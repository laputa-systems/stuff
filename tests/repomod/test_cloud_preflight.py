from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/cloud-preflight.py"


def git(root: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(root), *args], check=True, capture_output=True, text=True).stdout.strip()


@pytest.fixture
def checkout(tmp_path: Path) -> tuple[Path, str]:
    root = tmp_path / "usr"
    root.mkdir()
    git(root, "init", "-q")
    git(root, "config", "user.name", "Fixture")
    git(root, "config", "user.email", "fixture@example.invalid")
    for name in ("orchestrate", "todo"):
        path = root / f"dotfiles/base/.agents/skills/{name}/SKILL.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f"# {name}\n", encoding="utf-8")
    (root / "TODO.md").write_text("Prefix: ABC\nNext: 1\n", encoding="utf-8")
    git(root, "add", ".")
    git(root, "commit", "-qm", "fixture")
    return root, git(root, "rev-parse", "HEAD")


def invoke(root: Path, revision: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run([sys.executable, "-B", str(SCRIPT), "--usr", str(root), "--usr-rev", revision,
                           *args], capture_output=True, text=True, check=False)


def test_selected_printed_and_offline_receipt(
    checkout: tuple[Path, str], monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("PRIVATE_FIXTURE", "do-not-print-this-value")
    root, revision = checkout
    args = ("--skill", "orchestrate", "--skill", "todo", "--print-skills", "--require-bin", "no-such-cloud-tool")
    one = invoke(root, revision, *args)
    two = invoke(root, revision, *args)
    assert one.returncode == two.returncode == 0
    assert one.stdout == two.stdout
    receipt = json.loads(one.stdout)
    assert receipt["usr"]["sha"] == revision
    assert [skill["name"] for skill in receipt["skills"]] == ["orchestrate", "todo"]
    assert all(skill["selected"] and skill["printed"] and not skill["applied_by_preflight"]
               for skill in receipt["skills"])
    assert receipt["skills"][0]["instructions"] == "# orchestrate\n"
    assert receipt["binaries"][0]["status"] == "missing"
    assert receipt["executed_commands"] == []
    assert "PATH=" not in one.stdout
    assert "do-not-print-this-value" not in one.stdout


@pytest.mark.parametrize("name", ["../todo", "todo/../todo", "missing", ".", "-bad"])
def test_refuses_unknown_or_escaped_skill(checkout: tuple[Path, str], name: str) -> None:
    root, revision = checkout
    result = invoke(root, revision, f"--skill={name}")
    assert result.returncode != 0
    assert not result.stdout


def test_refuses_wrong_revision_and_modified_or_symlinked_skill(checkout: tuple[Path, str]) -> None:
    root, revision = checkout
    assert invoke(root, "0" * 40, "--skill", "todo").returncode == 2
    assert invoke(root, "HEAD", "--skill", "todo").returncode == 2
    path = root / "dotfiles/base/.agents/skills/todo/SKILL.md"
    path.write_text("changed", encoding="utf-8")
    assert invoke(root, revision, "--skill", "todo").returncode == 2
    path.unlink()
    path.symlink_to(root / "TODO.md")
    assert invoke(root, revision, "--skill", "todo").returncode == 2
    assert invoke(root / "dotfiles", revision, "--skill", "todo").returncode == 2


def test_locked_asset_states(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    spec = importlib.util.spec_from_file_location("cloud_preflight", SCRIPT)
    assert spec is not None
    assert spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    (tmp_path / ".github").mkdir()
    archive = tmp_path / "archive"
    archive.write_bytes(b"fixture")
    digest = hashlib.sha256(b"fixture").hexdigest()
    pin = {"name": "x.tar.xz", "size": 7, "sha256": digest}
    (tmp_path / ".github/tools.lock.json").write_text(json.dumps({"schema": 1, "tools": {
        "x": {"tag": "pin", "assets": {"x86_64-unknown-linux-musl": pin}},
    }}), encoding="utf-8")
    git(tmp_path, "init", "-q")
    git(tmp_path, "config", "user.name", "Fixture")
    git(tmp_path, "config", "user.email", "fixture@example.invalid")
    git(tmp_path, "add", ".github/tools.lock.json")
    git(tmp_path, "commit", "-qm", "lock")
    monkeypatch.setattr(module, "ROOT", tmp_path)
    target = "x86_64-unknown-linux-musl"
    assert module.locked_assets(["x"], [], target)[0]["status"] == "unverified"
    assert module.locked_assets(["x"], [f"x={archive}"], target)[0]["status"] == "verified"
    archive.write_bytes(b"changed")
    assert module.locked_assets(["x"], [f"x={archive}"], target)[0]["status"] == "unverified"
    archive.unlink()
    assert module.locked_assets(["x"], [f"x={archive}"], target)[0]["status"] == "missing"
    with pytest.raises(module.PreflightError):
        module.locked_assets(["x"], [f"other={archive}"], target)
    (tmp_path / ".github/tools.lock.json").write_text("{}", encoding="utf-8")
    with pytest.raises(module.PreflightError, match="differs"):
        module.locked_assets(["x"], [], target)




def test_help_is_offline_and_explains_scope() -> None:
    bare = subprocess.run([sys.executable, "-B", str(SCRIPT)], capture_output=True, text=True, check=False)
    help_result = subprocess.run([sys.executable, "-B", str(SCRIPT), "--help"],
                                 capture_output=True, text=True, check=False)
    assert bare.returncode == help_result.returncode == 0
    assert bare.stdout == help_result.stdout
    assert "--usr-rev" in bare.stdout
    assert "Ctrl-C" in bare.stdout
    assert "Maintained by Joshua Li" in bare.stdout


def test_interrupt_reports_signal_and_no_receipt(tmp_path: Path) -> None:
    import signal
    import time

    # Replace only the test process's git lookup with a blocking child, then signal the real entry point.
    fake_git = tmp_path / "git"
    marker = tmp_path / "ready"
    fake_git.write_text(f'#!/bin/sh\nprintf "%s" "$$" > "{marker}"\nexec /bin/sleep 60\n', encoding="utf-8")
    fake_git.chmod(0o755)
    wrapper = (
        "import os,runpy,sys; os.defpath=sys.argv[1]; sys.argv=[sys.argv[2], '--usr', sys.argv[1], "
        "'--usr-rev', '0'*40, '--skill', 'todo']; runpy.run_path(sys.argv[0], run_name='__main__')"
    )
    process = subprocess.Popen([sys.executable, "-B", "-c", wrapper, str(tmp_path), str(SCRIPT)],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        deadline = time.monotonic() + 5
        while not marker.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.01)
        assert marker.exists()
        child = int(marker.read_text())
        process.send_signal(signal.SIGINT)
        stdout, stderr = process.communicate(timeout=5)
        assert process.returncode == -signal.SIGINT
        assert stdout == ""
        assert "interrupted" in stderr
        with pytest.raises(ProcessLookupError):
            os.kill(child, 0)
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
