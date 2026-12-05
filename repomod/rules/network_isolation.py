from __future__ import annotations

import os
import posixpath
import re
import shlex
from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
from typing import Literal

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_RULE = "test-network-isolation"
_MAX_SCRIPT_BYTES = 512 * 1024
_MAX_DEPTH = 4
_MAX_LOGICAL_LINES = 200
_MAX_EXPANSION = 8
_MAX_CASE_LINE = 4096
_SHOWN_COMMAND = 80
_PLACEHOLDER = "$(...)"

_SHELLS = frozenset({"bash", "dash", "ksh", "sh", "zsh"})
_MAKES = frozenset({"gmake", "make"})
_CONTAINER_ENGINES = frozenset({"docker", "nerdctl", "podman"})
_SCRIPT_RUNNERS = frozenset({"pdm", "poetry", "rye", "hatch", "uv", "uvx", "coverage"})
_PACKAGE_MANAGERS = frozenset({"bun", "npm", "pnpm", "yarn"})
_INERT = frozenset({
    ":", "[", "[[", "]]", "awk", "basename", "break", "cat", "cd", "chmod", "chown", "cksum", "cmp",
    "comm", "continue", "cp", "cut", "date", "df", "diff", "dirname", "du", "echo", "exit", "expr",
    "false", "file", "getconf", "grep", "gunzip", "gzip", "head", "hostname", "id", "install",
    "jaq", "jq", "kill", "ldd", "ln", "ls", "lsof", "mkdir", "mktemp", "mv", "nm", "nproc",
    "objdump", "od", "otool", "paste", "pgrep", "pkg-config", "printf", "ps", "pwd", "read",
    "readelf", "readlink", "realpath", "return", "rg", "rm", "rmdir", "sed", "seq", "set",
    "sha256sum", "sha512sum", "shasum", "shift", "shopt", "sleep", "sort", "stat", "strip",
    "sysctl", "tail", "tar", "tee", "test", "touch", "tr", "trap", "true", "type", "ulimit",
    "umask", "uname", "uniq", "unset", "unzip", "wait", "wc", "whoami", "xz", "zstd",
})
_EXECUTING_FINDERS = frozenset({"-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"})
_GIT_NETWORK = frozenset({"clone", "fetch", "ls-remote", "pull", "push", "remote", "submodule"})
_CONTAINER_RUNS = frozenset({"build", "create", "run"})
_CONTAINER_INERT = frozenset({
    "cp", "images", "info", "inspect", "kill", "load", "logs", "ls", "network", "ps", "rm", "rmi",
    "save", "stop", "tag", "version", "volume", "wait",
})
_CONTAINER_GROUPS = frozenset({"buildx", "container", "image"})
_CONTAINER_GLOBAL_VALUES = frozenset({"--config", "--context", "-c", "--host", "-H", "--log-level", "-l"})
_DENIED_NETWORK = frozenset({"--network=none", "--net=none"})
_NETWORK_FLAGS = frozenset({"--network", "--net"})
_UNSHARE_VALUES = frozenset({
    "--load-interp", "--map-group", "--map-groups", "--map-user", "--map-users", "--propagation",
    "--root", "--setgid", "--setgroups", "--setuid", "--wd", "-G", "-R", "-S", "-l", "-w",
})
_SUDO_VALUES = frozenset({"-C", "-D", "-g", "-h", "-p", "-R", "-r", "-T", "-t", "-U", "-u"})
_NAMED_DENY_PROFILES = frozenset({"no-internet", "no-network"})
_SANDBOX_VALUES = frozenset({"-D", "-f", "-n", "-p"})
_MAKE_VALUES = frozenset({"-C", "--directory", "-f", "--file", "--makefile", "-I", "--include-dir", "-o", "-W"})
_PACKAGE_VALUES = frozenset({"-C", "--cwd", "--dir", "--filter", "-F", "--prefix", "-w", "--workspace"})
_KEYWORDS = frozenset({
    "!", "(", ")", "{", "}", "do", "done", "elif", "else", "esac", "exec", "fi", "if", "nohup",
    "then", "time", "until", "while",
})

