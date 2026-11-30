from __future__ import annotations

import re
from pathlib import Path

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod.rules.consistency import _make_targets
from repomod.rules.lint import _makefile_parts, _root_makefile
from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "compile-cache"
_RESTORE = "laputa-systems/buildlib/kache-restore"
_SAVE = "laputa-systems/buildlib/kache-save"
_CARGO = re.compile(
    r"(?:^|[;&|])\s*[@+-]?(?:[A-Za-z_][A-Za-z_0-9]*=\S+\s+)*"
    r"(?:cargo|musl-cargo|\$\(CARGO\))\s+(?:\+\S+\s+)?"
    r"(?:build|check|clippy|doc|install|nextest|run|rustc|test|bench)\b",
    re.MULTILINE,
)


def _cargo_make_targets(source: str) -> set[str]:
    recipes, prerequisites = _makefile_parts(source)
    builds = {name for name, lines in recipes.items() if _CARGO.search("\n".join(lines))}
    while True:
        dependents = {name for name, deps in prerequisites.items() if builds.intersection(deps)}
        if dependents <= builds:
            return builds
        builds.update(dependents)


def _cache_step(step: dict[str, object], action: str) -> bool:
    uses = step.get("uses")
    return (
        isinstance(uses, str)
        and uses.partition("@")[0] == action
        and "@" in uses
        and "if" not in step
        and step.get("continue-on-error", False) is False
    )


def _compiles(step: dict[str, object], cargo_targets: set[str]) -> bool:
    command = step.get("run")
    if not isinstance(command, str):
        return False
    if _CARGO.search(command):
        return True
    return any(cargo_targets.intersection(_make_targets(line)) for line in command.splitlines())


def _check(root: Path, repository: Repository) -> list[Finding]:
    if not (root / "Cargo.toml").is_file():
        return []
    makefile = _root_makefile(root)
    if makefile is None or makefile.is_symlink() or not makefile.is_file():
        cargo_targets: set[str] = set()
    else:
        try:
            cargo_targets = _cargo_make_targets(makefile.read_text(encoding="utf-8"))
        except (OSError, UnicodeError) as error:
            return [operational(repository, _RULE, makefile.name, f"cannot read Make recipes: {error}")]

    sources, problems = read_workflow_sources(root, repository)
    findings = [operational(repository, _RULE, file, message) for file, message in problems]
    yaml = YAML(typ="safe")
    for path, source in sources:
        try:
            document = yaml.load(source)
        except YAMLError as error:
            findings.append(operational(repository, _RULE, path, f"cannot parse workflow YAML: {error}"))
            continue
        jobs = document.get("jobs") if isinstance(document, dict) else None
        if not isinstance(jobs, dict):
            continue
        for name, job in jobs.items():
            steps = job.get("steps") if isinstance(job, dict) else None
            if not isinstance(steps, list):
                continue
            steps = [step for step in steps if isinstance(step, dict)]
            compiling = [index for index, step in enumerate(steps) if _compiles(step, cargo_targets)]
            if not compiling:
                continue
            if any(_cache_step(step, _RESTORE) for step in steps[:compiling[0]]) and any(
                _cache_step(step, _SAVE) for step in steps[compiling[-1] + 1:]
            ):
                continue
            findings.append(violation(
                repository,
                _RULE,
                path,
                f"job {name!r} must restore the buildlib kache store before compiling and save it afterwards",
                severity="warning",
            ))
    return findings


def compile_cache_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require a persisted buildlib kache store for Cargo workflow jobs",
            TagPredicate(),
            _check,
            None,
            None,
            (),
        ),
    )
