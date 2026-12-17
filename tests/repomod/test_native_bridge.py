from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import cast

import pytest

from repomod import paths, xsh_runtime
from repomod.rules import rules
from repomod.rules.native_bridge import _call, is_native
from repomod.types import RepoId, Repository


def native_registry() -> list[dict[str, object]]:
    script = paths.ROOT / "xsh" / "repomod" / "cli.xsh"
    result = subprocess.run(
        [xsh_runtime.executable(), script, "rule", "list"], capture_output=True, text=True, check=True
    )
    return cast("list[dict[str, object]]", json.loads(result.stdout))


def test_python_adapters_match_the_native_registry() -> None:
    adapters = {rule.id: rule for rule in rules() if is_native(rule)}
    registry = {str(row["id"]): row for row in native_registry()}
    assert set(adapters) == set(registry)
    for rule_id, rule in adapters.items():
        row = registry[rule_id]
        assert rule.description == row["description"]
        assert sorted(rule.applies_to.all_of) == row["all_of"]
        assert sorted(rule.applies_to.any_of) == row["any_of"]
        assert (rule.fix is not None) == row["fixer"]
        assert (rule.validate is not None) == row["validator"]
        assert rule.commit_message == row["commit_message"]
        assert list(rule.allowed_paths) == row["allowed_paths"]


def test_an_adapter_returns_the_native_findings(tmp_path: Path) -> None:
    rule = next(rule for rule in rules() if rule.id == "repo-template")
    (tmp_path / "README.md").write_text("# Library\n", encoding="utf-8")
    findings = rule.check(tmp_path, Repository(RepoId("acme", "lib"), ("library",)))
    assert [(finding.repository, finding.message) for finding in findings] == [
        ("acme/lib", "add project metadata or an understandable build entry point"),
        ("acme/lib", "document package metadata and public API"),
    ]


def test_archive_check_respects_repository_visibility(tmp_path: Path) -> None:
    workflow = tmp_path / ".github/workflows/release.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text("run: gh release create v1 demo.zip\n")
    repo = RepoId("acme", "demo")
    check = next(rule.check for rule in rules() if rule.id == "release-archive-format")
    assert check(tmp_path, Repository(repo, ()))
    assert not check(tmp_path, Repository(repo, (), private=True))


def test_a_native_failure_is_raised_with_the_rule_and_its_reason() -> None:
    repository = Repository(RepoId("acme", "x"), ())
    with pytest.raises(RuntimeError, match="native rule repo-integrity: repomod: rule repo-integrity has no fixer"):
        _call("plan", "repo-integrity", Path("/nonexistent"), repository)
