from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
from collections.abc import Generator
from contextlib import contextmanager
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from typing import override

import pytest
from git_helpers import git, make_remote

from repomod import paths
from repomod.cmd import pins
from repomod.rules import python_standard

CLI = paths.ROOT / "xsh" / "repomod" / "cli.xsh"


@pytest.fixture
def xsh() -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    return executable


def run(command: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=paths.ROOT, capture_output=True, text=True, timeout=30, check=False)


def run_oracle(catalog: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return run([
        sys.executable, "-c",
        "import sys; from pathlib import Path; from repomod import paths, cli, ghapi, github\n"
        "paths.CATALOG = Path(sys.argv.pop(1))\n"
        "with github.request_client(ghapi.Client(ghapi.HttpTransport.from_environment())):\n"
        "    raise SystemExit(cli.main())",
        str(catalog), *args,
    ])


@contextmanager
def metadata_server(monkeypatch: pytest.MonkeyPatch, document: dict[str, object]) -> Generator[None]:
    class Metadata(BaseHTTPRequestHandler):
        def do_POST(self) -> None:
            self.rfile.read(int(self.headers["Content-Length"]))
            payload = json.dumps({"data": document}).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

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
            yield
        finally:
            server.shutdown()
            thread.join()


def github_repository(sha: str, *, archived: bool = False) -> dict[str, object]:
    return {
        "isArchived": archived,
        "isPrivate": False,
        "defaultBranchRef": {"name": "main", "target": {"oid": sha}},
        "parent": None,
    }


@pytest.mark.parametrize("checkout", ["empty", "missing", "dirty", "invalid", "archived"])
def test_sync_dry_run(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, checkout: str,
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
    with metadata_server(monkeypatch, {"r0": github_repository("f" * 40, archived=checkout == "archived")}):
        args = ["sync", "--dry-run"]
        expected = run_oracle(catalog, args)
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


@pytest.mark.parametrize(("variant", "code"), [("missing", 1), ("healthy", 0), ("excluded", 0), ("operational", 2)])
def test_lint_native_rules(
    xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, variant: str, code: int,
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


@pytest.mark.parametrize(("operation", "name"), [
    ("substitute", "ninja-build"), ("substitute", "https://github.com/astral-sh/uv/"),
    ("substitute", "no-owned-substitute-fixture"), ("which", "no-owned-command-fixture"),
])
def test_tools_lookup(xsh: str, operation: str, name: str) -> None:
    args = ["tools", operation, name, "--json"]
    expected = run(["repomod", *args])
    actual = run([xsh, str(CLI), *args])
    assert actual.returncode == expected.returncode, actual.stderr
    assert actual.stderr == expected.stderr
    assert json.loads(actual.stdout) == json.loads(expected.stdout)


def test_tools_static_coverage(xsh: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    args = ["tools", "coverage", "--json"]
    expected = run(["repomod", *args])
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
    expected = run([repomod, *args])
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
    expected = run([repomod, *args])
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
