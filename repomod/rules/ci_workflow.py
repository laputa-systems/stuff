from __future__ import annotations

import re
import shlex
from pathlib import Path
from typing import Any

from repomod.git import run_git

_MAKE_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z_0-9]*=(?:[A-Za-z0-9_./:$-]|\$\{\{ *[A-Za-z0-9_.]+ *\}\})*")


def _make_command(command: str, targets: frozenset[str]) -> bool:
    if "\n" in command.strip():
        return False
    try:
        tokens = shlex.split(command)
    except ValueError:
        return False
    if len(tokens) < 2 or tokens[0] != "make":
        return False
    rest = tokens[1:]
    return (
        sum(token in targets for token in rest) == 1
        and all(
            token in targets or _MAKE_ASSIGNMENT.fullmatch(token)
            for token in rest
        )
    )


def _local_default_branch(root: Path) -> str | None:
    result = run_git(["symbolic-ref", "refs/remotes/origin/HEAD"], cwd=root, check=False)
    if result.returncode != 0:
        return None
    reference = result.stdout.strip()
    prefix = "refs/remotes/origin/"
    if not reference.startswith(prefix):
        return None
    branch = reference[len(prefix):]
    if not branch or any(character.isspace() for character in branch):
        return None
    return branch


def _trigger_problem(document: dict[str, Any], root: Path) -> tuple[bool, str | None]:
    trigger = document.get("on")
    if isinstance(trigger, str):
        return trigger == "pull_request", None
    if isinstance(trigger, list):
        return "pull_request" in trigger, None
    if not isinstance(trigger, dict):
        return False, "cannot determine the workflow triggers"
    if "pull_request" not in trigger:
        return False, None
    options = trigger["pull_request"]
    if options is None:
        return True, None
    if not isinstance(options, dict):
        return True, "unsupported pull_request configuration"
    for key in ("paths", "paths-ignore", "branches-ignore"):
        if key in options:
            return True, f"unsupported pull_request {key}"
    if "branches" in options:
        branch = _local_default_branch(root)
        branches = options["branches"]
        if branch is None or not isinstance(branches, list) or branch not in branches:
            return True, "unsupported or ambiguous pull_request branches"
    if "types" in options:
        types = options["types"]
        if not isinstance(types, list) or not all(
            event in types for event in ("opened", "synchronize", "reopened")
        ):
            return True, "unsupported pull_request types: require opened, synchronize, reopened"
    return True, None


def _run_shell(*scopes: dict[str, Any]) -> object:
    for scope in scopes:
        if "shell" in scope:
            return scope["shell"]
        defaults = scope.get("defaults")
        run = defaults.get("run") if isinstance(defaults, dict) else None
        if isinstance(run, dict) and "shell" in run:
            return run["shell"]
    return None


def _step_problem(
    document: dict[str, Any], job: dict[str, Any], step: dict[str, Any], targets: frozenset[str]
) -> str | None:
    if "if" in job:
        return "unsupported job-level if"
    if "continue-on-error" in job and job["continue-on-error"] is not False:
        return "unsupported job continue-on-error"
    if "uses" in job:
        return "unsupported reusable-workflow job uses"
    if "if" in step:
        return "unsupported step-level if"
    if "continue-on-error" in step and step["continue-on-error"] is not False:
        return "unsupported step continue-on-error"
    shell = _run_shell(step, job, document)
    if shell is not None and (not isinstance(shell, str) or shell.split()[0] not in ("bash", "sh")):
        return "unsupported step shell"
    command = step.get("run")
    if isinstance(command, str) and "\n" not in command.strip():
        try:
            tokens = shlex.split(command)
        except ValueError:
            tokens = []
        if tokens and tokens[0] == "make":
            flag = next((token for token in tokens[1:] if token.startswith("-")), None)
            if flag is not None:
                return f"unsupported make flag {flag}; put make test in its own step"
            operator = next((token for token in ("||", "&&", ";", "|", ">", "<") if token in command), None)
            if operator is not None:
                return f"unsupported shell operator {operator}; put make test in its own step"
    if not isinstance(command, str) or not _make_command(command, targets):
        return ("unsupported multi-line or wrapped command; cannot verify failure propagation; "
                "put make test in its own step; "
                "for a container, use a single-line make test-ci step whose Make target wraps the container run")
    return None
