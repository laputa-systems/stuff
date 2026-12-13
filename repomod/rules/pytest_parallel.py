from __future__ import annotations

import posixpath
import re
import shlex
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Literal

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod.io import read_toml
from repomod.rules.lint import _makefile_parts, _root_makefile
from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "pytest-parallel"
_OWNED_RUNNER = "joshuarli-pytest-parallel"
_PRODUCER_REPO = "joshuarli/pytest-parallel"
_TEST_TARGETS = ("test", "test-ci")
_MAKE_INDIRECTION = re.compile(r"(?m)^\s*-?include\s|\$\(eval\b")
_PYTEST_PROGRAM = re.compile(r"pytest(?:-[0-9]+(?:\.[0-9]+)*)?\Z")
_PYTHON_PROGRAM = re.compile(r"python[0-9.]*\Z")
_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z_0-9]*=")
_REQUIREMENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
_DYNAMIC = re.compile(r"[$`]")
_SEGMENT_OPERATORS = frozenset({";", "&&", "||", "|", "&"})
_SHELLS = frozenset({"bash", "sh", "dash", "zsh", "ksh"})
_PREFIX_COMMANDS = frozenset({"env", "time", "command", "exec", "nohup"})
_RUNNERS = frozenset({"poetry", "pdm", "hatch", "rye"})
_UV_VALUE_OPTIONS = frozenset({
    "--python", "--project", "--directory", "--with", "--with-editable", "--with-requirements",
    "--index", "--index-url", "--extra-index-url", "--find-links", "--config-file", "--cache-dir",
    "--env-file", "--group", "--only-group", "--no-group", "--package", "--extra",
})
_MAX_SCRIPT_BYTES = 512 * 1024
_MAX_SCRIPT_DEPTH = 2


@dataclass(frozen=True, slots=True)
class _PytestCall:
    file: str
    directory: str | None
    bypass: str | None
    environment_bypass: str | None


@dataclass(frozen=True, slots=True)
class _Scan:
    calls: tuple[_PytestCall, ...]
    problems: tuple[tuple[str, str], ...]


def _normalize(value: str) -> str:
    return re.sub(r"[-_.]+", "-", value).casefold()


def _segments(line: str) -> list[list[str]]:
    try:
        lexer = shlex.shlex(line, posix=True, punctuation_chars=";&|")
        lexer.whitespace_split = True
        lexer.commenters = "#"
        tokens = list(lexer)
    except ValueError:
        return []
    segments: list[list[str]] = []
    current: list[str] = []
    for token in tokens:
        if token in _SEGMENT_OPERATORS:
            if current:
                segments.append(current)
            current = []
            continue
        current.append(token)
    if current:
        segments.append(current)
    return segments


def _command_tokens(tokens: list[str]) -> list[str]:
    index = 0
    while index < len(tokens):
        token = tokens[index]
        if _ASSIGNMENT.fullmatch(token) or token in _PREFIX_COMMANDS:
            index += 1
            continue
        break
    return tokens[index:]


def _module_pytest(tokens: list[str]) -> list[str] | None:
    for index, token in enumerate(tokens[:-1]):
        if token == "-m":
            return tokens[index + 2:] if tokens[index + 1] == "pytest" else None
    return None


def _coverage_pytest(tokens: list[str]) -> list[str] | None:
    if not tokens or tokens[0] != "run":
        return None
    return _module_pytest(tokens[1:])


def _uv_pytest(tokens: list[str]) -> list[str] | None:
    if not tokens or tokens[0] != "run":
        return None
    index = 1
    while index < len(tokens):
        token = tokens[index]
        if token == "--":
            return _pytest_arguments(tokens[index + 1:])
        if token.startswith("-") and "=" not in token:
            index += 2 if token in _UV_VALUE_OPTIONS else 1
            continue
        break
    return _pytest_arguments(tokens[index:])


def _pytest_arguments(tokens: list[str]) -> list[str] | None:
    tokens = _command_tokens(tokens)
    if not tokens:
        return None
    program = PurePosixPath(tokens[0]).name
    rest = tokens[1:]
    if _PYTEST_PROGRAM.fullmatch(program):
        return rest
    if _PYTHON_PROGRAM.fullmatch(program):
        return _module_pytest(rest)
    if program in {"uv", "uvx"}:
        return _uv_pytest(rest)
    if program == "coverage":
        return _coverage_pytest(rest)
    if program in _RUNNERS:
        return _runner_pytest(rest)
    return None


def _runner_pytest(tokens: list[str]) -> list[str] | None:
    if not tokens or tokens[0] != "run":
        return None
    return _pytest_arguments(tokens[1:])