_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z_0-9]*(?:\[[^\]]*\])?\+?=")
_DYNAMIC = re.compile(r"[$\x60]")
_SEPARATOR = re.compile(r"[;&|]+")
_REDIRECTION = re.compile(r"[0-9]*(?:[<>]&[0-9-]+|&>>?|>&)")
_REDIRECT_TOKEN = re.compile(r"[0-9]*(?:>>?|<<?|>\|)(.*)")
_CASE_WORD = r"(?:[^\s()|;&'\"]|'[^']*'|\"[^\"]*\")+"
_CASE_ALTERNATIVES = re.compile(rf"(?<![\w$])({_CASE_WORD}(?:\|{_CASE_WORD})+)\)")
_FUNCTION = re.compile(r"[A-Za-z_][A-Za-z_0-9:.-]*\(\)")
_BRACED_NAME = re.compile(r"\$\{[A-Za-z_][A-Za-z_0-9]*\}")
_SHELL_REFERENCE = re.compile(r"\$(?:\{([A-Za-z_][A-Za-z_0-9]*)\}|([A-Za-z_][A-Za-z_0-9]*))")
_MAKE_REFERENCE = re.compile(r"(?<!\$)\$[({]([A-Za-z_][A-Za-z_0-9.-]*)[)}]")
_DENY_NETWORK = re.compile(r"\(\s*deny\s+network(?:\*|-outbound)\s*\)")
_DENY_DEFAULT = re.compile(r"\(\s*deny\s+default\s*\)")
_ALLOW_NETWORK = re.compile(r"\(\s*allow\s+network")
_PYTEST_PROGRAM = re.compile(r"pytest(?:-[0-9]+(?:\.[0-9]+)*)?")
_PYTHON_PROGRAM = re.compile(r"python[0-9.]*")
_MAKE_CONDITIONAL = re.compile(r"\s*(?:ifeq|ifneq|ifdef|ifndef|else|endif)\b")
_MAKE_DEFINE = re.compile(r"\s*(?:(?:export|override)\s+)*define\b")
_MAKE_ENDEF = re.compile(r"\s*endef\b")
_MAKE_VARIABLE = re.compile(
    r"\s*(?:(?:export|override|private)\s+)*([A-Za-z_][A-Za-z_0-9.-]*)\s*(:::=|::=|:=|\?=|\+=|!=|=)\s*(.*)"
)
_MAKE_RULE = re.compile(r"([^:=#\s][^:=#]*?)\s*(::?)(?!=)(.*)")
_MAKEFILE_NAMES = ("GNUmakefile", "makefile", "Makefile")
_SHELL_FUNCTION = re.compile(
    r"(?m)^[ \t]*(?:function[ \t]+([A-Za-z_][A-Za-z_0-9:.-]*)|([A-Za-z_][A-Za-z_0-9:.-]*)[ \t]*\(\))"
)


type _Effect = Literal["denied", "exposed", "inert"]


@dataclass(frozen=True, slots=True)
class _Exposure:
    file: str
    command: str


@dataclass(slots=True)
class _Scan:
    tests: bool = False
    exposures: list[_Exposure] = field(default_factory=list)
    denied_arguments: bool = False
    exposed_arguments: bool = False

    def absorb(self, other: _Scan) -> None:
        self.exposures.extend(other.exposures)
        self.denied_arguments = self.denied_arguments or other.denied_arguments
        self.exposed_arguments = self.exposed_arguments or other.exposed_arguments


@dataclass(frozen=True, slots=True)
class _Makefile:
    path: str
    directory: str
    recipes: dict[str, list[str]]
    prerequisites: dict[str, list[str]]
    variables: dict[str, str]
    default: str | None


def _program(token: str) -> str:
    return PurePosixPath(token).name


