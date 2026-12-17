from __future__ import annotations

import copy
import json
import re
import shlex
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any

from ruamel.yaml import YAML
from ruamel.yaml.comments import CommentedMap, CommentedSeq
from ruamel.yaml.error import YAMLError

from repomod import buildlib_pins
from repomod.owned_tools import load_owned_tools
from repomod.rules.actions import (
    ACTION_LOCK_PATH,
    ActionPins,
    Pin,
    lock_workflow_plan,
    parse_action_ref,
    rewrite_action_uses,
    workflow_action,
)
from repomod.rules.native_bridge import validate_workflows as _validate_workflows
from repomod.rules.tools_lock import _load_policy as _approved_tools
from repomod.rules.workflows import read_workflow_sources
from repomod.run_cache import cached
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "owned-command-selection"
_POLICY = "fleet/policy/owned-tools.toml"
_BUILDLIB = "laputa-systems/buildlib"
_LOCK = ".github/tools.lock.json"
_SETUP = "laputa-systems/buildlib/setup"
_LOCAL_SETUP = ("./setup", "$/setup")
_TOOL_ALIASES = {
    "clang": "llvm",
    "ld.mold": "mold",
    "meson": "gluon",
    "ninja": "gluon",
    "python3": "cpython",
    "shellcheck": "shuck",
}
_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z_0-9]*=")
_RUNNER_TRIPLES = {
    "ubuntu-26.04": "x86_64-unknown-linux-musl",
    "ubuntu-26.04-arm": "aarch64-unknown-linux-musl",
    "xcode-27": "aarch64-apple-darwin",
    "xcode-27-xlarge": "aarch64-apple-darwin",
}
_STEP_DASH = re.compile(r"(?P<indent> *)-[ ]+\Z")
_YAML_ALIAS = re.compile(r"(?:^|\s)[&*][A-Za-z0-9_-]+")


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


def _selection(step: dict[Any, Any], repository: Repository) -> tuple[str, str] | None:
    uses = step.get("uses")
    if not isinstance(uses, str) or "if" in step or step.get("continue-on-error", False) is not False:
        return None
    local_buildlib = uses in _LOCAL_SETUP and str(repository.id) == _BUILDLIB
    reference = parse_action_ref(uses, lockable=True)
    if not local_buildlib and (reference is None or reference.name.lower() != _SETUP):
        return None
    settings = step.get("with")
    if not isinstance(settings, dict):
        return None
    tools = settings.get("tools")
    filename = settings.get("lock", "tools.lock.json")
    if not isinstance(tools, str) or not isinstance(filename, str):
        return None
    return tools, filename


def _installed_tools(
    root: Path, step: dict[Any, Any], repository: Repository, pins: ActionPins, path: str
) -> dict[str, object]:
    selection = _selection(step, repository)
    if selection is None or (
        step["uses"] not in _LOCAL_SETUP and not pins.approves_step(step["uses"], _SETUP, path)
    ):
        return {}
    tools, filename = selection
    locked = cached(("owned-command-lock", root, filename), lambda: _locked_tools(root, filename))
    selected = {name: locked[name] for name in tools.split() if name in locked}
    if "kache" in selected and "kache-engine" in locked:
        selected["kache-engine"] = locked["kache-engine"]
    return selected


@dataclass(frozen=True, slots=True)
class _Gap:
    executable: str
    tool: str
    owner: str
    step: int
    message: str
    pinned: bool


@dataclass(frozen=True, slots=True)
class _Job:
    path: str
    name: str
    job: dict[str, Any]
    steps: list[Any]
    gaps: tuple[_Gap, ...]


@dataclass(frozen=True, slots=True)
class _Insert:
    step: int
    tools: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class _Extend:
    step: int
    tools: tuple[str, ...]


type _Edit = _Insert | _Extend


@dataclass(frozen=True, slots=True)
class _Analysis:
    findings: list[Finding]
    plan: dict[str, str]