def _bypass(arguments: list[str]) -> str | None:
    index = 0
    while index < len(arguments):
        token = arguments[index]
        if token == "--serial":
            return "--serial"
        if token in {"-j", "--jobs"}:
            value = arguments[index + 1] if index + 1 < len(arguments) else None
            if value == "0":
                return f"{token} 0"
            index += 2
            continue
        if token in {"-j0", "--jobs=0"}:
            return token
        if token == "-p":
            value = arguments[index + 1] if index + 1 < len(arguments) else None
            if value is not None and value.casefold() == "no:parallel":
                return "-p no:parallel"
            index += 2
            continue
        if token.casefold() == "-pno:parallel":
            return "-p no:parallel"
        if token == "-n" or token == "--numprocesses" or token.startswith(("-n", "--numprocesses=")):
            return "-n/--numprocesses"
        index += 1
    return None


def _addopts_bypass(value: str) -> str | None:
    try:
        arguments = shlex.split(value)
    except ValueError:
        return None
    return _bypass(arguments)


def _script_path(tokens: list[str], directory: str, root: Path) -> Path | None:
    tokens = _command_tokens(tokens)
    if not tokens:
        return None
    program = PurePosixPath(tokens[0]).name
    candidate: str | None = None
    if program in _SHELLS:
        arguments = [token for token in tokens[1:] if not token.startswith("-")]
        candidate = arguments[0] if arguments else None
    elif tokens[0].startswith(("./", "../")) or "/" in tokens[0]:
        candidate = tokens[0]
    if candidate is None or _DYNAMIC.search(candidate) or candidate.startswith("/"):
        return None
    relative = posixpath.normpath(posixpath.join(directory, candidate))
    if relative == ".." or relative.startswith(("../", "/")):
        return None
    path = root / relative
    if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(root.resolve()):
        return None
    return path


def _cd_directory(tokens: list[str], directory: str | None) -> str | None:
    if directory is None or len(tokens) != 2 or tokens[1].startswith("/") or tokens[1].startswith("~"):
        return None
    if _DYNAMIC.search(tokens[1]):
        return None
    relative = posixpath.normpath(posixpath.join(directory, tokens[1]))
    if relative == ".." or relative.startswith("../"):
        return None
    return relative


def _scan_script(
    root: Path,
    script: str,
    filename: str,
    directory: str,
    *,
    session: bool,
    depth: int,
    visited: set[str],
    environment_bypass: str | None,
) -> _Scan:
    calls: list[_PytestCall] = []
    problems: list[tuple[str, str]] = []
    current: str | None = directory
    joined = script.replace("\\\r\n", " ").replace("\\\n", " ")
    for line in joined.splitlines():
        line_directory = current
        for tokens in _segments(line):
            if not session and tokens and tokens[0][:1] in {"@", "-", "+"}:
                tokens = [tokens[0][1:], *tokens[1:]]
            first = tokens[0] if tokens else ""
            if first == "cd":
                line_directory = _cd_directory(tokens, line_directory)
                if session:
                    current = line_directory
                continue
            arguments = _pytest_arguments(tokens)
            if arguments is not None:
                call_directory = line_directory
                calls.append(_PytestCall(filename, call_directory, _bypass(arguments), environment_bypass))
                continue
            if depth >= _MAX_SCRIPT_DEPTH or line_directory is None:
                continue
            path = _script_path(tokens, line_directory, root)
            if path is None:
                continue
            relative = path.relative_to(root).as_posix()
            if relative in visited:
                continue
            try:
                if path.stat().st_size > _MAX_SCRIPT_BYTES:
                    continue
                source = path.read_text(encoding="utf-8")
            except (OSError, UnicodeError) as error:
                problems.append((relative, f"cannot read test script: {error}"))
                continue
            nested = _scan_script(
                root,
                source,
                relative,
                line_directory,
                session=True,
                depth=depth + 1,
                visited={*visited, relative},
                environment_bypass=environment_bypass,
            )
            calls.extend(nested.calls)
            problems.extend(nested.problems)
        if not session:
            current = directory
    return _Scan(tuple(calls), tuple(problems))


def _test_recipe(source: str) -> tuple[list[str], bool]:
    source = source.replace("\\\r\n", " ").replace("\\\n", " ")
    recipes, prerequisites = _makefile_parts(source)
    if not any(target in recipes for target in _TEST_TARGETS):
        return [], False
    seen: set[str] = set()
    queue = [target for target in _TEST_TARGETS if target in recipes]
    lines: list[str] = []
    while queue:
        name = queue.pop(0)
        if name in seen:
            continue
        seen.add(name)
        lines.extend(recipes.get(name, []))
        queue.extend(prerequisite for prerequisite in prerequisites.get(name, []) if prerequisite not in seen)
    return lines, _MAKE_INDIRECTION.search(source) is not None


