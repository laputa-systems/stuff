from __future__ import annotations

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
import tomllib
from copy import deepcopy
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from typing import Any, override

import github_rest_fake
import pytest
from exposed_origin import exposed_origin

from repomod import paths, xsh_runtime
from repomod.catalog import atomic_write
from repomod.fleet_api import desired_state, dispatch, main
from repomod.fleet_intent import intent_revision
from repomod.fleet_views import SCHEMA, inventory, normalize_snapshot, project

XSH_FLEET = paths.ROOT / "xsh" / "fleet"
FIXTURE = Path(__file__).with_name("fleet-conformance.json")


@pytest.mark.parametrize("command", ["validate", "brief", "ready", "show", "api"])
def test_installed_fleet_dispatches_reads(
    xsh: str, command: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
) -> None:
    marker = tmp_path / "ran-xsh"
    launcher = tmp_path / "pinned-xsh"
    launcher.write_text(f'#!/bin/sh\nprintf "%s" "$2" > "{marker}"\nexec "{xsh}" "$@"\n')
    launcher.chmod(0o755)
    monkeypatch.delenv("REPOMOD_FLEET_ENGINE", raising=False)
    flags = [] if command == "api" else ["--json"]
    if command not in {"api", "validate"}:
        flags.extend(["--freshness", "offline"])
    payload = json.dumps({"schema": SCHEMA, "op": "snapshot", "views": ["brief"], "freshness": "offline"})
    code = (
        "import sys; from pathlib import Path; from repomod import xsh_runtime; from repomod.fleet_api import main\n"
        "launcher = Path(sys.argv.pop(1)); xsh_runtime.executable = lambda: launcher\n"
        "raise SystemExit(main())"
    )
    args = [sys.executable, "-c", code, str(launcher), command, *flags]
    result = subprocess.run(
        args, cwd=paths.ROOT, input=payload, capture_output=True, text=True, timeout=20, check=False,
    )
    assert result.returncode == 0, result.stderr
    assert marker.read_text() == command
    assert json.loads(result.stdout)["schema"] == "stuff.fleet.response.v1"
    marker.unlink()
    monkeypatch.setenv("REPOMOD_FLEET_ENGINE", "python")
    rollback = subprocess.run(
        args, cwd=paths.ROOT, input=payload, capture_output=True, text=True, timeout=20, check=False,
    )
    assert rollback.returncode == 0, rollback.stderr
    assert not marker.exists()
    assert json.loads(rollback.stdout)["schema"] == "stuff.fleet.response.v1"


