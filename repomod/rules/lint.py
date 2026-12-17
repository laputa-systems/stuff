from __future__ import annotations

import os
import re
from pathlib import Path

from repomod.git import GitError
from repomod.owned_python import environment_lines, lock_plan, render_lock, setup_step_lines
from repomod.rules.actions import ACTION_LOCK_PATH, load_pins, lock_workflow_plan, workflow_action
from repomod.rules.languages import _language_sources
from repomod.rules.native_bridge import validate_workflows as _validate_workflows
from repomod.rules.python_standard import load_approved_python_tool_versions
from repomod.rules.typescript_standard import load_typescript_tool_pins
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_LINT_WORKFLOW_NAMES = ("lint.yml", "lint.yaml")
_MAKE_LINT = re.compile(r"(?m)\bmake\s+(?:[^\n#]*\s)?lint\b")
_MAKEFILE_NAMES = ("GNUmakefile", "makefile", "Makefile")
_TARGET = re.compile(r"^([A-Za-z0-9_./%-][^:]*?)\s*:(?!/=)([^=]*)$")


def _lint_workflow_path(root: Path) -> Path | None:
    for name in _LINT_WORKFLOW_NAMES:
        candidate = root / ".github" / "workflows" / name
        if candidate.is_symlink() or candidate.is_file():
            return candidate
    return None


def _workflow_without_comments(source: str) -> str:
    return "\n".join(
        "" if line.lstrip().startswith("#") else line for line in source.splitlines()
    )


def _runs_make_lint(source: str) -> bool:
    return _MAKE_LINT.search(_workflow_without_comments(source)) is not None


def _gha_lint_workflow_findings(root: Path, repository: Repository) -> list[Finding]:
    path = _lint_workflow_path(root)
    if path is None:
        return [
            violation(
                repository,
                "gha-lint-workflow",
                ".github/workflows/lint.yml",
                "add a lint workflow that runs make lint",
                fixable=True,
            )
        ]
    relative = path.relative_to(root).as_posix()
    if path.is_symlink():
        return [
            operational(
                repository,
                "gha-lint-workflow",
                relative,
                "lint workflow is a symlink and was not inspected",
            )
        ]
    try:
        source = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        return [
            operational(
                repository,
                "gha-lint-workflow",
                relative,
                f"cannot read lint workflow: {error}",
            )
        ]
    if not _runs_make_lint(source):
        return [
            violation(
                repository,
                "gha-lint-workflow",
                relative,
                "lint workflow must run make lint",
            )
        ]
    return []


def _setup_steps(languages: set[str], *, owned_python: bool = False) -> list[str]:
    try:
        pins = load_pins()
    except ValueError as error:
        raise GitError(f"cannot template the lint workflow: {error}") from error
    steps: list[str] = []
    if "python" in languages:
        setup = pins.get("astral-sh/setup-uv")
        if setup is None:
            raise GitError("cannot template the lint workflow: actions.toml has no astral-sh/setup-uv pin")
        try:
            uv = load_approved_python_tool_versions()["uv"]
        except ValueError as error:
            raise GitError(f"cannot template the lint workflow: {error}") from error
        if owned_python:
            owned = pins.get("laputa-systems/buildlib")
            if owned is None:
                raise GitError(
                    "cannot template the lint workflow: actions.toml has no laputa-systems/buildlib pin"
                )
            steps.extend(setup_step_lines("      ", owned))
        steps.extend(
            [
                f'      - uses: {workflow_action("astral-sh/setup-uv", setup)}',
                "        with:",
                f"          version: {uv}",
            ]
        )
        if not owned_python:
            steps.append("      - run: uv python install 3.15")
    if {"typescript", "javascript"} & languages:
        setup = pins.get("pnpm/setup")
        if setup is None:
            raise GitError("cannot template the lint workflow: actions.toml has no pnpm/setup pin")
        try:
            tools = load_typescript_tool_pins()
        except ValueError as error:
            raise GitError(f"cannot template the lint workflow: {error}") from error
        steps.extend(
            [
                f'      - uses: {workflow_action("pnpm/setup", setup)}',
                "        with:",
                f"          version: {tools.pnpm}",
                f"          runtime: node@{tools.node}",
                "          install: false",
            ]
        )
    return steps


