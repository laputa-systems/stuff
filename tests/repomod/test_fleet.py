from __future__ import annotations

import json
import threading
import time
import tomllib
from pathlib import Path

import pytest

from repomod import ghapi, paths
from repomod.catalog import add_pending, delete_repositories, load_catalog, remove_repository
from repomod.fleet_api import RevisionConflictError, dispatch, main
from repomod.fleet_facts import collect
from repomod.fleet_intent import intent_revision
from repomod.fleet_views import SCHEMA, inventory, normalize_snapshot, project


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
        "laputa-systems/python-build", "laputa-systems/smolith",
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
