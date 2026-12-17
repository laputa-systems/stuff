from __future__ import annotations

from collections.abc import Callable
from pathlib import Path

from ruamel.yaml import YAML

from repomod.rules import rules
from repomod.rules.actions import ACTION_LOCK_PATH
from repomod.types import FixPlan, Repository


def workflow_fixer(rule_id: str) -> Callable[[Path, Repository], FixPlan]:
    fix = next(rule for rule in rules() if rule.id == rule_id).fix
    assert fix is not None
    return fix


def write_action_lock(root: Path, workflows: dict[str, dict[str, str]]) -> None:
    path = root / ACTION_LOCK_PATH
    path.parent.mkdir(parents=True, exist_ok=True)
    document = {
        "version": "v0.0.3",
        "workflows": {workflow: sorted(entries) for workflow, entries in sorted(workflows.items())},
        "dependencies": {
            key: {"commit": f"sha1-{sha}"}
            for entries in workflows.values()
            for key, sha in sorted(entries.items())
        },
    }
    YAML(typ="safe").dump(document, path)
