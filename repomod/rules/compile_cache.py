from __future__ import annotations

import json
import re
from io import StringIO
from pathlib import Path

from ruamel.yaml import YAML
from ruamel.yaml.comments import CommentedMap, CommentedSeq
from ruamel.yaml.error import YAMLError

from repomod.rules.actions import Pin, _validate_workflows, load_pins
from repomod.rules.consistency import _make_targets
from repomod.rules.lint import _makefile_parts, _root_makefile
from repomod.rules.tools_lock import _load_policy as _approved_tools
from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "compile-cache"
_RESTORE = "laputa-systems/buildlib/kache-restore"
_SETUP = "laputa-systems/buildlib/setup"
_SAVE = "laputa-systems/buildlib/kache-save"
_LOCK = ".github/tools.lock.json"
_CACHE_ID = "repomod-kache"
_CACHE_TOOLS = ("kache", "kache-engine")
_NATIVE_RUNNERS = frozenset({"ubuntu-26.04", "ubuntu-26.04-arm", "xcode-27"})
_PASSTHROUGH_ACTIONS = frozenset({"actions/checkout", "actions/upload-artifact", "dtolnay/rust-toolchain"})
_MANUAL_REPOS = frozenset({"joshuarli/ctrs", "joshuarli/kache"})
_DIRECT_CARGO = re.compile(
    r"cargo (?:\+[-.0-9A-Za-z]+ )?(?:build|check|clippy|test|nextest run)\b[ \w.,:+/=-]*"
)
_CUSTOM_CARGO = re.compile(r"(?:^|\s)--(?:target|config)(?:\s|=|$)")
_MAKE_INDIRECTION = re.compile(r"(?m)^\s*(?:-?include|sinclude)\s|\$\(eval\b|\b(?:RUSTC_WRAPPER|KACHE_CACHE_DIR)\b")
_PLAIN_MAKE = re.compile(r"make ([A-Za-z0-9_-]+)")
_YAML_ALIAS = re.compile(r"(?:^|\s)[&*][A-Za-z0-9_-]+")
_SETUP_USES = re.compile(
    r"^(?P<prefix>[ \t]*(?:-[ \t]+)?uses:[ \t]+"
    rf"{re.escape(_SETUP)}@)(?P<sha>[0-9a-f]{{40}})(?P<tail>[^\r\n]*)$",
    re.IGNORECASE | re.MULTILINE,
)
_SETUP_VERSION = re.compile(r"(?P<head>[ \t]+#[ \t]*)v[0-9]+\.[0-9]+\.[0-9]+(?P<trailing>[ \t]*)$")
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


def _yaml_text(yaml: YAML, document: CommentedMap) -> str:
    output = StringIO()
    yaml.dump(document, output)
    return output.getvalue()


def _action_step(action: str, pin: Pin, settings: dict[str, str]) -> CommentedMap:
    step = CommentedMap({"uses": f"laputa-systems/buildlib/{action}@{pin.sha}", "with": settings})
    step.yaml_add_eol_comment(pin.version, "uses", column=0)
    return step


def _simple_cargo(command: str) -> bool:
    return _DIRECT_CARGO.fullmatch(command) is not None and _CUSTOM_CARGO.search(command) is None


def _simple_make_targets(root: Path) -> set[str]:
    makefile = _root_makefile(root)
    if makefile is None or makefile.is_symlink() or not makefile.is_file():
        return set()
    try:
        source = makefile.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return set()
    if _MAKE_INDIRECTION.search(source):
        return set()
    recipes, prerequisites = _makefile_parts(source)
    return {
        target for target, lines in recipes.items()
        if not prerequisites.get(target, [])
        and any(_simple_cargo(line) for line in lines)
        and all(not line or _simple_cargo(line) for line in lines)
    }


def _supported_defaults(scope: CommentedMap) -> bool:
    defaults = scope.get("defaults")
    if defaults is None:
        return True
    if not isinstance(defaults, dict) or set(defaults) != {"run"}:
        return False
    run = defaults["run"]
    return isinstance(run, dict) and set(run) <= {"shell"}


def _can_repair_job(job: CommentedMap, build: int, steps: CommentedSeq, make_targets: set[str]) -> bool:
    runner = job.get("runs-on")
    if not isinstance(runner, str) or runner not in _NATIVE_RUNNERS:
        return False
    if set(job) - {"name", "runs-on", "timeout-minutes", "permissions", "steps", "defaults"}:
        return False
    if not _supported_defaults(job):
        return False
    for step in steps:
        if not isinstance(step, CommentedMap) or set(step) - {"name", "uses", "id", "run", "with", "shell"}:
            return False
        uses = step.get("uses")
        if uses is not None and (
            not isinstance(uses, str) or uses.partition("@")[0].casefold() not in _PASSTHROUGH_ACTIONS
        ):
            return False
        command = step.get("run")
        if not isinstance(command, str):
            continue
        command = command.strip()
        if command == "rustup show active-toolchain" or _simple_cargo(command):
            continue
        make = _PLAIN_MAKE.fullmatch(command)
        if make is None or make[1] not in make_targets:
            return False
    return any(
        isinstance(uses := step.get("uses"), str) and uses.startswith("actions/checkout@")
        for step in steps[:build]
    )