def _job_gaps(
    root: Path,
    repository: Repository,
    path: str,
    name: str,
    job: dict[str, Any],
    owners: dict[str, str],
    approved: dict[str, dict[str, Any]],
    pins: ActionPins,
) -> _Job | None:
    steps = job.get("steps")
    if "container" in job or not isinstance(steps, list):
        return None
    installed: dict[str, object] = {}
    gaps: dict[str, _Gap] = {}
    for index, step in enumerate(steps):
        if not isinstance(step, dict):
            continue
        installed.update(_installed_tools(root, step, repository, pins, path))
        command = step.get("run")
        if not isinstance(command, str):
            continue
        for executable in _commands(command).intersection(owners):
            tool = _TOOL_ALIASES.get(executable, executable)
            pin = approved.get(tool)
            owner = owners[executable]
            first = gaps[executable].step if executable in gaps else index
            if pin is None or pin["repository"] != owner:
                message = f"runs {executable} with no approved buildlib pin for {owner}"
                gaps[executable] = _Gap(executable, tool, owner, first, message, False)
            elif installed.get(tool) != pin:
                gaps[executable] = _Gap(
                    executable,
                    tool,
                    owner,
                    first,
                    f"runs {executable} before buildlib/setup selects the approved release from {owner}",
                    True,
                )
    if not gaps:
        return None
    return _Job(path, name, job, steps, tuple(gaps[key] for key in sorted(gaps)))


def _unpinned_reason(gap: _Gap) -> str:
    if gap.tool not in buildlib_pins.TOOLS_LOCK_TOOLS:
        return f"buildlib has no {gap.tool} tool; add one and approve a {gap.owner} release first"
    return f"fleet/policy/tools-lock.toml approves no {gap.tool} release from {gap.owner}"


def _triggers(document: dict[str, Any]) -> Any:
    return document.get("on", document.get(True))


def _pull_request_runs(document: dict[str, Any], path: str) -> str | None:
    triggers = _triggers(document)
    if isinstance(triggers, str):
        triggers = [triggers]
    if not isinstance(triggers, (list, dict)) or "pull_request" not in triggers:
        return "the workflow does not run on pull_request, so the fix PR cannot exercise the job"
    settings = triggers.get("pull_request") if isinstance(triggers, dict) else None
    if settings is None:
        return None
    if not isinstance(settings, dict):
        return "the workflow's pull_request trigger cannot be read"
    changed = (PurePosixPath(path), PurePosixPath(_LOCK))
    include = settings.get("paths")
    exclude = settings.get("paths-ignore")
    for patterns in (include, exclude):
        if patterns is not None and (
            not isinstance(patterns, list)
            or not all(isinstance(pattern, str) and not pattern.startswith("!") for pattern in patterns)
        ):
            return "the workflow's pull_request path filters cannot be evaluated"
    if isinstance(include, list) and not any(
        item.full_match(pattern) for item in changed for pattern in include
    ):
        return "the workflow's pull_request path filters skip the files the fix PR changes"
    if isinstance(exclude, list) and all(
        any(item.full_match(pattern) for pattern in exclude) for item in changed
    ):
        return "the workflow's pull_request path filters skip the files the fix PR changes"
    return None


def _checkout(step: object) -> bool:
    if not isinstance(step, dict):
        return False
    uses = step.get("uses")
    settings = step.get("with", {})
    return (
        isinstance(uses, str)
        and uses.casefold().startswith("actions/checkout@")
        and "if" not in step
        and isinstance(settings, dict)
        and "path" not in settings
        and "repository" not in settings
    )


def _plan_job(
    job: _Job, tools: tuple[str, ...], approved: dict[str, dict[str, Any]], repository: Repository
) -> _Edit | str:
    if "if" in job.job:
        return "the job is conditional, so the fix PR may not run it"
    runner = job.job.get("runs-on")
    triple = _RUNNER_TRIPLES.get(runner) if isinstance(runner, str) else None
    if triple is None:
        return f"runs-on is not one literal runner of {', '.join(sorted(_RUNNER_TRIPLES))}"
    for tool in tools:
        if triple not in approved[tool]["assets"]:
            return f"the approved {tool} release has no {triple} asset for runner {runner}"
    steps = job.steps
    first = min(gap.step for gap in job.gaps if gap.tool in tools)
    setups = [
        index for index, step in enumerate(steps)
        if isinstance(step, dict)
        and isinstance(uses := step.get("uses"), str)
        and (uses.casefold().startswith(f"{_SETUP}@") or uses in _LOCAL_SETUP)
    ]
    if not setups:
        if not any(_checkout(step) for step in steps[:first]):
            return "no unconditional actions/checkout of this repository precedes the first step that runs it"
        return _Insert(first, tools)
    if len(setups) > 1:
        return "the job runs buildlib/setup more than once; merge the selection by hand"
    if setups[0] > first:
        return "the job's buildlib/setup step runs after the command; move it by hand"
    selection = _selection(steps[setups[0]], repository)
    if selection is None:
        return "the job's buildlib/setup step is conditional, invalid or has no literal tools input"
    if selection[1] != _LOCK:
        return f"the job's buildlib/setup step reads {selection[1]}, not {_LOCK}"
    listed = selection[0].split()
    return _Extend(setups[0], tuple(tool for tool in tools if tool not in listed))


