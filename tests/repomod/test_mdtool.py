from __future__ import annotations

import json
import stat
from pathlib import Path, PurePosixPath

import pytest

from repomod.policy import PolicyError, is_mdtool_code_ignore, validate_ignored_rules
from repomod.rules import rules
from repomod.rules.workspace import is_workspace_excluded, workspace_excluded
from repomod.types import RepoId, Repository


def test_workspace_excluded_dirs_skip_vendored_forks(tmp_path: Path) -> None:
    (tmp_path / "Cargo.toml").write_text(
        '[workspace]\nexclude = ["crates/laputa-h2-futures-lite"]\n', encoding="utf-8"
    )

    prefixes = workspace_excluded(tmp_path)

    assert is_workspace_excluded(prefixes, PurePosixPath("crates/laputa-h2-futures-lite/README.md"))
    assert not is_workspace_excluded(prefixes, PurePosixPath("crates/h12tiny-core/README.md"))
    assert not is_workspace_excluded(prefixes, PurePosixPath("README.md"))
    assert workspace_excluded(tmp_path / "missing") == frozenset()


def test_per_code_ignore_drops_only_that_code(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    records = [
        {"code": code, "severity": "warn", "file": "README.md", "line": 1, "col": 1,
         "message": "finding", "target": "x"}
        for code in ("R005", "L001")
    ]
    executable = tmp_path / ".local" / "bin" / "mdtool"
    executable.parent.mkdir(parents=True)
    output = "\n".join(json.dumps(record) for record in records)
    executable.write_text(f"#!/bin/sh\ncat <<'EOF'\n{output}\nEOF\n", encoding="utf-8")
    executable.chmod(executable.stat().st_mode | stat.S_IXUSR)
    monkeypatch.setenv("HOME", str(tmp_path))
    repository = Repository(RepoId("acme", "demo"), (), ignored_rules=frozenset({"mdtool:R005"}))

    check = next(rule.check for rule in rules() if rule.id == "mdtool")
    findings = check(tmp_path, repository)

    assert [finding.message for finding in findings] == ["line 1:1: L001 finding: x"]


def test_only_well_formed_mdtool_code_ignores_validate() -> None:
    assert is_mdtool_code_ignore("mdtool:R005")
    assert not is_mdtool_code_ignore("mdtool:r5")
    assert not is_mdtool_code_ignore("mdtool")
    with pytest.raises(PolicyError):
        validate_ignored_rules((Repository(RepoId("acme", "demo"), (), ignored_rules=frozenset({"mdtool:nope"})),))
