"""Workflow steps that use repository scripts or actions before checkout."""

from __future__ import annotations

import re
import shlex
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

from repomod.rules.binary_release import _job_ranges, _step_end, _workflow_without_comments
from repomod.rules.workflow_settings import _key_value
from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

RULE = "workflow-script-checkout"
MESSAGE = "workflow step runs a repository script before checkout"
_LOCAL_ACTION_MESSAGE = "workflow step uses a local action before checkout"
_REVIEW = "; review repository, ref, path, conditions, workspace, and step effects before adding or changing checkout"
_LATER = "; a later checkout candidate is present in this job"
_ABSENT = "; no later checkout candidate was recognized in this job"

_STEPS = re.compile(r"^(?P<indent> +)steps:\s*$")
_CHECKOUT_ACTION = re.compile(r"^[\w.-]+/checkout(?:@|$)")
# Prior steps whose effect on the workspace the workflow text does not show: a later step may run a
# file they wrote, so the rule stays silent after them.
_OPAQUE_ACTION = re.compile(r"^actions/(?:download-artifact|cache(?:/restore)?)(?:@|$)")
_OPAQUE_COMMAND = re.compile(
    r"\b(?:git\s+(?:clone|checkout|init|worktree|switch|restore|archive)|tar\s+(?:-\w*x|x)|unzip|bsdtar|7z|"
    r"gh\s+(?:release|run)\s+download|wget|curl\s[^\n]*(?:-O\b|--remote-name)|rsync|cp\s+-\w*[rR]|ln\s)"
)
_ACTION_MANIFEST_WRITE = re.compile(
    r"(?P<mkdir>mkdir -p [\w./-]+\n[ \t]*)?"
    r"printf[ \t]+'[^'\n]*'[ \t]+'[^'\n]*'[ \t]*>[ \t]*(?:\./)?"
    r"(?P<directory>(?:[\w.-]+/)*)action\.ya?ml"
)
_HEREDOC = re.compile(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?")
_EXPRESSION = re.compile(r"\$\{\{\s*([^}]*?)\s*\}\}")
_WORKSPACE_PREFIXES = ("${GITHUB_WORKSPACE}/", "$GITHUB_WORKSPACE/")
_ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
_CD = re.compile(r"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+)(?:cd|pushd)\b", re.MULTILINE)
_SEPARATORS = frozenset({";", "&&", "||", "|", "&", "(", ")", "{", "}", "!", ";;", "|&"})
_PREFIXES = frozenset({"then", "do", "else", "elif", "if", "while", "until", "time", "exec", "sudo", "env", "command"})
_SHELLS = frozenset({"bash", "sh", "dash", "zsh", "ksh"})
_INTERPRETERS = _SHELLS | frozenset({"python", "python3", "node", "ruby", "perl", "source", "."})
_STOP_FLAGS = frozenset({"-c", "-m", "-e", "--command", "--eval"})
_SCRIPT_SUFFIXES = (".sh", ".bash", ".zsh", ".py", ".pl", ".rb", ".js", ".mjs", ".cjs", ".ts")
_WORKSPACE_DIRECTORIES = frozenset({"${{ github.workspace }}", "$GITHUB_WORKSPACE", "${GITHUB_WORKSPACE}"})
_UNSURE_PATH_CHARACTERS = frozenset("$*?[`=:")


@dataclass(frozen=True, slots=True)
class _Step:
    line: int
    text: str
    keys: dict[str, str]
    run: str | None


def _step_keys(lines: list[str], indentation: int) -> tuple[dict[str, str], str | None]:
    """Top-level keys of one step and the text of its run: value."""
    lines = [" " * (indentation + 1) + lines[0][indentation + 1 :], *lines[1:]]
    key_indentation = len(lines[0]) - len(lines[0].lstrip(" "))
    keys: dict[str, str] = {}
    run: str | None = None
    for index, line in enumerate(lines):
        parsed = _key_value(line)
        if parsed is None or parsed[0] != key_indentation:
            continue
        _, key, value = parsed
        keys[key] = value
        if key != "run":
            continue
        body = []
        for following in lines[index + 1 :]:
            if following.strip() and len(following) - len(following.lstrip(" ")) <= key_indentation:
                break
            body.append(following)
        if value[:1] in {"|", ">"}:
            run = "\n".join(body)
        else:
            run = "\n".join([value, *(item.strip() for item in body)])
    return keys, run


def _job_steps(lines: list[str], start: int, end: int) -> tuple[str, list[_Step]] | None:
    """The job header and its steps, or None for a job without a steps list."""
    steps_line = None
    steps_indent = 0
    for index in range(start, end):
        match = _STEPS.match(lines[index])
        if match is not None:
            steps_line, steps_indent = index, len(match.group("indent"))
            break
    if steps_line is None:
        return None
    steps: list[_Step] = []
    index = steps_line + 1
    while index < end:
        line = lines[index]
        stripped = line.lstrip(" ")
        indentation = len(line) - len(stripped)
        if not stripped:
            index += 1
            continue
        if indentation <= steps_indent and not stripped.startswith("-"):
            break
        if not stripped.startswith("-"):
            index += 1
            continue
        step_end = _step_end(lines, index, end, indentation)
        block = lines[index:step_end]
        keys, run = _step_keys(block, indentation)
        steps.append(_Step(index + 1, "\n".join(block), keys, run))
        index = step_end
    return "\n".join(lines[start:steps_line]), steps


def _logical_lines(run: str) -> Iterator[tuple[str, str]]:
    """Each logical shell line outside heredoc bodies, with the run text before it."""
    raw = run.splitlines()
    index = 0
    while index < len(raw):
        start = index
        parts: list[str] = [raw[index]]
        while parts[-1].rstrip().endswith("\\") and index + 1 < len(raw):
            parts[-1] = parts[-1].rstrip()[:-1]
            index += 1
            parts.append(raw[index])
        line = " ".join(part.strip() for part in parts)
        yield line, "\n".join(raw[:start])
        index += 1
        heredoc = _HEREDOC.search(line)
        if heredoc is not None:
            while index < len(raw) and raw[index].strip() != heredoc.group(1):
                index += 1
            index += 1


def _tokens(line: str) -> list[str] | None:
    line = _EXPRESSION.sub(
        lambda match: "$GITHUB_WORKSPACE" if match.group(1) == "github.workspace" else "$__EXPRESSION__",
        line,
    )
    lexer = shlex.shlex(line, posix=True, punctuation_chars=";&|()!")
    lexer.whitespace_split = True
    lexer.commenters = "#"
    try:
        return list(lexer)
    except ValueError:
        return None


def _repository_path(token: str, *, command: bool) -> str | None:
    """The repository-relative path a command word or script argument surely names, or None."""
    workspace = next((prefix for prefix in _WORKSPACE_PREFIXES if token.startswith(prefix)), None)
    if workspace is not None:
        path = token.removeprefix(workspace)
    elif token.startswith("./"):
        path = token[2:]
    elif token.endswith(_SCRIPT_SUFFIXES) and ("/" in token or not command):
        path = token
    else:
        return None
    path = path.removeprefix("./")
    if (
        not path
        or path.startswith(("/", "~", "-", "../"))
        or "/../" in path
        or not _UNSURE_PATH_CHARACTERS.isdisjoint(path)
    ):
        return None
    return path


def _script_argument(tokens: list[str], start: int, command: str) -> tuple[str | None, str]:
    """The repository path an interpreter runs and the argument that names it."""
    index = start
    while index < len(tokens):
        token = tokens[index]
        if token in _SEPARATORS:
            return None, ""
        if not token.startswith(("-", "+")) or token in {"-", "--"}:
            return _repository_path(token, command=False), token
        if token in _STOP_FLAGS or (command in _SHELLS and not token.startswith("--") and "c" in token[1:]):
            return None, ""
        takes_argument = command in _SHELLS and not token.startswith("--") and token[-1] in "oO"
        index += 2 if takes_argument else 1
    return None, ""


@dataclass(frozen=True, slots=True)
class _Script:
    path: str
    # Anchored to the workspace, so no change of directory can move it.
    anchored: bool
    # An earlier command on the same line changed directory.
    moved: bool


def _scripts(line: str) -> list[_Script]:
    """Repository paths the line executes."""
    tokens = _tokens(line)
    if tokens is None:
        return []
    found: list[_Script] = []
    at_command = True
    moved = False
    for index, token in enumerate(tokens):
        if token in _SEPARATORS:
            at_command = True
            continue
        if not at_command or token in _PREFIXES or _ASSIGNMENT.match(token) is not None:
            continue
        at_command = False
        if token in {"cd", "pushd", "popd"}:
            moved = True
            continue
        if token in _INTERPRETERS:
            path, argument = _script_argument(tokens, index + 1, token)
        else:
            path, argument = _repository_path(token, command=True), token
        if path is not None:
            found.append(_Script(path, argument.startswith(_WORKSPACE_PREFIXES), moved))
    return found


def _mentioned(path: str, text: str) -> bool:
    """Whether earlier text names the script's top directory or file, so it may have created it."""
    names = {path.split("/", 1)[0], path.rsplit("/", 1)[-1]}
    return any(re.search(rf"(?<![\w.-]){re.escape(name)}(?![\w-])", text) for name in names if name)


def _scoped_value(keys: dict[str, str], key: str, header: str, prelude: str) -> str | None:
    value = keys.get(key)
    if value is not None:
        return value
    for scope in (header, prelude):
        match = re.search(rf"^\s+{key}:\s*(.+?)\s*$", scope, re.MULTILINE)
        if match is not None:
            found = match.group(1)
            assert isinstance(found, str)
            return found.strip("'\"")
    return None


def _shell_step(keys: dict[str, str], header: str, prelude: str) -> bool:
    shell = _scoped_value(keys, "shell", header, prelude)
    return shell is None or shell.split()[0].rsplit("/", 1)[-1] in _SHELLS


def _relative_base_unknown(keys: dict[str, str], header: str, prelude: str) -> bool:
    directory = _scoped_value(keys, "working-directory", header, prelude)
    return directory is not None and directory.rstrip("/") not in _WORKSPACE_DIRECTORIES


def _step_runs_script(run: str, prior: str, relative_unknown: bool) -> bool | None:
    """True when the step runs an unwritten repository script, None when it makes later steps opaque."""
    for line, before in _logical_lines(run):
        if _OPAQUE_COMMAND.search(line) is not None:
            return None
        changed_directory = _CD.search(before) is not None
        for script in _scripts(line):
            if not script.anchored and (script.moved or relative_unknown or changed_directory):
                continue
            if not _mentioned(script.path, prior + "\n" + before):
                return True
    return False


def _written_action_directory(run: str, keys: dict[str, str], header: str, prelude: str) -> str | None:
    write = _ACTION_MANIFEST_WRITE.fullmatch(run.strip())
    if write is None or (write["mkdir"] is not None and not keys["run"].startswith("|")):
        return None
    shell = _scoped_value(keys, "shell", header, prelude)
    if (shell is not None and shell not in _SHELLS) or "if" in keys or "continue-on-error" in keys:
        return None
    directory = write["directory"]
    assert isinstance(directory, str)
    return directory.rstrip("/")


def _job_findings(
    repository: Repository, path: str, header: str, steps: list[_Step], prelude: str
) -> list[Finding]:
    if re.search(r"^    uses:", header, re.MULTILINE):
        return []
    findings: list[Finding] = []
    prior = ""
    written_action_directories: set[str] = set()
    # The scan stops at the first checkout, so any finding precedes every candidate.
    later_checkout = any(_CHECKOUT_ACTION.match(step.keys.get("uses", "")) for step in steps)
    guidance = (_LATER if later_checkout else _ABSENT) + _REVIEW
    for step in steps:
        action = step.keys.get("uses", "")
        if _CHECKOUT_ACTION.match(action) or _OPAQUE_ACTION.match(action):
            break
        if action.startswith("./") and action.removeprefix("./").rstrip("/") not in written_action_directories:
            findings.append(violation(repository, RULE, path, _LOCAL_ACTION_MESSAGE + guidance, line=step.line))
        if step.run is not None and _shell_step(step.keys, header, prelude):
            relative_unknown = _relative_base_unknown(step.keys, header, prelude)
            runs = _step_runs_script(step.run, prior, relative_unknown)
            if runs is None:
                break
            if runs:
                findings.append(violation(repository, RULE, path, MESSAGE + guidance, line=step.line))
            if not relative_unknown:
                directory = _written_action_directory(step.run, step.keys, header, prelude)
                if directory is not None:
                    written_action_directories.add(directory)
        prior += "\n" + step.text
    return findings


def _workflow_findings(repository: Repository, path: str, source: str) -> list[Finding]:
    clean = _workflow_without_comments(source)
    lines = clean.splitlines()
    jobs = _job_ranges(clean)
    prelude = "\n".join(lines[: jobs[0][1]]) if jobs else ""
    findings: list[Finding] = []
    for _, start, end in jobs:
        parsed = _job_steps(lines, start, end)
        if parsed is not None:
            findings.extend(_job_findings(repository, path, parsed[0], parsed[1], prelude))
    return findings


def _script_checkout_findings(root: Path, repository: Repository) -> list[Finding]:
    sources, problems = read_workflow_sources(root)
    findings = [operational(repository, RULE, path, message) for path, message in problems]
    for path, source in sources:
        findings.extend(_workflow_findings(repository, path, source))
    return findings


def workflow_checkout_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            RULE,
            "Require a checkout before a workflow step uses a repository script or local action",
            TagPredicate(),
            _script_checkout_findings,
            None,
            None,
            (),
        ),
    )
