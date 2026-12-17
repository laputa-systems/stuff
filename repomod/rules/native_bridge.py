"""Python adapters for rules that run in XSH, the bridge of the Python retirement campaign.

A rule moves to XSH by adding it to xsh/repomod/rule.xsh and replacing its Python definition with
`native_rule(...)`. The adapter keeps the Python Rule shape, so the Python lint and fix flows keep
working, but its check, fix and validate run `xsh xsh/repomod/cli.xsh rule ...` and read the JSON.
Parity goldens under tests/parity are recorded from the Python definition before the switch;
tests/parity/record.py refuses an adapter.
"""

from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

from repomod import paths, xsh_runtime
from repomod.types import Finding, FixPlan, OpenPullRequest, Repository, Rule, TagPredicate

_NATIVE = "__repomod_native_rule__"


def title_findings(
    observed: Mapping[str, tuple[list[OpenPullRequest], str | None]],
) -> dict[str, list[Finding]]:
    batch = {
        "rows": {
            name: [
                {"number": pr.number, "title": pr.title, "url": pr.url, "draft": pr.draft} for pr in requests
            ]
            for name, (requests, _) in observed.items()
        },
        "errors": {name: error for name, (_, error) in observed.items() if error is not None},
    }
    response = _batch("titles", batch)
    return {name: [Finding(**row) for row in rows] for name, rows in response.items()}


def _batch(command: str, batch: object) -> Any:
    result = subprocess.run(
        [xsh_runtime.executable(), paths.ROOT / "xsh" / "repomod" / "cli.xsh", "rule", command],
        input=json.dumps(batch), capture_output=True, text=True, check=False,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"xsh exited {result.returncode}")
    return json.loads(result.stdout)


def action_files(root: Path, repository: Repository, *, lint: bool) -> tuple[list[Path], list[Finding]]:
    result = _batch("workflows", {
        "operation": "lint" if lint else "files", "checkout": str(root),
        "repository": str(repository.id), "fork": "fork" in repository.tags, "changed": [],
    })
    return [root / path for path in result["paths"]], [Finding(**item) for item in result["problems"]]


def validate_workflows(root: Path, repository: Repository, changed: tuple[str, ...]) -> list[str]:
    return list(_batch("workflows", {
        "operation": "validate", "checkout": str(root), "repository": str(repository.id),
        "fork": "fork" in repository.tags, "changed": changed,
    }))


def _call(command: str, rule: str, root: Path, repository: Repository, *options: str) -> Any:
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        raise RuntimeError(f"native rule {rule}: {error}") from error
    arguments = [
        str(executable),
        str(paths.ROOT / "xsh" / "repomod" / "cli.xsh"),
        "rule",
        command,
        "--rule",
        rule,
        "--repository",
        str(repository.id),
        "--checkout",
        str(root),
    ]
    for tag in repository.tags:
        arguments += ["--tag", tag]
    if command in {"check", "plan"} and repository.private:
        arguments.append("--private")
    if command == "check":
        for ignored in sorted(repository.ignored_rules):
            arguments += ["--ignore", ignored]
    result = subprocess.run(
        [*arguments, *options], capture_output=True, text=True, check=False,
        env={**os.environ, "REPOMOD_CATALOG": str(paths.CATALOG)},
    )
    if result.returncode != 0:
        detail = result.stderr.strip() or f"xsh exited {result.returncode}"
        raise RuntimeError(f"native rule {rule}: {detail}")
    return json.loads(result.stdout)


def _mark[T: Callable[..., Any]](function: T) -> T:
    setattr(function, _NATIVE, True)
    return function


def native_rule(
    rule_id: str,
    description: str,
    applies_to: TagPredicate,
    *,
    fixer: bool = False,
    commit_message: str | None = None,
    allowed_paths: tuple[str, ...] = (),
    validator: bool = False,
) -> Rule:
    """A Rule whose check, fix and validate run the XSH rule with the same id."""

    @_mark
    def check(root: Path, repository: Repository) -> list[Finding]:
        return [Finding(**row) for row in _call("check", rule_id, root, repository)]

    @_mark
    def fix(root: Path, repository: Repository) -> FixPlan:
        return {str(path): str(text) for path, text in _call("plan", rule_id, root, repository).items()}

    @_mark
    def validate(root: Path, repository: Repository, changed: tuple[str, ...]) -> list[str]:
        options = [option for path in changed for option in ("--changed", path)]
        return [str(row) for row in _call("validate", rule_id, root, repository, *options)]

    return Rule(
        rule_id,
        description,
        applies_to,
        check,
        fix if fixer else None,
        commit_message,
        allowed_paths,
        validate if validator else None,
    )


def is_native(rule: Rule) -> bool:
    """Whether the rule's check runs in XSH."""
    return bool(getattr(rule.check, _NATIVE, False))
