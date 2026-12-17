from __future__ import annotations

import re
import tomllib
from pathlib import Path

from repomod import paths
from repomod.rules.native_bridge import native_rule
from repomod.run_cache import cached
from repomod.types import Rule, TagPredicate

PYTHON_TOOL_NAMES = ("uv", "ruff", "ty")
_VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){1,3}\Z")


def python_tools_file() -> Path:
    return paths.POLICY / "python-tools.toml"


def _parse_approved_versions(source: str) -> dict[str, str]:
    try:
        document = tomllib.loads(source)
    except tomllib.TOMLDecodeError as error:
        raise ValueError(f"approved Python tool versions are invalid TOML: {error}") from error
    tools = document.get("tools")
    if set(document) != {"tools"} or not isinstance(tools, dict) or set(tools) != set(PYTHON_TOOL_NAMES):
        raise ValueError("python-tools.toml must contain only [tools] with uv, ruff, and ty")
    versions: dict[str, str] = {}
    for name in PYTHON_TOOL_NAMES:
        version = tools.get(name)
        if not isinstance(version, str) or _VERSION.fullmatch(version) is None:
            raise ValueError(f"python-tools.toml contains an invalid approved version for {name}")
        versions[name] = version
    return versions


def load_approved_python_tool_versions(path: Path | None = None) -> dict[str, str]:
    target = python_tools_file() if path is None else path
    return cached(("python-tool-versions", target), lambda: _read_approved_python_tool_versions(target))


def _read_approved_python_tool_versions(target: Path) -> dict[str, str]:
    if target.is_symlink():
        raise ValueError(f"approved Python tool versions are a symlink: {target}")
    try:
        source = target.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        raise ValueError(f"cannot read approved Python tool versions at {target}: {error}") from error
    return _parse_approved_versions(source)


def python_standard_rules() -> tuple[Rule, ...]:
    return (
        native_rule(
            "python-standard",
            "Require Python 3.15 and refreshed uv, Ruff, and ty versions",
            TagPredicate(all_of=frozenset({"python"})),
            fixer=True,
            commit_message="chore(repomod): refresh python standards",
            allowed_paths=(
                "pyproject.toml",
                "uv.lock",
                ".python-version",
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
            ),
            validator=True,
        ),
    )
