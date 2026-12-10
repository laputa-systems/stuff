from __future__ import annotations

import argparse
import json
import shutil
import subprocess
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from typing import override

import pytest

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
