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


def test_compile_cache_fixer_pins_actions_and_tools_and_preserves_order(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    import json

    from repomod.rules import compile_cache
    from repomod.rules.actions import Pin

    sha = "b" * 40
    pin = Pin("v0", "v0.5.0", sha)
    pins = {
        "kache": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache"},
        "kache-engine": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache-engine"},
    }
    monkeypatch.setattr(compile_cache, "load_pins", lambda: {"laputa-systems/buildlib": pin})
    monkeypatch.setattr(compile_cache, "_approved_tools", lambda: pins)
    checkout = "      - uses: actions/checkout@pin\n"
    cargo = "      - run: cargo test --locked\n"
    path = ".github/workflows/ci.yml"
    assert _findings(tmp_path, checkout + cargo)[0].fixable
    rule = next(rule for rule in rules() if rule.id == "compile-cache")
    assert rule.fix is not None
    repo = Repository(RepoId("owner", "repo"), ("tool", "rust"))
    plan = rule.fix(tmp_path, repo)

    lock = ".github/tools.lock.json"
    assert set(plan) == {path, lock}
    assert json.loads(plan[lock]) == {"schema": 1, "tools": pins}
    assert plan[path].index(checkout) < plan[path].index(f"setup@{sha}")
    assert plan[path].index(f"kache-restore@{sha}") < plan[path].index(cargo)
    assert plan[path].index(cargo) < plan[path].index(f"kache-save@{sha}")
    for action in ("setup", "kache-restore", "kache-save"):
        assert f"buildlib/{action}@{sha} # v0.5.0" in plan[path]
    assert "steps.repomod-kache.outputs.key" in plan[path]
    for filename, content in plan.items():
        (tmp_path / filename).write_text(content, encoding="utf-8")
    assert rule.check(tmp_path, repo) == []
    assert rule.fix(tmp_path, repo) == {}
    assert rule.fix(tmp_path, Repository(RepoId("joshuarli", "ctrs"), ("tool", "rust"))) == {}

    make = "      - run: make test\n"
    assert _findings(tmp_path, checkout + make, makefile="test:\n\tcargo test --locked\n")[0].fixable
    make_plan = rule.fix(tmp_path, repo)[path]
    assert make_plan.index(f"kache-restore@{sha}") < make_plan.index(make)

    cross_target = "      - run: cargo test --target x86_64-unknown-linux-musl\n"
    assert not _findings(tmp_path, checkout + cross_target)[0].fixable
    assert rule.fix(tmp_path, repo) == {}
