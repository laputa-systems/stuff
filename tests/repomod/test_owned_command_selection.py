from __future__ import annotations

import json
from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.rules.tools_lock import _load_policy
from repomod.types import Finding, RepoId, Repository

_SHA = "a" * 40
_WORKFLOW = "on: pull_request\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n"
_SETUP = (
    f"      - uses: laputa-systems/buildlib/setup@{_SHA}\n"
    "        with:\n"
    "          tools: git llvm cpython\n"
    "          lock: .github/tools.lock.json\n"
)
_COMMANDS = "      - run: |\n          git rev-parse HEAD\n          clang --version\n          python3 -V\n"


def _findings(root: Path, steps: str, *, lock: bool = False) -> list[Finding]:
    path = root / ".github" / "workflows" / "ci.yml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(_WORKFLOW + steps, encoding="utf-8")
    if lock:
        approved = _load_policy()
        document = {"schema": 1, "tools": {tool: approved[tool] for tool in ("git", "llvm", "cpython")}}
        (root / ".github" / "tools.lock.json").write_text(json.dumps(document), encoding="utf-8")
    rule = next(rule for rule in rules() if rule.id == "owned-command-selection")
    return rule.check(root, Repository(RepoId("owner", "repo"), ("tool",)))


def test_pinned_buildlib_setup_must_precede_owned_command(tmp_path: Path) -> None:
    assert _findings(tmp_path, _SETUP + _COMMANDS, lock=True) == []
    findings = _findings(tmp_path, _COMMANDS + _SETUP)
    assert [finding.message.split()[3] for finding in findings] == ["clang", "git", "python3"]
    assert all(finding.severity == "warning" for finding in findings)


@pytest.mark.parametrize("setup", [
    _SETUP.replace(_SHA, "main"),
    _SETUP.replace("        with:", "        if: false\n        with:"),
    _SETUP.replace(".github/tools.lock.json", "../tools.lock.json"),
])
def test_only_unconditional_pinned_setup_with_repo_lock_counts(tmp_path: Path, setup: str) -> None:
    assert len(_findings(tmp_path, setup + _COMMANDS, lock=True)) == 3


def test_ignores_local_paths_and_printed_words(tmp_path: Path) -> None:
    steps = "      - run: |\n          echo 'git status'\n          ./git --help\n          command -v git\n"
    assert _findings(tmp_path, steps) == []


def test_meson_and_ninja_are_selected_by_the_gluon_pin(tmp_path: Path) -> None:
    steps = "      - run: |\n          meson setup build\n          ninja -C build\n"
    setup = _SETUP.replace("tools: git llvm cpython", "tools: gluon")
    path = tmp_path / ".github" / "tools.lock.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"schema": 1, "tools": {"gluon": _load_policy()["gluon"]}}), encoding="utf-8")

    assert _findings(tmp_path, setup + steps) == []
    findings = _findings(tmp_path, steps + setup)
    assert [finding.message for finding in findings] == [
        "job 'verify' runs meson before buildlib/setup selects the approved release from laputa-systems/gluon",
        "job 'verify' runs ninja before buildlib/setup selects the approved release from laputa-systems/gluon",
    ]


def test_host_launchers_from_usr_are_not_hosted_runner_commands(tmp_path: Path) -> None:
    steps = "      - run: |\n          sh -c true\n          bash -c true\n          docker version\n"

    assert _findings(tmp_path, steps) == []


def test_setup_with_a_different_release_still_reports_the_command(tmp_path: Path) -> None:
    assert _findings(tmp_path, _SETUP + _COMMANDS, lock=True) == []
    lock = tmp_path / ".github" / "tools.lock.json"
    document = json.loads(lock.read_text(encoding="utf-8"))
    document["tools"]["git"]["tag"] = "release-other"
    lock.write_text(json.dumps(document), encoding="utf-8")
    findings = _findings(tmp_path, _SETUP + _COMMANDS)
    assert len(findings) == 1
    assert "runs git before buildlib/setup selects the approved release" in findings[0].message