def _run_directory(scope: object) -> str | None:
    if not isinstance(scope, dict):
        return None
    defaults = scope.get("defaults")
    run = defaults.get("run") if isinstance(defaults, dict) else None
    value = run.get("working-directory") if isinstance(run, dict) else None
    if not isinstance(value, str):
        return None
    return None if _DYNAMIC.search(value) else posixpath.normpath(value)


def _step_directory(document: dict[str, object], job: dict[str, object], step: dict[str, object]) -> str | None:
    if "working-directory" in step:
        value = step["working-directory"]
        if not isinstance(value, str):
            return None
        return None if _DYNAMIC.search(value) else posixpath.normpath(value)
    for scope in (job, document):
        directory = _run_directory(scope)
        if directory is not None:
            return directory
    return "."


def _environment(scope: object, key: str) -> tuple[str | None, bool]:
    if not isinstance(scope, dict):
        return None, False
    environment = scope.get("env")
    if not isinstance(environment, dict) or key not in environment:
        return None, False
    value = environment.get(key)
    if not isinstance(value, str):
        return None, True
    if _DYNAMIC.search(value):
        return None, True
    return value, False


def _environment_pytest_addopts(
    document: dict[str, object], job: dict[str, object], step: dict[str, object]
) -> tuple[str | None, bool]:
    for scope in (step, job, document):
        found, unresolved = _environment(scope, "PYTEST_ADDOPTS")
        if found is not None or unresolved:
            return found, unresolved
    return None, False


def _dependency_lists(document: dict[str, object]) -> list[object]:
    values: list[object] = []
    metadata = document.get("project")
    if isinstance(metadata, dict):
        values.append(metadata.get("dependencies"))
        optional = metadata.get("optional-dependencies")
        if isinstance(optional, dict):
            values.extend(optional.values())
    groups = document.get("dependency-groups")
    if isinstance(groups, dict):
        values.extend(groups.values())
    tool = document.get("tool")
    uv = tool.get("uv") if isinstance(tool, dict) else None
    if isinstance(uv, dict):
        values.append(uv.get("dev-dependencies"))
    return values


def _runner_state(path: Path) -> tuple[Literal["declared", "absent", "unknown"], str | None]:
    document, error = read_toml(path)
    if document is None:
        return "unknown", error
    unknown = False
    for value in _dependency_lists(document):
        if value is None:
            continue
        if not isinstance(value, list):
            unknown = True
            continue
        for item in value:
            if isinstance(item, str):
                match = _REQUIREMENT.match(item.strip())
                if match is not None and _normalize(match.group(0)) == _OWNED_RUNNER:
                    return "declared", None
            else:
                unknown = True
    return ("unknown" if unknown else "absent"), None


def _addopts_bypass_for(path: Path) -> str | None:
    document, _error = read_toml(path)
    if document is None:
        return None
    tool = document.get("tool")
    pytest = tool.get("pytest") if isinstance(tool, dict) else None
    ini = pytest.get("ini_options") if isinstance(pytest, dict) else None
    value = ini.get("addopts") if isinstance(ini, dict) else None
    if not isinstance(value, str):
        return None
    return _addopts_bypass(value)


def _project(root: Path, directory: str) -> tuple[Path | None, str | None]:
    normalized = posixpath.normpath(directory)
    if normalized.startswith("/"):
        return None, "pytest runs with an absolute working directory outside the repository"
    if normalized == ".." or normalized.startswith("../"):
        return None, "pytest runs outside the repository"
    candidate = root if normalized == "." else root / normalized
    for current in (candidate, *candidate.parents):
        pyproject = current / "pyproject.toml"
        if pyproject.is_symlink():
            return None, f"{pyproject.relative_to(root).as_posix()} is a symlink and is not followed"
        if pyproject.is_file():
            return pyproject, None
        if current == root:
            break
    return None, None