def _replace_substitutions(line: str) -> str:
    output: list[str] = []
    index = 0
    while index < len(line):
        if line.startswith("$(", index):
            depth = 0
            end = index + 1
            while end < len(line):
                if line[end] == "(":
                    depth += 1
                elif line[end] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            output.append(_PLACEHOLDER)
            index = end + 1
            continue
        if line.startswith("${", index):
            depth = 0
            end = index + 1
            while end < len(line):
                if line[end] == "{":
                    depth += 1
                elif line[end] == "}":
                    depth -= 1
                    if depth == 0:
                        break
                end += 1
            reference = line[index:end + 1]
            output.append(reference if _BRACED_NAME.fullmatch(reference) else _PLACEHOLDER)
            index = end + 1
            continue
        if line.startswith("$#", index):
            output.append(_PLACEHOLDER)
            index += 2
            continue
        if line[index] == "\x60":
            end = line.find("\x60", index + 1)
            output.append(_PLACEHOLDER)
            index = len(line) if end < 0 else end + 1
            continue
        output.append(line[index])
        index += 1
    return "".join(output)


def _tokens(line: str) -> list[str] | None:
    lexer = shlex.shlex(line, posix=True, punctuation_chars=";&|")
    lexer.whitespace_split = True
    lexer.commenters = "#"
    try:
        return list(lexer)
    except ValueError:
        return None


def _segments(line: str) -> list[list[str]]:
    prepared = _REDIRECTION.sub(" ", _replace_substitutions(line))
    if len(prepared) <= _MAX_CASE_LINE:
        prepared = _CASE_ALTERNATIVES.sub(lambda match: match.group(1).replace("|", ",") + ")", prepared)
    tokens = _tokens(prepared) or []
    segments: list[list[str]] = []
    current: list[str] = []
    for token in tokens:
        if _SEPARATOR.fullmatch(token):
            if current:
                segments.append(current)
            current = []
        else:
            current.append(token)
    if current:
        segments.append(current)
    return segments


def _heredoc_delimiter(tokens: list[str]) -> str | None:
    for index, token in enumerate(tokens):
        if token.startswith("<<") and not token.startswith("<<<"):
            delimiter = token[2:].lstrip("-")
            if delimiter:
                return delimiter
            return tokens[index + 1] if index + 1 < len(tokens) else None
    return None


def _logical_lines(source: str) -> list[str]:
    lines: list[str] = []
    pending: list[str] = []
    heredoc: str | None = None
    for raw in source.replace("\r\n", "\n").split("\n"):
        if heredoc is not None:
            if raw.strip() == heredoc:
                heredoc = None
            continue
        pending.append(raw)
        joined = "\n".join(pending)
        if joined.endswith("\\"):
            pending[-1] = raw[:-1]
            continue
        if _tokens(joined) is None and len(pending) < _MAX_LOGICAL_LINES:
            continue
        pending = []
        heredoc = _heredoc_delimiter(_tokens(joined) or [])
        lines.append(joined)
    if pending:
        lines.append("\n".join(pending))
    return lines


def _skip_options(tokens: list[str], values: frozenset[str]) -> list[str]:
    index = 0
    while index < len(tokens) and tokens[index].startswith("-") and tokens[index] != "-":
        index += 2 if tokens[index] in values else 1
    return tokens[index:]


def _shell_syntax(token: str) -> bool:
    case_label = token.endswith(")") and "(" not in token.lstrip("(") and not token.startswith("$")
    return (
        case_label
        or token in _KEYWORDS
        or token == "function"
        or _ASSIGNMENT.match(token) is not None
        or _FUNCTION.fullmatch(token) is not None
    )


def _strip_prefix(tokens: list[str]) -> list[str]:
    while tokens:
        head = tokens[0]
        name = _program(head)
        if _ASSIGNMENT.match(head) and head.partition("=")[2].startswith("(") and not head.endswith(")"):
            end = next((index for index, token in enumerate(tokens) if token.endswith(")")), len(tokens) - 1)
            tokens = tokens[end + 1:]
        elif _shell_syntax(head):
            tokens = tokens[1:]
        elif head.startswith("(") and len(head) > 1:
            tokens = [head[1:], *tokens[1:]]
        elif (redirect := _REDIRECT_TOKEN.fullmatch(head)) is not None:
            tokens = tokens[1:] if redirect.group(1) else tokens[2:]
        elif head == "case":
            tokens = tokens[tokens.index("in") + 1:] if "in" in tokens else []
        elif head in {"declare", "export", "for", "local", "readonly", "select", "typeset"}:
            return []
        elif head == "command":
            if tokens[1:2] in (["-v"], ["-V"]):
                return []
            tokens = tokens[1:]
        elif name == "env":
            tokens = _skip_options(tokens[1:], frozenset({"-u", "--unset", "-C", "--chdir", "-S"}))
        elif name == "sudo":
            tokens = _skip_options(tokens[1:], _SUDO_VALUES)
        elif name == "nice":
            tokens = _skip_options(tokens[1:], frozenset({"-n", "--adjustment"}))
        elif name == "timeout":
            rest = _skip_options(tokens[1:], frozenset({"-k", "--kill-after", "-s", "--signal"}))
            tokens = rest[1:]
        else:
            return tokens
    return tokens


