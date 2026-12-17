from __future__ import annotations

import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from repomod import paths
from repomod.rules.native_bridge import native_rule
from repomod.types import Rule, TagPredicate

_ALLOWED_PATHS = (
    ".cargo/config.toml",
    ".npmrc",
    "*/.npmrc",
    "pyproject.toml",
    "*/pyproject.toml",
    "uv.lock",
    "*/uv.lock",
)


@dataclass(frozen=True, slots=True)
class RegistryPolicy:
    enforce: bool
    cargo_source: str
    cargo_native: str
    npm_registry: str
    python_index: str
    npm_allowed: tuple[str, ...]
    artifact_mirror: str
    artifact_alpine: str


def registry_policy_file() -> Path:
    return paths.REGISTRIES


def _table(
    document: dict[str, Any], name: str, keys: tuple[str, ...], scheme: str
) -> dict[str, str]:
    table = document.get(name)
    if not isinstance(table, dict) or set(table) != set(keys):
        raise ValueError(f"registries.toml [{name}] must contain only {', '.join(keys)}")
    values = {}
    for key in keys:
        value = table[key]
        if not isinstance(value, str) or not value.startswith(scheme) or not value.endswith("/"):
            raise ValueError(f"registries.toml {name}.{key} must be a {scheme} URL ending in /")
        values[key] = value
    return values


def parse_registry_policy(source: str) -> RegistryPolicy:
    try:
        document = tomllib.loads(source)
    except tomllib.TOMLDecodeError as error:
        raise ValueError(f"registries.toml is invalid TOML: {error}") from error
    if set(document) != {"enforce", "cargo", "npm", "python", "artifacts"}:
        raise ValueError("registries.toml must contain only enforce, [cargo], [npm], [python], and [artifacts]")
    enforce = document["enforce"]
    if not isinstance(enforce, bool):
        raise ValueError("registries.toml enforce must be a boolean")
    cargo = _table(document, "cargo", ("source", "native"), "sparse+https://")
    npm = document.get("npm")
    if not isinstance(npm, dict) or set(npm) != {"registry", "allowed"}:
        raise ValueError("registries.toml [npm] must contain only registry and allowed")
    registry = npm["registry"]
    allowed = npm["allowed"]
    if not isinstance(registry, str) or not registry.startswith("https://") or not registry.endswith("/"):
        raise ValueError("registries.toml npm.registry must be a https:// URL ending in /")
    if not isinstance(allowed, list) or any(
        not isinstance(url, str) or not url.startswith("https://") or not url.endswith("/")
        for url in allowed
    ) or len(allowed) != len(set(allowed)):
        raise ValueError("registries.toml npm.allowed must contain unique https:// URLs ending in /")
    python = _table(document, "python", ("index",), "https://")
    artifacts = _table(document, "artifacts", ("mirror", "alpine"), "https://")
    if not artifacts["alpine"].startswith(artifacts["mirror"]):
        raise ValueError("registries.toml artifacts.alpine must be a path under artifacts.mirror")
    return RegistryPolicy(
        enforce,
        cargo["source"],
        cargo["native"],
        registry,
        python["index"],
        tuple(allowed),
        artifacts["mirror"],
        artifacts["alpine"],
    )


def load_registry_policy(path: Path | None = None) -> RegistryPolicy:
    target = registry_policy_file() if path is None else path
    if target.is_symlink():
        raise ValueError(f"registry policy is a symlink: {target}")
    try:
        source = target.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as error:
        raise ValueError(f"cannot read registry policy at {target}: {error}") from error
    return parse_registry_policy(source)


def registry_sources_rules() -> tuple[Rule, ...]:
    return (
        native_rule(
            "registry-sources",
            "Require dependencies to resolve only from the private stuff registry",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): resolve dependencies from stuff",
            allowed_paths=_ALLOWED_PATHS,
        ),
    )
