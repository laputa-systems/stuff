from __future__ import annotations

import re
import tomllib
from dataclasses import dataclass
from pathlib import Path

from repomod import paths
from repomod.rules.native_bridge import native_rule
from repomod.run_cache import cached
from repomod.types import Repository, Rule, TagPredicate

_RELEASE_VERSION = re.compile(r"v?(?P<major>0|[1-9][0-9]*)\.(?P<minor>0|[1-9][0-9]*)\.(?P<patch>0|[1-9][0-9]*)\Z")


@dataclass(frozen=True, slots=True)
class TypeScriptToolPins:
    node: str
    pnpm: str


def typescript_tools_file() -> Path:
    return paths.POLICY / "typescript-tools.toml"


def _release_version(value: str) -> tuple[int, int, int] | None:
    match = _RELEASE_VERSION.fullmatch(value)
    if match is None:
        return None
    return (
        int(match.group("major")),
        int(match.group("minor")),
        int(match.group("patch")),
    )


def load_typescript_tool_pins(path: Path | None = None) -> TypeScriptToolPins:
    target = typescript_tools_file() if path is None else path
    return cached(("typescript-tool-pins", target), lambda: _read_typescript_tool_pins(target))


def _read_typescript_tool_pins(target: Path) -> TypeScriptToolPins:
    if target.is_symlink():
        raise ValueError(f"approved TypeScript tool pins are a symlink: {target}")
    try:
        parsed = tomllib.loads(target.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise ValueError(f"cannot read approved TypeScript tool pins at {target}: {error}") from error
    if set(parsed) != {"node", "pnpm"}:
        raise ValueError("typescript-tools.toml must contain exactly [node] and [pnpm] tables")
    versions = {}
    for name in ("node", "pnpm"):
        details = parsed.get(name)
        version = details.get("version") if isinstance(details, dict) else None
        if (
            not isinstance(details, dict)
            or set(details) != {"version"}
            or not isinstance(version, str)
            or _release_version(version) is None
        ):
            raise ValueError(f"typescript-tools.toml [{name}] must contain one exact stable version")
        versions[name] = version.removeprefix("v")
    return TypeScriptToolPins(versions["node"], versions["pnpm"])


def load_frontend_tool_versions(repository: Repository) -> dict[str, str]:
    policy = paths.POLICY / "frontend-toolchain.toml"
    repositories, versions = cached(
        ("frontend-toolchain", policy), lambda: _read_frontend_tool_policy(policy)
    )
    return versions if str(repository.id) in repositories else {}


def _read_frontend_tool_policy(policy: Path) -> tuple[tuple[str, ...], dict[str, str]]:
    try:
        if policy.is_symlink():
            raise ValueError("frontend toolchain policy must not be a symlink")
        data = tomllib.loads(policy.read_text(encoding="utf-8"))
        repositories = data.get("repositories")
        package_versions = data.get("packages")
        if (
            set(data) != {"repositories", "packages"}
            or not isinstance(repositories, list)
            or not all(isinstance(name, str) for name in repositories)
            or not isinstance(package_versions, dict)
            or not package_versions
        ):
            raise ValueError("frontend toolchain policy requires repositories and exact package versions")
        versions: dict[str, str] = {}
        for name, version in package_versions.items():
            if not isinstance(name, str) or not isinstance(version, str) or not re.fullmatch(
                r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?", version,
            ):
                raise ValueError("frontend toolchain policy requires exact package versions")
            versions[name] = version
    except (OSError, ValueError) as error:
        raise ValueError(f"cannot read frontend toolchain policy: {error}") from error
    names = tuple(name for name in repositories if isinstance(name, str))
    return names, versions


def typescript_standard_rules() -> tuple[Rule, ...]:
    return (
        native_rule(
            "typescript-stack",
            "Check TypeScript projects against the pnpm, Node, and TypeScript stack",
            TagPredicate(all_of=frozenset({"typescript"})),
            fixer=True,
            commit_message="chore(repomod): adopt TypeScript stack policy",
            allowed_paths=("package.json", "*/package.json"),
            validator=True,
        ),
    )
