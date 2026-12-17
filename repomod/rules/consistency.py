from __future__ import annotations

import re
import shlex
from pathlib import Path

from repomod.git import root_ignore_matches, tracked_paths
from repomod.rules.languages import _language_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, violation

_GITHUB_EXPRESSION = re.compile(r"\$\{\{.*?\}\}")
_MAKE_TARGET = re.compile(r"^[A-Za-z0-9_./%-]+\Z")
_MAKE_ASSIGNMENT = re.compile(r"^ *[A-Za-z_][A-Za-z0-9_.-]*\s*(?:::?=|[+?]?=)")
_MAKE_CONDITIONALS = {"ifeq", "ifneq", "ifdef", "ifndef"}
_MAKE_OPTIONS_WITH_VALUE = {"-C", "-f", "-I", "-j", "-l", "-o", "-W", "--directory", "--file"}
_TRACKED_ARTIFACTS = {
    ".DS_Store": (":(glob)**/.DS_Store", None),
    "Thumbs.db": (":(glob)**/Thumbs.db", None),
    "__pycache__": (":(glob)**/__pycache__/**", "python"),
    ".pytest_cache": (":(glob)**/.pytest_cache/**", "python"),
    ".ruff_cache": (":(glob)**/.ruff_cache/**", "python"),
    ".mypy_cache": (":(glob)**/.mypy_cache/**", "python"),
    ".tox": (":(glob)**/.tox/**", "python"),
    ".venv": (":(glob)**/.venv/**", "python"),
    "node_modules": (":(glob)**/node_modules/**", "javascript"),
    "target": (":(glob)**/target/**", "rust"),
    ".build": (":(glob)**/.build/**", "swift"),
    ".zig-cache": (":(glob)**/.zig-cache/**", "zig"),
    "zig-out": (":(glob)**/zig-out/**", "zig"),
    ".pyc": (":(glob)**/*.pyc", "python"),
    ".pyo": (":(glob)**/*.pyo", "python"),
}
_FIXTURE_PARTS = {"example", "examples", "fixture", "fixtures", "test", "tests", "third_party", "vendor"}
_COMPOSED_IGNORE_PROBES = {
    "python": (
        (".venv/repomod-ignore-probe", ".venv/"),
        ("__pycache__/repomod-ignore-probe.pyc", "__pycache__/"),
        (".pytest_cache/repomod-ignore-probe", ".pytest_cache/"),
        (".ruff_cache/repomod-ignore-probe", ".ruff_cache/"),
        (".mypy_cache/repomod-ignore-probe", ".mypy_cache/"),
        (".tox/repomod-ignore-probe", ".tox/"),
    ),
    "rust": (("target/repomod-ignore-probe", "target/"),),
    "javascript": (("node_modules/repomod-ignore-probe", "node_modules/"),),
    "typescript": (("node_modules/repomod-ignore-probe", "node_modules/"),),
    "swift": ((".build/repomod-ignore-probe", ".build/"),),
    "zig": (
        (".zig-cache/repomod-ignore-probe", ".zig-cache/"),
        ("zig-out/repomod-ignore-probe", "zig-out/"),
    ),
}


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


def _artifact_pathspecs(languages: set[str]) -> tuple[str, ...]:
    return tuple(
        pathspec
        for pathspec, language in _TRACKED_ARTIFACTS.values()
        if language is None or language in languages
    )


def _artifact_name(path: str, languages: set[str]) -> str | None:
    parts = Path(path).parts
    if any(part.casefold() in _FIXTURE_PARTS for part in parts):
        return None
    for name, (_, language) in _TRACKED_ARTIFACTS.items():
        if language is not None and language not in languages:
            continue
        if name in {".pyc", ".pyo"}:
            if path.endswith(name):
                return name
        elif name in parts:
            if name == "target" and "src" in parts[: parts.index(name)]:
                continue
            return name
    return None


def _tracked_artifact_findings(root: Path, repository: Repository) -> list[Finding]:
    languages = _language_sources(root)
    tracked = tracked_paths(root, _artifact_pathspecs(languages))
    groups: dict[str, list[str]] = {}
    for path in tracked:
        name = _artifact_name(path, languages)
        if name is not None:
            groups.setdefault(name, []).append(path)
    findings = [
        violation(
            repository,
            "generated-artifacts",
            paths[0],
            f"{len(paths)} tracked generated artifact path(s) match {name}; remove them from Git",
        )
        for name, paths in sorted(groups.items())
    ]
    missing = _missing_ignore_patterns(root, languages)
    if missing:
        findings.append(
            violation(
                repository,
                "generated-artifacts",
                ".gitignore",
                "composed ignore policy is missing in-repository patterns for " + ", ".join(missing),
                severity="warning",
                fixable=_gitignore_is_appendable(root),
            )
        )
    return findings


def _missing_ignore_patterns(root: Path, languages: set[str]) -> list[str]:
    required = [
        probe
        for language in sorted(languages)
        for probe in _COMPOSED_IGNORE_PROBES.get(language, ())
    ]
    ignored = root_ignore_matches(root, tuple(probe for probe, _ in required))
    return sorted({pattern for probe, pattern in required if probe not in ignored})


def _gitignore_is_appendable(root: Path) -> bool:
    path = root / ".gitignore"
    return not path.is_symlink() and (path.is_file() or not path.exists())


def _fix_ignore_coverage(root: Path, repository: Repository) -> dict[str, str]:
    missing = _missing_ignore_patterns(root, _language_sources(root))
    if not missing:
        return {}
    if not _gitignore_is_appendable(root):
        raise ValueError("cannot fix .gitignore because it is not a regular file")
    path = root / ".gitignore"
    source = path.read_text(encoding="utf-8", newline="") if path.exists() else ""
    newline = "\r\n" if "\r\n" in source else "\n"
    if source and not source.endswith("\n"):
        source += newline
    return {".gitignore": source + "".join(pattern + newline for pattern in missing)}


def consistency_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            "generated-artifacts",
            "Check tracked generated files and composed ignore coverage",
            TagPredicate(),
            _tracked_artifact_findings,
            _fix_ignore_coverage,
            "chore(repomod): ignore generated artifact directories",
            (".gitignore",),
        ),
    )
