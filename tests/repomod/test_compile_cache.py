from __future__ import annotations

from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository

_RESTORE = "      - uses: laputa-systems/buildlib/kache-restore@pin\n"
_SAVE = "      - uses: laputa-systems/buildlib/kache-save@pin\n"


def _findings(root: Path, steps: str, *, makefile: str = "") -> list[Finding]:
    (root / "Cargo.toml").touch()
    (root / "Makefile").write_text(makefile, encoding="utf-8")
    workflow = root / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True, exist_ok=True)
    workflow.write_text(
        "on: pull_request\njobs:\n  compile:\n    runs-on: ubuntu-26.04\n    steps:\n" + steps,
        encoding="utf-8",
    )
    rule = next(rule for rule in rules() if rule.id == "compile-cache")
    return rule.check(root, Repository(RepoId("owner", "repo"), ("tool", "rust")))


def test_compile_cache_accepts_restore_before_and_save_after_all_builds(tmp_path: Path) -> None:
    steps = _RESTORE + "      - run: cargo +nightly test\n      - run: make build\n" + _SAVE
    assert _findings(tmp_path, steps, makefile="build:\n\tcargo build\n") == []


@pytest.mark.parametrize("save", ["", _SAVE + "        if: ${{ false }}\n"])
def test_compile_cache_reports_a_make_build_without_an_unconditional_save(tmp_path: Path, save: str) -> None:
    steps = _RESTORE + "      - run: make test\n" + save
    findings = _findings(tmp_path, steps, makefile="test: build\nbuild:\n\t$(CARGO) build\n")
    assert [(item.file, item.severity) for item in findings] == [(".github/workflows/ci.yml", "warning")]
    assert "job 'compile'" in findings[0].message


def test_compile_cache_reports_an_early_build_and_ignores_non_compiling_commands(tmp_path: Path) -> None:
    assert _findings(tmp_path, "      - run: cargo fmt --check\n      - run: cargo fetch\n") == []
    findings = _findings(tmp_path, "      - run: cargo build\n" + _RESTORE + _SAVE)
    assert len(findings) == 1