def _line_ending(line: str) -> str:
    return "\r\n" if line.endswith("\r\n") else "\n"


def _rewrite(source: str, edits: dict[str, _Edit], pin: Pin) -> str | None:
    if _YAML_ALIAS.search(source):
        return None
    yaml = YAML(typ="rt")
    try:
        document = yaml.load(source)
        expected = YAML(typ="safe").load(source)
    except YAMLError:
        return None
    jobs = document.get("jobs") if isinstance(document, CommentedMap) else None
    if not isinstance(jobs, CommentedMap):
        return None
    lines = source.splitlines(keepends=True)
    setup_use = workflow_action(_SETUP, pin)
    changes: list[tuple[int, int, int, list[str]]] = []
    for name, edit in edits.items():
        job = jobs.get(name)
        steps = job.get("steps") if isinstance(job, CommentedMap) else None
        if not isinstance(steps, CommentedSeq):
            return None
        line, column = steps.lc.item(edit.step)
        dash = _STEP_DASH.fullmatch(lines[line][:column])
        if dash is None:
            return None
        expected_steps = expected["jobs"][name]["steps"]
        if isinstance(edit, _Insert):
            indent = dash["indent"]
            start = line
            while start > 0 and lines[start - 1].startswith(f"{indent}#"):
                start -= 1
            end = _line_ending(lines[line])
            block = [
                f"{indent}- uses: {setup_use}{end}",
                f"{indent}  with:{end}",
                f"{indent}    tools: {' '.join(edit.tools)}{end}",
                f"{indent}    lock: {_LOCK}{end}",
            ]
            changes.append((start, start, 0, block))
            expected_steps.insert(
                edit.step,
                {"uses": setup_use, "with": {"tools": " ".join(edit.tools), "lock": _LOCK}},
            )
            continue
        settings = steps[edit.step].get("with")
        if not isinstance(settings, CommentedMap):
            return None
        current = settings["tools"]
        value_line, value_column = settings.lc.value("tools")
        body = lines[value_line].rstrip("\r\n")
        if body[value_column:].rstrip() != current:
            return None
        updated = " ".join((current, *edit.tools))
        replaced = f"{body[:value_column]}{updated}{lines[value_line][len(body):]}"
        changes.append((value_line, value_line + 1, 1, [replaced]))
        expected_steps[edit.step]["with"]["tools"] = updated
    for start, stop, _, block in sorted(changes, key=lambda change: (change[0], change[2]), reverse=True):
        lines[start:stop] = block
    for job in expected["jobs"].values():
        for step in job.get("steps", []) if isinstance(job, dict) else []:
            reference = parse_action_ref(step.get("uses"), lockable=True) if isinstance(step, dict) else None
            if reference is not None and reference.name.lower() == _SETUP:
                step["uses"] = reference.pinned(pin)
    try:
        rewritten, _ = rewrite_action_uses(
            "".join(lines), True, {_BUILDLIB: pin}, names=frozenset({_SETUP})
        )
        if YAML(typ="safe").load(rewritten) != expected:
            return None
    except YAMLError:
        return None
    return rewritten


def _lock_document(root: Path) -> dict[str, Any] | None:
    path = root / _LOCK
    if (root / ".github").is_symlink() or path.is_symlink():
        return None
    if not path.exists():
        return {"schema": 1, "tools": {}}
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError):
        return None
    if not isinstance(document, dict) or set(document) != {"schema", "tools"}:
        return None
    if type(document["schema"]) is not int or document["schema"] != 1 or not isinstance(document["tools"], dict):
        return None
    return document


def _repository_refusal(repository: Repository, problems: bool) -> str | None:
    if str(repository.id) == _BUILDLIB:
        return "buildlib's own workflows exercise its setup action from the checkout"
    if problems:
        return "a workflow in this repository cannot be read or parsed, so the fixer refuses to plan any change"
    return None


