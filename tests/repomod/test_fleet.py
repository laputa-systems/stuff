from __future__ import annotations

import json
import subprocess
import tomllib
from pathlib import Path
from typing import Any

import pytest

from repomod import paths, xsh_runtime
from repomod.catalog import add_pending, delete_repositories, load_catalog, remove_repository
from repomod.fleet_api import main
from repomod.fleet_intent import intent_revision

SCHEMA = "stuff.fleet.request.v1"


def dispatch(catalog: Path, request: dict[str, Any]) -> dict[str, Any]:
    result = subprocess.run(
        [xsh_runtime.executable(), paths.ROOT / "xsh/fleet/cli.xsh", "api", "--catalog", catalog],
        input=json.dumps(request), capture_output=True, text=True, timeout=20, check=False,
    )
    response = json.loads(result.stdout)
    if result.returncode == 2:
        raise ValueError(response["error"]["message"])
    if result.returncode == 3:
        assert response["error"]["code"] == "revision_conflict"
        raise ValueError("revision conflict")
    assert result.returncode == 0, result.stderr
    return response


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
    with pytest.raises(ValueError, match="revision conflict"):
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
    catalog_path: Path, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setattr(paths, "CATALOG", catalog_path)
    assert main(["show", "laputa-systems/python-build", "--freshness", "offline", "--limit", "1"]) == 0
    output = capfd.readouterr().out
    assert "Fleet brief" in output
    assert "repositories (1):" in output
    assert "campaigns (" in output
    assert "python-jit" in output


def test_owner_scopes_offline(catalog_path: Path, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    before = catalog_path.read_bytes()
    reply = dispatch(catalog_path, {
        "schema": SCHEMA, "op": "snapshot", "freshness": "offline",
        "views": ["repositories", "campaigns", "ready", "blockers", "conflicts", "status"],
    })
    rows = reply["results"]
    repos = {row["id"]: row for row in rows["repositories"]["items"]}
    campaigns = {row["id"]: row for row in rows["campaigns"]["items"]}
    assert repos["laputa-systems/gluon"]["readiness"] == "continuous_without_task"
    assert campaigns["python-jit"]["disposition"] == "paused"
    for repo in ("laputa-systems/node-build", "laputa-systems/python-build", "laputa-systems/smolith"):
        assert repos[repo]["readiness"] == "demand_driven_without_task"
    assert campaigns["smolith-http"]["disposition"] == "retired"
    assert repos["joshuarli/discover"]["pause"]["scope"] == "feature and research work"
    assert repos["laputa-systems/tm"]["management"] == "ignored"
    assert repos["laputa-systems/tm"]["pause"] is None
    assert campaigns["laputa-venus"]["disposition"] == "active"
    assert campaigns["laputa-venus"]["environment"] == "dev-dri"
    assert campaigns["stats-ns4"]["outcome"] == "accepted"
    assert not any(row["id"] == "stats-ns4" for row in rows["ready"]["items"])
    assert rows["conflicts"]["items"] == []
    assert reply["sources"]["campaign_reconciliation"]["errors"] == {}
    assert reply["sources"]["campaign_reconciliation"]["complete"]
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
    request = {
        "views": ["brief", "campaigns", "ready"], "select": {"repos": repos},
    }
    facts = {"metadata": {name: {"archived": False} for name in repos}}
    fixture = {"intent": intent, "facts": facts, "request": request, "as_of": "2026-12-09T00:00:00Z"}
    run = subprocess.run(
        [xsh_runtime.executable(), paths.ROOT / "xsh/fleet/conformance_driver.xsh"],
        input=json.dumps(fixture), text=True, capture_output=True, check=True, timeout=20,
    )
    results = json.loads(run.stdout)["results"]
    staffed = {
        "bctl-reactor-rustification", "crabc-f3", "stuff-xsh-port", "xsh-structural-performance",
    }
    ready = {row["id"] for row in results["ready"]["items"]}
    assert staffed <= set(results["brief"]["staffed"])
    assert staffed.isdisjoint(ready)
    assert "node-build-icu" not in ready | set(results["brief"]["staffed"])
    assert "node-build-crypto" in ready
    assert {"ctrs-compatibility", "stuff-completion", "stuff-graviola"} <= ready
    campaigns = {row["id"]: row for row in results["campaigns"]["items"]}
    assert campaigns["stuff-native-host"]["readiness"] == campaigns["bctl-external-benchmarks"]["readiness"] == "paused"
    assert campaigns["node-build-icu"]["readiness"] == "retired"
    assert campaigns["ctrs-compatibility"]["next"].endswith("(CTRS-248)")
    assert campaigns["ctrs-compatibility"]["evidence"][0]["source"].endswith("/pull/62")


def test_fleet_help_names_producer(capfd: pytest.CaptureFixture[str]) -> None:
    assert main(["--help"]) == 0
    assert "Maintained by Joshua Li: https://github.com/laputa-systems/stuff" in capfd.readouterr().out
