from __future__ import annotations

import json
import subprocess
import threading
import time
import tomllib
from pathlib import Path
from typing import override

import pytest

from repomod import fleet_facts, fleet_observers, ghapi, github, paths
from repomod.catalog import add_pending, delete_repositories, load_catalog, remove_repository
from repomod.fleet_api import RevisionConflictError, dispatch, main
from repomod.fleet_facts import collect
from repomod.fleet_intent import intent_revision
from repomod.fleet_views import SCHEMA, inventory, normalize_snapshot, project
from repomod.types import OpenPullRequest, RemoteRepository


def test_language_neutral_snapshot() -> None:
    fixture = json.loads(Path(__file__).with_name("fleet-conformance.json").read_text())
    intent, facts = fixture["intent"], fixture["facts"]
    request = normalize_snapshot(fixture["request"], inventory(intent))
    response = project(intent, intent_revision(intent), facts, request, fixture["as_of"])
    results = response["results"]
    actual = {
        "brief": results["brief"],
        "ready": [row["id"] for row in results["ready"]["items"]],
        "blockers": {row["id"]: row["reasons"] for row in results["blockers"]["items"]},
    }
    assert actual == fixture["expected"]
    reverse = dict(reversed(tuple(intent.items())))
    assert project(reverse, intent_revision(reverse), facts, request, fixture["as_of"]) == response


@pytest.fixture
def catalog_path(tmp_path: Path) -> Path:
    path = tmp_path / "catalog.toml"
    path.write_text(paths.CATALOG.read_text(), encoding="utf-8")
    return path


def test_migration_and_writers_keep_history(catalog_path: Path) -> None:
    initial = tomllib.loads(catalog_path.read_text())
    catalog = load_catalog(catalog_path)
    assert set(catalog.owners) == {"laputa-systems", "joshuarli"}
    assert delete_repositories(catalog, ["laputa-systems/tm", "joshuarli/jstack", "laputa-systems/python-build"]) == [
        "joshuarli/jstack", "laputa-systems/python-build", "laputa-systems/tm",
    ]
    assert remove_repository(catalog, "LAPUTA-SYSTEMS", "smolith")
    assert add_pending(catalog, ["laputa-systems/smolith", "laputa-systems/new"]) == ["laputa-systems/new"]
    now = tomllib.loads(catalog_path.read_text())
    assert now["overrides"] == initial["overrides"]
    assert now["policy"] == initial["policy"]
    assert now["campaigns"] == initial["campaigns"]
    assert now["repos"] == {**initial["repos"], "laputa-systems": {**initial["repos"]["laputa-systems"], "new": []}}
    assert {str(repo.id) for repo in load_catalog(catalog_path).retired_checkouts} == {
        *initial.get("archived", {}), "laputa-systems/python-build", "laputa-systems/smolith",
    }


def test_apply_is_atomic_and_revision_checked(catalog_path: Path) -> None:
    before = catalog_path.read_bytes()
    revision = intent_revision(tomllib.loads(before.decode()))
    good = {"kind": "policy", "id": "laputa-systems/gluon", "desired": {"standing": "demand-driven"}}
    request = {"op": "apply", "schema": SCHEMA, "expected_intent_revision": revision}
    with pytest.raises(ValueError, match="conflicting desired states"):
        dispatch(catalog_path, {**request, "changes": [good, {**good, "desired": {"standing": "continuous"}}]})
    with pytest.raises(ValueError, match="unknown repository"):
        dispatch(catalog_path, {**request, "changes": [good, {**good, "id": "some/missing"}]})
    assert catalog_path.read_bytes() == before
    first = dispatch(catalog_path, {**request, "changes": [good, good]})
    assert first["changed"]
    after = catalog_path.read_bytes()
    with pytest.raises(RevisionConflictError):
        dispatch(catalog_path, {**request, "changes": [good]})
    next_request = {**request, "expected_intent_revision": first["intent_revision"], "changes": [good]}
    assert not dispatch(catalog_path, next_request)["changed"]
    assert catalog_path.read_bytes() == after
    old, new = tomllib.loads(before.decode()), tomllib.loads(after.decode())
    old["policy"]["laputa-systems/gluon"]["standing"] = "demand-driven"
    assert old == new


