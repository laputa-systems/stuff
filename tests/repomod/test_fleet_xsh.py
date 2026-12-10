from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import time
import tomllib
from copy import deepcopy
from pathlib import Path
from typing import Any

import pytest

from repomod import paths
from repomod.fleet_api import desired_state, dispatch, main
from repomod.fleet_intent import intent_revision
from repomod.fleet_views import SCHEMA, inventory, normalize_snapshot, project

XSH_FLEET = paths.ROOT / "xsh" / "fleet"
FIXTURE = Path(__file__).with_name("fleet-conformance.json")


@pytest.fixture
def xsh(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    monkeypatch.delenv("REPOMOD_CATALOG", raising=False)
    return executable


def run_xsh(
    executable: str, args: list[str], value: object | None = None, *, script: str = "cli.xsh",
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [executable, XSH_FLEET / script, *args],
        cwd=paths.ROOT,
        input=json.dumps(value) if value is not None else None,
        text=True,
        capture_output=True,
        check=False,
        timeout=10,
    )


def assert_snapshot(actual: dict[str, Any], expected: dict[str, Any]) -> None:
    assert actual["as_of"][:10] == expected["as_of"][:10]
    assert actual["snapshot_id"].startswith("sha256:")
    assert {k: v for k, v in actual.items() if k not in {"as_of", "snapshot_id"}} == {
        k: v for k, v in expected.items() if k not in {"as_of", "snapshot_id"}
    }


@pytest.mark.parametrize("variant", ["shared", "archive-and-ordering", "empty"])
def test_fleet_conformance(xsh: str, variant: str) -> None:
    fixture = json.loads(FIXTURE.read_text())
    data, facts, request = fixture["intent"], fixture["facts"], fixture["request"]
    if variant == "archive-and-ordering":
        data["archived"] = {"acme/tool": True}
        data["repos"]["acme"] = dict(reversed(list(data["repos"]["acme"].items())))
        facts["sources"] = {"test": {"complete": False, "observations": ["2025-12-31T00:00:00Z"]}}
        request.update(views=["repositories", "conflicts", "brief", "campaigns", "ready"], limit=1, offset=0)
    elif variant == "empty":
        request.update(select={"owners": ["missing"]}, views=["brief", "repositories", "conflicts"], offset=10)
    normalized = normalize_snapshot(request, inventory(data))
    expected = project(data, intent_revision(data), facts, normalized, fixture["as_of"])
    run = run_xsh(xsh, [], fixture, script="conformance_driver.xsh")
    assert run.returncode == 0, run.stderr
    assert json.loads(run.stdout) == expected


@pytest.mark.parametrize("command", ["validate", "brief", "ready", "show"])
def test_real_catalog(xsh: str, command: str, capsys: pytest.CaptureFixture[str]) -> None:
    flags = ["--json"]
    if command != "validate":
        flags.extend(["--freshness", "offline"])
    if command == "show":
        flags.extend(["--inventory", "pending"])
    assert main([command, *flags]) == 0
    expected = json.loads(capsys.readouterr().out)
    run = run_xsh(xsh, [command, *flags])
    assert run.returncode == 0, run.stderr
    actual = json.loads(run.stdout)
    if command == "validate":
        assert actual == expected
    else:
        assert_snapshot(actual, expected)


@pytest.mark.parametrize("freshness", ["offline", "cached"])
def test_cached_fleet_metadata(xsh: str, freshness: str) -> None:
    cache = Path(os.environ["XDG_CACHE_HOME"]) / "repomod"
    cache.mkdir(parents=True)
    name = "laputa-systems/stuff"
    fetched_at = int(time.time()) - 9
    (cache / "fleet-metadata-v1.json").write_text(json.dumps({
        "version": 1,
        "entries": {name: {
            "fetched_at": fetched_at,
            "remote": {"repository": name, "default_branch": "main", "sha": "fixture",
                       "archived": False, "private": False},
        }},
    }))
    request = {
        "schema": SCHEMA, "op": "snapshot", "select": {"repos": [name]},
        "freshness": freshness, "views": ["repositories"],
    }
    expected = dispatch(paths.CATALOG, request)
    run = run_xsh(xsh, ["api"], request)
    assert run.returncode == 0, run.stderr
    actual = json.loads(run.stdout)
    old_row = expected["results"]["repositories"]["items"][0]
    new_row = actual["results"]["repositories"]["items"][0]
    assert abs(old_row.pop("age_seconds") - new_row.pop("age_seconds")) <= 1
    assert_snapshot(actual, expected)


@pytest.mark.parametrize(
    ("request_update", "message"),
    [
        ({"views": []}, "views must name one or more supported views"),
        ({"select": {"repos": ["missing/repository"]}}, "select.repos contains an unknown repository ID"),
        ({"limit": 0}, "offset must be nonnegative and limit must be positive"),
    ],
)
def test_invalid_snapshot(xsh: str, request_update: dict[str, object], message: str) -> None:
    request = {"schema": SCHEMA, "op": "snapshot", "freshness": "offline", **request_update}
    with pytest.raises(ValueError, match=f"^{re.escape(message)}$"):
        dispatch(paths.CATALOG, request)
    run = run_xsh(xsh, ["api"], request)
    assert run.returncode == 2
    assert json.loads(run.stdout)["error"] == {"code": "invalid_request", "message": message}


def test_invalid_catalog_and_path_override(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(paths.CATALOG.read_text().replace("version = 4", "version = 99", 1))
    monkeypatch.setattr(paths, "CATALOG", catalog)
    monkeypatch.setenv("REPOMOD_CATALOG", str(catalog))
    assert main(["validate", "--json"]) == 1
    expected = json.loads(capsys.readouterr().out)
    run = run_xsh(xsh, ["validate", "--json"])
    assert run.returncode == 1
    assert json.loads(run.stdout) == expected
    run = run_xsh(xsh, ["validate", "--json", "--catalog", str(paths.FLEET / "catalog.toml")])
    assert run.returncode == 0, run.stderr


def test_desired_state_and_revision_conflict(xsh: str, tmp_path: Path) -> None:
    catalog = tmp_path / "catalog.toml"
    before = paths.CATALOG.read_bytes()
    catalog.write_bytes(before)
    data = tomllib.loads(before.decode())
    request = {
        "schema": SCHEMA, "op": "apply", "expected_intent_revision": intent_revision(data),
        "changes": [{"kind": "policy", "id": "laputa-systems/gluon", "desired": {"standing": "demand-driven"}}],
    }
    for changes in (request["changes"], []):
        updated = {**request, "changes": changes}
        expected = [
            {"kind": {"policy": "policy", "campaigns": "campaign", "repos": "repository"}[table],
             "id": target, "desired": desired}
            for (table, target), desired in desired_state(data, updated).items()
        ]
        run = run_xsh(xsh, [], {"intent": data, "request": updated}, script="conformance_driver.xsh")
        assert run.returncode == 0, run.stderr
        assert json.loads(run.stdout) == expected
    stale = {**request, "expected_intent_revision": "sha256:stale"}
    run = run_xsh(xsh, ["api", "--catalog", str(catalog)], stale)
    assert run.returncode == 3
    assert json.loads(run.stdout)["error"] == {
        "code": "revision_conflict", "current_intent_revision": request["expected_intent_revision"],
        "message": "expected intent revision does not match the current catalog",
    }
    noop = {**request, "changes": []}
    run = run_xsh(xsh, ["api", "--catalog", str(catalog)], noop)
    assert run.returncode == 0, run.stderr
    assert json.loads(run.stdout) == dispatch(catalog, noop)
    run = run_xsh(xsh, ["api", "--catalog", str(catalog)], request)
    assert run.returncode == 1
    assert json.loads(run.stdout)["error"]["code"] == "catalog_error"
    assert catalog.read_bytes() == before


def test_scoped_pause_cannot_become_ready(xsh: str) -> None:
    fixture = json.loads(FIXTURE.read_text())
    scoped = deepcopy(fixture["intent"]["campaigns"]["prepare"])
    scoped["pause"] = {"reason": "waiting", "scope": "this campaign", "source": "owner", "resume": "decision"}
    fixture["intent"]["campaigns"]["prepare"] = scoped
    run = run_xsh(xsh, [], fixture, script="conformance_driver.xsh")
    assert run.returncode == 0, run.stderr
    results = json.loads(run.stdout)["results"]
    assert results["ready"]["items"] == []
    assert results["blockers"]["items"][0]["reasons"] == [{"code": "scope_review_required", "ref": "prepare"}]


def test_human_show_renders_brief_and_list(xsh: str) -> None:
    run = run_xsh(xsh, ["show", "--freshness", "offline", "--inventory", "pending", "--limit", "1"])
    assert run.returncode == 0, run.stderr
    assert "Fleet brief · " in run.stdout
    assert "repositories (" in run.stdout
    assert "next offset: 1" in run.stdout
