from __future__ import annotations

import re
import shlex
from pathlib import Path

_GITHUB_EXPRESSION = re.compile(r"\$\{\{.*?\}\}")
_MAKE_TARGET = re.compile(r"^[A-Za-z0-9_./%-]+\Z")
_MAKE_ASSIGNMENT = re.compile(r"^ *[A-Za-z_][A-Za-z0-9_.-]*\s*(?:::?=|[+?]?=)")
_MAKE_CONDITIONALS = {"ifeq", "ifneq", "ifdef", "ifndef"}
_MAKE_OPTIONS_WITH_VALUE = {"-C", "-f", "-I", "-j", "-l", "-o", "-W", "--directory", "--file"}


def _make_targets(command: str) -> list[str]:
    try:
        tokens = shlex.split(_GITHUB_EXPRESSION.sub(" ", command), comments=True, posix=True)
    except ValueError:
        return []
    operators = {";", "&&", "||", "|"}
    targets = []
    index = 0
    while index < len(tokens):
        if tokens[index] != "make" or (index and tokens[index - 1] not in operators):
            index += 1
            continue
        index += 1
        invocation = []
        while index < len(tokens) and tokens[index] not in operators:
            invocation.append(tokens[index])
            index += 1
        if any(option in _MAKE_OPTIONS_WITH_VALUE for option in invocation):
            continue
        for token in invocation:
            if token.startswith("-") or "=" in token or not _MAKE_TARGET.fullmatch(token):
                continue
            targets.append(token)
    return targets


def _declared_make_targets(makefile: Path, *, include_phony: bool = True) -> set[str] | None:
    if makefile.is_symlink():
        return None
    source = makefile.read_text(encoding="utf-8")
    if re.search(r"(?m)^\s*-?include\s|\$\(eval\b", source):
        return None
    targets = set()
    conditional_depth = 0
    for line in source.splitlines():
        statement = line.partition("#")[0].strip()
        if not statement:
            continue
        directive = statement.split(maxsplit=1)[0] if not line.startswith("\t") else ""
        if directive in _MAKE_CONDITIONALS:
            conditional_depth += 1
            continue
        if directive in {"else", "endif"}:
            if not conditional_depth:
                return None
            if directive == "endif":
                conditional_depth -= 1
            continue
        if conditional_depth:
            if not _MAKE_ASSIGNMENT.match(line) or statement.endswith("\\"):
                return None
            continue
        if line[0].isspace():
            continue
        left, separator, right = line.partition(":")
        if not separator or right.startswith("=") or "=" in left:
            continue
        if left == ".PHONY":
            if include_phony:
                targets.update(target for target in right.split() if _MAKE_TARGET.fullmatch(target))
            continue
        for target in left.split():
            if "%" not in target and "$" not in target:
                targets.add(target)
    return None if conditional_depth else targets
