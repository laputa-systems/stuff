from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import platform
import pty
import re
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time
import tomllib
from collections.abc import Callable, Generator
from contextlib import contextmanager
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from typing import Any, cast, override
from urllib.parse import unquote

import github_rest_fake
import pytest
from exposed_origin import exposed_origin
from git_helpers import git, make_parent, make_remote

from repomod import checkout_sync, cli, fleet_api, github, paths, substitutes, xsh_runtime
from repomod.catalog import load_catalog, remove_repository
from repomod.cmd import fix as fix_cmd
from repomod.cmd import release as release_cmd
from repomod.fix import FixOutcome
from repomod.git import GitError, repository_lock
from repomod.types import RemoteRepository, RepoId, Repository

CLI = paths.ROOT / "xsh" / "repomod" / "cli.xsh"
UPSTREAM_URL = "https://github.com/acme/upstream.git"


@pytest.fixture
def xsh() -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    return executable


def run(command: list[str], *, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=paths.ROOT, env=env, capture_output=True, text=True, timeout=30, check=False)


def run_oracle(catalog: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return run([
        sys.executable, "-c",
        "import sys; from pathlib import Path; from repomod import paths, cli, ghapi, github\n"
        "paths.CATALOG = Path(sys.argv.pop(1))\n"
        "with github.request_client(ghapi.Client(ghapi.HttpTransport.from_environment())):\n"
        "    raise SystemExit(cli.main(sys.argv[1:]))",
        str(catalog), *args,
    ])


def installed_sync(catalog: Path, *options: str) -> list[str]:
    return [
        sys.executable, "-c",
        "import sys; from pathlib import Path; from repomod import cli, paths\n"
        "paths.CATALOG = Path(sys.argv.pop(1))\n"
        "raise SystemExit(cli.main())",
        str(catalog), "sync", *options,
    ]


def echo_runtime(monkeypatch: pytest.MonkeyPatch, directory: Path) -> None:
    """Make the pinned runtime a script that prints its arguments and exits 7."""
    launcher = directory / "pinned-xsh"
    launcher.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit 7\n')
    launcher.chmod(0o755)
    monkeypatch.setattr(xsh_runtime, "executable", lambda: launcher)


def missing_runtime(monkeypatch: pytest.MonkeyPatch) -> None:
    def unavailable() -> Path:
        raise xsh_runtime.XshRuntimeError("no runtime here")

    monkeypatch.setattr(xsh_runtime, "executable", unavailable)


def poisoned_path_xsh(directory: Path) -> Path:
    """Write an xsh that records being run and fails; prepend its directory to PATH to use it."""
    marker = directory / "ran-path-xsh"
    launcher = directory / "xsh"
    launcher.write_text(f'#!/bin/sh\ntouch "{marker}"\nexit 99\n')
    launcher.chmod(0o755)
    return marker


@pytest.mark.parametrize(("command", "native"), [
    ("status --offline --json --repo acme/tool", True),
    ("status --json", True),
    ("status", True),
    ("status --offline", True),
    ("status --offline --json --checkout /tmp --repo acme/tool", True),
    ("tools substitute ninja-build", True),
    ("tools which ninja --json", True),
    ("tools which ninja", True),
    ("tools coverage", True),
    ("tools coverage --json", True),
    ("pins refresh --check --only python", True),
    ("pins refresh --only actions", True),
    ("pins refresh --only typescript", True),
    ("pins refresh --only musl", True),
    ("pins refresh --check", True),
    ("sync --dry-run", True),
    ("sync", True),
    ("ci check --baseline fleet/ci/v1/index.json", True),
    ("ci steps --repo acme/tool --json", True),
    ("ci rank --limit 2 --days 1 --json", True),
    ("ci refresh --days 2 --html", True),
    ("ci snapshot --data example", True),
    ("musl build --platform linux/amd64", True),
    ("merge --dry-run --repo acme/tool", True),
    ("discover --owner acme --json", True),
    ("lint --rule workflow-redundancy", True),
    ("lint --rule workflow-script-checkout", True),
    ("lint --rule strict-profile --rule strict-typing-profile --rule coverage-target --rule mutation-lane", True),
    ("lint --rule make-coverage-target", True),
    ("lint --rule gha-ubuntu --rule gha-macos", True),
    ("lint --rule gha-settings --rule gha-triggers", True),
    ("fix --rule gha-settings --dry-run", True),
    ("fix --rule gha-triggers --repo acme/tool", False),
    ("fix --rule gha-ubuntu --repo acme/tool", False),
    ("fix --rule tools-lock --repo acme/tool", False),
    ("lint --rule tools-lock", True),
    ("fix --rule gha-macos --rule repo-integrity", False),
    ("clean --dry-run --tag rust", True),
    ("gc --dry-run --force", True),
    ("loc snapshot --strict --repo acme/tool", True),
    ("topics diff --repo acme/tool", True),
    ("topics apply --tag rust --workers 2", True),
    ("push --repo acme/tool --tag rust --workers 2", True),
    ("lint --rule repo-template --rule repo-integrity --json", True),
    ("lint --rule mirrored-docs --rule fork-workflow-names --json", True),
    ("lint --rule repo-template --rule owned-tool-support", False),
    ("lint --rule repo-template --checkout /tmp --repo acme/tool", False),
    ("lint", False),
    ("deps diff", True),
    ("deps why sample", True),
    ("deps check", True),
    ("deps snapshot", True),
    ("deps mirror --dry-run", True),
    ("deps apks", True),
    ("deps enrich --offline", True),
    ("deps render", True),
    ("deps report", True),
    ("deps ownership", True),
    ("fix --dry-run --rule repo-template --owner acme acme/tool", True),
    ("fix --rule repo-integrity --repo acme/tool", True),
    ("fix --rule owned-tool-support", False),
    ("fix", False),
    ("release --dry-run --repo acme/tool --json", True),
    ("release --repo acme/tool --propagate", False),
    ("release --consumer acme/tool", False),
    ("release --no-mirror", False),
    ("release", True),
    ("release --repo acme/tool --tag rust --workers 2", True),
])
def test_production_command_ownership(
    command: str, native: bool, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
    capfd: pytest.CaptureFixture[str],
) -> None:
    args = command.split()
    echo_runtime(monkeypatch, tmp_path)
    monkeypatch.setenv("REPOMOD_ENGINE", "xsh")
    monkeypatch.setattr(sys, "argv", ["repomod", *args])
    assert native or hasattr(cli, "_" + args[0])
    monkeypatch.setattr(cli, "_" + args[0], lambda _: 42, raising=False)
    assert cli.main() == (7 if native else 42)
    captured = capfd.readouterr()
    if native:
        assert captured.out.splitlines()[:2] == [str(CLI), args[0]]
    else:
        assert captured.out == ""
    assert captured.err == ""


@pytest.mark.parametrize("engine", [None, "xsh", "python"])
@pytest.mark.parametrize("available", [False, True])
def test_installed_repomod_engine(
    engine: str | None, available: bool, tmp_path: Path, capfd: pytest.CaptureFixture[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    if engine is None:
        monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    else:
        monkeypatch.setenv("REPOMOD_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["repomod", "status", "--offline"])
    if available:
        echo_runtime(monkeypatch, tmp_path)
    else:
        missing_runtime(monkeypatch)
    status = cli.main()
    captured = capfd.readouterr()
    if engine == "python":
        assert (status, captured.out) == (2, "")
        assert captured.err == "repomod: status runs only in XSH: unset REPOMOD_ENGINE\n"
    elif available:
        assert status == 7
        assert captured.out.splitlines() == [str(CLI), "status", "--offline"]
        assert captured.err == ""
    else:
        assert (status, captured.out) == (1, "")
        assert captured.err == "repomod: no runtime here\n"


@pytest.mark.parametrize("engine", ["python", "xsh"])
@pytest.mark.parametrize("command", [
    "fix --dry-run --rule owned-tool-support",
    "fix --dry-run --rule python-standard",
    "fix --dry-run --rule typescript-stack",
    "release --dry-run",
    "release --repo acme/tool --json",
    "release acme/tool",
])
def test_native_dry_run_never_invokes_a_python_write(
    engine: str, command: str, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str],
) -> None:
    args = command.split()
    monkeypatch.setenv("REPOMOD_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["repomod", *args])
    monkeypatch.setattr(cli, "_" + args[0], lambda _: pytest.fail("dry-run reached the Python write handler"))
    assert cli.main() == 2
    error = capfd.readouterr().err
    if engine == "xsh" and args[-1] in {"python-standard", "typescript-stack"}:
        assert f"native fix publication is not ported yet; set REPOMOD_ENGINE=python to fix {args[-1]}" in error
    else:
        assert "require a supported native dry-run invocation" in error


@pytest.mark.parametrize("extra", [[], ["--propagate"]])
def test_release_rejects_rollback(
    extra: list[str], monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setenv("REPOMOD_ENGINE", "python")
    monkeypatch.setattr(sys, "argv", ["repomod", "release", "--repo", "acme/tool", *extra])
    monkeypatch.setattr(cli, "_release", lambda _: pytest.fail("rollback reached the hand-off"))
    assert cli.main() == 2
    assert capsys.readouterr().err == "repomod: release runs only in XSH: unset REPOMOD_ENGINE\n"


def test_installed_repomod_runs_native_substitute(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    marker = poisoned_path_xsh(tmp_path)
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    args = ["tools", "substitute", "ninja-build", "--json"]
    actual = run(["repomod", *args])
    assert actual.returncode == 0, actual.stderr
    assert json.loads(actual.stdout) == [
        {"producer": match.producer, "kind": match.kind, "matched": match.matched}
        for match in substitutes.lookup("ninja-build")
    ]
    assert not marker.exists()


@contextmanager
def metadata_server(
    monkeypatch: pytest.MonkeyPatch, document: dict[str, object],
    *, rollup: dict[str, object] | None = None, release_status: int = 404, graphql: bool = True,
) -> Generator[list[str]]:
    """Serve acme/tool as alias r0. Without graphql, refuse GraphQL and serve the same data through REST."""
    calls: list[str] = []

    class Metadata(BaseHTTPRequestHandler):
        def send(self, status: int, body: object | None = None) -> None:
            payload = b"" if body is None else json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def do_POST(self) -> None:
            calls.append(f"POST {self.path}")
            request = self.rfile.read(int(self.headers["Content-Length"]))
            if not graphql:
                self.send(403, github_rest_fake.REFUSED)
                return
            data = rollup if rollup is not None and b"statusCheckRollup" in request else document
            self.send(200, {"data": data})

        def do_GET(self) -> None:
            calls.append(f"GET {self.path}")
            if "/releases/tags/" in self.path:
                self.send(release_status)
            elif graphql:
                self.send(500)
            else:
                node = dict(cast("dict[str, object]", document["r0"]))
                if rollup is not None:
                    commit = cast("dict[str, dict[str, object]]", rollup["r0"])["object"]
                    node["statusCheckRollup"] = cast("dict[str, object]", commit["statusCheckRollup"])["state"]
                self.send(*github_rest_fake.rest_reply(self.path, {"acme/tool": node}))

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Metadata) as server, monkeypatch.context() as context:
        context.delenv("REPOMOD_ROOT", raising=False)
        context.delenv("GH_TOKEN", raising=False)
        context.delenv("GITHUB_TOKEN", raising=False)
        context.setenv("GITHUB_API_URL", f"http://127.0.0.1:{server.server_port}")
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield calls
        finally:
            server.shutdown()
            thread.join()
    if not graphql and calls:
        assert calls[0] == "POST /graphql", calls
        assert "GET /repos/acme/tool" in calls, calls


def github_repository(sha: str, *, archived: bool = False) -> dict[str, object]:
    return {
        "isArchived": archived,
        "isPrivate": False,
        "defaultBranchRef": {"name": "main", "target": {"oid": sha}},
        "parent": None,
    }


@pytest.mark.parametrize("graphql", [True, False], ids=["graphql", "rest-fallback"])
@pytest.mark.parametrize("checkout", ["empty", "missing", "dirty", "invalid", "archived"])
def test_sync_dry_run(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, checkout: str, graphql: bool,
) -> None:
    target = tmp_path / "tool"
    if checkout in {"dirty", "invalid"}:
        target.mkdir()
    if checkout == "dirty":
        for arguments in (
            ["init", "-b", "main"],
            ["remote", "add", "origin", "https://github.com/acme/tool.git"],
        ):
            result = run(["git", "-C", str(target), *arguments])
            assert result.returncode == 0, result.stderr
        (target / "keep").write_text("untracked work")
    catalog = tmp_path / "catalog.toml"
    source = f'version = 4\n[workspace]\nroot = "{tmp_path}"\npersonal_owner = "acme"\n[repos.acme]\n'
    if checkout != "empty":
        source += 'tool = ["tool"]\n'
    catalog.write_text(source)
    document: dict[str, object] = {"r0": github_repository("f" * 40, archived=checkout == "archived")}
    args = ["sync", "--dry-run"]
    with metadata_server(monkeypatch, document):
        expected = run(installed_sync(catalog, "--dry-run"))
    with metadata_server(monkeypatch, document, graphql=graphql):
        actual = run([xsh, str(CLI), *args, "--catalog", str(catalog)])

    assert actual.returncode == expected.returncode == (1 if checkout == "invalid" else 0)
    assert (actual.stdout, actual.stderr) == (expected.stdout, expected.stderr)
    assert catalog.read_text() == source
    if checkout == "dirty":
        assert (target / "keep").read_text() == "untracked work"
    elif checkout != "invalid":
        assert not target.exists()


def write_tool_catalog(catalog: Path, workspace: Path, tags: str = '"tool"', *, archived: bool = False) -> None:
    source = f'version = 4\n[workspace]\nroot = "{workspace}"\npersonal_owner = "acme"\n[repos.acme]\ntool = [{tags}]\n'
    if archived:
        source += '[archived]\n"acme/tool" = true\n'
    catalog.write_text(source)


@pytest.mark.parametrize("engine", [None, "xsh", "python"])
def test_workflow_checkout_lint(
    engine: str | None, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str],
) -> None:
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    workflow = tmp_path / "tool/.github/workflows/release.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text(
        "on: push\njobs:\n  release:\n    runs-on: ubuntu-latest\n    steps:\n"
        "      - uses: ./.github/actions/gate\n      - uses: actions/checkout@pin\n",
        encoding="utf-8",
    )
    monkeypatch.setattr(paths, "CATALOG", catalog)
    monkeypatch.delenv("REPOMOD_ROOT", raising=False)
    monkeypatch.setattr(github, "repository_visibility", lambda *args, **kwargs: {"acme/tool": False})
    if engine is None:
        monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    else:
        monkeypatch.setenv("REPOMOD_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["repomod", "lint", "--rule", "workflow-script-checkout", "--json"])

    with metadata_server(monkeypatch, {"r0": github_repository("f" * 40)}):
        assert cli.main() == 1
    captured = capfd.readouterr()
    assert captured.err == ""
    assert [(row["rule"], row["line"], row["fixable"]) for row in json.loads(captured.out)] == [
        ("workflow-script-checkout", 6, False),
    ]


@pytest.mark.parametrize("query", [["diff"], ["why", "sample"]])
def test_deps_rejects_rollback(
    query: list[str], monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setenv("REPOMOD_ENGINE", "python")
    monkeypatch.setattr(sys, "argv", ["repomod", "deps", *query])
    monkeypatch.setattr(cli, "_deps", lambda _: pytest.fail("rollback reached Python"))
    assert cli.main() == 2
    assert capsys.readouterr().err == f"repomod: deps {query[0]} runs only in XSH: unset REPOMOD_ENGINE\n"


def test_deps_queries_match_recorded_outputs(
    xsh: str, tmp_path: Path, git_environment: None,
) -> None:
    responses = json.loads((Path(__file__).parent / "fixtures/deps-queries.json").read_text())
    git("init", cwd=tmp_path)
    (tmp_path / "README").write_text("empty baseline")
    git("add", "README", cwd=tmp_path)
    git("commit", "-m", "empty", cwd=tmp_path)
    inventory = tmp_path / "fleet/dependencies/v1"
    repo_file = inventory / "repos/acme/tool.json"
    repo_file.parent.mkdir(parents=True)

    def snapshot(version: str) -> None:
        component = "pkg:cargo/sample"
        (inventory / "index.json").write_text(json.dumps({
            "schema": 1, "repositories": {"acme/tool": {
                "commit": version, "inputs_fingerprint": "fingerprint", "state": "complete",
            }},
        }))
        repo_file.write_text(json.dumps({
            "repository": "acme/tool", "tags": ["tool"], "inputs": [], "inputs_fingerprint": "fingerprint",
            "components": [{"purl": component, "name": "sample", "display_name": "sample", "ecosystem": "cargo"}],
            "instances": [{"id": version, "purl": f"{component}@{version}", "component": component,
                           "version": version, "context": "", "source_kind": "registry", "first_party": False}],
            "projects": [{"id": "project", "ecosystem": "cargo", "directory": "."}],
            "edges": [{"from": "project", "to": version, "relation": "direct", "scope": "runtime",
                       "optional": False, "constraint": ">=1.0", "source_kind": "registry", "resolution": "resolved"}],
            "issues": [],
        }))

    snapshot("1.0")
    git("add", "fleet", cwd=tmp_path)
    git("commit", "-m", "inventory", cwd=tmp_path)
    snapshot("2.0")
    command = [xsh, str(CLI), "deps", "diff", "--root", str(tmp_path)]
    for expected in responses[:3]:
        base = expected["json"]["from"]
        target = expected["json"]["to"]
        if target == "working tree":
            target = None
        args = [*command, "--from", base, *(["--to", target] if target is not None else [])]
        actual = run([*args, "--json"])
        assert actual.returncode == 0, actual.stderr
        assert json.loads(actual.stdout) == expected["json"]
        actual = run(args)
        assert actual.returncode == 0, actual.stderr
        assert actual.stdout == expected["text"]
    invalid = run([*command, "--from", "missing"])
    assert invalid.returncode == 2
    assert invalid.stderr == "repomod: unknown revision: missing\n"

    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    why = [xsh, str(CLI), "deps", "why", "--root", str(tmp_path), "--catalog", str(catalog), "--repo", "tool"]
    for expected in responses[3:]:
        package = expected["json"]["package"]["text"]
        status = int(not expected["json"]["paths"])
        actual = run([*why, package, "--json"])
        assert actual.returncode == status, actual.stderr
        assert json.loads(actual.stdout) == expected["json"]
        actual = run([*why, package])
        assert actual.returncode == status, actual.stderr
        assert actual.stdout == expected["text"]
    invalid = run([*why, "sample", "--max-paths", "0"])
    assert (invalid.returncode, invalid.stderr) == (2, "repomod: max-paths must be at least one\n")


@pytest.mark.parametrize("rule", [
    "repo-integrity", "repo-template", "mirrored-docs", "fork-workflow-names", "workflow-script-checkout",
    "owned-tool-support",
])
def test_fix_refuses_rules_without_native_fixers(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, rule: str,
) -> None:
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    with metadata_server(monkeypatch, {"r0": github_repository("f" * 40)}):
        actual = run([xsh, str(CLI), "fix", "--dry-run", "--catalog", str(catalog),
                      "--owner", "acme", "--tag", "tool", "--rule", rule, "tool"])
        if rule != "owned-tool-support":
            expected = run_oracle(catalog, ["fix", "--repo", "tool", "--rule", rule])
            assert (actual.returncode, actual.stdout, actual.stderr) == (
                expected.returncode, expected.stdout, expected.stderr,
            )
        else:
            assert actual.returncode == 2
            assert "rules not supported by native lint: owned-tool-support" in actual.stderr
    assert not (tmp_path / "tool").exists()


@pytest.mark.parametrize("graphql", [True, False], ids=["graphql", "rest-fallback"])
@pytest.mark.parametrize(("scenario", "state"), [
    ("no-workflow", "skipped"), ("dirty", "blocked"), ("red", "blocked"),
    ("unreleased", "planned"), ("released", "exists"),
])
def test_release_read_only_preflight(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None, scenario: str, state: str,
    graphql: bool,
) -> None:
    catalog_path = tmp_path / "catalog.toml"
    write_tool_catalog(catalog_path, tmp_path)
    checkout = tmp_path / "tool"
    git("init", "--initial-branch=main", str(checkout))
    git("remote", "add", "origin", "https://github.com/acme/tool.git", cwd=checkout)
    if scenario != "no-workflow":
        workflow = checkout / ".github/workflows/release.yml"
        workflow.parent.mkdir(parents=True)
        workflow.write_text("on: workflow_dispatch\nenv: {TAG: 'release-${{ github.sha }}'}\n")
        git("add", ".github", cwd=checkout)
    git("commit", "--allow-empty", "-m", "baseline", cwd=checkout)
    sha = git("rev-parse", "HEAD", cwd=checkout)
    if scenario == "dirty":
        (checkout / "keep").write_text("local")
    workflow_state = "FAILURE" if scenario == "red" else "SUCCESS"
    rollup: dict[str, object] = {"r0": {"object": {"oid": sha, "statusCheckRollup": {"state": workflow_state}}}}
    with metadata_server(
        monkeypatch, {"r0": github_repository(sha)}, rollup=rollup,
        release_status=200 if scenario == "released" else 404, graphql=graphql,
    ):
        args = [xsh, str(CLI), "release", "--dry-run", "--catalog", str(catalog_path), "tool"]
        actual = run([*args, "--json"])
        human = run(args)
    assert actual.returncode == human.returncode == int(state == "blocked"), (actual.stderr, actual.stdout)
    target = json.loads(actual.stdout)["targets"][0]
    assert target["state"] == state
    assert git("rev-parse", "HEAD", cwd=checkout) == sha
    if scenario == "dirty":
        assert target["detail"] == "checkout is dirty"
        assert (checkout / "keep").read_text() == "local"
        return
    tag = f"release-{sha}" if state in {"planned", "exists"} else None
    detail = {
        "skipped": "no dispatchable release workflow",
        "blocked": f"CI on {sha[:12]} is failed",
        "planned": f"{tag} on main",
        "exists": tag,
    }[state]
    assert target["detail"] == detail
    assert human.stdout.splitlines()[0] == f"{state:<10} acme/tool  {detail}"
    assert target["workflow"] == (None if state == "skipped" else "release.yml")
    assert target["tag"] == tag


def test_sync_applies_only_safe_changes(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None,
) -> None:
    _, seed, _ = make_remote(tmp_path)
    py_root = tmp_path / "python"
    xsh_root = tmp_path / "xsh"
    py_catalog = tmp_path / "python.toml"
    xsh_catalog = tmp_path / "xsh.toml"
    write_tool_catalog(py_catalog, py_root)
    write_tool_catalog(xsh_catalog, xsh_root)
    py_checkout, xsh_checkout = py_root / "tool", xsh_root / "tool"

    def synchronize(action: str, sha: str, *, archived: bool = False, code: int = 0) -> None:
        with metadata_server(monkeypatch, {"r0": github_repository(sha, archived=archived)}):
            expected = run(installed_sync(py_catalog))
            actual = run([xsh, str(CLI), "sync", "--catalog", str(xsh_catalog)])
        assert actual.returncode == expected.returncode == code, (actual.stdout, actual.stderr, expected.stderr)
        assert (actual.stdout, actual.stderr) == (expected.stdout, expected.stderr)
        assert f"acme/tool: {action}:" in actual.stdout

    first = git("rev-parse", "HEAD", cwd=seed)
    synchronize("cloned", first)
    assert git("rev-parse", "HEAD", cwd=xsh_checkout) == first
    assert git("symbolic-ref", "refs/remotes/origin/HEAD", cwd=xsh_checkout) == "refs/remotes/origin/main"
    note = seed / "README.md"
    note.write_text("second\n")
    git("commit", "-am", "second", cwd=seed)
    git("push", "origin", "main", cwd=seed)
    second = git("rev-parse", "HEAD", cwd=seed)
    synchronize("updated", second)
    for checkout in (py_checkout, xsh_checkout):
        assert git("rev-parse", "HEAD", cwd=checkout) == second
        (checkout / "keep").write_text("untracked work")
    note.write_text("third\n")
    git("commit", "-am", "third", cwd=seed)
    git("push", "origin", "main", cwd=seed)
    third = git("rev-parse", "HEAD", cwd=seed)
    synchronize("fetched", third)
    assert git("rev-parse", "refs/remotes/origin/main", cwd=xsh_checkout) == third
    assert git("rev-parse", "HEAD", cwd=xsh_checkout) == second
    write_tool_catalog(py_catalog, py_root, archived=True)
    write_tool_catalog(xsh_catalog, xsh_root, archived=True)
    synchronize("skipped", third, archived=True, code=1)
    for checkout in (py_checkout, xsh_checkout):
        assert (checkout / "keep").read_text() == "untracked work"
        (checkout / "keep").unlink()
        git("branch", "unpublished", cwd=checkout)
    synchronize("skipped", third, archived=True, code=1)
    for checkout in (py_checkout, xsh_checkout):
        git("branch", "-d", "unpublished", cwd=checkout)
        git("worktree", "add", "--detach", str(checkout.parent / "linked"), cwd=checkout)
    synchronize("skipped", third, archived=True, code=1)
    for checkout in (py_checkout, xsh_checkout):
        git("worktree", "remove", str(checkout.parent / "linked"), cwd=checkout)
    synchronize("removed", third, archived=True)
    assert not xsh_checkout.exists()


@pytest.mark.parametrize("partial", [False, True])
def test_native_title_batch(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, partial: bool) -> None:
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    node = github_repository("f" * 40)
    node["pullRequests"] = {
        "nodes": [
            {"number": 2, "title": "not ready", "url": "url2", "isDraft": True},
            {"number": 3, "title": "messy title", "url": "url3", "isDraft": False},
        ],
        "pageInfo": {"hasNextPage": partial},
    }
    with metadata_server(monkeypatch, {"r0": node}) as calls:
        actual = run([xsh, str(CLI), "lint", "--catalog", str(catalog), "--rule", "conventional-commits", "--json"])
    assert actual.returncode == (2 if partial else 1), actual.stderr
    assert calls == ["POST /graphql", "POST /graphql"]
    [finding] = json.loads(actual.stdout)
    assert finding["rule"] == "conventional-commits"
    assert finding["kind"] == ("operational" if partial else "violation")
    assert ("coverage is partial" if partial else "PR #3 url3") in finding["message"]


@pytest.mark.parametrize("graphql", [True, False], ids=["graphql", "rest-fallback"])
@pytest.mark.parametrize(("variant", "code"), [("missing", 1), ("healthy", 0), ("excluded", 0), ("operational", 2)])
def test_lint_native_rules(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, variant: str, code: int, graphql: bool,
) -> None:
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path, '"extension"' if variant == "operational" else '"tool"')
    checkout = tmp_path / "tool"
    if variant == "healthy":
        checkout.mkdir()
        (checkout / ".git").mkdir()
        (checkout / "README.md").write_text("# Tool\n")
        (checkout / "Makefile").write_text("all:\n")
    filters = ["--tag", "data"] if variant == "excluded" else []
    rules = ["--rule", "repo-template", "--rule", "repo-integrity", "--json", *filters]
    with metadata_server(monkeypatch, {"r0": github_repository("f" * 40)}):
        expected = run_oracle(catalog, ["lint", "--repo", "acme/tool", *rules])
    with metadata_server(monkeypatch, {"r0": github_repository("f" * 40)}, graphql=graphql):
        actual = run([xsh, str(CLI), "lint", "--catalog", str(catalog), "--owner", "acme", *rules, "acme/tool"])
    assert actual.returncode == expected.returncode == code, (actual.stderr, expected.stderr)
    assert actual.stderr == expected.stderr
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


@pytest.mark.parametrize("filters", [[], ["--dirty"], ["--failed"], ["--tag", "data"]])
def test_offline_status(
    xsh: str, filters: list[str], tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    repo = "laputa-systems/python-build"
    cache = tmp_path / "cache"
    (cache / "repomod").mkdir(parents=True)
    (cache / "repomod" / "visibility.json").write_text(json.dumps({
        "version": 1, "entries": {repo: {"private": False, "fetched_at": 1}},
    }))
    monkeypatch.setenv("XDG_CACHE_HOME", str(cache))
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path / "workspace"))
    args = ["status", "--offline", "--repo", repo, "--json", *filters]
    expected = run(["repomod", *args])
    actual = run([xsh, str(CLI), *args])
    assert expected.returncode == actual.returncode == 0, (expected.stderr, actual.stderr)
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_offline_status_missing_visibility(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    args = ["status", "--offline", "--repo", "laputa-systems/python-build", "--json"]
    expected = run(["repomod", *args])
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode == 2
    assert actual.stdout == expected.stdout == ""
    assert actual.stderr == expected.stderr


@pytest.mark.parametrize(("command", "expected"), [
    ("tools which ninja", ["tools", "which", "--", "ninja"]),
    ("tools which ninja --json", ["tools", "which", "--json", "--", "ninja"]),
    ("tools coverage", ["tools", "coverage"]),
    ("tools coverage --json", ["tools", "coverage", "--json"]),
    ("tools substitute ninja-build", ["tools", "substitute", "--", "ninja-build"]),
])
def test_tools_run_only_in_xsh(
    command: str, expected: list[str], tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
    capfd: pytest.CaptureFixture[str],
) -> None:
    echo_runtime(monkeypatch, tmp_path)
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    monkeypatch.setattr(sys, "argv", ["repomod", *command.split()])
    assert cli.main() == 7
    assert capfd.readouterr().out.splitlines() == [str(CLI), *expected]


@pytest.mark.parametrize("engine", [None, "python"])
def test_tools_without_xsh_have_no_python_rollback(
    engine: str | None, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    if engine is None:
        monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    else:
        monkeypatch.setenv("REPOMOD_ENGINE", engine)
    missing_runtime(monkeypatch)
    monkeypatch.setattr(sys, "argv", ["repomod", "tools", "coverage"])
    status = cli.main()
    captured = capsys.readouterr()
    assert captured.out == ""
    if engine is None:
        assert status == 1
        assert captured.err == "repomod: no runtime here\n"
    else:
        assert status == 2
        assert "tools runs only in XSH" in captured.err


STATUS_LAUNCHER = (
    "import sys; from pathlib import Path; from repomod import paths, cli\n"
    "paths.CATALOG = Path(sys.argv.pop(1))\n"
    "raise SystemExit(cli.main())"
)
STATUS_NAMES = ("app", "broken", "lib", "secret", "tool", "upstreamed", "widget", "wild")
STATUS_SHAS = {name: f"{index + 1:x}" * 40 for index, name in enumerate(STATUS_NAMES)}
PARENT_SHA = "f" * 40
RELEASE_SHA = "e" * 40
STATUS_CACHE_FILES = ("ci.json", "releases-v2.json", "upstream.json", "visibility.json")


def check_run(
    name: str, conclusion: str | None, *, status: str = "COMPLETED", suite: int = 10, run: int | None = 100,
    attempt: int = 1, workflow: str = "ci", app: str = "GitHub Actions", completed: str | None = "2026-10-20T12:01:00Z",
) -> dict[str, object]:
    workflow_run = None if run is None else {
        "databaseId": run, "runNumber": 1, "runAttempt": attempt, "workflow": {"name": workflow},
    }
    return {
        "__typename": "CheckRun", "databaseId": 1, "name": name, "status": status, "conclusion": conclusion,
        "startedAt": "2026-10-20T12:00:00Z", "completedAt": completed,
        "detailsUrl": f"https://github.invalid/checks/{name}",
        "checkSuite": {"databaseId": suite, "app": {"databaseId": 15368, "slug": "a", "name": app},
                       "workflowRun": workflow_run},
    }


def status_context(context: str, state: str, creator: str | None, updated: str) -> dict[str, object]:
    return {
        "__typename": "StatusContext", "context": context, "state": state, "targetUrl": None,
        "createdAt": "2026-10-21T12:00:00Z", "updatedAt": updated,
        "creator": None if creator is None else {"__typename": "Bot", "login": creator},
    }


def workflow_run(identity: int, name: str, conclusion: str | None, **fields: object) -> dict[str, object]:
    value: dict[str, object] = {
        "id": identity, "name": name, "workflow_id": identity, "path": f".github/workflows/{name.lower()}.yml",
        "run_number": 1, "run_attempt": 1, "event": "push", "status": "completed", "conclusion": conclusion,
        "head_sha": "a" * 40, "head_branch": "main", "created_at": "2026-01-01T00:00:00Z",
        "updated_at": "2026-01-01T00:01:00Z", "run_started_at": "2026-01-01T00:00:00Z",
        "html_url": f"https://github.invalid/runs/{identity}", "url": f"https://api.github.invalid/runs/{identity}",
        "pull_requests": [],
    }
    value.update(fields)
    return value


def release(tag: str, target: str, *, draft: bool = False, prerelease: bool = False) -> dict[str, object]:
    return {
        "tag_name": tag, "target_commitish": target, "html_url": f"https://github.invalid/releases/{tag}",
        "published_at": "2026-01-01T00:00:00Z", "draft": draft, "prerelease": prerelease,
    }


def pull(number: int, mergeable: str) -> dict[str, object]:
    return {
        "number": number, "url": f"https://github.invalid/pull/{number}", "mergeable": mergeable,
        "mergeStateStatus": "DIRTY" if mergeable == "CONFLICTING" else "CLEAN", "title": "t", "isDraft": False,
    }


@dataclass
class StatusGitHub:
    """GitHub as `status` reads it. Repositories absent from `repositories` are answered with null."""

    repositories: dict[str, dict[str, Any]] = field(default_factory=dict)
    failures: dict[str, list[tuple[int, object]]] = field(default_factory=dict)
    calls: list[str] = field(default_factory=list)

    def node(self, name: str) -> dict[str, object] | None:
        repository = self.repositories.get(name)
        if repository is None:
            return None
        parent = repository.get("parent")
        return {
            "isArchived": False,
            "isPrivate": repository.get("private", False),
            "defaultBranchRef": {
                "name": "main",
                "target": {"oid": STATUS_SHAS[name.split("/")[1]], "committedDate": "2026-01-01T00:00:00Z"},
            },
            "parent": None if parent is None else {
                "nameWithOwner": parent,
                "defaultBranchRef": {"name": "release/1.x", "target": {"oid": PARENT_SHA}},
            },
        }

    def post(self, path: str) -> tuple[int, object]:
        return 404, {"message": "Not Found"}

    def graphql(self, query: str) -> dict[str, object]:
        data: dict[str, object] = {}
        errors: list[dict[str, object]] = []
        pattern = r'(r\d+): repository\(owner: ("[^"]+"|\$\w+), name: ("[^"]+"|\$\w+)\)'
        found = list(re.finditer(pattern, query))
        for index, match in enumerate(found):
            alias, owner, name = match.group(1), json.loads(match.group(2)), json.loads(match.group(3))
            full = f"{owner}/{name}"
            selection = query[match.end():found[index + 1].start() if index + 1 < len(found) else len(query)]
            if "pullRequests" in selection:
                pulls = self.repositories.get(full, {}).get("pulls", [])
                data[alias] = {"pullRequests": {"pageInfo": {"hasNextPage": False, "endCursor": None}, "nodes": pulls}}
            elif "statusCheckRollup" in selection:
                after = re.search(r"after: (null|\"[^\"]*\"|\$\w+)", selection)
                assert after is not None
                pages = self.repositories[full].get("checks")
                if pages is None:
                    data[alias] = {"object": {"statusCheckRollup": None}}
                    continue
                if isinstance(pages, str):
                    data[alias] = {"object": {"statusCheckRollup": None}}
                    errors.append({"message": pages, "path": [alias, "object"]})
                    continue
                number = 0 if after.group(1) == "null" else int(json.loads(after.group(1)))
                more = number + 1 < len(pages)
                data[alias] = {"object": {"statusCheckRollup": {"contexts": {
                    "totalCount": len(pages[number]),
                    "pageInfo": {"hasNextPage": more, "endCursor": str(number + 1) if more else None},
                    "nodes": pages[number],
                }}}}
            else:
                data[alias] = self.node(full)
                if data[alias] is None:
                    errors.append({"message": f"Could not resolve to a Repository with the name '{full}'.",
                                   "path": [alias]})
        return {"data": data, "errors": errors} if errors else {"data": data}

    def rest(self, path: str) -> tuple[int, object]:
        if self.failures.get(path, []):
            return self.failures[path].pop(0)
        compare = re.fullmatch(r"repos/([^/]+/[^/]+)/compare/(.+)\.\.\.(.+)", path)
        if compare:
            repository = self.repositories.get(compare.group(1), {})
            key = f"{unquote(compare.group(2))}...{unquote(compare.group(3))}"
            if key not in repository.get("compare", {}):
                return 404, {"message": "No common ancestor"}
            status, ahead, behind = repository["compare"][key]
            return 200, {"status": status, "ahead_by": ahead, "behind_by": behind, "total_commits": ahead}
        match = re.fullmatch(r"repos/([^/]+/[^/]+)/([^?]+?)(?:\?.*)?", path)
        assert match, path
        repository = self.repositories.get(match.group(1), {})
        route = match.group(2)
        if route == "actions/runs":
            runs = repository.get("runs", [])
            if isinstance(runs, int):
                return runs, {"message": "Server Error"}
            return 200, {"total_count": len(runs), "workflow_runs": runs}
        if route == "releases":
            return 200, repository.get("releases", [])
        if route == "tags":
            return 200, [{"name": name} for name in repository.get("tags", [])]
        if route.startswith("commits/"):
            sha = repository.get("commits", {}).get(unquote(route.removeprefix("commits/")))
            return (200, {"sha": sha}) if sha else (404, {"message": "No commit found"})
        return 404, {"message": "Not Found"}


def status_github() -> StatusGitHub:
    up_to_date = {f"{RELEASE_SHA}...{STATUS_SHAS['app']}": ("identical", 0, 0)}
    return StatusGitHub({
        "acme/app": {
            "checks": [[check_run("build", "SUCCESS")]],
            "runs": [workflow_run(1, "ci", "success")],
            "releases": [release("v1.0.0", RELEASE_SHA)],
            "compare": up_to_date,
        },
        "acme/lib": {
            "checks": [
                [
                    check_run("build", "FAILURE", attempt=1),
                    check_run("build", "SUCCESS", suite=11, attempt=2),
                    status_context("deploy preview", "SUCCESS", "deploy", "2026-10-21T12:00:00Z"),
                ],
                [
                    status_context("deploy preview", "FAILURE", "deploy", "2026-10-22T12:00:00Z"),
                    status_context("scan", "PENDING", None, "2026-10-22T12:00:00Z"),
                    check_run("External", "NEUTRAL", run=None, app="Other"),
                ],
            ],
            "runs": [
                workflow_run(3, "test", "failure"),
                workflow_run(2, "Lint", "success"),
                workflow_run(4, "nightly", None, status="in_progress"),
                workflow_run(5, "nightly", "failure", workflow_id=4, run_number=0),
                workflow_run(6, "docs", "cancelled", head_branch="topic"),
            ],
            "releases": [release("v9.9.9", "main", draft=True), release("v2.0.0/rc 1", "main", prerelease=True)],
            "commits": {"v2.0.0/rc 1": RELEASE_SHA},
            "compare": {f"{RELEASE_SHA}...{STATUS_SHAS['lib']}": ("ahead", 12, 0)},
            "pulls": [pull(7, "CONFLICTING"), pull(8, "MERGEABLE")],
        },
        "acme/secret": {"private": True, "checks": [[check_run("build", "FAILURE")]]},
        "acme/tool": {
            "checks": None,
            "tags": ["nightly", "h12-web-v0.8.0"],
            "compare": {f"h12-web-v0.8.0...{STATUS_SHAS['tool']}": ("diverged", 4, 1)},
        },
        "acme/upstreamed": {
            "parent": "up/stream",
            "checks": [[
                check_run("ci", "SUCCESS", workflow="ci"),
                check_run("nightly", "FAILURE", suite=12, run=101, workflow="nightly"),
                check_run("external", "FAILURE", run=None),
            ]],
            "runs": [workflow_run(1, "ci", "success"), workflow_run(2, "nightly", "failure")],
        },
        "up/stream": {"compare": {"release/1.x...acme:main": ("diverged", 1, 3)}},
        "acme/widget": {"checks": "query resource limit exceeded", "runs": 500},
        "acme/wild": {"parent": "up/unrelated", "checks": [[check_run("build", "CANCELLED")]]},
    })


@contextmanager
def serve_status(fake: StatusGitHub, monkeypatch: pytest.MonkeyPatch) -> Generator[None]:
    class Handler(BaseHTTPRequestHandler):
        def send(self, status: int, body: object) -> None:
            payload = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Retry-After", "0")
            self.end_headers()
            self.wfile.write(payload)

        def do_POST(self) -> None:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            path = self.path.lstrip("/")
            if path != "graphql":
                fake.calls.append(f"POST {path} {json.dumps(body)}")
                status, answer = fake.post(path)
                if status == 204:
                    self.send_response(204)
                    self.end_headers()
                else:
                    self.send(status, answer)
                return
            fake.calls.append("POST graphql")
            query = body["query"]
            for key, value in (body.get("variables") or {}).items():
                query = re.sub(rf"(?<=[:] )\${key}\b", json.dumps(value), query)
            self.send(200, fake.graphql(query))

        def do_GET(self) -> None:
            path = self.path.lstrip("/")
            fake.calls.append(f"GET {path}")
            self.send(*fake.rest(path))

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, monkeypatch.context() as context:
        context.setenv("GITHUB_API_URL", f"http://127.0.0.1:{server.server_port}")
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield
        finally:
            server.shutdown()
            thread.join()


@dataclass
class StatusWorld:
    xsh: str
    catalog: Path
    workspace: Path
    root: Path

    def cache(self, engine: str) -> Path:
        return self.root / engine / "repomod"

    def environment(self, engine: str, extra: dict[str, str]) -> dict[str, str]:
        kept = {key: value for key, value in os.environ.items() if key not in {
            "GH_TOKEN", "GITHUB_TOKEN", "NO_COLOR", "CLICOLOR", "COLUMNS", "REPOMOD_ROOT", "REPOMOD_ENGINE",
        }}
        return {
            **kept, "PATH": str(self.root / "bin"), "XDG_CACHE_HOME": str(self.root / engine),
            "REPOMOD_CATALOG": str(self.catalog), "TERM": "xterm", **extra,
        }

    def command(self, engine: str, args: list[str]) -> list[str]:
        if engine == "python":
            return [sys.executable, "-c", STATUS_LAUNCHER, str(self.catalog), "status", *args]
        return [self.xsh, str(CLI), "status", *args]

    def run(self, engine: str, args: list[str], **extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            self.command(engine, args), cwd=paths.ROOT, env=self.environment(engine, extra),
            capture_output=True, text=True, timeout=60, check=False,
        )

    def terminal(self, engine: str, args: list[str], columns: int, **extra: str) -> str:
        return on_terminal(self.command(engine, args), self.environment(engine, extra), columns)


def on_terminal(command: list[str], env: dict[str, str], columns: int) -> str:
    """Run a command that must succeed with a pseudoterminal as standard output, and return what it drew."""
    leader, follower = pty.openpty()
    output = b""
    with os.fdopen(leader, "rb", buffering=0) as screen, tempfile.TemporaryFile() as errors:
        with os.fdopen(follower, "wb", buffering=0) as device:
            fcntl.ioctl(device, termios.TIOCSWINSZ, struct.pack("HHHH", 24, columns, 0, 0))
            process = subprocess.Popen(command, cwd=paths.ROOT, env=env, stdout=device, stderr=errors)
        try:
            deadline = time.monotonic() + 60
            while select.select([screen], [], [], max(0, deadline - time.monotonic()))[0]:
                try:
                    chunk = os.read(screen.fileno(), 4096)
                except OSError:
                    break
                if not chunk:
                    break
                output += chunk
            process.wait(timeout=max(0, deadline - time.monotonic()))
        finally:
            process.kill()
            process.wait()
        errors.seek(0)
        assert process.returncode == 0, errors.read()
    return output.decode()


@pytest.fixture
def status_world(xsh: str, tmp_path: Path, git_environment: None) -> StatusWorld:
    bin_directory = tmp_path / "bin"
    bin_directory.mkdir()
    executable = shutil.which("git")
    assert executable is not None
    (bin_directory / "git").symlink_to(executable)
    workspace = tmp_path / "workspace"
    catalog = tmp_path / "catalog.toml"
    tags = {"lib": '"library"', "upstreamed": '"tool", "fork"', "app": '"app"'}
    entries = "".join(f"{name} = [{tags.get(name, chr(34) + 'tool' + chr(34))}]\n" for name in (*STATUS_NAMES, "gone"))
    catalog.write_text(
        f'version = 4\n[workspace]\nroot = "{workspace}"\npersonal_owner = "acme"\n[repos.acme]\n{entries}',
        encoding="utf-8",
    )
    checkout = workspace / "lib"
    git("init", "--initial-branch=main", str(checkout))
    git("remote", "add", "origin", "https://github.com/acme/lib.git", cwd=checkout)
    git("commit", "--allow-empty", "-m", "baseline", cwd=checkout)
    git("checkout", "-b", "topic", cwd=checkout)
    (checkout / "TODO.md").write_text("### LIB-1 · P2 · keep parity\n")
    return StatusWorld(xsh, catalog, workspace, tmp_path)


def ageless(text: str) -> str:
    text = re.sub(r"cached \d+s", "cached Ns", text)
    return re.sub(r'("(?:ci_)?age_seconds":)[1-9]\d*', r"\g<1>0", text)


def cache_contents(status_world: StatusWorld, engine: str) -> dict[str, object]:
    contents = {}
    for name in STATUS_CACHE_FILES:
        file = status_world.cache(engine) / name
        if file.exists():
            document = json.loads(file.read_text())
            for entry in document["entries"].values():
                fetched_at = entry.pop("fetched_at")
                assert abs(fetched_at - time.time()) < 3600
                for check in entry.get("checks", []):
                    check.setdefault("workflow_name", None)
            contents[name] = document
    return contents


def assert_same_status(status_world: StatusWorld, args: list[str], **extra: str) -> str:
    expected = status_world.run("python", args, **extra)
    actual = status_world.run("xsh", args, **extra)
    assert (actual.returncode, ageless(actual.stdout), ageless(actual.stderr)) == (
        expected.returncode, ageless(expected.stdout), ageless(expected.stderr),
    )
    return actual.stdout


LIVE_STATUS = [
    ["--json"],
    [],
    ["--details"],
    ["--include-private", "--json"],
    ["--include-private", "--details"],
    ["--failed", "--json"],
    ["--dirty", "--json"],
    ["--tag", "library", "--tag", "app", "--json"],
    ["--repo", "secret", "--repo", "acme/lib", "--json"],
    ["--repo", "lib", "--refresh", "--details"],
]


@pytest.mark.parametrize("args", LIVE_STATUS, ids=[" ".join(args) or "text" for args in LIVE_STATUS])
def test_live_status(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch, args: list[str]) -> None:
    with serve_status(status_github(), monkeypatch):
        assert_same_status(status_world, args)
        assert cache_contents(status_world, "xsh") == cache_contents(status_world, "python")
        assert_same_status(status_world, args)


def test_live_status_observes_what_the_fake_serves(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = status_github()
    with serve_status(fake, monkeypatch):
        result = status_world.run("xsh", ["--json"])
    assert result.returncode == 0, result.stderr
    rows = {row["repository"]: row for row in json.loads(result.stdout)}
    assert sorted(rows) == [
        "acme/app", "acme/broken", "acme/gone", "acme/lib", "acme/tool", "acme/upstreamed", "acme/widget", "acme/wild",
    ]
    assert (rows["acme/app"]["ci_state"], rows["acme/app"]["release"]["state"]) == ("passed", "up-to-date")
    assert (rows["acme/lib"]["ci_state"], rows["acme/lib"]["release"]["commits_since"]) == ("failed", 12)
    assert rows["acme/lib"]["release"]["tag"] == "v2.0.0/rc 1"
    assert [item["name"] for item in rows["acme/lib"]["workflows"]] == ["Lint", "nightly", "test"]
    assert rows["acme/upstreamed"]["ci_state"] == "passed"
    assert [item["name"] for item in rows["acme/upstreamed"]["workflows"]] == ["ci"]
    assert rows["acme/upstreamed"]["upstream"]["behind_by"] == 3
    assert rows["acme/wild"]["upstream"]["state"] == "unknown"
    assert rows["acme/widget"]["ci_error"].startswith("query resource limit exceeded; GitHub GET repos/acme/widget/")
    assert rows["acme/gone"]["default_branch"] is None


def test_status_attention_and_failure_filters(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = status_github()
    fake.repositories["acme/app"]["compare"] = {f"{RELEASE_SHA}...{STATUS_SHAS['app']}": ("ahead", 10, 0)}
    with serve_status(fake, monkeypatch):
        result = status_world.run("xsh", ["--details"])
        failed = status_world.run("xsh", ["--failed", "--json"])
    assert result.returncode == failed.returncode == 0
    assert "release v1.0.0 · 10 since" in result.stdout
    assert "FAIL test" in result.stdout
    assert "PASS Lint" not in result.stdout
    assert "up to date" not in result.stdout
    names = {row["repository"] for row in json.loads(failed.stdout)}
    assert "acme/lib" in names
    assert "acme/app" not in names


def test_status_release_errors_and_offline_reads(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = status_github()
    fake.failures["repos/acme/app/releases?per_page=20"] = [(403, {"message": "boom"})] * 4
    with serve_status(fake, monkeypatch):
        result = status_world.run("xsh", ["--details", "--repo", "app"])
        assert result.returncode == 0
        assert "release unavailable" in result.stdout, (fake.calls, result.stderr)
        assert "release detail:" in result.stderr
        assert "boom" in result.stderr
        fake.calls.clear()
        assert status_world.run("xsh", ["--offline", "--json", "--repo", "app"]).returncode == 0
        assert not fake.calls


def test_cached_status_crosses_launchers(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    with serve_status(status_github(), monkeypatch):
        for engine in ("python", "xsh"):
            assert status_world.run(engine, ["--include-private", "--json"]).returncode == 0
    python_cache, xsh_cache = status_world.cache("python"), status_world.cache("xsh")
    shutil.copytree(xsh_cache, status_world.root / "swap")
    shutil.rmtree(xsh_cache)
    shutil.copytree(python_cache, xsh_cache)
    shutil.rmtree(python_cache)
    shutil.copytree(status_world.root / "swap", python_cache)
    for args in (["--json"], [], ["--details", "--include-private"], ["--failed"], ["--refresh", "--json"]):
        assert_same_status(status_world, ["--offline", *args])


def test_stale_status_when_github_stops_answering(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = status_github()
    with serve_status(fake, monkeypatch):
        for engine in ("python", "xsh"):
            assert status_world.run(engine, ["--json"]).returncode == 0
        for name in list(fake.repositories):
            fake.repositories[name]["checks"] = "rollup unavailable"
            fake.repositories[name]["runs"] = 500
        assert_same_status(status_world, ["--refresh", "--json"])
        fake.repositories.pop("acme/lib")
        assert_same_status(status_world, ["--json"])
        assert_same_status(status_world, ["--details"])


def test_transient_errors_are_retried(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    path = "repos/acme/app/releases?per_page=20"
    for engine in ("python", "xsh"):
        fake = status_github()
        fake.failures[path] = [(502, {"message": "Bad Gateway"}), (503, {"message": "Unavailable"})]
        with serve_status(fake, monkeypatch):
            result = status_world.run(engine, ["--repo", "app", "--json"])
        assert result.returncode == 0, result.stderr
        assert json.loads(result.stdout)[0]["release"]["state"] == "up-to-date"
        assert fake.calls.count(f"GET {path}") == 3


@pytest.mark.parametrize("columns", [30, 52, 200])
def test_terminal_text(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch, columns: int) -> None:
    with serve_status(status_github(), monkeypatch):
        expected = status_world.terminal("python", ["--include-private"], columns)
        actual = status_world.terminal("xsh", ["--include-private"], columns)
        assert "\x1b[36macme/lib\x1b[0m" in expected
        assert ageless(actual) == ageless(expected)
        for extra in ({"NO_COLOR": ""}, {"TERM": "dumb"}, {"CLICOLOR": "0"}, {"COLUMNS": "61"}):
            assert ageless(status_world.terminal("xsh", [], columns, **extra)) == ageless(
                status_world.terminal("python", [], columns, **extra)
            )


def test_explicit_checkout(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    other = tmp_path / "other"
    git("init", "--initial-branch=main", str(other))
    git("remote", "add", "origin", "git@github.com:acme/app.git", cwd=other)
    link = tmp_path / "link"
    link.symlink_to(other)
    plain = tmp_path / "plain"
    plain.mkdir()
    with serve_status(status_github(), monkeypatch):
        assert_same_status(status_world, ["--repo", "app", "--checkout", str(other), "--json"])
        assert_same_status(status_world, ["--repo", "app", "--checkout", f"{plain}/../other", "--json"])
        for checkout, repo in ((link, "app"), (plain, "app"), (other, "lib"), (tmp_path / "absent", "app")):
            assert_same_status(status_world, ["--repo", repo, "--checkout", str(checkout)])
        assert_same_status(status_world, ["--checkout", str(other)])
        assert_same_status(status_world, ["--repo", "app", "--repo", "lib", "--checkout", str(other)])


@pytest.mark.parametrize("args", [
    ["--repo", "nothing"],
    ["--tag", "nonsense"],
    ["--tag", "tool", "--tag", "tool"],
    ["--offline"],
    ["--repo", "a/b/c"],
    ["--repo", ".."],
], ids=[
    "unknown-repository", "unknown-tag", "duplicate-tag", "offline-without-cache", "too-many-segments", "dot-name",
])
def test_refused_selections(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch, args: list[str]) -> None:
    with serve_status(status_github(), monkeypatch):
        assert_same_status(status_world, args)
        assert status_world.run("xsh", args).returncode == 2


def test_token_is_not_sent_over_plain_http(status_world: StatusWorld) -> None:
    for engine in ("python", "xsh"):
        result = status_world.run(engine, ["--json"], GH_TOKEN="secret", GITHUB_API_URL="http://github.invalid")
        assert (result.returncode, result.stderr) == (
            2,
            "repomod: cannot read the visibility of acme/app: refusing to send a GitHub token to "
            "http://github.invalid; the API URL must use https\n",
        )


def test_launcher_runs_status_natively(status_world: StatusWorld, monkeypatch: pytest.MonkeyPatch) -> None:
    args = ["--repo", "lib", "--tag", "library", "--details", "--include-private", "--refresh"]
    launcher = status_world.command("python", args)
    path = f"{status_world.root / 'bin'}{os.pathsep}{Path(status_world.xsh).parent}"
    with serve_status(status_github(), monkeypatch):
        expected = status_world.run("xsh", args)
        actual = run(launcher, env=status_world.environment("xsh", {"PATH": path}))
    assert expected.returncode == actual.returncode == 0, (expected.stderr, actual.stderr)
    assert (ageless(actual.stdout), actual.stderr) == (ageless(expected.stdout), expected.stderr)


@pytest.mark.parametrize("command", [
    ["status", "--repo", "tool"],
    ["lint", "--rule", "repo-template", "--owner", "acme"],
    ["release", "--dry-run", "--repo", "tool"],
    ["release", "--repo", "tool"],
    ["sync", "--dry-run"],
    ["deps", "why", "sample"],
    ["pins", "refresh", "--only", "actions", "--check"],
], ids=["status", "lint", "release", "release-dispatch", "sync", "deps-why", "pins-refresh"])
def test_commands_never_send_a_token_over_exposed_http(
    xsh: str, command: list[str], tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    (tmp_path / "policy").mkdir()
    (tmp_path / "policy/actions.toml").write_text(
        f'[actions."acme/action"]\nversion = "v1.0.0"\nchannel = "v1"\nsha = "{"a" * 40}"\n'
    )
    inventory = tmp_path / "fleet/dependencies/v1"
    (inventory / "repos/acme").mkdir(parents=True)
    (inventory / "index.json").write_text(json.dumps({"schema": 1, "repositories": {"acme/tool": {
        "commit": "1", "inputs_fingerprint": "f", "state": "complete",
    }}}))
    (inventory / "repos/acme/tool.json").write_text(json.dumps({
        "repository": "acme/tool", "tags": ["tool"], "inputs": [], "inputs_fingerprint": "f",
        "components": [], "instances": [], "projects": [], "edges": [], "issues": [],
    }))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    arguments = [*command, "--catalog", str(catalog)]
    if command[:2] == ["deps", "why"]:
        arguments += ["--root", str(tmp_path)]
    with exposed_origin(monkeypatch) as (origin, received):
        actual = run([xsh, str(CLI), *arguments])
    assert received == []
    assert actual.returncode == 2, (actual.stdout, actual.stderr)
    assert f"refusing to send a GitHub token to {origin}; the API URL must use https" in actual.stderr


def add_config(text: str) -> None:
    with Path(os.environ["GIT_CONFIG_GLOBAL"]).open("a", encoding="utf-8") as config:
        config.write(text)


@dataclass(frozen=True)
class Side:
    root: Path
    catalog: Path

    @property
    def checkout(self) -> Path:
        return self.root / "tool"


class Twins:
    """Compare installed and standalone launchers against identical catalogs and one remote."""

    def __init__(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, xsh: str) -> None:
        self.tmp_path = tmp_path
        self.monkeypatch = monkeypatch
        self.xsh = xsh
        self.bare, self.seed, self.url = make_remote(tmp_path)
        self.python = self.side("python")
        self.native = self.side("xsh")

    def side(self, name: str) -> Side:
        root = self.tmp_path / name
        root.mkdir()
        catalog = self.tmp_path / f"{name}.toml"
        catalog.write_text(
            f'# fleet rationale\nversion = 4\n[workspace]\nroot = "{root}"\npersonal_owner = "acme"\n'
            '[repos.acme]\ntool = ["tool"] # kept\n',
        )
        return Side(root, catalog)

    def sides(self) -> tuple[Side, Side]:
        return self.python, self.native

    def commit(self, text: str) -> str:
        (self.seed / "README.md").write_text(text)
        git("commit", "-am", text, cwd=self.seed)
        git("push", "origin", "main", cwd=self.seed)
        return self.tip()

    def tip(self) -> str:
        return git("rev-parse", "HEAD", cwd=self.seed)

    def clone(self, *options: str) -> None:
        for side in self.sides():
            git("clone", "-q", *options, self.url, str(side.checkout))

    def document(self, *, archived: bool = False, parent: str | None = None) -> dict[str, object]:
        repository = github_repository(self.tip(), archived=archived)
        if parent is not None:
            repository["parent"] = {
                "nameWithOwner": "acme/upstream",
                "defaultBranchRef": {"name": "main", "target": {"oid": parent}},
            }
        return {"r0": repository}

    def sync(self, document: dict[str, object]) -> str:
        with metadata_server(self.monkeypatch, document):
            expected = run(installed_sync(self.python.catalog))
            actual = run([self.xsh, str(CLI), "sync", "--catalog", str(self.native.catalog)])
        assert actual.returncode == expected.returncode, (actual.stdout, actual.stderr, expected.stderr)
        assert stable(actual.stdout, self.native) == stable(expected.stdout, self.python), expected.stdout
        assert stable(actual.stderr, self.native) == stable(expected.stderr, self.python)
        assert state(self.native) == state(self.python)
        return actual.stdout


def stable(output: str, side: Side) -> str:
    output = output.replace(str(side.root), "ROOT")
    return re.sub(r"Cloning into '[^']*'", "Cloning into STAGING", output)


def state(side: Side) -> dict[str, object]:
    catalog = side.catalog.read_text().replace(str(side.root), "ROOT")
    checkout = side.checkout
    if not (checkout / ".git").exists():
        return {"catalog": catalog, "present": checkout.exists()}
    return {
        "catalog": catalog,
        "head": git("rev-parse", "HEAD", cwd=checkout),
        "branch": git("branch", "--show-current", cwd=checkout),
        "refs": git("for-each-ref", "--format=%(refname) %(objectname)", cwd=checkout),
        "config": sorted(
            line for line in git("config", "--local", "--list", cwd=checkout).splitlines()
            if line.startswith(("remote.", "branch."))
        ),
        "shallow": git("rev-parse", "--is-shallow-repository", cwd=checkout),
        "dirty": git("status", "--porcelain", cwd=checkout),
        "scratch": sorted(path.name for path in side.root.iterdir() if path.name not in {"tool", ".repomod"}),
    }


@pytest.fixture
def twins(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None) -> Twins:
    return Twins(tmp_path, monkeypatch, xsh)


def ahead(twins: Twins) -> None:
    twins.clone()
    for side in twins.sides():
        git("commit", "--allow-empty", "-q", "-m", "local", "--date=2026-01-01T00:00:00Z", cwd=side.checkout)


def diverged(twins: Twins) -> None:
    ahead(twins)
    twins.commit("remote")


def detached(twins: Twins) -> None:
    twins.clone()
    twins.commit("remote")
    for side in twins.sides():
        git("checkout", "-q", "--detach", cwd=side.checkout)


def other_branch(twins: Twins) -> None:
    twins.clone()
    twins.commit("remote")
    for side in twins.sides():
        git("checkout", "-q", "-b", "feature", cwd=side.checkout)


def shallow(twins: Twins) -> None:
    twins.commit("second")
    twins.clone("--depth=1")
    twins.commit("third")


def unshallow_failure(twins: Twins) -> None:
    shallow(twins)
    shutil.rmtree(twins.bare)


def fetch_failure(twins: Twins) -> None:
    twins.clone()
    shutil.rmtree(twins.bare)


def clone_failure(twins: Twins) -> None:
    shutil.rmtree(twins.bare)


def invalid(twins: Twins) -> None:
    for side in twins.sides():
        side.checkout.mkdir()


def wrong_origin(twins: Twins) -> None:
    twins.clone()
    for side in twins.sides():
        git("remote", "set-url", "origin", "https://github.com/acme/other.git", cwd=side.checkout)


def current(twins: Twins) -> None:
    twins.clone()


@pytest.mark.parametrize(
    ("setup", "message"),
    [
        (current, "current: already at GitHub's reported default branch tip"),
        (ahead, "fetched: local branch is ahead of the remote default branch"),
        (diverged, "fetched: local and remote default branches have diverged or ancestry is unknown"),
        (detached, "fetched: HEAD is detached"),
        (other_branch, "fetched: on branch feature; default is main"),
        (shallow, "updated: fast-forwarded; completed full history"),
        (unshallow_failure, "failed: could not complete history from shallow clone"),
        (fetch_failure, "failed: git fetch --no-tags failed"),
        (clone_failure, "failed: git clone --filter=blob:none failed"),
        (invalid, "failed: directory is not a valid Git checkout"),
        (wrong_origin, "failed: origin does not match the catalogued GitHub repository"),
    ],
)
def test_sync_checkout_states(twins: Twins, setup: Callable[[Twins], None], message: str) -> None:
    setup(twins)

    assert f"acme/tool: {message}" in twins.sync(twins.document())


@pytest.mark.parametrize("case", ["clone", "add", "repoint", "fetched", "unavailable"])
def test_sync_upstream_remote(twins: Twins, case: str) -> None:
    bare, parent_sha = make_parent(twins.tmp_path)
    source = twins.tmp_path / "missing.git" if case == "unavailable" else bare
    add_config(f'\n[url "file://{source}"]\n\tinsteadOf = {UPSTREAM_URL}\n')
    if case != "clone":
        twins.clone()
    for side in twins.sides():
        if case == "repoint":
            git("remote", "add", "upstream", "https://github.com/acme/elsewhere.git", cwd=side.checkout)
        if case == "fetched":
            git("remote", "add", "upstream", UPSTREAM_URL, cwd=side.checkout)
    expected = {
        "clone": "cloned main; upstream acme/upstream added and fetched",
        "add": "upstream acme/upstream added and fetched",
        "repoint": "upstream acme/upstream repointed and fetched",
        "fetched": "upstream acme/upstream fetched",
        "unavailable": "upstream acme/upstream unavailable: git fetch --no-tags failed",
    }

    assert expected[case] in twins.sync(twins.document(parent=parent_sha))


def test_sync_records_archival_in_the_catalog(twins: Twins) -> None:
    twins.clone()

    output = twins.sync(twins.document(archived=True))

    assert "acme/tool: removed: removed archived checkout" in output
    assert "acme/tool: untracked: recorded in catalog.toml (archived on GitHub)" in output
    for side in twins.sides():
        assert not side.checkout.exists()
        assert side.catalog.read_text().startswith("# fleet rationale\n")
        assert '"acme/tool" = true' in side.catalog.read_text()
    again = twins.sync(twins.document(archived=True))
    assert "acme/tool: skipped: already untracked from catalog" in again


@pytest.mark.parametrize("table", ["existing", "absent"])
def test_archive_record_matches_python_on_the_fleet_catalog(
    xsh: str, table: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    source = paths.CATALOG.read_text()
    if table == "absent":
        source = source[: source.index("\n[archived]\n") + 1]
    name = str(load_catalog(paths.CATALOG).repositories[-1].id)
    oracle, native = tmp_path / "python" / "catalog.toml", tmp_path / "xsh" / "catalog.toml"
    for path in (oracle, native):
        path.parent.mkdir()
        path.write_text(source)
    driver = tmp_path / "record.xsh"
    driver.write_text(
        "use fleet.api\n\ncli main(catalog: Path, name: Str) [fs, env, error, io] with {\n"
        '  name: "record",\n  help: "record",\n} {\n  print f"{api.record_archived(catalog, name)?}"\n}\n'
    )
    monkeypatch.setenv("XSH_MODULE_PATH", str(paths.ROOT / "xsh"))
    owner, repository = name.split("/")

    assert remove_repository(load_catalog(oracle), owner, repository) is True
    actual = run([xsh, str(driver), str(native), name])

    assert (actual.returncode, actual.stdout) == (0, "true\n"), actual.stderr
    assert native.read_text() == oracle.read_text()
    assert native.read_text() != source


def archived_sync(twins: Twins, dry: bool = False) -> subprocess.CompletedProcess[str]:
    with metadata_server(twins.monkeypatch, twins.document(archived=True)):
        options = ["--dry-run"] if dry else []
        return run([twins.xsh, str(CLI), "sync", "--catalog", str(twins.native.catalog), *options])


@pytest.mark.parametrize("dry_run", [False, True])
@pytest.mark.parametrize("state", ["branch", "tag", "recovery", "stash", "worktree", "dirty-worktree",
                                   "missing-worktree", "hidden-local", "hidden-global", "remote-missing"])
def test_removal_preserves_repository_state(
    twins: Twins, dry_run: bool, state: str,
) -> None:
    twins.clone()
    tmp_path = twins.tmp_path
    checkout = twins.native.checkout
    original = git("rev-parse", "HEAD", cwd=checkout)
    linked = tmp_path / "linked"
    if state == "branch":
        git("checkout", "-b", "unpublished", cwd=checkout)
        (checkout / "feature").write_text("unpublished")
        git("add", "feature", cwd=checkout)
        git("commit", "-m", "unpublished", cwd=checkout)
        original = git("rev-parse", "HEAD", cwd=checkout)
        git("checkout", "main", cwd=checkout)
    elif state == "tag":
        git("tag", "unpublished", cwd=checkout)
    elif state == "recovery":
        git("update-ref", "refs/repomod/recovery/test", original, cwd=checkout)
    elif state == "stash":
        (checkout / "README.md").write_text("saved")
        git("stash", cwd=checkout)
    elif "worktree" in state:
        git("worktree", "add", "--detach", str(linked), cwd=checkout)
        if state == "dirty-worktree":
            (linked / "local").write_text("preserve")
        elif state == "missing-worktree":
            shutil.rmtree(linked)
    elif state.startswith("hidden-"):
        scope = "--local" if state == "hidden-local" else "--global"
        git("config", scope, "status.showUntrackedFiles", "no", cwd=checkout)
        (checkout / "local").write_text("preserve")
        assert (checkout / "local").exists()
    elif state == "remote-missing":
        git("--git-dir", str(twins.bare), "update-ref", "-d", "refs/heads/main")
    before_refs = git("show-ref", cwd=checkout)
    result = archived_sync(twins, dry_run)
    assert result.returncode == 1, result
    assert "acme/tool: skipped:" in result.stdout
    assert checkout.is_dir()
    assert git("show-ref", cwd=checkout) == before_refs
    assert git("cat-file", "-t", original, cwd=checkout) == "commit"
    if linked.exists():
        git("status", "--porcelain", cwd=linked)
        if state == "dirty-worktree":
            assert (linked / "local").read_text() == "preserve"
    if state.startswith("hidden-"):
        assert (checkout / "local").read_text() == "preserve"


def test_removal_refuses_unavailable_remote(twins: Twins) -> None:
    twins.clone()
    twins.bare.rename(twins.tmp_path / "unavailable.git")
    assert archived_sync(twins).returncode == 1
    assert twins.native.checkout.exists()


def test_sync_rechecks_for_hidden_untracked_files(twins: Twins) -> None:
    twins.clone()
    checkout = twins.native.checkout
    git("config", "status.showUntrackedFiles", "no", cwd=checkout)
    (checkout / "local").write_text("preserve")
    original = twins.tip()
    twins.commit("advance")
    with metadata_server(twins.monkeypatch, twins.document()):
        result = run([twins.xsh, str(CLI), "sync", "--catalog", str(twins.native.catalog)])
    assert result.returncode == 0, result
    assert "fetched:" in result.stdout
    assert git("rev-parse", "HEAD", cwd=checkout) == original
    assert (checkout / "local").read_text() == "preserve"


def test_removal_rechecks_refs_after_remote_inspection(twins: Twins, monkeypatch: pytest.MonkeyPatch) -> None:
    twins.clone()
    real = shutil.which("git")
    wrapper = twins.tmp_path / "bin" / "git"
    wrapper.parent.mkdir()
    wrapper.write_text(
        f'#!/bin/sh\n"{real}" "$@" || exit $?\n'
        f'if [ "$3" = ls-remote ]; then "{real}" -C "$2" update-ref refs/repomod/recovery/concurrent HEAD; fi\n'
    )
    wrapper.chmod(0o755)
    monkeypatch.setenv("PATH", f"{wrapper.parent}{os.pathsep}{os.environ['PATH']}")
    result = archived_sync(twins)
    assert result.returncode == 1, result
    assert "repository changed during removal inspection" in result.stdout
    assert git("rev-parse", "refs/repomod/recovery/concurrent", cwd=twins.native.checkout)


def test_sync_keeps_an_unrecorded_archive_it_cannot_remove(twins: Twins) -> None:
    twins.clone()
    for side in twins.sides():
        (side.checkout / "keep").write_text("untracked work")
    before = twins.native.catalog.read_text()

    output = twins.sync(twins.document(archived=True))

    assert "acme/tool: skipped: checkout has uncommitted changes; refusing to remove archived checkout" in output
    assert "untrack" not in output
    assert twins.native.catalog.read_text() == before


def test_sync_leaves_a_branch_switched_during_fetch(twins: Twins, monkeypatch: pytest.MonkeyPatch) -> None:
    twins.clone()
    for side in twins.sides():
        git("branch", "feature", cwd=side.checkout)
    start = twins.tip()
    twins.commit("remote")
    real = shutil.which("git")
    wrapper = twins.tmp_path / "bin" / "git"
    wrapper.parent.mkdir()
    wrapper.write_text(
        f'#!/bin/sh\nif [ "$1" = -C ]; then target=$2; else target=$PWD; fi\n"{real}" "$@"\ncode=$?\n'
        f'case "$*" in *"fetch --no-tags origin"*) "{real}" -C "$target" checkout -q feature ;; esac\nexit $code\n',
    )
    wrapper.chmod(0o755)
    monkeypatch.setenv("PATH", f"{wrapper.parent}{os.pathsep}{os.environ['PATH']}")

    assert "acme/tool: fetched: checkout changed during sync" in twins.sync(twins.document())
    for side in twins.sides():
        assert git("rev-parse", "HEAD", cwd=side.checkout) == start


def test_sync_runs_repositories_in_parallel_and_reports_them_in_order(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None,
) -> None:
    names = ["one", "two", "three", "four", "five"]
    heads: dict[str, str] = {}
    for name in names:
        _, seed, _ = make_remote(tmp_path, name)
        heads[name] = git("rev-parse", "HEAD", cwd=seed)
    entries = "".join(f'{name} = ["tool"]\n' for name in names)
    ordered = sorted(names)
    document: dict[str, object] = {
        f"r{index}": github_repository(heads[name]) for index, name in enumerate(names)
    }
    results: dict[str, tuple[str, list[str]]] = {}
    for engine in ("python", "xsh"):
        root = tmp_path / engine
        catalog = tmp_path / f"{engine}.toml"
        header = f'version = 4\n[workspace]\nroot = "{root}"\npersonal_owner = "acme"\n[repos.acme]\n'
        catalog.write_text(header + entries)
        with metadata_server(monkeypatch, document):
            if engine == "python":
                result = run(installed_sync(catalog, "--workers", "2"))
            else:
                result = run([xsh, str(CLI), "sync", "--workers", "2", "--catalog", str(catalog)])
        assert result.returncode == 0, (result.stdout, result.stderr)
        progress = sorted(
            re.sub(r"\d+/5", "N/5", line)
            for line in result.stderr.splitlines() if line.startswith("Repository progress")
        )
        results[engine] = (result.stdout, progress)
        for name in names:
            assert git("rev-parse", "HEAD", cwd=root / name) == heads[name]
    assert results["xsh"] == results["python"]
    assert [line.split(":")[0] for line in results["xsh"][0].splitlines()] == [f"acme/{name}" for name in ordered]


def wait_for_lock_waiter(locked: Path, process: subprocess.Popen[str]) -> None:
    """Return once the kernel lists a process blocked on the file or directory's flock."""
    inode = f":{locked.stat().st_ino} "
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if any(" -> " in line and inode in line for line in Path("/proc/locks").read_text().splitlines()):
            return
        assert process.poll() is None, "sync finished without waiting for the lock"
        time.sleep(0.05)
    raise AssertionError("sync never waited for the lock")


def checkouts(
    twins: Twins, capfd: pytest.CaptureFixture[str], side: Side, document: dict[str, object], engine: str | None
) -> tuple[bool, str]:
    """Synchronize one side's checkout the way fix and release do, and return the failure flag and report."""
    catalog = load_catalog(side.catalog)
    with metadata_server(twins.monkeypatch, document), twins.monkeypatch.context() as context:
        context.setattr(xsh_runtime, "executable", lambda: Path(twins.xsh))
        if engine is None:
            context.delenv("REPOMOD_ENGINE", raising=False)
        else:
            context.setenv("REPOMOD_ENGINE", engine)
        capfd.readouterr()
        failed = checkout_sync.sync_checkouts(catalog, catalog.repositories, jobs=2)
    output = capfd.readouterr()
    assert output.out == ""
    return failed, output.err


@pytest.mark.parametrize(
    ("setup", "archived", "failed", "message"),
    [
        (current, False, False, ""),
        (ahead, False, False, "acme/tool: sync fetched: local branch is ahead of the remote default branch"),
        (shallow, False, False, "acme/tool: sync updated: fast-forwarded; completed full history"),
        (invalid, False, True, "acme/tool: sync failed: directory is not a valid Git checkout"),
        (fetch_failure, False, True, "acme/tool: sync failed: git fetch --no-tags failed"),
        (current, True, False, "acme/tool: sync removed: removed archived checkout"),
    ],
)
def test_fix_and_release_synchronize_named_checkouts(
    twins: Twins,
    capfd: pytest.CaptureFixture[str],
    setup: Callable[[Twins], None],
    archived: bool,
    failed: bool,
    message: str,
) -> None:
    setup(twins)
    document = twins.document(archived=archived)

    expected = checkouts(twins, capfd, twins.python, document, "python")
    actual = checkouts(twins, capfd, twins.native, document, None)

    assert actual[0] is failed is expected[0]
    assert stable(actual[1], twins.native) == stable(expected[1], twins.python)
    assert actual[1].startswith(message) if message else actual[1] == ""
    assert state(twins.native) == state(twins.python)
    assert "archived" not in twins.native.catalog.read_text(), "a fix or release records no archival"


def test_fix_synchronizes_selected_checkouts_through_xsh_before_fixing(
    twins: Twins, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str]
) -> None:
    twins.clone()
    head = twins.commit("remote update")
    side = twins.native
    catalog = load_catalog(side.catalog)
    observed: dict[str, str] = {}

    def fix_repository(_catalog: object, repository: Repository, *_: object) -> FixOutcome:
        observed["head"] = git("rev-parse", "HEAD", cwd=side.checkout)
        return FixOutcome(str(repository.id))

    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    monkeypatch.setattr(fix_cmd.common, "default_catalog", lambda: catalog)
    monkeypatch.setattr(fix_cmd.common, "with_visibility", lambda repositories: repositories)
    monkeypatch.setattr(
        fix_cmd.github,
        "remote_metadata",
        lambda _: {"acme/tool": RemoteRepository("acme/tool", "main", head, False)},
    )
    monkeypatch.setattr(fix_cmd.fix_engine, "fix_repository", fix_repository)
    monkeypatch.setattr(fix_cmd.fix_engine, "unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(xsh_runtime, "executable", lambda: Path(twins.xsh))

    with metadata_server(monkeypatch, twins.document()):
        status = fix_cmd._fix(argparse.Namespace(
            repo=[], tag=[], rule=[], workers=1, no_mirror=True, no_auto_merge=False, max_pull_requests=8,
        ))

    assert status == 0
    assert observed["head"] == head
    assert "acme/tool: sync updated: fast-forwarded" in capfd.readouterr().err


def test_fix_and_release_select_no_checkouts_without_starting_xsh(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(f'version = 4\n[workspace]\nroot = "{tmp_path}"\npersonal_owner = "acme"\n[repos.acme]\n')
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    monkeypatch.setattr(xsh_runtime, "executable", lambda: pytest.fail("started XSH for an empty selection"))

    assert checkout_sync.sync_checkouts(load_catalog(catalog), (), jobs=4) is False


@pytest.mark.parametrize("failure", ["runtime", "exit"])
def test_fix_and_release_stop_when_xsh_cannot_synchronize(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, failure: str
) -> None:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        f'version = 4\n[workspace]\nroot = "{tmp_path}"\npersonal_owner = "acme"\n[repos.acme]\ntool = ["tool"]\n'
    )
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    (missing_runtime if failure == "runtime" else lambda patch: echo_runtime(patch, tmp_path))(monkeypatch)
    loaded = load_catalog(catalog)

    with pytest.raises(GitError, match="cannot synchronize checkouts:"):
        checkout_sync.sync_checkouts(loaded, loaded.repositories, jobs=4)


@pytest.mark.skipif(not Path("/proc/locks").exists(), reason="lock waiters are observed through /proc/locks")
@pytest.mark.parametrize("lock", ["repository", "catalog"])
def test_sync_waits_for_locks_python_holds(twins: Twins, lock: str) -> None:
    side = twins.native
    twins.clone()
    before = side.catalog.read_text()
    document = twins.document(archived=lock == "catalog")
    with metadata_server(twins.monkeypatch, document):
        if lock == "repository":
            twins.commit("remote")
            held = repository_lock(side.root, RepoId("acme", "tool"))
            locked = side.root / ".repomod" / "locks" / "acme" / "tool.lock"
        else:
            held = directory_lock(side.catalog.parent)
            locked = side.catalog.parent
        head = git("rev-parse", "HEAD", cwd=side.checkout)
        with held:
            process = subprocess.Popen(
                [twins.xsh, str(CLI), "sync", "--catalog", str(side.catalog)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                wait_for_lock_waiter(locked, process)
                assert side.catalog.read_text() == before
                if lock == "repository":
                    assert git("rev-parse", "HEAD", cwd=side.checkout) == head
            except BaseException:
                process.kill()
                process.wait()
                raise
        try:
            stdout, stderr = process.communicate(timeout=30)
        finally:
            process.kill()
            process.wait()
    assert process.returncode == 0, (stdout, stderr)


@contextmanager
def directory_lock(directory: Path) -> Generator[None]:
    descriptor = os.open(directory, os.O_RDONLY)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def test_sync_redraws_progress_on_a_terminal(twins: Twins) -> None:
    twins.clone()
    screens: dict[str, str] = {}
    with metadata_server(twins.monkeypatch, twins.document()):
        for engine, side in (("python", twins.python), ("xsh", twins.native)):
            command = (
                installed_sync(side.catalog) if engine == "python"
                else [twins.xsh, str(CLI), "sync", "--catalog", str(side.catalog)]
            )
            screens[engine] = terminal_stderr(command)
    assert screens["xsh"] == screens["python"]
    assert "\r" in screens["xsh"]
    assert "\x1b[K" in screens["xsh"]


def terminal_stderr(command: list[str]) -> str:
    leader, follower = pty.openpty()
    output = b""
    with os.fdopen(leader, "rb", buffering=0) as screen:
        with os.fdopen(follower, "wb", buffering=0) as device:
            process = subprocess.Popen(command, cwd=paths.ROOT, stdout=subprocess.DEVNULL, stderr=device)
        try:
            deadline = time.monotonic() + 30
            while select.select([screen], [], [], max(0, deadline - time.monotonic()))[0]:
                try:
                    chunk = os.read(screen.fileno(), 4096)
                except OSError:
                    break
                if not chunk:
                    break
                output += chunk
            assert process.wait(timeout=30) == 0, output
        finally:
            process.kill()
            process.wait()
    return output.decode()


@pytest.fixture
def pin_server(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Generator[PinServer]:
    """Serve a stand-in runtime and point the pin and cache at it."""
    served = PinServer(tmp_path)

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            served.requests += 1
            self.send_response(200)
            self.send_header("Content-Length", str(len(served.body)))
            self.end_headers()
            self.wfile.write(served.body)

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            served.pin(f"http://127.0.0.1:{server.server_port}/xsh", served.body)
            monkeypatch.setattr(paths, "XSH_RUNTIME", served.manifest)
            monkeypatch.setenv("REPOMOD_XSH_CACHE", str(served.cache))
            monkeypatch.setenv("no_proxy", "127.0.0.1")
            yield served
        finally:
            server.shutdown()
            thread.join()


class PinServer:
    def __init__(self, directory: Path) -> None:
        self.manifest = directory / "xsh-runtime.toml"
        self.cache = directory / "runtime-cache"
        self.body = b"#!/bin/sh\nexit 0\n"
        self.requests = 0

    def pin(self, url: str, content: bytes) -> None:
        digest = hashlib.sha256(content).hexdigest()
        self.manifest.write_text(
            f'revision = "test"\n[targets.{xsh_runtime.host_target()}]\nurl = "{url}"\n'
            f'size = {len(content)}\nsha256 = "{digest}"\n'
        )

    def cached(self) -> list[Path]:
        return sorted(path for path in self.cache.rglob("*") if path.is_file())


def test_pinned_runtime_downloads_once_and_reuses_the_verified_copy(
    pin_server: PinServer, capsys: pytest.CaptureFixture[str],
) -> None:
    cold = xsh_runtime.executable()
    assert "downloading XSH release-test" in capsys.readouterr().err
    warm = xsh_runtime.executable()

    assert (warm, pin_server.requests, pin_server.cached()) == (cold, 1, [cold])
    assert cold.read_bytes() == pin_server.body
    assert os.access(cold, os.X_OK)
    assert capsys.readouterr().err == ""


def test_pinned_runtime_replaces_a_cached_copy_that_no_longer_matches(pin_server: PinServer) -> None:
    cached = xsh_runtime.executable()
    cached.write_bytes(b"x" * len(pin_server.body))

    assert xsh_runtime.executable().read_bytes() == pin_server.body
    assert pin_server.requests == 2


@pytest.mark.parametrize("served", [b"#!/bin/sh\nexit 1\n", b"short", b"#!/bin/sh\nexit 0\n# longer\n"])
def test_pinned_runtime_refuses_a_download_that_differs_from_the_pin(pin_server: PinServer, served: bytes) -> None:
    pin_server.body = served

    with pytest.raises(xsh_runtime.XshRuntimeError, match="does not match its pinned size and SHA-256"):
        xsh_runtime.executable()

    assert pin_server.cached() == []


@pytest.mark.parametrize(("entry", "rollback"), [
    ("repomod", "REPOMOD_ENGINE=python"), ("fleet", ""),
])
def test_unavailable_runtime_only_names_available_rollback_and_ignores_path(
    entry: str, rollback: str, pin_server: PinServer, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    pin_server.pin("http://127.0.0.1:1/xsh", pin_server.body)
    marker = poisoned_path_xsh(tmp_path)
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    monkeypatch.delenv("REPOMOD_FLEET_ENGINE", raising=False)
    arguments = ["lint", "--rule", "repo-template"] if entry == "repomod" else ["brief"]
    monkeypatch.setattr(sys, "argv", [entry, *arguments])

    status = cli.main() if entry == "repomod" else fleet_api.main()

    error = capsys.readouterr().err
    assert status == 1
    assert f"{entry}: cannot get XSH release-test from http://127.0.0.1:1/xsh" in error
    if rollback:
        assert error.endswith(f"; set {rollback} to roll back\n")
    else:
        assert "roll back" not in error
    assert not marker.exists()


def test_unsupported_host_has_no_pinned_runtime(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(platform, "machine", lambda: "riscv64")

    with pytest.raises(xsh_runtime.XshRuntimeError, match=r"no pinned XSH release for .* riscv64"):
        xsh_runtime.executable()


def test_runtime_pin_covers_each_host_and_matches_ci() -> None:
    pin = tomllib.loads(paths.XSH_RUNTIME.read_text())
    revision = pin["revision"]

    assert sorted(pin["targets"]) == ["aarch64-apple-darwin", "aarch64-linux-musl", "x86_64-linux-musl"]
    for target, asset in pin["targets"].items():
        assert asset["url"] == (
            f"https://github.com/laputa-systems/xsh/releases/download/release-{revision}/"
            f"xsh-release-{revision}-{target}"
        )
    verify = (paths.ROOT / "xsh" / "work-pilot" / "verify_linux.sh").read_text()
    assert f"\nci_pin={revision}\n" in verify
    assert f"\nci_xsh_sha256={pin['targets']['aarch64-linux-musl']['sha256']}\n" in verify


COMMIT_TAG_WORKFLOW = "on: workflow_dispatch\nenv: {TAG: 'release-${{ github.sha }}'}\n"
INSTALLED_RELEASE = (
    "import sys; from pathlib import Path; from repomod import paths, cli, xsh_runtime\n"
    "paths.CATALOG = Path(sys.argv.pop(1))\n"
    "runtime = Path(sys.argv.pop(1))\n"
    "xsh_runtime.executable = lambda: runtime\n"
    "raise SystemExit(cli.main())"
)


@dataclass
class ReleaseGitHub(StatusGitHub):
    """GitHub as `release` reads and writes it. A dispatch makes the repository's `run` listed."""

    shas: dict[str, str] = field(default_factory=dict)
    dispatched: set[str] = field(default_factory=set)

    def add(self, name: str, **repository: object) -> None:
        self.shas[name] = f"{len(self.shas) + 1:040x}"
        self.repositories[name] = {
            "checks": [[check_run("build", "SUCCESS")]], "runs": [workflow_run(1, "ci", "success")], **repository,
        }

    @override
    def node(self, name: str) -> dict[str, object] | None:
        if name not in self.shas:
            return None
        return github_repository(self.shas[name])

    def release_run(self, name: str, status: str, conclusion: str | None) -> dict[str, object]:
        return workflow_run(
            int(self.shas[name], 16) + 100, "release", conclusion, status=status, head_sha=self.shas[name],
            html_url=f"https://github.invalid/{name}/actions/runs/1",
        )

    @override
    def rest(self, path: str) -> tuple[int, object]:
        if self.failures.get(path, []):
            return self.failures[path].pop(0)
        match = re.fullmatch(r"repos/([^/]+/[^/]+)/(.+)", path)
        assert match, path
        name, route = match.group(1), match.group(2)
        repository = self.repositories.get(name, {})
        if route.startswith("releases/tags/"):
            status = cast(int, repository.get("tag_status", 404))
            return status, {} if status == 200 else {"message": "Not Found" if status == 404 else "Server Error"}
        if route.startswith("actions/workflows/"):
            # Newest first: a dispatched run precedes the one already listed.
            found = [repository.get("appears") if name in self.dispatched else None, repository.get("listed")]
            runs = [self.release_run(name, *run) for run in found if run is not None]
            return 200, {"total_count": len(runs), "workflow_runs": runs}
        if re.fullmatch(r"actions/runs/\d+", route):
            return 200, self.release_run(name, *repository.get("finishes", ("completed", "success")))
        return super().rest(path)

    @override
    def post(self, path: str) -> tuple[int, object]:
        name = "/".join(path.split("/")[1:3])
        status = cast(int, self.repositories[name].get("dispatch_status", 204))
        if status == 204:
            self.dispatched.add(name)
        return status, {"message": "Resource not accessible by integration"}


@dataclass
class ReleaseWorld:
    xsh: str
    root: Path
    github: ReleaseGitHub

    def catalog(self) -> Path:
        catalog = self.root / "catalog.toml"
        names = sorted(name.split("/")[1] for name in self.github.repositories if name.startswith("acme/"))
        entries = "".join(
            f'{name} = [{chr(34) + "tool" + chr(34)}{", " + chr(34) + "fork" + chr(34) if name == "forked" else ""}]\n'
            for name in names
        )
        catalog.write_text(
            f'version = 4\n[workspace]\nroot = "{self.root / "workspace"}"\npersonal_owner = "acme"\n'
            f"[repos.acme]\n{entries}",
        )
        for full, repository in self.github.repositories.items():
            source = repository.get("workflow", COMMIT_TAG_WORKFLOW)
            if source is not None:
                workflows = self.root / "workspace" / full.split("/")[1] / ".github" / "workflows"
                workflows.mkdir(parents=True, exist_ok=True)
                (workflows / "release.yml").write_text(source)
        return catalog

    def environment(self, engine: str) -> dict[str, str]:
        kept = {key: value for key, value in os.environ.items() if key not in {
            "GH_TOKEN", "GITHUB_TOKEN", "NO_COLOR", "CLICOLOR", "REPOMOD_ROOT", "REPOMOD_ENGINE",
        }}
        return {**kept, "XDG_CACHE_HOME": str(self.root / engine), "TERM": "xterm"}

    def command(self, engine: str, args: list[str]) -> list[str]:
        if engine == "installed":
            return [sys.executable, "-c", INSTALLED_RELEASE, str(self.catalog()), self.xsh, "release", *args]
        return [self.xsh, str(CLI), "release", "--catalog", str(self.catalog()), *args]

    def writes(self) -> list[str]:
        return [call for call in self.github.calls if call.startswith("POST ") and call != "POST graphql"]

    def both(self, args: list[str]) -> tuple[subprocess.CompletedProcess[str], list[str]]:
        """Require identical output and writes from the installed and direct commands."""
        results = []
        for engine in ("installed", "xsh"):
            self.github.calls.clear()
            self.github.dispatched.clear()
            completed = subprocess.run(
                self.command(engine, args), cwd=paths.ROOT, env=self.environment(engine), capture_output=True,
                text=True, timeout=90, check=False,
            )
            results.append((completed, self.writes()))
            (self.root / f"{engine}.out").write_text(completed.stdout + completed.stderr)
        (expected, expected_writes), (actual, writes) = results
        assert (actual.returncode, actual.stdout, actual.stderr) == (
            expected.returncode, expected.stdout, expected.stderr,
        ), (actual.stderr, expected.stderr)
        assert writes == expected_writes
        return actual, writes


@pytest.fixture
def releases(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Generator[ReleaseWorld]:
    world = ReleaseWorld(xsh, tmp_path, ReleaseGitHub())
    with serve_status(world.github, monkeypatch):
        yield world


def test_release_blocks_and_reports_without_dispatching(releases: ReleaseWorld) -> None:
    add = releases.github.add
    add("acme/published", tag_status=200)
    add("acme/red", checks=[[check_run("build", "FAILURE")]])
    add("acme/waiting", checks=[[status_context("scan", "PENDING", None, "2026-10-22T12:00:00Z")]])
    add("acme/unchecked", checks=None, runs=[])
    add("acme/unreadable", checks="query resource limit exceeded")
    add("acme/broken", tag_status=500)
    add("acme/refused", dispatch_status=403)
    add("acme/plain", workflow=None)
    add("acme/untagged", workflow="on: workflow_dispatch\njobs: {release: {steps: [{run: gh release create v1}]}}\n")
    add("acme/forked", checks=[[check_run("external", "FAILURE", run=None), check_run("ci", "FAILURE", workflow="ci")]])

    result, writes = releases.both(["--repo", "published", "--repo", "red"])
    assert (result.returncode, writes) == (1, [])
    names = [name.split("/")[1] for name in releases.github.repositories]
    result, writes = releases.both([value for name in names for value in ("--repo", name)])

    lines = {line.split()[1]: line.split()[0] for line in result.stdout.splitlines() if not line.startswith("summary")}
    assert lines == {
        "acme/published": "exists", "acme/red": "blocked", "acme/waiting": "blocked", "acme/unchecked": "blocked",
        "acme/unreadable": "blocked", "acme/broken": "error", "acme/refused": "error", "acme/plain": "skipped",
        "acme/untagged": "skipped", "acme/forked": "blocked",
    }
    assert result.stdout.splitlines()[-1] == "summary: ok 1; failed 7; skipped 2"
    assert [write.split()[1] for write in writes] == [
        "repos/acme/refused/actions/workflows/release.yml/dispatches",
    ]


def test_release_dispatches_waits_and_finishes(releases: ReleaseWorld) -> None:
    add = releases.github.add
    add("acme/fresh", appears=("queued", None))
    add("acme/going", listed=("in_progress", None), finishes=("completed", "failure"))
    add("acme/green", listed=("completed", "success"))
    add("acme/retried", listed=("completed", "failure"), appears=("queued", None))

    result, writes = releases.both(["--repo", "fresh", "--repo", "going", "--repo", "green", "--repo", "retried"])

    assert result.returncode == 1, result.stdout
    assert "failed     acme/going  release-" in result.stdout
    assert result.stdout.splitlines()[-1] == "summary: ok 3; failed 1; skipped 0"
    assert [write.split(" ", 2)[1:] for write in writes] == [
        ["repos/acme/fresh/actions/workflows/release.yml/dispatches", '{"ref": "main"}'],
        ["repos/acme/retried/actions/workflows/release.yml/dispatches", '{"ref": "main"}'],
    ]


def test_release_redraws_its_lines_on_a_terminal(releases: ReleaseWorld) -> None:
    releases.github.add("acme/going", listed=("completed", "success"))
    releases.github.add("acme/published", tag_status=200)
    args = ["--repo", "going", "--repo", "published"]

    expected = on_terminal(releases.command("installed", args), releases.environment("installed"), 100)
    actual = on_terminal(releases.command("xsh", args), releases.environment("xsh"), 100)

    assert actual == expected
    assert "\x1b[2A" in actual
    assert "\x1b[32mpassed     acme/going" in actual


@pytest.mark.parametrize("selection", [[], ["--tag", "tool"]], ids=["stale", "tag"])
def test_release_without_selectors_targets_only_stale_releases(
    releases: ReleaseWorld, selection: list[str]
) -> None:
    add = releases.github.add
    released = "d" * 40
    for name, comparison in (("old", ("ahead", 12, 0)), ("fresh", ("identical", 0, 0)), ("near", ("ahead", 9, 0))):
        add(f"acme/{name}", releases=[release("v1", released)], tag_status=200)
        sha = releases.github.shas[f"acme/{name}"]
        releases.github.repositories[f"acme/{name}"]["compare"] = {f"{released}...{sha}": comparison}
    add("acme/empty", tag_status=200)

    result, writes = releases.both(selection)

    assert (result.returncode, writes) == (0, [])
    selected = [line.split()[1] for line in result.stdout.splitlines()[:-1]]
    if selection:
        assert selected == ["acme/empty", "acme/fresh", "acme/near", "acme/old"]
        assert result.stderr == ""
    else:
        assert selected == ["acme/old"]
        assert result.stderr == "release: 1 of 4 repositories have a release at least 10 commits behind\n"


@pytest.mark.parametrize("args", [["--workers", "0"], ["--repo", "missing"], ["--tag", "nonsense"]])
def test_release_rejects_what_it_cannot_select(releases: ReleaseWorld, args: list[str]) -> None:
    releases.github.add("acme/tool")

    result, writes = releases.both(args)

    assert (result.returncode, writes, result.stdout) == (2, [], "")


def test_propagate_reads_its_releases_from_xsh(
    releases: ReleaseWorld, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str]
) -> None:
    releases.github.add("acme/published", tag_status=200)
    releases.github.add("acme/plain", workflow=None)
    releases.github.add("acme/red", checks=[[check_run("build", "FAILURE")]])
    catalog = load_catalog(releases.catalog())
    monkeypatch.setattr(release_cmd.common, "default_catalog", lambda: catalog)
    monkeypatch.setattr(xsh_runtime, "executable", lambda: Path(releases.xsh))
    args = argparse.Namespace(
        repo=["published", "plain", "red"], tag=[], propagate=True, consumer=[], workers=1, no_mirror=False,
        no_auto_merge=False,
    )
    handed: dict[str, list[tuple[object, ...]]] = {}
    for engine in (None, "xsh"):
        if engine is None:
            monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
        else:
            monkeypatch.setenv("REPOMOD_ENGINE", engine)
        monkeypatch.setenv("XDG_CACHE_HOME", str(releases.root / f"cache-{engine}"))
        seen: list[tuple[object, ...]] = []

        def hand_off(
            _catalog: object, target: release_cmd.ReleaseTarget, _args: object,
            seen: list[tuple[object, ...]] = seen,
        ) -> bool:
            remote = target.remote
            assert remote is not None
            seen.append((
                target.repository, target.state, target.workflow, remote.sha, remote.default_branch,
                remote.error,
            ))
            return False

        monkeypatch.setattr(release_cmd, "_hand_off", hand_off)
        capfd.readouterr()
        assert release_cmd._release(args) == 1
        assert capfd.readouterr().out.splitlines()[-1] == "summary: ok 1; failed 1; skipped 1"
        handed[str(engine)] = seen

    assert handed["None"] == handed["xsh"]
    assert [row[1] for row in handed["None"]] == ["exists", "skipped", "blocked"]
    assert releases.writes() == []


def test_propagate_refuses_a_state_it_does_not_know(
    releases: ReleaseWorld, monkeypatch: pytest.MonkeyPatch
) -> None:
    releases.github.add("acme/tool")
    catalog = load_catalog(releases.catalog())
    row = {
        "repository": "acme/tool", "state": "running", "detail": "", "workflow": None, "branch": "main", "sha": None,
        "remote_error": None, "run_id": None, "run_url": None,
    }

    def run(_purpose: str, _command: str, *options: str) -> int:
        outcomes = next(option for option in options if option.startswith("--outcomes="))
        Path(outcomes.removeprefix("--outcomes=")).write_text(json.dumps([row]))
        return 0

    monkeypatch.setattr(release_cmd.native, "run", run)
    args = argparse.Namespace(repo=["tool"], tag=[])

    with pytest.raises(GitError, match="XSH reported a release as running"):
        release_cmd._native_releases(catalog, catalog.repositories, args)

@pytest.mark.parametrize("selected", [None, "app", "secret"])
def test_render_restricts_pages_status_and_changes_to_visible_repositories(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None, selected: str | None,
) -> None:
    from deps_fixtures import instance, project, repository, write_inventory

    from repomod.dependencies.model import Ecosystem

    names = ("app", "secret", "tool")
    git("init", cwd=tmp_path)
    for version in ("2", "1"):
        write_inventory(tmp_path / version, [
            repository(f"acme/{name}", (instance(Ecosystem.CARGO, f"{name}-pkg", version),),
                       projects=(project(".", Ecosystem.CARGO),)) for name in names
        ])
        location = tmp_path / "fleet/dependencies/v1"
        location.parent.mkdir(parents=True, exist_ok=True)
        if location.exists():
            location.rename(tmp_path / "baseline")
        (tmp_path / version / "data/dependencies/v1").rename(location)
        git("add", "fleet", cwd=tmp_path)
        git("commit", "-m", version, cwd=tmp_path)
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        'version = 1\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n'
        '[repos.acme]\napp = ["tool"]\nsecret = ["tool"]\ntool = ["IGNORE", "tool"]\n',
        encoding="utf-8",
    )
    counts = tmp_path / "fleet/loc/v1"
    (counts / "repos/acme").mkdir(parents=True)
    (counts / "index.json").write_text('{"loc_version":"loc 2.0"}')
    for name in names:
        (counts / f"repos/acme/{name}.json").write_text(json.dumps({
            "repository": f"acme/{name}", "state": "complete", "commit": "abc",
            "loc": {"languages": [{"name": "XSH", "file_count": 1,
                                   "lines": {"total": 100, "code": 90, "comment": 5, "blank": 5}}]},
        }))
    output = tmp_path / "dashboard"
    fake = status_github()
    args = ["--repo", f"acme/{selected}", "--status"] if selected is not None else []
    with serve_status(fake, monkeypatch):
        result = subprocess.run(
            [xsh, CLI, "deps", "render", "--root", tmp_path, "--catalog", catalog, "--output", output, *args],
            cwd=paths.ROOT, capture_output=True, text=True, check=False, timeout=120,
            env={**os.environ, "REPOMOD_CATALOG": str(paths.CATALOG), "XDG_CACHE_HOME": str(tmp_path / "cache"),
                 "REPOMOD_ROOT": str(tmp_path / "workspace"), "GH_TOKEN": "fixture", "GITHUB_TOKEN": "fixture"},
        )
    assert result.returncode == 0, result.stderr
    assert "wrote 14 pages" in result.stdout
    visible = selected or "app"
    if selected is not None:
        assert any(f"repos/acme/{selected}/" in call for call in fake.calls)
        assert not any(f"repos/acme/{name}" in call for call in fake.calls for name in names if name != selected)
    else:
        assert "1 private hidden" in (output / "repositories.html").read_text()
    lines = (output / "lines.html").read_text()
    for name in names:
        assert (f"acme/{name}" in lines) == (name == visible)
        assert (output / "repos/acme" / name / "index.html").is_file() == (name == visible)
    for page in ("packages.html", "changes.html", "assets/search.js", "assets/atlas-data.js"):
        text = (output / page).read_text()
        assert f"{visible}-pkg" in text
        for name in set(names) - {visible}:
            assert f"{name}-pkg" not in text
