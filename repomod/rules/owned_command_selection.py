from __future__ import annotations

import json
import re
import shlex
from pathlib import Path, PurePosixPath

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod.owned_tools import load_owned_tools
from repomod.rules.tools_lock import _load_policy as _approved_tools
from repomod.rules.workflows import read_workflow_sources
from repomod.run_cache import cached
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "owned-command-selection"
_POLICY = "fleet/policy/owned-tools.toml"
_SETUP = re.compile(r"laputa-systems/buildlib/setup@[0-9a-f]{40}\Z", re.IGNORECASE)
_TOOL_ALIASES = {
    "clang": "llvm",
    "ld.mold": "mold",
    "meson": "gluon",
    "ninja": "gluon",
    "python3": "cpython",
}
_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z_0-9]*=")


def _commands(script: str) -> set[str]:
    if "<<" in script:
        return set()
    invoked: set[str] = set()
    for line in script.splitlines():
        if "${{" in line:
            continue
        try:
            tokens = shlex.split(line, comments=True, posix=True)
        except ValueError:
            continue
        for token in tokens:
            if token not in {"env", "command"} and not _ASSIGNMENT.match(token):
                invoked.add(token)
                break
    return invoked


def _locked_tools(root: Path, filename: str) -> dict[str, object]:
    relative = PurePosixPath(filename)
    if relative.is_absolute() or not relative.parts or ".." in relative.parts or "\x00" in filename:
        return {}
    path = root
    for part in relative.parts:
        path /= part
        if path.is_symlink():
            return {}
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError):
        return {}
    if not isinstance(document, dict) or type(document.get("schema")) is not int or document["schema"] != 1:
        return {}
    tools = document.get("tools")
    return {name: entry for name, entry in tools.items() if isinstance(name, str)} if isinstance(tools, dict) else {}


def _installed_tools(root: Path, step: dict[str, object], repository: Repository) -> dict[str, object]:
    uses = step.get("uses")
    if not isinstance(uses, str) or "if" in step or step.get("continue-on-error", False) is not False:
        return {}
    local_buildlib = uses == "./setup" and str(repository.id) == "laputa-systems/buildlib"
    if not local_buildlib and _SETUP.fullmatch(uses) is None:
        return {}
    settings = step.get("with")
    if not isinstance(settings, dict):
        return {}
    tools = settings.get("tools")
    filename = settings.get("lock", "tools.lock.json")
    if not isinstance(tools, str) or not isinstance(filename, str):
        return {}
    locked = cached(("owned-command-lock", root, filename), lambda: _locked_tools(root, filename))
    selected = {name: locked[name] for name in tools.split() if name in locked}
    if "kache" in selected and "kache-engine" in locked:
        selected["kache-engine"] = locked["kache-engine"]
    return selected


def _check(root: Path, repository: Repository) -> list[Finding]:
    sources, problems = read_workflow_sources(root, repository)
    if not sources and not problems:
        return []
    try:
        policy = cached(("owned-command-selection",), load_owned_tools)
        approved = _approved_tools()
    except ValueError as error:
        return [operational(repository, _RULE, _POLICY, str(error))]
    # A producer with `bin` directories (usr) installs dev-host launchers, not release archives buildlib can lock;
    # a hosted runner never has those launchers, so its sh, bash or docker is the runner's own command.
    owners = {
        command.name: str(producer.repo)
        for producer in policy.producers
        if producer.repo != repository.id and not producer.bin
        for command in producer.commands
    }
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
            if not isinstance(job, dict) or "container" in job:
                continue
            steps = job.get("steps")
            if not isinstance(steps, list):
                continue
            installed: dict[str, object] = {}
            missing: dict[str, str] = {}
            for step in steps:
                if not isinstance(step, dict):
                    continue
                installed.update(_installed_tools(root, step, repository))
                command = step.get("run")
                if not isinstance(command, str):
                    continue
                for executable in _commands(command).intersection(owners):
                    tool = _TOOL_ALIASES.get(executable, executable)
                    pin = approved.get(tool)
                    owner = owners[executable]
                    if pin is None or pin["repository"] != owner:
                        missing[executable] = f"runs {executable} with no approved buildlib pin for {owner}"
                    elif installed.get(tool) != pin:
                        missing[executable] = (
                            f"runs {executable} before buildlib/setup selects the approved release from {owner}"
                        )
            findings.extend(
                violation(repository, _RULE, path, f"job {name!r} {message}", severity="warning")
                for _, message in sorted(missing.items())
            )
    return findings


def owned_command_selection_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require hosted workflow jobs to select the locked owned commands they invoke",
            TagPredicate(),
            _check,
            None,
            None,
            (),
        ),
    )