def _unshare_denies(arguments: list[str]) -> bool:
    index = 0
    while index < len(arguments):
        token = arguments[index]
        if token == "--" or not token.startswith("-") or token == "-":
            return False
        if token == "--net" or token.startswith("--net="):
            return True
        if token.startswith("--"):
            index += 2 if token in _UNSHARE_VALUES else 1
            continue
        letters = token[1:]
        for position, letter in enumerate(letters):
            if letter == "n":
                return True
            if f"-{letter}" in _UNSHARE_VALUES:
                if position == len(letters) - 1:
                    index += 1
                break
        index += 1
    return False


def _bwrap_denies(arguments: list[str]) -> bool:
    return "--unshare-net" in arguments or ("--unshare-all" in arguments and "--share-net" not in arguments)


def _container_effect(arguments: list[str]) -> _Effect:
    rest = _skip_options(arguments, _CONTAINER_GLOBAL_VALUES)
    if rest and rest[0] in _CONTAINER_GROUPS:
        rest = rest[1:]
    if not rest:
        return "exposed"
    if rest[0] in _CONTAINER_INERT:
        return "inert"
    if rest[0] not in _CONTAINER_RUNS:
        return "exposed"
    options = rest[1:]
    for index, token in enumerate(options):
        if token in _DENIED_NETWORK:
            return "denied"
        if token in _NETWORK_FLAGS and options[index + 1:index + 2] == ["none"]:
            return "denied"
    return "exposed"


def _denied_profile(text: str) -> bool:
    if _DENY_DEFAULT.search(text) is not None and _ALLOW_NETWORK.search(text) is None:
        return True
    return _DENY_NETWORK.search(text) is not None


def _variable(value: str, variables: Mapping[str, str]) -> str:
    match = _SHELL_REFERENCE.fullmatch(value)
    if match is None:
        return value
    return variables.get(match.group(1) or match.group(2), value)


def _inline_script(arguments: list[str]) -> str | None:
    index = 0
    while index < len(arguments) and arguments[index].startswith(("-", "+")) and arguments[index] != "--":
        token = arguments[index]
        if token in {"-o", "+o"}:
            index += 2
            continue
        if not token.startswith("--") and "c" in token[1:]:
            return arguments[index + 1] if index + 1 < len(arguments) else None
        index += 1
    return None


def _make_targets(arguments: list[str]) -> tuple[list[str], str | None, str | None]:
    targets: list[str] = []
    directory: str | None = None
    makefile: str | None = None
    index = 0
    while index < len(arguments):
        token = arguments[index]
        if token in _MAKE_VALUES:
            value = arguments[index + 1] if index + 1 < len(arguments) else ""
            if token in {"-C", "--directory"}:
                directory = value
            elif token in {"-f", "--file", "--makefile"}:
                makefile = value
            index += 2
            continue
        if token.startswith("--directory="):
            directory = token.partition("=")[2]
        elif token.startswith(("--file=", "--makefile=")):
            makefile = token.partition("=")[2]
        elif token.startswith("-C") and len(token) > 2:
            directory = token[2:]
        elif token.startswith("-f") and len(token) > 2:
            makefile = token[2:]
        elif not token.startswith("-") and "=" not in token and not token.isdigit():
            targets.append(token)
        index += 1
    return targets, directory, makefile