def _analyze(root: Path, repository: Repository) -> _Analysis:
    sources, problems = read_workflow_sources(root, repository)
    if not sources and not problems:
        return _Analysis([], {})
    try:
        policy = cached(("owned-command-selection",), load_owned_tools)
        approved = _approved_tools()
        action_pins = ActionPins.read(root)
    except ValueError as error:
        return _Analysis([operational(repository, _RULE, _POLICY, str(error))], {})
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
    jobs: list[_Job] = []
    documents: dict[str, dict[str, Any]] = {}
    for path, source in sources:
        try:
            document = yaml.load(source)
        except YAMLError as error:
            findings.append(operational(repository, _RULE, path, f"cannot parse workflow YAML: {error}"))
            continue
        if not isinstance(document, dict) or not isinstance(document.get("jobs"), dict):
            continue
        documents[path] = document
        for name, job in document["jobs"].items():
            if isinstance(job, dict) and (
                gaps := _job_gaps(root, repository, path, name, job, owners, approved, action_pins)
            ):
                jobs.append(gaps)

    reasons: dict[tuple[str, str, str], str] = {}
    edits: dict[str, dict[str, _Edit]] = {}
    refusal = _repository_refusal(repository, bool(findings))
    pin = action_pins.pins.get(_BUILDLIB)
    lock = _lock_document(root)
    if refusal is None and pin is None:
        refusal = f"fleet/policy/actions.toml has no {_BUILDLIB} pin"
    if refusal is None and lock is None:
        refusal = f"{_LOCK} is not a schema 1 tools lock the fixer can extend"
    for job in jobs:
        pinned = [gap for gap in job.gaps if gap.pinned]
        if not pinned:
            continue
        reason: str | None = refusal
        if reason is None:
            reason = _pull_request_runs(documents[job.path], job.path)
        conflicts = {
            gap.tool for gap in pinned
            if lock is not None and gap.tool in lock["tools"] and lock["tools"][gap.tool] != approved[gap.tool]
        }
        for gap in pinned:
            if gap.tool in conflicts:
                reasons[(job.path, job.name, gap.executable)] = (
                    f"{_LOCK} pins another {gap.tool} release; run the tools-lock fixer first"
                )
        tools = tuple(sorted({gap.tool for gap in pinned if gap.tool not in conflicts}))
        if reason is None and tools:
            planned = _plan_job(job, tools, approved, repository)
            if isinstance(planned, str):
                reason = planned
            else:
                edits.setdefault(job.path, {})[job.name] = planned
        if reason is not None:
            for gap in pinned:
                reasons.setdefault((job.path, job.name, gap.executable), reason)

    plan: dict[str, str] = {}
    added: set[str] = set()
    for path, source in sources:
        if path not in edits:
            continue
        assert pin is not None
        rewritten = _rewrite(source, edits[path], pin)
        if rewritten is None:
            for job in jobs:
                if job.path == path and job.name in edits[path]:
                    for gap in job.gaps:
                        reasons.setdefault(
                            (path, job.name, gap.executable), "the workflow cannot be rewritten safely"
                        )
            continue
        plan[path] = rewritten
        for job in jobs:
            if job.path == path and job.name in edits[path]:
                added.update(
                    gap.tool for gap in job.gaps if gap.pinned and (path, job.name, gap.executable) not in reasons
                )
    if plan:
        assert lock is not None
        document = copy.deepcopy(lock)
        document["tools"].update({tool: approved[tool] for tool in added})
        content = json.dumps(document, indent=2, sort_keys=True) + "\n"
        existing = root / _LOCK
        if not existing.exists() or existing.read_text(encoding="utf-8") != content:
            plan[_LOCK] = content

    for job in jobs:
        for gap in job.gaps:
            key = (job.path, job.name, gap.executable)
            if not gap.pinned:
                suffix = f"; manual: {_unpinned_reason(gap)}"
            elif key in reasons:
                suffix = f"; manual: {reasons[key]}"
            else:
                suffix = ""
            findings.append(violation(
                repository,
                _RULE,
                job.path,
                f"job {job.name!r} {gap.message}{suffix}",
                severity="warning",
                fixable=gap.pinned and key not in reasons,
            ))
    return _Analysis(findings, plan)


def _check(root: Path, repository: Repository) -> list[Finding]:
    return _analyze(root, repository).findings


def _fix(root: Path, repository: Repository) -> dict[str, str]:
    return lock_workflow_plan(root, _analyze(root, repository).plan)


def owned_command_selection_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require hosted workflow jobs to select the locked owned commands they invoke",
            TagPredicate(),
            _check,
            _fix,
            "ci(tools): select owned commands through buildlib setup",
            (_LOCK, ACTION_LOCK_PATH, ".github/workflows/*.yml", ".github/workflows/*.yaml"),
            _validate_workflows,
        ),
    )
