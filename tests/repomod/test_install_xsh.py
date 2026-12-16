import importlib.util
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("install_xsh", ROOT / "scripts/install-xsh.py")
assert spec
assert spec.loader
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def test_installs_the_pinned_runtime_on_github_path(tmp_path, monkeypatch, capsys):
    pinned = tmp_path / "pinned-xsh"
    pinned.write_bytes(b"#!/bin/sh\nexit 0\n")
    github_path = tmp_path / "github-path"
    github_path.write_text("")
    destination = tmp_path / "installed"
    monkeypatch.setattr(module.xsh_runtime, "executable", lambda: pinned)
    monkeypatch.setenv("GITHUB_PATH", str(github_path))
    monkeypatch.setattr(sys, "argv", ["install-xsh.py", str(destination)])

    module.main()

    executable = destination / "xsh"
    assert executable.read_bytes() == pinned.read_bytes()
    assert executable.stat().st_mode & 0o777 == 0o755
    assert [entry.name for entry in destination.iterdir()] == ["xsh"]
    assert github_path.read_text().splitlines() == [str(destination.absolute())]
    assert f"installed XSH release into {destination.absolute()}" in capsys.readouterr().err


def test_requires_one_destination(monkeypatch):
    monkeypatch.setattr(sys, "argv", ["install-xsh.py"])
    with pytest.raises(SystemExit, match=r"usage: install-xsh\.py DESTINATION"):
        module.main()