def _package_script(arguments: list[str]) -> str | None:
    rest = _skip_options(arguments, _PACKAGE_VALUES)
    if not rest:
        return None
    if rest[0] in {"run", "run-script"}:
        rest = _skip_options(rest[1:], _PACKAGE_VALUES)
        return rest[0] if rest else None
    if rest[0] == "exec":
        rest = _skip_options(rest[1:], _PACKAGE_VALUES)
        return _program(rest[0]) if rest else None
    return rest[0]


def _test_invocation(tokens: list[str]) -> bool:
    if not tokens:
        return False
    name = _program(tokens[0])
    rest = tokens[1:]
    if name in _MAKES:
        return any(target == "test" or target.startswith("test-") for target in _make_targets(rest)[0])
    if name == "cargo":
        words = [token for token in rest if not token.startswith(("-", "+"))]
        return bool(words) and words[0] in {"nextest", "test"}
    if _PYTEST_PROGRAM.fullmatch(name) or name in {"ctest", "vitest"}:
        return True
    if _PYTHON_PROGRAM.fullmatch(name) or name in _SCRIPT_RUNNERS:
        modules = [rest[index + 1] for index, token in enumerate(rest[:-1]) if token == "-m"]
        return any(module in {"pytest", "unittest"} for module in modules) or any(
            _PYTEST_PROGRAM.fullmatch(_program(token)) for token in rest
        )
    if name in _PACKAGE_MANAGERS:
        script = _package_script(rest)
        return script is not None and (script in {"test", "vitest"} or script.startswith("test:"))
    if name == "node":
        return any(token == "--test" or token.startswith("--test-") for token in rest)
    if name in {"deno", "go", "swift"}:
        return rest[:1] == ["test"]
    if name == "zig":
        return rest[:2] == ["build", "test"]
    if name in _SHELLS or name in _CONTAINER_ENGINES or name in {"bwrap", "sandbox-exec", "unshare"}:
        for index in range(1, len(tokens)):
            token = tokens[index]
            if " " in token and any(_test_invocation(_strip_prefix(segment)) for segment in _segments(token)):
                return True
            if _test_invocation(_strip_prefix(tokens[index:])):
                return True
    return False


def _inert(name: str, arguments: list[str]) -> bool:
    if name in _INERT:
        return True
    if name == "git":
        words = _skip_options(arguments, frozenset({"-C", "-c", "--git-dir", "--work-tree"}))
        return bool(words) and words[0] not in _GIT_NETWORK
    if name in {"fd", "find"}:
        for index, token in enumerate(arguments):
            if token in _EXECUTING_FINDERS:
                executed = _strip_prefix(arguments[index + 1:])
                if not executed or not _inert(_program(executed[0]), executed[1:]):
                    return False
        return True
    return False


def _expand(text: str, variables: Mapping[str, str], depth: int = 0) -> str:
    def replace(match: re.Match[str]) -> str:
        value = variables.get(match.group(1))
        if value is None:
            return match.group(0)
        return value if depth >= _MAX_EXPANSION else _expand(value, variables, depth + 1)

    return _MAKE_REFERENCE.sub(replace, text)


def _parse_makefile(path: str, directory: str, source: str) -> _Makefile:
    recipes: dict[str, list[str]] = {}
    prerequisites: dict[str, list[str]] = {}
    variables: dict[str, str] = {"MAKE": "make", "CURDIR": "."}
    default: str | None = None
    current: list[str] = []
    in_define = False
    for line in source.replace("\r\n", "\n").replace("\\\n", " ").split("\n"):
        if in_define:
            in_define = _MAKE_ENDEF.match(line) is None
            continue
        if line.startswith("\t"):
            for target in current:
                recipes[target].append(line[1:].strip())
            continue
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or _MAKE_CONDITIONAL.match(line):
            continue
        if _MAKE_DEFINE.match(line):
            in_define = True
            current = []
            continue
        variable = _MAKE_VARIABLE.fullmatch(line)
        if variable is not None:
            name, operator, value = variable.groups()
            value = value.split(" #", 1)[0].strip()
            if operator == "?=":
                variables.setdefault(name, value)
            elif operator == "+=":
                variables[name] = f"{variables.get(name, '')} {value}".strip()
            elif operator == "!=":
                variables.pop(name, None)
            else:
                variables[name] = value
            current = []
            continue
        rule = _MAKE_RULE.fullmatch(line)
        if rule is None:
            current = []
            continue
        names, _, rest = rule.groups()
        listed, _, inline = rest.partition(";")
        if "=" in listed:
            current = []
            continue
        current = [name for name in names.split() if "%" not in name and "$" not in name]
        for name in current:
            recipes.setdefault(name, [])
            prerequisites.setdefault(name, []).extend(listed.split("#", 1)[0].split())
            if default is None and not name.startswith("."):
                default = name
            if inline.strip():
                recipes[name].append(inline.strip())
    return _Makefile(path, directory, recipes, prerequisites, variables, default)