def _rewrite_workflow(source: str, pin: Pin, make_targets: set[str]) -> tuple[str, set[str]]:
    if _YAML_ALIAS.search(source):
        return source, set()
    yaml = YAML(typ="rt")
    yaml.preserve_quotes = True
    yaml.indent(mapping=2, sequence=4, offset=2)
    yaml.width = 4096
    try:
        document = yaml.load(source)
    except YAMLError:
        return source, set()
    if not isinstance(document, CommentedMap) or set(document) - {
        "name", "on", "permissions", "concurrency", "defaults", "jobs",
    }:
        return source, set()
    raw_triggers = document.get("on")
    triggers = {raw_triggers} if isinstance(raw_triggers, str) else raw_triggers
    if not isinstance(triggers, (dict, list, set)) or "pull_request" not in triggers:
        return source, set()
    if any(trigger not in {"pull_request", "push", "workflow_dispatch"} for trigger in triggers):
        return source, set()
    if not _supported_defaults(document):
        return source, set()
    jobs = document.get("jobs")
    if not isinstance(jobs, CommentedMap) or _yaml_text(yaml, document) != source:
        return source, set()

    repaired: set[str] = set()
    for name, job in jobs.items():
        if not isinstance(name, str) or not isinstance(job, CommentedMap):
            continue
        steps = job.get("steps")
        if not isinstance(steps, CommentedSeq):
            continue
        builds = [
            index for index, step in enumerate(steps)
            if isinstance(step, CommentedMap) and _compiles(step, make_targets)
        ]
        if not builds or not _can_repair_job(job, builds[0], steps, make_targets):
            continue
        if any(step.get("id") == _CACHE_ID for step in steps):
            continue
        setup = _action_step("setup", pin, {"tools": "kache", "lock": _LOCK})
        restore = _action_step("kache-restore", pin, {"target": "native"})
        restore.insert(0, "id", _CACHE_ID)
        save = _action_step("kache-save", pin, {
            "key": f"${{{{ steps.{_CACHE_ID}.outputs.key }}}}",
            "cache-hit": f"${{{{ steps.{_CACHE_ID}.outputs.cache-hit }}}}",
        })
        steps.insert(builds[0], setup)
        steps.insert(builds[0] + 1, restore)
        steps.append(save)
        repaired.add(name)
    return (_yaml_text(yaml, document), repaired) if repaired else (source, repaired)


def _rewrite_setup_pins(source: str, pin: Pin) -> str:
    def replace(match: re.Match[str]) -> str:
        tail = match["tail"]
        version = _SETUP_VERSION.search(tail)
        if version is not None:
            tail = f"{tail[:version.start()]}{version['head']}{pin.version}{version['trailing']}"
        return f"{match['prefix']}{pin.sha}{tail}"

    return _SETUP_USES.sub(replace, source)


def _repair_config(root: Path, repository: Repository) -> tuple[Pin, str] | None:
    if str(repository.id) in _MANUAL_REPOS or (root / ".github").is_symlink():
        return None
    path = root / _LOCK
    if path.is_symlink():
        return None
    try:
        pin = load_pins().get("laputa-systems/buildlib")
        approved = _approved_tools()
        document = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {"schema": 1, "tools": {}}
    except (OSError, UnicodeError, ValueError):
        return None
    if pin is None or not all(tool in approved for tool in _CACHE_TOOLS):
        return None
    if not isinstance(document, dict) or set(document) != {"schema", "tools"}:
        return None
    locked = document["tools"]
    if type(document["schema"]) is not int or document["schema"] != 1 or not isinstance(locked, dict):
        return None
    if any(tool in locked and locked[tool] != approved[tool] for tool in _CACHE_TOOLS):
        return None
    locked.update({tool: approved[tool] for tool in _CACHE_TOOLS})
    return pin, json.dumps(document, indent=2, sort_keys=True) + "\n"


def _fix(root: Path, repository: Repository) -> dict[str, str]:
    if not (root / "Cargo.toml").is_file() or (config := _repair_config(root, repository)) is None:
        return {}
    pin, lock = config
    sources, problems = read_workflow_sources(root, repository)
    if problems:
        return {}
    plan: dict[str, str] = {}
    make_targets = _simple_make_targets(root)
    for path, source in sources:
        updated, repaired = _rewrite_workflow(source, pin, make_targets)
        if repaired:
            plan[path] = updated
    if plan:
        for path, source in sources:
            current = plan.get(path, source)
            rewritten = _rewrite_setup_pins(current, pin)
            if rewritten != current:
                plan[path] = rewritten
        plan[_LOCK] = lock
    return plan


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
    config = _repair_config(root, repository)
    make_targets = set() if config is None else _simple_make_targets(root)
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
        repaired = set() if config is None else _rewrite_workflow(source, config[0], make_targets)[1]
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
                fixable=name in repaired,
            ))
    return findings


def compile_cache_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require a persisted buildlib kache store for Cargo workflow jobs",
            TagPredicate(),
            _check,
            _fix,
            "ci(kache): persist the rust compilation cache",
            (_LOCK, ".github/workflows/*.yml", ".github/workflows/*.yaml"),
            _validate_workflows,
        ),
    )