def _check(root: Path, repository: Repository) -> list[Finding]:
    if str(repository.id) == _PRODUCER_REPO:
        return []
    findings: list[Finding] = []
    calls: list[_PytestCall] = []
    problems: list[tuple[str, str]] = []

    sources, source_problems = read_workflow_sources(root, repository)
    problems.extend(source_problems)
    yaml = YAML(typ="safe")
    for path, source in sources:
        try:
            document = yaml.load(source)
        except YAMLError as error:
            problems.append((path, f"cannot parse workflow YAML: {error}"))
            continue
        if not isinstance(document, dict):
            problems.append((path, "cannot determine the workflow jobs"))
            continue
        jobs = document.get("jobs")
        if not isinstance(jobs, dict):
            continue
        for job in jobs.values():
            if not isinstance(job, dict):
                continue
            steps = job.get("steps")
            if not isinstance(steps, list):
                continue
            for step in steps:
                if not isinstance(step, dict):
                    continue
                command = step.get("run")
                if not isinstance(command, str):
                    continue
                directory = _step_directory(document, job, step)
                environment_addopts, environment_unknown = _environment_pytest_addopts(document, job, step)
                if directory is None:
                    arguments: list[str] | None = None
                    for tokens in _segments(command):
                        found = _pytest_arguments(tokens)
                        if found is not None:
                            arguments = found
                            break
                    if arguments is not None:
                        problems.append((path, "cannot resolve the working directory of a pytest step"))
                    continue
                environment_bypass = _addopts_bypass(environment_addopts or "")
                scan = _scan_script(
                    root,
                    command,
                    path,
                    directory,
                    session=True,
                    depth=0,
                    visited=set(),
                    environment_bypass=environment_bypass,
                )
                calls.extend(scan.calls)
                problems.extend(scan.problems)
                if environment_unknown and scan.calls:
                    problems.append((path, "cannot determine PYTEST_ADDOPTS for a pytest step"))

    makefile = _root_makefile(root)
    if makefile is not None and makefile.is_symlink():
        problems.append((makefile.name, "Makefile is a symlink and is not followed"))
    elif makefile is not None and makefile.is_file():
        try:
            makefile_source = makefile.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as error:
            problems.append((makefile.name, f"cannot read Make recipes: {error}"))
        else:
            lines, indirection = _test_recipe(makefile_source)
            if indirection:
                problems.append(
                    (makefile.name, "root Makefile uses includes or eval; its test recipes need manual inspection")
                )
            for line in lines:
                scan = _scan_script(
                    root,
                    line,
                    makefile.name,
                    ".",
                    session=False,
                    depth=0,
                    visited=set(),
                    environment_bypass=None,
                )
                calls.extend(scan.calls)
                problems.extend(scan.problems)

    findings.extend(operational(repository, _RULE, path, message) for path, message in problems)
    addopts_reported: set[Path] = set()
    for call in calls:
        if call.directory is None:
            findings.append(
                operational(repository, _RULE, call.file, "cannot resolve the working directory of a pytest run")
            )
            continue
        pyproject, problem = _project(root, call.directory)
        if problem is not None:
            findings.append(operational(repository, _RULE, call.file, problem))
            continue
        if pyproject is None:
            findings.append(
                violation(
                    repository,
                    _RULE,
                    call.file,
                    "runs pytest with no pyproject.toml declaring the owned joshuarli-pytest-parallel runner",
                    severity="warning",
                )
            )
            continue
        relative = pyproject.relative_to(root).as_posix()
        state, error = _runner_state(pyproject)
        if state == "unknown":
            findings.append(
                operational(
                    repository,
                    _RULE,
                    relative,
                    f"cannot determine whether joshuarli-pytest-parallel is declared: {error or 'unsupported entries'}",
                )
            )
            continue
        if state == "absent":
            findings.append(
                violation(
                    repository,
                    _RULE,
                    call.file,
                    f"runs pytest without the owned joshuarli-pytest-parallel runner in {relative}; "
                    "add it to the project's dev dependencies",
                    severity="warning",
                )
            )
            continue
        bypass = call.bypass or call.environment_bypass
        if bypass is not None:
            findings.append(
                violation(
                    repository,
                    _RULE,
                    call.file,
                    f"runs pytest with {bypass}, which bypasses the pytest-parallel network guard",
                    severity="warning",
                )
            )
            continue
        if pyproject in addopts_reported:
            continue
        addopts_bypass = _addopts_bypass_for(pyproject)
        if addopts_bypass is not None:
            addopts_reported.add(pyproject)
            findings.append(
                violation(
                    repository,
                    _RULE,
                    relative,
                    f"tool.pytest.ini_options.addopts runs pytest with {addopts_bypass}, "
                    "which bypasses the pytest-parallel network guard",
                    severity="warning",
                )
            )

    return findings


def pytest_parallel_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Require Python test suites to run pytest through the owned pytest-parallel runner",
            TagPredicate(all_of=frozenset({"python"})),
            _check,
            None,
            None,
            (),
        ),
    )