class _Scanner:
    def __init__(self, root: Path) -> None:
        self._root = root
        self._resolved_root = root.resolve()
        self._makefiles: dict[str, _Makefile | None] = {}

    def _inside(self, path: Path) -> bool:
        return path.resolve().is_relative_to(self._resolved_root)

    def _resolve(self, directory: str | None, value: str) -> str | None:
        if directory is None or not value or _DYNAMIC.search(value) or value.startswith(("/", "~")):
            return None
        relative = posixpath.normpath(posixpath.join(directory, value))
        if relative == ".." or relative.startswith("../"):
            return None
        return relative

    def _read(self, relative: str) -> str | None:
        path = self._root / relative
        if path.is_symlink() or not path.is_file() or not self._inside(path):
            return None
        try:
            if path.stat().st_size > _MAX_SCRIPT_BYTES:
                return None
            return path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            return None

    def _makefile(self, directory: str, name: str | None) -> _Makefile | None:
        if name is None:
            folder = self._root / directory
            if not self._inside(folder):
                return None
            try:
                present = {entry.name for entry in os.scandir(folder)}
            except OSError:
                return None
            candidates = [candidate for candidate in _MAKEFILE_NAMES if candidate in present]
        else:
            candidates = [name]
        for candidate in candidates:
            relative = self._resolve(directory, candidate)
            if relative is None:
                return None
            if relative in self._makefiles:
                return self._makefiles[relative]
            source = self._read(relative)
            if source is None:
                continue
            parsed = _parse_makefile(relative, directory, source)
            self._makefiles[relative] = parsed
            return parsed
        return None

    def _sandbox_denies(self, arguments: list[str], variables: Mapping[str, str], directory: str | None) -> bool:
        index = 0
        while index + 1 < len(arguments) and arguments[index] in _SANDBOX_VALUES:
            option, value = arguments[index], _variable(arguments[index + 1], variables)
            if option == "-n" and value in _NAMED_DENY_PROFILES:
                return True
            if option == "-p" and _denied_profile(value):
                return True
            if option == "-f":
                relative = self._resolve(directory, value)
                text = self._read(relative) if relative is not None else None
                if text is not None and _denied_profile(text):
                    return True
            index += 2
        return False

    def _denial(
        self, name: str, arguments: list[str], variables: Mapping[str, str], directory: str | None
    ) -> _Effect | None:
        if name == "unshare":
            return "denied" if _unshare_denies(arguments) else "exposed"
        if name == "sandbox-exec":
            return "denied" if self._sandbox_denies(arguments, variables, directory) else "exposed"
        if name == "bwrap":
            return "denied" if _bwrap_denies(arguments) else "exposed"
        if name in _CONTAINER_ENGINES:
            return _container_effect(arguments)
        return None

    def _script(self, tokens: list[str], directory: str | None) -> tuple[str, list[str]] | None:
        name = _program(tokens[0])
        if name in _SHELLS or name in {".", "source"}:
            rest = _skip_options(tokens[1:], frozenset({"-o", "+o"}))
            if not rest:
                return None
            candidate, arguments, shell = rest[0], rest[1:], True
        elif "/" in tokens[0]:
            candidate, arguments, shell = tokens[0], tokens[1:], False
        else:
            return None
        relative = self._resolve(directory, candidate)
        if relative is None:
            return None
        source = self._read(relative)
        if source is None:
            return None
        if not shell and not relative.endswith(".sh"):
            first = source.split("\n", 1)[0]
            words = first[2:].split() if first.startswith("#!") else []
            interpreter = _program(words[0]) if words else ""
            if interpreter == "env":
                interpreter = next((_program(word) for word in words[1:] if not word.startswith("-")), "")
            if interpreter not in _SHELLS:
                return None
        return relative, arguments

    def scan(
        self,
        source: str,
        file: str,
        directory: str | None,
        *,
        session: bool,
        tests_only: bool,
        depth: int,
        variables: dict[str, str] | None = None,
        functions: frozenset[str] = frozenset(),
    ) -> _Scan:
        result = _Scan()
        shell_variables: dict[str, str] = {} if variables is None else variables
        defined = functions | {
            match.group(1) or match.group(2) for match in _SHELL_FUNCTION.finditer(source)
        }
        current = directory
        for line in _logical_lines(source):
            line_directory = current
            for raw in _segments(line):
                for token in raw:
                    if _ASSIGNMENT.match(token):
                        name, _, value = token.partition("=")
                        shell_variables[name.rstrip("+")] = value
                tokens = _strip_prefix(raw)
                if not tokens:
                    continue
                if tokens[0] == "cd":
                    line_directory = self._resolve(line_directory, tokens[1]) if len(tokens) == 2 else None
                    if session:
                        current = line_directory
                    continue
                test = _test_invocation(tokens)
                result.tests = result.tests or test
                if tests_only and not test:
                    continue
                if tokens[0] in defined:
                    continue
                result.absorb(self._command(tokens, file, line_directory, depth, shell_variables, defined))
            if not session:
                current = directory
        return result

    def _command(
        self,
        tokens: list[str],
        file: str,
        directory: str | None,
        depth: int,
        variables: dict[str, str],
        functions: frozenset[str],
    ) -> _Scan:
        result = _Scan()
        name = _program(tokens[0])
        arguments = tokens[1:]
        effect = self._denial(name, arguments, variables, directory)
        if effect == "denied":
            result.denied_arguments = "$@" in arguments or "$*" in arguments
            return result
        if effect == "inert" or (effect is None and _inert(name, arguments)):
            return result
        if tokens[0] in {"$@", "$*"}:
            result.exposed_arguments = True
            return result
        if effect is None and depth < _MAX_DEPTH:
            if name in _MAKES:
                return self._make(tokens, file, directory, depth)
            inline = _inline_script(arguments) if name in _SHELLS else None
            if inline is not None:
                result.absorb(
                    self.scan(
                        inline, file, directory, session=True, tests_only=False, depth=depth + 1,
                        variables=dict(variables), functions=functions,
                    )
                )
                return result
            script = self._script(tokens, directory)
            if script is not None:
                relative, script_arguments = script
                source = self._read(relative) or ""
                nested = self.scan(
                    source, relative, directory, session=True, tests_only=False, depth=depth + 1
                )
                result.exposures.extend(nested.exposures)
                if nested.denied_arguments and not nested.exposed_arguments:
                    return result
                if nested.exposed_arguments and script_arguments:
                    result.absorb(
                        self._command(script_arguments, file, directory, depth + 1, variables, functions)
                    )
                return result
        result.exposures.append(_Exposure(file, " ".join(tokens)))
        return result

    def _make(self, tokens: list[str], file: str, directory: str | None, depth: int) -> _Scan:
        result = _Scan()
        targets, make_directory, makefile_name = _make_targets(tokens[1:])
        base = directory
        if make_directory is not None:
            base = self._resolve(directory, make_directory)
        makefile = self._makefile(base, makefile_name) if base is not None else None
        if makefile is None:
            result.exposures.append(_Exposure(file, " ".join(tokens)))
            return result
        if not targets and makefile.default is not None:
            targets = [makefile.default]
        missing = [target for target in targets if target not in makefile.recipes]
        result.exposures.extend(_Exposure(makefile.path, f"make {target} (no readable recipe)") for target in missing)
        seen: set[str] = set()
        queue = [target for target in targets if target in makefile.recipes]
        while queue:
            target = queue.pop(0)
            if target in seen:
                continue
            seen.add(target)
            for prerequisite in makefile.prerequisites.get(target, []):
                queue.extend(
                    name
                    for name in _expand(prerequisite, makefile.variables).split()
                    if name in makefile.recipes and name not in seen
                )
            for line in makefile.recipes[target]:
                command = _expand(line.lstrip("@+-"), makefile.variables).replace("$$", "$")
                result.absorb(
                    self.scan(
                        command, makefile.path, makefile.directory, session=False, tests_only=False,
                        depth=depth + 1,
                    )
                )
        return result


