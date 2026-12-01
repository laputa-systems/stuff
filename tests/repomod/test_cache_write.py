from __future__ import annotations

from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository

_RULE = "cache-read-without-write"
_FILE = ".github/workflows/ci.yml"
_BUILD = "      - uses: docker/build-push-action@pin\n        with:\n"
_RESTORE = "      - uses: actions/cache/restore@v4\n        with:\n          path: cache\n          key: k\n"
_SAVE = "      - uses: actions/cache/save@v4\n        with:\n          path: cache\n          key: k\n"


def _findings(root: Path, jobs: str) -> list[Finding]:
    workflow = root / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True, exist_ok=True)
    workflow.write_text("on: pull_request\njobs:\n" + jobs, encoding="utf-8")
    rule = next(rule for rule in rules() if rule.id == _RULE)
    return rule.check(root, Repository(RepoId("owner", "repo"), ("tool", "rust")))


def _job(name: str, steps: str) -> str:
    return f"  {name}:\n    runs-on: ubuntu-26.04\n    steps:\n{steps}"


def test_buildx_read_without_a_cache_to_is_reported(tmp_path: Path) -> None:
    steps = _BUILD + "          cache-from: type=gha,scope=app\n"
    findings = _findings(tmp_path, _job("build", steps))

    assert [(item.rule, item.file, item.severity) for item in findings] == [(_RULE, _FILE, "warning")]
    assert "job 'build'" in findings[0].message
    assert "type=gha,scope=app" in findings[0].message


def test_actions_cache_restore_without_a_save_is_reported(tmp_path: Path) -> None:
    findings = _findings(tmp_path, _job("test", _RESTORE))

    assert [(item.rule, item.file, item.severity) for item in findings] == [(_RULE, _FILE, "warning")]
    assert "job 'test'" in findings[0].message
    assert "actions/cache/save" in findings[0].message


def test_matched_scopes_and_steps_pass(tmp_path: Path) -> None:
    steps = (
        _BUILD
        + "          cache-from: type=gha,scope=app\n"
        + "          cache-to: type=gha,mode=max,scope=app\n"
        + _RESTORE
        + _SAVE
    )
    assert _findings(tmp_path, _job("build", steps)) == []


@pytest.mark.parametrize(
    ("cache_from", "cache_to"),
    [
        ("type=gha", "type=gha,mode=max"),
        ("type=registry,ref=owner/app:cache", "type=registry,mode=max,ref=owner/app:cache"),
        ("type=local,src=/tmp/cache", "type=local,mode=max,dest=/tmp/cache"),
    ],
)
def test_matching_is_by_backend_identity(tmp_path: Path, cache_from: str, cache_to: str) -> None:
    steps = _BUILD + f"          cache-from: {cache_from}\n          cache-to: {cache_to}\n"
    assert _findings(tmp_path, _job("build", steps)) == []


def test_a_different_cache_scope_is_not_a_write(tmp_path: Path) -> None:
    steps = (
        _BUILD
        + "          cache-from: type=gha,scope=app\n"
        + "          cache-to: type=gha,mode=max,scope=other\n"
    )
    findings = _findings(tmp_path, _job("build", steps))

    assert len(findings) == 1
    assert "scope=app" in findings[0].message


def test_a_write_in_another_job_does_not_count(tmp_path: Path) -> None:
    read = _BUILD + "          cache-from: type=gha,scope=app\n" + _RESTORE
    write = _BUILD + "          cache-to: type=gha,mode=max,scope=app\n" + _SAVE
    findings = _findings(tmp_path, _job("read", read) + _job("write", write))

    assert len(findings) == 2
    assert all("job 'read'" in item.message for item in findings)


def test_buildx_command_lines_are_checked(tmp_path: Path) -> None:
    paired = (
        "      - run: docker buildx build --cache-from type=gha,scope=app "
        "--cache-to type=gha,mode=max,scope=app .\n"
    )
    assert _findings(tmp_path, _job("build", paired)) == []

    unpaired = "      - run: docker buildx build --cache-from \"type=gha,scope=app\" .\n"
    findings = _findings(tmp_path, _job("build", unpaired))
    assert len(findings) == 1
    assert "type=gha,scope=app" in findings[0].message


def test_steps_without_cache_inputs_are_ignored(tmp_path: Path) -> None:
    steps = "      - uses: actions/checkout@pin\n      - run: cargo test\n"
    assert _findings(tmp_path, _job("test", steps)) == []
