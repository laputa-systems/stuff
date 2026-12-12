from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from collections.abc import Generator
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from typing import cast, override

import github_rest_fake
import pytest
from git_helpers import git, make_remote

from repomod import cli, github, paths
from repomod.catalog import load_catalog
from repomod.cmd import deps as deps_cmd
from repomod.cmd import pins
from repomod.cmd import release as release_cmd
from repomod.dependencies import diff as dependency_diff
from repomod.dependencies import graph as dependency_graph
from repomod.rules import python_standard
from repomod.types import RemoteRepository

CLI = paths.ROOT / "xsh" / "repomod" / "cli.xsh"


@pytest.fixture
def xsh() -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    return executable


def run(command: list[str], *, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=paths.ROOT, env=env, capture_output=True, text=True, timeout=30, check=False)


def run_python(args: list[str], *, executable: str = "repomod") -> subprocess.CompletedProcess[str]:
    return run([executable, *args], env={**os.environ, "REPOMOD_ENGINE": "python"})


def run_oracle(catalog: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return run([
        sys.executable, "-c",
        "import sys; from pathlib import Path; from repomod import paths, cli, ghapi, github\n"
        "paths.CATALOG = Path(sys.argv.pop(1))\n"
        "with github.request_client(ghapi.Client(ghapi.HttpTransport.from_environment())):\n"
        "    raise SystemExit(cli.main(sys.argv[1:]))",
        str(catalog), *args,
    ])


@pytest.mark.parametrize(("command", "native"), [
    ("status --offline --json --repo acme/tool", True),
    ("status --json", False),
    ("status --offline", False),
    ("status --offline --json --checkout /tmp --repo acme/tool", False),
    ("tools substitute ninja-build", True),
    ("tools which ninja --json", True),
    ("tools which ninja", False),
    ("tools coverage --json", False),
    ("pins refresh --check --only python", True),
    ("pins refresh --only actions", False),
    ("pins refresh --only typescript", False),
    ("pins refresh --only musl", False),
    ("pins refresh --check", False),
    ("sync --dry-run", True),
    ("sync", False),
    ("lint --rule repo-template --rule repo-integrity --json", True),
    ("lint --rule repo-template --rule owned-tool-support", False),
    ("lint --rule repo-template --checkout /tmp --repo acme/tool", False),
    ("lint", False),
    ("deps diff", True),
    ("deps why sample", True),
    ("deps check", False),
    ("deps report", False),
    ("deps ownership", False),
    ("fix --dry-run --rule repo-template --owner acme acme/tool", True),
    ("fix --rule repo-integrity --repo acme/tool", True),
    ("fix --rule owned-tool-support", False),
    ("fix", False),
    ("release --dry-run --repo acme/tool --json", True),
    ("release --repo acme/tool --propagate", False),
    ("release", False),
])
def test_production_command_ownership(
    command: str, native: bool, monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
    capfd: pytest.CaptureFixture[str],
) -> None:
    args = command.split()
    launcher = tmp_path / "xsh"
    launcher.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit 7\n')
    launcher.chmod(0o755)
    monkeypatch.setenv("PATH", str(tmp_path))
    monkeypatch.setenv("REPOMOD_ENGINE", "xsh")
    monkeypatch.setattr(sys, "argv", ["repomod", *args])
    monkeypatch.setattr(cli, "_" + args[0], lambda _: 42)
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
    monkeypatch.setenv("PATH", str(tmp_path))
    monkeypatch.setattr(sys, "argv", ["repomod", "tools", "substitute", "ninja-build", "--js"])
    monkeypatch.setattr(cli, "_tools", lambda _: 42)
    if available:
        launcher = tmp_path / "xsh"
        launcher.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit 7\n')
        launcher.chmod(0o755)
    status = cli.main()
    captured = capfd.readouterr()
    if engine == "python":
        assert (status, captured.out, captured.err) == (42, "", "")
    elif available:
        assert status == 7
        assert captured.out.splitlines() == [str(CLI), "tools", "substitute", "--json", "--", "ninja-build"]
        assert captured.err == ""
    else:
        assert (status, captured.out) == (1, "")
        assert "xsh is required on PATH" in captured.err
        assert "REPOMOD_ENGINE=python" in captured.err


@pytest.mark.parametrize("engine", ["python", "xsh"])
@pytest.mark.parametrize("command", [
    "fix --dry-run --rule owned-tool-support",
    "fix --dry-run --rule workflow-script-checkout",
    "release --dry-run",
])
def test_native_dry_run_never_invokes_a_python_write(
    engine: str, command: str, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    args = command.split()
    monkeypatch.setenv("REPOMOD_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["repomod", *args])
    monkeypatch.setattr(cli, "_" + args[0], lambda _: pytest.fail("dry-run reached the Python write handler"))
    assert cli.main() == 2
    assert "require a supported native dry-run invocation" in capsys.readouterr().err


def test_installed_repomod_runs_native_substitute(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    marker = tmp_path / "ran-xsh"
    launcher = tmp_path / "xsh"
    launcher.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > "{marker}"\nexec "{xsh}" "$@"\n')
    launcher.chmod(0o755)
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    args = ["tools", "substitute", "ninja-build", "--json"]
    actual = run(["repomod", *args])
    expected = run_python(args)
    assert actual.returncode == expected.returncode == 0, actual.stderr
    assert json.loads(actual.stdout) == json.loads(expected.stdout)
    assert marker.read_text().splitlines()[:3] == [str(CLI), "tools", "substitute"]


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
        expected = run_oracle(catalog, args)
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
def test_workflow_checkout_lint_uses_python(
    engine: str | None, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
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
    monkeypatch.setattr(cli, "_run_xsh", lambda *args: pytest.fail("workflow-script-checkout reached XSH"))
    if engine is None:
        monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    else:
        monkeypatch.setenv("REPOMOD_ENGINE", engine)
    monkeypatch.setattr(sys, "argv", ["repomod", "lint", "--rule", "workflow-script-checkout", "--json"])

    assert cli.main() == 1
    captured = capsys.readouterr()
    assert captured.err == ""
    assert [(row["rule"], row["line"], row["fixable"]) for row in json.loads(captured.out)] == [
        ("workflow-script-checkout", 6, False),
    ]


def test_deps_diff_matches_inventory_oracle(
    xsh: str, tmp_path: Path, git_environment: None, capsys: pytest.CaptureFixture[str],
) -> None:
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
    for base, target in (("HEAD~1", "HEAD"), ("HEAD", "HEAD"), ("HEAD", None)):
        value = dependency_diff.diff_inventory(tmp_path, inventory, from_rev=base, to_rev=target)
        args = [*command, "--from", base, *(["--to", target] if target else [])]
        actual = run([*args, "--json"])
        assert actual.returncode == 0, actual.stderr
        assert json.loads(actual.stdout) == dependency_diff.diff_dict(value)
        actual = run(args)
        assert actual.returncode == 0, actual.stderr
        assert actual.stdout.splitlines() == dependency_diff.diff_text(value)
    invalid = run([*command, "--from", "missing"])
    assert invalid.returncode == 2
    assert invalid.stderr == "repomod: unknown revision: missing\n"

    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    graph = dependency_graph.build_graph(dependency_graph.load_inventory(inventory), load_catalog(catalog))
    why = [xsh, str(CLI), "deps", "why", "--root", str(tmp_path), "--catalog", str(catalog), "--repo", "tool"]
    for package in ("cargo:SAMPLE@2.0", "npm:sample", "sample@0"):
        query = dependency_graph.parse_query(package)
        result = dependency_graph.why(graph, query, repositories=["acme/tool"])
        actual = run([*why, package, "--json"])
        assert actual.returncode == int(not result.paths), actual.stderr
        assert json.loads(actual.stdout) == deps_cmd._why_dict(graph, result)
        actual = run([*why, package])
        deps_cmd._print_why(graph, result)
        assert actual.stdout == capsys.readouterr().out
    invalid = run([*why, "sample", "--max-paths", "0"])
    assert (invalid.returncode, invalid.stderr) == (2, "repomod: max-paths must be at least one\n")


@pytest.mark.parametrize("rule", ["repo-integrity", "repo-template", "owned-tool-support"])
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
    catalog = load_catalog(catalog_path)
    oracle = release_cmd.ReleaseTarget(
        repository=catalog.repositories[0], workflow=None, remote=RemoteRepository("acme/tool", "main", sha, False),
        tag=None, state="skipped", detail="pending",
    )
    gate = f"CI on {sha[:12]} is failed" if scenario == "red" else None
    monkeypatch.setattr(release_cmd, "_ci_gate_detail", lambda *_: gate)
    monkeypatch.setattr(release_cmd.github, "release_tag_exists", lambda *_: scenario == "released")
    monkeypatch.setattr(release_cmd, "_attach_run", lambda *_: False)
    monkeypatch.setattr(release_cmd.github, "dispatch_workflow", lambda *_: None)
    release_cmd._dispatch_target(catalog, oracle)
    if oracle.state == "dispatched":
        oracle.state = "planned"
    assert human.stdout.splitlines()[0] == release_cmd._label(oracle)
    assert (target["workflow"], target["tag"]) == (oracle.workflow, oracle.tag)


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
            expected = run_oracle(py_catalog, ["sync"])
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


def test_sync_unrecorded_archive_is_left_intact(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None,
) -> None:
    _, seed, url = make_remote(tmp_path)
    catalog = tmp_path / "catalog.toml"
    write_tool_catalog(catalog, tmp_path)
    source = catalog.read_bytes()
    checkout = tmp_path / "tool"
    git("clone", url, str(checkout))
    sha = git("rev-parse", "HEAD", cwd=seed)
    with metadata_server(monkeypatch, {"r0": github_repository(sha, archived=True)}):
        actual = run([xsh, str(CLI), "sync", "--catalog", str(catalog)])
    assert actual.returncode == 1
    assert "cannot record archival safely" in actual.stdout
    assert catalog.read_bytes() == source
    assert git("rev-parse", "HEAD", cwd=checkout) == sha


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
    expected = run_python(args)
    actual = run([xsh, str(CLI), *args])
    assert expected.returncode == actual.returncode == 0, (expected.stderr, actual.stderr)
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_offline_status_missing_visibility(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    args = ["status", "--offline", "--repo", "laputa-systems/python-build", "--json"]
    expected = run_python(args)
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode == 2
    assert actual.stdout == expected.stdout == ""
    assert actual.stderr == expected.stderr


@pytest.mark.parametrize(("operation", "name"), [
    ("substitute", "ninja-build"), ("substitute", "https://github.com/astral-sh/uv/"),
    ("substitute", "no-owned-substitute-fixture"), ("which", "no-owned-command-fixture"),
])
def test_tools_lookup(xsh: str, operation: str, name: str) -> None:
    args = ["tools", operation, name, "--json"]
    expected = run_python(args)
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode, actual.stderr
    assert actual.stderr == expected.stderr
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_tools_static_coverage(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    args = ["tools", "coverage", "--json"]
    expected = run_python(args)
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode
    assert actual.stderr == expected.stderr
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_owned_tool_missing_checkout(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    repomod = shutil.which("repomod")
    assert repomod is not None
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    monkeypatch.setenv("PATH", str(tmp_path))
    args = ["tools", "which", "agentctl", "--json"]
    expected = run_python(args, executable=repomod)
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode == 1
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_owned_tool_install_record(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    repomod = shutil.which("repomod")
    assert repomod is not None
    executables = tmp_path / ".cargo" / "bin"
    executables.mkdir(parents=True)
    program = executables / "kache"
    program.write_bytes(b"fixture executable")
    program.chmod(0o755)
    digest = sha256(program.read_bytes()).hexdigest()
    (executables / ".kache-release").write_text(f"release-{'a' * 40}\n{digest}  kache\n")
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path / "workspace"))
    monkeypatch.setenv("PATH", str(executables))
    args = ["tools", "which", "kache", "--json"]
    expected = run_python(args, executable=repomod)
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode == 1
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


@pytest.mark.parametrize("variant", ["unchanged", "drift", "write", "older"])
def test_python_pins(
    xsh: str, variant: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str],
) -> None:
    policy = tmp_path / "policy"
    policy.mkdir()
    target = policy / "python-tools.toml"
    source = '[tools]\nuv = "1.2"\nruff = "1.2"\nty = "1.2"\n'
    target.write_text(source)
    scratch = tmp_path / "scratch"
    scratch.mkdir()
    monkeypatch.setenv("TMPDIR", str(scratch))
    versions = {"uv": {"unchanged": "1.2", "older": "1.1"}.get(variant, "1.10"), "ruff": "1.2", "ty": "1.2"}
    monkeypatch.setattr(pins, "_targets", lambda: {"python": target})
    monkeypatch.setattr(python_standard, "_latest_version", versions.__getitem__)

    class Releases(BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            name = self.path.split("/")[2]
            payload = json.dumps({"info": {"name": name, "version": versions[name]}}).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    check = variant != "write"
    expected_code = pins._pins(argparse.Namespace(operation="refresh", only="python", check=check))
    expected = capsys.readouterr()
    expected_source = target.read_text()
    target.write_text(source)

    with ThreadingHTTPServer(("127.0.0.1", 0), Releases) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            monkeypatch.setenv("REPOMOD_PYPI_ORIGIN", f"http://127.0.0.1:{server.server_port}")
            args = ["pins", "refresh", "--only", "python", "--catalog", str(tmp_path / "catalog.toml")]
            actual = run([xsh, str(CLI), *args, *(["--check"] if check else [])])
        finally:
            server.shutdown()
            thread.join()

    assert actual.returncode == expected_code, actual.stderr
    assert (actual.stdout, actual.stderr) == (expected.out, expected.err)
    assert target.read_text() == expected_source