def _run_default(scope: object, key: str) -> tuple[bool, object]:
    defaults = scope.get("defaults") if isinstance(scope, dict) else None
    run = defaults.get("run") if isinstance(defaults, dict) else None
    if isinstance(run, dict) and key in run:
        return True, run.get(key)
    return False, None


def _step_setting(document: object, job: object, step: object, key: str) -> tuple[bool, object]:
    if isinstance(step, dict) and key in step:
        return True, step.get(key)
    for scope in (job, document):
        found, value = _run_default(scope, key)
        if found:
            return True, value
    return False, None


def _directory(document: object, job: object, step: object) -> str | None:
    found, value = _step_setting(document, job, step, "working-directory")
    if not found:
        return "."
    if not isinstance(value, str) or _DYNAMIC.search(value) or value.startswith(("/", "~")):
        return None
    return posixpath.normpath(value)


def _posix_shell(document: object, job: object, step: object) -> bool:
    found, value = _step_setting(document, job, step, "shell")
    if not found:
        return True
    return isinstance(value, str) and bool(value.split()) and _program(value.split()[0]) in _SHELLS


def _shown(command: str) -> str:
    command = " ".join(command.split())
    return command if len(command) <= _SHOWN_COMMAND else command[: _SHOWN_COMMAND - 3] + "..."