def _install_steps(root: Path, languages: set[str]) -> list[str]:
    if {"typescript", "javascript"} & languages and (root / "package.json").is_file():
        if (root / "pnpm-lock.yaml").is_file():
            return ["      - run: pnpm install --frozen-lockfile"]
        return ["      - run: pnpm install"]
    return []


def workflow_source(
    root: Path,
    languages: set[str],
    *,
    name: str,
    step: str,
    target: str,
    owned_python: bool = False,
) -> str:
    try:
        pins = load_pins()
    except ValueError as error:
        raise GitError(f"cannot template the {name} workflow: {error}") from error
    checkout = pins.get("actions/checkout")
    if checkout is None:
        raise GitError(f"cannot template the {name} workflow: actions.toml has no actions/checkout pin")
    lines = [
        f"name: {name}",
        "",
        "on:",
        "  pull_request:",
        "  push:",
        "    branches: [main, master]",
        "",
        "permissions: {}",
        "",
        "concurrency:",
        '  group: "${{ github.workflow }}-${{ github.head_ref || github.run_id }}"',
        "  cancel-in-progress: true",
        "",
        *([*environment_lines(), ""] if owned_python and "python" in languages else []),
        "defaults:",
        "  run:",
        "    shell: bash -euo pipefail {0}",
        "",
        "jobs:",
        f"  {name}:",
        f"    name: {name}",
        "    runs-on: ubuntu-26.04-arm",
        "    permissions:",
        "      contents: read",
        "    steps:",
        f'      - uses: {workflow_action("actions/checkout", checkout)}',
        "        with:",
        "          persist-credentials: false",
        *_setup_steps(languages, owned_python=owned_python),
        *_install_steps(root, languages),
        f"      - name: {step}",
        f"        run: make {target}",
    ]
    return "\n".join(lines) + "\n"


def _lint_workflow_fix(root: Path, repository: Repository) -> dict[str, str]:
    if _lint_workflow_path(root) is not None:
        return {}
    languages = _language_sources(root)
    if "python" in languages and render_lock(root) is None:
        return {}
    plan = {
        ".github/workflows/lint.yml": workflow_source(
            root,
            languages,
            name="lint",
            step="lint",
            target="lint",
            owned_python=True,
        )
    }
    if "python" in languages:
        plan.update(lock_plan(root))
    return lock_workflow_plan(root, plan)


def _root_makefile(root: Path) -> Path | None:
    try:
        names = {entry.name for entry in os.scandir(root)}
    except OSError:
        return None
    for name in _MAKEFILE_NAMES:
        if name in names:
            candidate = root / name
            if candidate.is_symlink() or candidate.exists():
                return candidate
    return None


def _makefile_parts(source: str) -> tuple[dict[str, list[str]], dict[str, list[str]]]:
    recipes: dict[str, list[str]] = {}
    prerequisites: dict[str, list[str]] = {}
    current: str | None = None
    for line in source.splitlines():
        if not line or line[0] in (" ", "\t"):
            if current is not None:
                recipes[current].append(line.strip())
            continue
        if line.lstrip().startswith("#"):
            current = None
            continue
        match = _TARGET.match(line)
        if match is None or match.group(2).strip().startswith("="):
            current = None
            continue
        parts: list[str] = [part for part in match.group(1).split() if "%" not in part and "$" not in part]
        if not parts:
            current = None
            continue
        current = parts[0]
        recipes.setdefault(current, [])
        prerequisites[current] = [
            part
            for part in match.group(2).partition("#")[0].split()
            if "%" not in part and "$" not in part and "=" not in part
        ]
    return recipes, prerequisites


def lint_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            "gha-lint-workflow",
            "Require a lint workflow that runs make lint",
            TagPredicate(),
            _gha_lint_workflow_findings,
            _lint_workflow_fix,
            "chore(repomod): add lint workflow",
            (".github/workflows/lint.yml", ".github/tools.lock.json", ACTION_LOCK_PATH),
            _validate_workflows,
        ),
    )
