from __future__ import annotations

import re
from collections.abc import Mapping
from pathlib import Path

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation
from repomod.workflow_policy import workflow_jobs

_RULE = "cache-read-without-write"
_RESTORE = "actions/cache/restore"
_SAVE = "actions/cache/save"
_CACHE_FLAG = re.compile(
    r"""(?:^|[\s;&|])--cache-(from|to)(?:=|\s+)("[^"]*"|'[^']*'|\S+)"""
)


def _specs(value: object) -> list[str]:
    if isinstance(value, str):
        entries = value.splitlines()
    elif isinstance(value, list):
        entries = [entry for entry in value if isinstance(entry, str)]
    else:
        return []
    return [entry.strip() for entry in entries if entry.strip()]


def _fields(spec: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for part in spec.split(","):
        key, separator, value = part.partition("=")
        if separator:
            fields[key.strip().casefold()] = value.strip()
    return fields


def _scope(spec: str) -> str:
    fields = _fields(spec)
    kind = fields.get("type", "").casefold()
    if not kind:
        return f"ref:{spec}"
    if kind == "gha":
        return f"gha:{fields.get('scope') or 'buildkit'}"
    ignored = {"type", "mode"}
    if kind == "local":
        ignored |= {"src", "dest"}
    identity = ",".join(f"{key}={fields[key]}" for key in sorted(fields) if key not in ignored)
    return f"{kind}:{identity}"


def _job_caches(
    job: Mapping[str, object],
) -> tuple[list[tuple[str, str]], set[str], bool, bool]:
    reads: list[tuple[str, str]] = []
    writes: set[str] = set()
    restores = False
    saves = False
    steps = job.get("steps")
    if not isinstance(steps, list):
        return reads, writes, restores, saves
    for step in steps:
        if not isinstance(step, Mapping):
            continue
        uses = step.get("uses")
        action = uses.partition("@")[0].casefold() if isinstance(uses, str) else ""
        restores = restores or action == _RESTORE
        saves = saves or action == _SAVE
        inputs = step.get("with")
        if isinstance(inputs, Mapping):
            reads.extend((_scope(spec), spec) for spec in _specs(inputs.get("cache-from")))
            writes.update(_scope(spec) for spec in _specs(inputs.get("cache-to")))
        command = step.get("run")
        if isinstance(command, str):
            for direction, spec in _CACHE_FLAG.findall(command):
                spec = spec.strip("'\"")
                if direction == "from":
                    reads.append((_scope(spec), spec))
                else:
                    writes.add(_scope(spec))
    return reads, writes, restores, saves


def _check(root: Path, repository: Repository) -> list[Finding]:
    sources, problems = read_workflow_sources(root, repository)
    findings = [operational(repository, _RULE, path, message) for path, message in problems]
    yaml = YAML(typ="safe")
    for path, source in sources:
        try:
            document = yaml.load(source)
        except YAMLError as error:
            findings.append(operational(repository, _RULE, path, f"cannot parse workflow YAML: {error}"))
            continue
        for name, job in workflow_jobs(document):
            reads, writes, restores, saves = _job_caches(job)
            missing = sorted({spec for scope, spec in reads if scope not in writes})
            if missing:
                findings.append(violation(
                    repository,
                    _RULE,
                    path,
                    f"job {name!r} reads buildx cache {', '.join(missing)} without a matching cache-to",
                    severity="warning",
                ))
            if restores and not saves:
                findings.append(violation(
                    repository,
                    _RULE,
                    path,
                    f"job {name!r} runs {_RESTORE} without {_SAVE} in the same job",
                    severity="warning",
                ))
    return findings


def cache_write_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Report workflow caches that are read but never written",
            TagPredicate(),
            _check,
            None,
            None,
            (),
        ),
    )