def test_resume_requires_explicit_decision(catalog_path: Path) -> None:
    before = catalog_path.read_bytes()
    intent = tomllib.loads(before.decode())
    campaign = intent["campaigns"]["python-jit"]
    request = {"op": "apply", "schema": SCHEMA, "expected_intent_revision": intent_revision(intent)}
    desired = {**campaign, "disposition": "active", "next": "Qualify the JIT"}
    change = {"kind": "campaign", "id": "python-jit", "desired": desired}
    with pytest.raises(ValueError, match="unresolved pause"):
        dispatch(catalog_path, {**request, "changes": [change]})
    del desired["pause"]
    with pytest.raises(ValueError, match="explicit resumption decision"):
        dispatch(catalog_path, {**request, "changes": [change]})
    assert catalog_path.read_bytes() == before
    desired["decision"] = {"reason": "Owner authorized resuming the scoped research", "source": "owner decision"}
    assert dispatch(catalog_path, {**request, "changes": [change]})["changed"]


def test_human_show(
    catalog_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setattr(paths, "CATALOG", catalog_path)
    assert main(["show", "laputa-systems/python-build", "--freshness", "offline", "--limit", "1"]) == 0
    output = capsys.readouterr().out
    assert "Fleet brief" in output
    assert "repositories (1):" in output
    assert "campaigns (" in output
    assert "python-jit" in output


def test_owner_scopes_offline(catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    def forbidden() -> ghapi.Transport:
        pytest.fail("offline touched GitHub")

    monkeypatch.setattr(ghapi, "default_transport", forbidden)
    monkeypatch.setattr(fleet_facts, "environments", lambda _: ({"dev-dri": False}, {}))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    before = catalog_path.read_bytes()
    reply = dispatch(catalog_path, {
        "schema": SCHEMA, "op": "snapshot", "freshness": "offline",
        "views": ["repositories", "campaigns", "ready", "blockers", "conflicts", "status"],
    })
    rows = reply["results"]
    repos = {row["id"]: row for row in rows["repositories"]["items"]}
    campaigns = {row["id"]: row for row in rows["campaigns"]["items"]}
    for repo in ("laputa-systems/python-build", "laputa-systems/smolith", "laputa-systems/gluon"):
        assert repos[repo]["readiness"] == "continuous_without_task"
    assert campaigns["python-jit"]["disposition"] == "paused"
    assert repos["laputa-systems/node-build"]["readiness"] == "demand_driven_without_task"
    assert campaigns["smolith-http"]["disposition"] == "retired"
    assert repos["joshuarli/discover"]["pause"]["scope"] == "feature and research work"
    assert repos["laputa-systems/tm"]["management"] == "ignored"
    assert repos["laputa-systems/tm"]["pause"] is None
    assert campaigns["laputa-venus"]["disposition"] == "active"
    assert {"code": "environment_required", "ref": "dev-dri"} in campaigns["laputa-venus"]["reasons"]
    assert campaigns["stats-ns4"]["outcome"] == "accepted"
    assert not any(row["id"] == "stats-ns4" for row in rows["ready"]["items"])
    assert rows["conflicts"]["items"] == []
    assert reply["sources"]["campaign_reconciliation"]["complete"]
    assert reply["sources"]["campaign_reconciliation"]["errors"] == {}
    assert not reply["sources"]["campaign_source_freshness"]["complete"]
    assert not reply["sources"]["open_prs"]["complete"]
    assert catalog_path.read_bytes() == before


def test_management_exclusions_remain_visible_without_observations(
    catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    excluded = {f"joshuarli/{name}" for name in ("SingleFile", "async-tar", "darkhttpd", "sentry", "single-file-cli")}
    other = "joshuarli/aincrad2"
    reply = dispatch(catalog_path, {
        "schema": SCHEMA, "op": "snapshot", "freshness": "offline",
        "select": {"repos": [other, *sorted(excluded)]},
        "views": ["repositories", "ready", "blockers", "dependencies"],
    })
    rows = {row["id"]: row for row in reply["results"]["repositories"]["items"]}
    for repo in excluded:
        row = rows[repo]
        assert row["management"] == row["readiness"] == "ignored"
        assert row["archived"] is None
        assert row["pause"] is None
        assert row["tags"]
        assert row["management_exclusion"]["reason"] == "the ones you cant resolve are out of scope"
    assert set(reply["sources"]["github.metadata"]["errors"]) == {other}
    assert excluded.isdisjoint(reply["sources"]["dependency_inventory"]["errors"])
    assert reply["results"]["ready"]["items"] == reply["results"]["blockers"]["items"] == []


def test_curated_work_distinguishes_staffed_campaigns_and_closed_actions(catalog_path: Path) -> None:
    intent = tomllib.loads(catalog_path.read_text())
    repos = ["joshuarli/bctl", "joshuarli/crabc", "joshuarli/ctrs", "laputa-systems/node-build",
             "laputa-systems/stuff", "laputa-systems/xsh"]
    request = normalize_snapshot({
        "views": ["brief", "campaigns", "ready"], "select": {"repos": repos},
    }, inventory(intent))
    facts = {"metadata": {name: {"archived": False} for name in repos}}
    results = project(intent, intent_revision(intent), facts, request, "2026-12-09T00:00:00Z")["results"]
    staffed = {
        "bctl-reactor-rustification", "crabc-f3", "stuff-xsh-port", "xsh-structural-performance",
    }
    ready = {row["id"] for row in results["ready"]["items"]}
    assert staffed <= set(results["brief"]["staffed"])
    assert staffed.isdisjoint(ready)
    assert {"node-build-icu", "node-build-crypto"}.isdisjoint(ready | set(results["brief"]["staffed"]))
    assert {"ctrs-compatibility", "stuff-completion", "stuff-graviola"} <= ready
    campaigns = {row["id"]: row for row in results["campaigns"]["items"]}
    assert campaigns["stuff-native-host"]["readiness"] == campaigns["bctl-external-benchmarks"]["readiness"] == "paused"
    assert campaigns["node-build-icu"]["readiness"] == "retired"
    assert campaigns["node-build-crypto"]["readiness"] == "paused"
    assert campaigns["ctrs-compatibility"]["next"].endswith("(CTRS-248)")
    assert campaigns["ctrs-compatibility"]["evidence"][0]["source"].endswith("/pull/62")


def test_reconciliation_coverage_tracks_selected_campaigns(catalog_path: Path) -> None:
    intent = tomllib.loads(catalog_path.read_text())
    python = intent["campaigns"]["python-jit"]
    python["reconciliation"] = {"unresolved": "roadmap not visible"}
    del intent["campaigns"]["smolith-http"]["reconciliation"]
    base = {"schema": SCHEMA, "op": "snapshot", "freshness": "offline", "views": ["campaigns", "conflicts"]}
    for repo, expected in (
        ("laputa-systems/python-build", {"python-jit": "roadmap not visible"}),
        ("laputa-systems/smolith", {"smolith-http": "no reviewed campaign sources recorded"}),
        ("joshuarli/usr", {}),
    ):
        request = normalize_snapshot({**base, "select": {"repos": [repo]}}, inventory(intent))
        facts, _ = collect(load_catalog(catalog_path), intent, request)
        source = facts["sources"]["campaign_reconciliation"]
        assert source["errors"] == expected
        assert source["complete"] == (not expected)


def test_reconciliation_reports_reviewed_conflict(catalog_path: Path) -> None:
    intent = tomllib.loads(catalog_path.read_text())
    review = intent["campaigns"]["usr-xsh"]["reconciliation"]
    review["conflict"] = {"code": "fixture_disagreement", "detail": "Two reviewed sources disagree"}
    request = normalize_snapshot({
        "op": "snapshot", "freshness": "offline", "views": ["conflicts"],
        "select": {"repos": ["joshuarli/usr"]},
    }, inventory(intent))
    facts, _ = collect(load_catalog(catalog_path), intent, request)
    assert {row["campaign"] for row in facts["conflicts"]} == {"usr-xsh"}
    assert all(row["sources"] for row in facts["conflicts"])
    assert facts["sources"]["campaign_reconciliation"]["complete"]


class FixtureTransport:
    api_url = ghapi.API_URL
    name = "fixture"

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.active = 0
        self.peak = 0
        self.metadata_calls = 0
        self.pr_calls = 0

    def send(self, method: str, path: str, body: bytes | None) -> ghapi.Response:
        with self._lock:
            self.active += 1
            self.peak = max(self.peak, self.active)
        try:
            if body is None:
                return ghapi.Response(200, {}, b"[]")
            request = json.loads(body)
            selected = {
                key.removesuffix("_owner") for key in request["variables"] if key.endswith("_owner")
            }
            if "isArchived isPrivate" in request["query"]:
                with self._lock:
                    self.metadata_calls += 1
                entry = {"isArchived": False, "isPrivate": False, "defaultBranchRef": {
                    "name": "main", "target": {"oid": "a" * 40, "committedDate": "2026-01-01T00:00:00Z"},
                }}
            elif "pullRequests(states: OPEN" in request["query"]:
                with self._lock:
                    self.pr_calls += 1
                entry = {"pullRequests": {"nodes": [], "pageInfo": {"hasNextPage": True, "endCursor": "more"}}}
            else:
                return ghapi.Response(200, {}, b'{"data":{}}')
            time.sleep(0.004)
            return ghapi.Response(200, {}, json.dumps({"data": dict.fromkeys(selected, entry)}).encode())
        finally:
            with self._lock:
                self.active -= 1


def test_live_campaign_observations(catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    catalog = load_catalog(catalog_path)
    intent = tomllib.loads(catalog_path.read_text())
    source = "https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md"
    campaign = intent["campaigns"]["laputa-venus"]
    intent["campaigns"] = {"laputa-venus": campaign}
    campaign["next"] = "Qualify LAP-51"
    campaign["evidence"] = []
    observed_ref = "https://github.com/laputa-systems/laputa/pull/10"
    monkeypatch.setattr(fleet_facts, "environments", lambda required: (dict.fromkeys(required, True), {}))
    monkeypatch.setattr(fleet_facts, "agent_work", lambda *a, **k: ({"laputa-venus"}, {}))
    monkeypatch.setattr(github, "open_pull_requests", lambda repos: {
        str(repo.id): ([
            OpenPullRequest(10, observed_ref, "MERGEABLE", "CLEAN", "LAP-51 qualification", True),
            OpenPullRequest(11, observed_ref + "1", "MERGEABLE", "CLEAN", "Unrelated launch work"),
        ] if repo.id.name == "laputa" else [], None) for repo in repos
    })

    class RoadmapTransport(FixtureTransport):
        def __init__(self) -> None:
            super().__init__()
            self.latest = "b" * 40

        @override
        def send(self, method: str, path: str, body: bytes | None) -> ghapi.Response:
            if method == "GET":
                assert path.startswith("repos/laputa-systems/laputa/contents/docs/roadmap.md?ref=")
                sha = self.latest if path.endswith("=master") else "a" * 40
                return ghapi.Response(200, {}, json.dumps({"sha": sha}).encode())
            return super().send(method, path, body)

    request = normalize_snapshot({
        "views": ["brief", "campaigns", "ready", "conflicts"], "freshness": "refresh",
        "select": {"repos": ["laputa-systems/laputa"]},
    }, inventory(intent))
    transport = RoadmapTransport()
    facts, as_of = collect(catalog, intent, request, transport=transport)
    assert facts["sources"]["campaign_source_freshness"]["complete"]
    response = project(intent, intent_revision(intent), facts, request, as_of)["results"]
    row = next(row for row in response["campaigns"]["items"] if row["id"] == "laputa-venus")
    assert row["source_drift"] == [{"ref": source, "reviewed": "a" * 40, "observed": "b" * 40}]
    assert row["overlapping_pull_requests"] == [observed_ref]
    assert row["liveness"] == "active"
    assert response["conflicts"]["items"] == []
    assert response["ready"]["items"] == []
    assert response["brief"]["staffed"] == ["laputa-venus"]

    transport.latest = "a" * 40
    monkeypatch.setattr(fleet_facts, "agent_work", lambda *a, **k: (set(), {"local": "unavailable"}))
    monkeypatch.setattr(github, "open_pull_requests", lambda repos: {str(repo.id): ([], None) for repo in repos})
    facts, as_of = collect(catalog, intent, request, transport=transport)
    response = project(intent, intent_revision(intent), facts, request, as_of)["results"]
    assert "laputa-venus" in [row["id"] for row in response["ready"]["items"]]
    assert response["brief"]["staffed"] == []


def test_second_laputa_campaign_does_not_change_venus_readiness(catalog_path: Path) -> None:
    intent = tomllib.loads(catalog_path.read_text())
    venus = intent["campaigns"]["laputa-venus"]
    intent["campaigns"] = {"laputa-venus": venus}
    request = normalize_snapshot({
        "views": ["brief", "campaigns", "ready"], "select": {"repos": ["laputa-systems/laputa"]},
    }, inventory(intent))
    facts = {
        "metadata": {name: {"archived": False} for name in venus["repositories"]},
        "environments": {"dev-dri": True},
    }

    before = project(intent, intent_revision(intent), facts, request, "2026-12-11T00:00:00Z")["results"]
    venus_before = before["campaigns"]["items"][0]
    assert venus_before["readiness"] == "ready"
    intent["campaigns"]["laputa-independent"] = {
        "repositories": ["laputa-systems/laputa"], "scope": "Independent work", "objective": "Separate proof",
        "disposition": "active", "assignment": "Another lane", "next": "Qualify independent work",
        "plan": "https://example.invalid/independent-plan",
        "reconciliation": {"sources": [{"ref": "https://example.invalid/independent-plan", "revision": "a" * 40}]},
    }
    after = project(intent, intent_revision(intent), facts, request, "2026-12-11T00:00:00Z")["results"]
    rows = {row["id"]: row for row in after["campaigns"]["items"]}
    assert rows["laputa-venus"] == venus_before
    assert rows["laputa-independent"]["readiness"] == "coordinate_assignment"
    assert [row["id"] for row in after["ready"]["items"]] == ["laputa-venus"]
    assert after["brief"]["staffed"] == ["laputa-independent"]


def test_git_observation_does_not_assert_archival_or_deletion(
    catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    intent = tomllib.loads(catalog_path.read_text())
    names = ("joshuarli/bctl", "joshuarli/agentctl")
    monkeypatch.setattr(github, "remote_metadata", lambda repos: {
        str(repo.id): RemoteRepository(str(repo.id), None, None, None, "GitHub API access error") for repo in repos
    })

    def ls_remote(args: list[str], **kwargs: object) -> subprocess.CompletedProcess[bytes]:
        assert kwargs["env"] == {"GIT_TERMINAL_PROMPT": "0"}
        if args[-2].endswith("/bctl.git"):
            return subprocess.CompletedProcess(args, 0, b"ref: refs/heads/main\tHEAD\n" + b"a" * 40 + b"\tHEAD\n", b"")
        return subprocess.CompletedProcess(args, 128, b"", b"not found")

    monkeypatch.setattr(fleet_observers.git, "run_git_bytes", ls_remote)
    request = normalize_snapshot({
        "views": ["repositories"], "freshness": "refresh", "select": {"repos": list(names)},
    }, inventory(intent))
    facts, as_of = collect(load_catalog(catalog_path), intent, request, transport=FixtureTransport())
    assert not facts["sources"]["github.metadata"]["complete"]
    assert not facts["sources"]["git.availability"]["complete"]
    rows = project(intent, intent_revision(intent), facts, request, as_of)["results"]["repositories"]["items"]
    rows = {row["id"]: row for row in rows}
    assert rows[names[0]]["metadata_state"] == "git_only"
    assert rows[names[0]]["head"] == "a" * 40
    assert rows[names[1]]["metadata_state"] == "access_error"
    assert all(row["archived"] is None for row in rows.values())


def test_local_agent_observer_only_matches_live_owned_work(
    catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
) -> None:
    catalog = load_catalog(catalog_path)
    repo = next(repo for repo in catalog.repositories if repo.id.name == "ctrs")
    monkeypatch.setattr(fleet_observers.shutil, "which", lambda _: "/bin/pi-subagent-bridge")
    monkeypatch.setattr(fleet_observers.git, "validated_checkout", lambda *_: tmp_path)

    def command(args: list[str], **_: object) -> str:
        assert args == ["/bin/pi-subagent-bridge", "campaign", "list", "--json", str(tmp_path)]
        return json.dumps([
            {"title": "CTRS-200 live", "owner_active": True, "execution_state": "running"},
            {"title": "CTRS-201 stale", "owner_active": False, "execution_state": "running"},
            {"title": "CTRS-202 finished", "owner_active": True, "execution_state": "succeeded"},
        ])

    monkeypatch.setattr(fleet_observers, "_command", command)
    campaigns = {str(n): {"repositories": [str(repo.id)], "scope": f"CTRS-{n}"} for n in range(200, 203)}
    assert fleet_observers.agent_work(catalog, (repo,), campaigns, jobs=1, deadline=time.monotonic() + 5) == (
        {"200"}, {},
    )


def test_collection_shares_metadata_and_budget(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    path = tmp_path / "catalog.toml"
    names = [f"tool-{index}" for index in range(22)]
    path.write_text(
        'version = 4\n[workspace]\nroot = "~/repos"\npersonal_owner = "me"\n[repos.me]\n'
        + "".join(f'{name} = ["tool"]\n' for name in names),
    )
    catalog = load_catalog(path)
    intent = tomllib.loads(path.read_text())
    request = normalize_snapshot({
        "views": ["brief", "repositories", "status", "ready"],
        "freshness": "refresh",
        "select": {"owners": ["me"], "tags": ["tool"], "repos": [f"me/{name}" for name in names] + ["ME/TOOL-0"]},
    }, inventory(intent))
    transport = FixtureTransport()
    facts, _ = collect(catalog, intent, request, transport=transport, jobs=1)
    assert len(facts["metadata"]) == len(facts["status"]) == 22
    assert transport.metadata_calls == 2
    assert transport.pr_calls == 2
    assert transport.peak == 1
    assert not facts["sources"]["open_prs"]["complete"]
    assert "first 20" in facts["sources"]["open_prs"]["errors"]["me/tool-0"]


def test_fleet_help_names_producer(capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(SystemExit) as raised:
        main(["--help"])
    assert raised.value.code == 0
    assert "Maintained by Joshua Li: https://github.com/laputa-systems/stuff" in capsys.readouterr().out