@pytest.mark.parametrize("engine", [None, "xsh"])
def test_fleet_apply_requires_xsh(
    engine: str | None, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    def unavailable() -> Path:
        raise xsh_runtime.XshRuntimeError("no runtime here")

    monkeypatch.setattr(xsh_runtime, "executable", unavailable)
    if engine is None:
        monkeypatch.delenv("REPOMOD_FLEET_ENGINE", raising=False)
    else:
        monkeypatch.setenv("REPOMOD_FLEET_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["fleet", "api"])
    assert main() == 1
    assert capsys.readouterr().err == "fleet: no runtime here; set REPOMOD_FLEET_ENGINE=python to roll back\n"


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
    stable = []
    for response in (actual, expected):
        response = deepcopy(response)
        as_of = datetime.fromisoformat(response.pop("as_of"))
        response.pop("snapshot_id")
        observations = sorted({at for source in response["sources"].values() for at in source["observations"]})
        assert response.pop("observation_window") == (
            {"oldest": observations[0], "newest": observations[-1]} if observations else None
        )
        for facet in ("checkout", "environment", "agent_work"):
            if facet in response["sources"]:
                source = response["sources"][facet]
                for at in source["observations"]:
                    assert 0 <= (as_of - datetime.fromisoformat(at)).total_seconds() < 5
                source["observations"] = bool(source["observations"])
        stable.append(response)
    assert stable[0] == stable[1]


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
    assert main([command, *flags]) == 0
    expected = json.loads(capsys.readouterr().out)
    run = run_xsh(xsh, [command, *flags])
    assert run.returncode == 0, run.stderr
    actual = json.loads(run.stdout)
    if command == "validate":
        assert actual == expected
    else:
        assert_snapshot(actual, expected)


def stable_text(output: str) -> str:
    output = re.sub(r"\d{4}-\d\d-\d\dT[\d:.]+(Z|\+00:00)", "TIME", output)
    output = re.sub(r'"observations": ?\[[^]]*\]', '"observations": []', output)
    output = re.sub(r'"snapshot_id": ?"sha256:[0-9a-f]+"', '"snapshot_id": "ID"', output)
    output = re.sub(r'age_seconds": \d+', 'age_seconds": 0', output)
    return re.sub(r"cached \d+[smhd] ", "cached AGE ", output)


@pytest.mark.parametrize("command", ["validate", "brief", "ready", "show"])
def test_real_catalog_text(xsh: str, command: str, capsys: pytest.CaptureFixture[str]) -> None:
    flags = [] if command == "validate" else ["--freshness", "offline"]
    assert main([command, *flags]) == 0
    expected = capsys.readouterr().out
    run = run_xsh(xsh, [command, *flags])
    assert run.returncode == 0, run.stderr
    assert stable_text(run.stdout) == stable_text(expected)


def test_fleet_qualification(xsh: str, tmp_path: Path) -> None:
    run = subprocess.run(
        [xsh, XSH_FLEET / "qualify.xsh", xsh, tmp_path / "qualification"],
        cwd=paths.ROOT, capture_output=True, text=True, check=False, timeout=180,
    )
    assert run.returncode == 0, run.stderr
    assert run.stdout.endswith("qualification: passed\n")


@pytest.mark.parametrize("freshness", ["offline", "cached"])
def test_cached_fleet_metadata(xsh: str, freshness: str, tmp_path: Path) -> None:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        'version = 4\n[workspace]\nroot = "/tmp"\npersonal_owner = "acme"\n[repos.acme]\ntool = ["tool"]\n'
    )
    cache = Path(os.environ["XDG_CACHE_HOME"]) / "repomod"
    cache.mkdir(parents=True)
    name = "acme/tool"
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
    python_start = int(time.time())
    expected = dispatch(catalog, request)
    python_end = int(time.time())
    xsh_start = int(time.time())
    run = run_xsh(xsh, ["api", "--catalog", str(catalog)], request)
    xsh_end = int(time.time())
    assert run.returncode == 0, run.stderr
    actual = json.loads(run.stdout)
    for response, start, end in ((expected, python_start, python_end), (actual, xsh_start, xsh_end)):
        row = response["results"]["repositories"]["items"][0]
        assert start - fetched_at <= row.pop("age_seconds") <= end - fetched_at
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
    assert catalog.read_bytes() == before


def test_installed_apply_matches_python(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    before = '# fleet rationale\n' + paths.CATALOG.read_text().replace(
        '[policy."laputa-systems/gluon"]\n', '[policy."laputa-systems/gluon"] # retained policy note\n',
    )
    catalog = tmp_path / "native.toml"
    catalog.write_text(before)
    oracle = tmp_path / "oracle.toml"
    oracle.write_text(before)
    data = tomllib.loads(before)
    campaign = data["campaigns"]["python-jit"]
    assert shutil.which("xsh") == xsh
    request = {
        "schema": SCHEMA, "op": "apply", "expected_intent_revision": intent_revision(data),
        "changes": [
            {"kind": "repository", "id": "laputa-systems/gluon", "desired": {"tags": ["tool"]}},
            {"kind": "policy", "id": "laputa-systems/gluon", "desired": {"standing": "demand-driven"}},
            {
                "kind": "campaign", "id": "python-jit",
                "desired": {**campaign, "objective": campaign["objective"] + " Update."},
            },
        ],
    }
    monkeypatch.delenv("REPOMOD_FLEET_ENGINE", raising=False)
    launcher = (
        "import sys; from pathlib import Path; from repomod import paths; "
        "from repomod.fleet_api import main; paths.CATALOG = Path(sys.argv.pop(1)); raise SystemExit(main())"
    )
    args = [sys.executable, "-c", launcher]
    native = subprocess.run(
        [*args, str(catalog), "api"], input=json.dumps(request), cwd=paths.ROOT,
        capture_output=True, text=True, timeout=20, check=False,
    )
    rollback = subprocess.run(
        [*args, str(oracle), "api"], input=json.dumps(request), cwd=paths.ROOT,
        env={**os.environ, "REPOMOD_FLEET_ENGINE": "python"},
        capture_output=True, text=True, timeout=20, check=False,
    )
    assert native.returncode == rollback.returncode == 0, (native.stderr, rollback.stderr)
    assert json.loads(native.stdout) == json.loads(rollback.stdout)
    assert tomllib.loads(catalog.read_text()) == tomllib.loads(oracle.read_text())
    assert "# fleet rationale" in catalog.read_text()
    assert "# retained policy note" in catalog.read_text()


def test_apply_waits_for_python_directory_lock(xsh: str, tmp_path: Path) -> None:
    catalog = tmp_path / "catalog.toml"
    before = paths.CATALOG.read_text()
    catalog.write_text(before)
    request_file = tmp_path / "request.json"
    request_file.write_text(json.dumps({
        "schema": SCHEMA, "op": "apply", "expected_intent_revision": intent_revision(tomllib.loads(before)),
        "changes": [{"kind": "policy", "id": "laputa-systems/gluon", "desired": {"standing": "demand-driven"}}],
    }))
    updated = before.replace('gluon = ["tool", "rust"]', 'gluon = ["tool"]', 1)
    revision = intent_revision(tomllib.loads(updated))
    assert revision != intent_revision(tomllib.loads(before))
    descriptor = os.open(tmp_path, os.O_RDONLY)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        with request_file.open() as stdin, subprocess.Popen(
            [xsh, XSH_FLEET / "cli.xsh", "api", "--catalog", catalog], stdin=stdin,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=paths.ROOT, text=True,
        ) as child:
            try:
                with pytest.raises(subprocess.TimeoutExpired):
                    child.wait(timeout=1)
                atomic_write(catalog, updated)
            finally:
                fcntl.flock(descriptor, fcntl.LOCK_UN)
            stdout, stderr = child.communicate(timeout=10)
        assert child.returncode == 3, stderr
        assert json.loads(stdout)["error"]["current_intent_revision"] == revision
        assert catalog.read_text() == updated
    finally:
        os.close(descriptor)


def test_scoped_repository_pause_cannot_become_ready(xsh: str) -> None:
    fixture = json.loads(FIXTURE.read_text())
    scoped = {"standing": "scoped-hold"}
    scoped["pause"] = {"reason": "waiting", "scope": "this campaign", "source": "owner", "resume": "decision"}
    fixture["intent"].setdefault("policy", {})["acme/build"] = scoped
    run = run_xsh(xsh, [], fixture, script="conformance_driver.xsh")
    assert run.returncode == 0, run.stderr
    results = json.loads(run.stdout)["results"]
    assert results["ready"]["items"] == []
    assert results["blockers"]["items"][0]["reasons"] == [{"code": "scope_review_required", "ref": "acme/build"}]


def test_active_pause_requires_explicit_resumption(xsh: str, tmp_path: Path) -> None:
    catalog = tmp_path / "catalog.toml"
    declaration = """
version = 4
[workspace]
root = "/tmp"
personal_owner = "acme"
[repos.acme]
tool = ["tool"]
[campaigns.release]
repositories = ["acme/tool"]
scope = "ACME-42 release"
objective = "release"
plan = "docs/plan.md"
next = "run checks"
disposition = "{}"
[campaigns.release.pause]
reason = "wait"
scope = "release"
source = "review"
resume = "decision"
"""
    catalog.write_text(declaration.format("active"))
    run = run_xsh(xsh, ["validate", "--json", "--catalog", str(catalog)])
    assert run.returncode == 1
    assert json.loads(run.stdout)["error"]["message"] == "campaigns.release cannot be active with an unresolved pause"
    catalog.write_text(declaration.format("paused"))
    data = tomllib.loads(catalog.read_text())
    resumed = {k: v for k, v in data["campaigns"]["release"].items() if k != "pause"}
    request = {
        "schema": SCHEMA, "op": "apply", "expected_intent_revision": intent_revision(data),
        "changes": [{"kind": "campaign", "id": "release", "desired": {**resumed, "disposition": "active"}}],
    }
    message = "campaigns.release requires an explicit resumption decision to clear its pause"
    with pytest.raises(ValueError, match=re.escape(message)):
        desired_state(data, request)
    run = run_xsh(xsh, ["api", "--catalog", str(catalog)], request)
    assert run.returncode == 2
    assert json.loads(run.stdout)["error"]["message"] == message


def test_local_checkout(xsh: str, tmp_path: Path) -> None:
    checkout = tmp_path / "laputa-systems" / "stuff"
    checkout.mkdir(parents=True)
    for argv in (
        ["init", "-b", "main"],
        ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial"],
        ["remote", "add", "origin", "https://github.com/laputa-systems/stuff.git"],
        ["checkout", "-b", "topic"],
    ):
        subprocess.run(["git", *argv], cwd=checkout, capture_output=True, check=True, timeout=5)
    (checkout / "TODO.md").write_text("### TEST-1 · P1 · verify checkout parity\n")
    request = {
        "schema": SCHEMA, "op": "snapshot", "select": {"repos": ["laputa-systems/stuff"]},
        "freshness": "offline", "views": ["status"],
    }
    expected = dispatch(paths.CATALOG, request)
    run = run_xsh(xsh, ["api"], request)
    assert run.returncode == 0, run.stderr
    actual = json.loads(run.stdout)
    assert_snapshot(actual, expected)
    row = actual["results"]["status"]["items"][0]
    assert row["local"] == "dirty (1) on topic for 0d"
    assert row["todo_items"] == 1


def test_live_metadata_refresh_and_cache(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    calls: list[tuple[str, str | None, str]] = []
    sha = "a" * 40
    repo = {
        "isArchived": False, "isPrivate": False, "parent": None,
        "defaultBranchRef": {"name": "main", "target": {"oid": sha, "committedDate": "2026-01-01T01:00:00Z"}},
    }
    responses = [{"data": {"r0": repo}}, {"data": {"r0": None}, "errors": [{"path": ["r0"], "message": "denied"}]}]

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self) -> None:
            query = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["query"]
            calls.append((self.path, self.headers.get("Authorization"), query))
            data = json.dumps(responses[min(len(calls) - 1, 1)]).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            monkeypatch.setenv("GITHUB_API_URL", f"http://127.0.0.1:{server.server_port}")
            monkeypatch.setenv("GH_TOKEN", "synthetic-test-token")
            catalog = tmp_path / "catalog.toml"
            catalog.write_text(
                'version = 4\n[workspace]\nroot = "/tmp"\npersonal_owner = "acme"\n[repos.acme]\ntool = ["tool"]\n'
            )
            request = {
                "schema": SCHEMA, "op": "snapshot", "views": ["repositories"], "freshness": "cached",
            }

            def snapshot(freshness: str) -> dict[str, Any]:
                run = run_xsh(xsh, ["api", "--catalog", str(catalog)], {**request, "freshness": freshness})
                assert run.returncode == 0, run.stderr
                return json.loads(run.stdout)

            for freshness in ("cached", "cached", "offline"):
                observed = snapshot(freshness)
                assert observed["sources"]["github.metadata"]["complete"]
                assert observed["results"]["repositories"]["items"][0]["head"] == sha
            assert len(calls) == 1
            assert calls[0][:2] == ("/graphql", "Bearer synthetic-test-token")
            assert 'r0: repository(owner: "acme", name: "tool")' in calls[0][2]
            observed = snapshot("refresh")
            assert observed["sources"]["github.metadata"]["errors"] == {"acme/tool": "denied"}
            assert snapshot("offline")["results"]["repositories"]["items"][0]["head"] == sha
            assert len(calls) == 2
        finally:
            server.shutdown()
            thread.join(timeout=5)


def github_node(sha: str, **fields: object) -> dict[str, Any]:
    return {
        "isArchived": False, "isPrivate": False, "parent": None,
        "defaultBranchRef": {"name": "main", "target": {"oid": sha, "committedDate": "2026-01-01T01:00:00Z"}},
        **fields,
    }


def github_pull(number: int, mergeable: str, state: str) -> dict[str, object]:
    return {
        "number": number, "url": f"https://github.com/acme/tool/pull/{number}", "title": f"change {number}",
        "isDraft": number == 2, "mergeable": mergeable, "mergeStateStatus": state,
    }


def test_live_status_reads_rest_when_graphql_is_refused(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    upstream = github_node("c" * 40)
    upstream["defaultBranchRef"]["name"] = "trunk"
    repositories = {
        "acme/tool": github_node("a" * 40, pullRequests=[
            github_pull(1, "CONFLICTING", "DIRTY"), github_pull(2, "MERGEABLE", "CLEAN"),
        ]),
        "acme/fork": github_node("b" * 40, isPrivate=True, parent={
            "nameWithOwner": "upstream/fork", "defaultBranchRef": upstream["defaultBranchRef"],
        }),
        "upstream/fork": upstream,
    }

    def graphql_data(query: str) -> dict[str, object]:
        data: dict[str, object] = {}
        for alias, owner, name in re.findall(r'(r\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\)', query):
            node = repositories[f"{owner}/{name}"]
            if "pullRequests" in query:
                pulls = node.get("pullRequests", [])
                data[alias] = {"pullRequests": {"pageInfo": {"hasNextPage": False, "endCursor": None}, "nodes": pulls}}
            else:
                data[alias] = {key: value for key, value in node.items() if key != "pullRequests"}
        return data

    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        'version = 4\n[workspace]\nroot = "/tmp"\npersonal_owner = "acme"\n'
        '[repos.acme]\ntool = ["tool"]\nfork = ["tool", "fork"]\n'
    )
    request = {"schema": SCHEMA, "op": "snapshot", "views": ["status", "repositories"], "freshness": "refresh"}

    def snapshot(graphql: bool) -> tuple[dict[str, Any], list[str]]:
        calls: list[str] = []

        class Handler(BaseHTTPRequestHandler):
            def send(self, status: int, body: object) -> None:
                payload = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def do_POST(self) -> None:
                query = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["query"]
                calls.append(f"POST {self.path}")
                if graphql:
                    self.send(200, {"data": graphql_data(query)})
                else:
                    self.send(403, github_rest_fake.REFUSED)

            def do_GET(self) -> None:
                calls.append(f"GET {self.path}")
                self.send(*github_rest_fake.rest_reply(self.path, repositories))

            @override
            def log_message(self, format: str, *args: object) -> None:
                pass

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                monkeypatch.setenv("GITHUB_API_URL", f"http://127.0.0.1:{server.server_port}")
                run = run_xsh(xsh, ["api", "--catalog", str(catalog)], request)
            finally:
                server.shutdown()
                thread.join(timeout=5)
        assert run.returncode == 0, run.stderr
        return json.loads(run.stdout), calls

    primary, primary_calls = snapshot(graphql=True)
    fallback, fallback_calls = snapshot(graphql=False)
    assert {call.split()[0] for call in primary_calls} == {"POST"}
    assert fallback_calls.count("POST /graphql") == 2
    for call in ("GET /repos/acme/fork", "GET /repos/upstream/fork/commits?per_page=1", "GET /repos/acme/tool/pulls/1"):
        assert call in fallback_calls
    for facet in ("github.metadata", "open_prs"):
        assert fallback["sources"][facet]["complete"], fallback["sources"][facet]
    assert fallback["sources"]["open_prs"]["fingerprint"] == primary["sources"]["open_prs"]["fingerprint"]
    for response in (primary, fallback):
        for row in response["results"]["repositories"]["items"]:
            row.pop("observed_at")
    assert fallback["results"] == primary["results"]
    status = {row["repository"]: row for row in fallback["results"]["status"]["items"]}
    assert [(pull["number"], pull["mergeable"]) for pull in status["acme/tool"]["open_prs"]] == [
        (1, "CONFLICTING"), (2, "MERGEABLE"),
    ]


def test_human_show_renders_brief_and_list(xsh: str) -> None:
    run = run_xsh(xsh, ["show", "--freshness", "offline", "--inventory", "pending", "--limit", "1"])
    assert run.returncode == 0, run.stderr
    assert "Fleet brief · " in run.stdout
    assert "repositories (" in run.stdout
    assert "next offset: 1" in run.stdout


@pytest.mark.parametrize("command", ["api", "brief", "show", "ready"])
def test_commands_never_send_a_token_over_exposed_http(
    xsh: str, command: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        'version = 4\n[workspace]\nroot = "/tmp"\npersonal_owner = "acme"\n[repos.acme]\ntool = ["tool"]\n'
    )
    request = None
    arguments = [command, "--catalog", str(catalog)]
    if command == "api":
        request = {"schema": SCHEMA, "op": "snapshot", "views": ["repositories"], "freshness": "refresh"}
    else:
        arguments += ["--freshness", "refresh"]
    with exposed_origin(monkeypatch) as (origin, received):
        actual = run_xsh(xsh, arguments, request)
    assert received == []
    assert actual.returncode == 2, (actual.stdout, actual.stderr)
    assert f"refusing to send a GitHub token to {origin}; the API URL must use https" in actual.stdout + actual.stderr


@pytest.mark.parametrize("operation", ["show", "acquire"])
def test_claim_never_sends_a_token_over_exposed_http(
    xsh: str, operation: str, monkeypatch: pytest.MonkeyPatch,
) -> None:
    arguments = ["claim", operation, "acme/tool#1", "--as", "test:host:session"]
    with exposed_origin(monkeypatch) as (origin, received):
        actual = run_xsh(xsh, arguments)
    assert received == []
    assert actual.returncode != 0, (actual.stdout, actual.stderr)
    assert f"refusing to send a GitHub token to {origin}; the API URL must use https" in actual.stdout + actual.stderr