def _job_exposures(scanner: _Scanner, path: str, document: object, job: object) -> tuple[bool, list[_Exposure]]:
    if not isinstance(job, dict):
        return False, []
    steps = job.get("steps")
    if "uses" in job or not isinstance(steps, list):
        return False, []
    tests = False
    exposures: list[_Exposure] = []
    for step in steps:
        if not isinstance(step, dict) or not isinstance(command := step.get("run"), str):
            continue
        if not _posix_shell(document, job, step):
            continue
        scan = scanner.scan(
            command, path, _directory(document, job, step), session=True, tests_only=True, depth=0
        )
        tests = tests or scan.tests
        exposures.extend(exposure for exposure in scan.exposures if exposure not in exposures)
    return tests, exposures


def _check(root: Path, repository: Repository) -> list[Finding]:
    sources, problems = read_workflow_sources(root, repository)
    findings = [operational(repository, _RULE, path, message) for path, message in problems]
    scanner = _Scanner(root)
    yaml = YAML(typ="safe")
    for path, source in sources:
        try:
            document = yaml.load(source)
        except YAMLError as error:
            findings.append(operational(repository, _RULE, path, f"cannot parse workflow YAML: {error}"))
            continue
        if not isinstance(document, dict):
            continue
        jobs = document.get("jobs")
        if not isinstance(jobs, dict):
            continue
        for name, job in jobs.items():
            tests, exposures = _job_exposures(scanner, path, document, job)
            if not tests or not exposures:
                continue
            first = exposures[0]
            more = f" ({len(exposures) - 1} more)" if len(exposures) > 1 else ""
            findings.append(
                violation(
                    repository,
                    _RULE,
                    path,
                    f"job {name!r} runs tests with network access: {first.file} runs "
                    f"'{_shown(first.command)}' outside an OS network denial{more}; run tests under "
                    "docker --network none, unshare -n, or a sandbox-exec profile that denies network",
                    severity="warning",
                )
            )
    return findings


def network_isolation_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE,
            "Report test jobs whose tests run without an OS-level network denial",
            TagPredicate(),
            _check,
            None,
            None,
            (),
        ),
    )
