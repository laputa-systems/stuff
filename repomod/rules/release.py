from __future__ import annotations

import tomllib
from pathlib import Path
from typing import Any

from repomod import paths

_POLICY_PATH = paths.POLICY / "release-policy.toml"


def _load_policy() -> dict[str, Any]:
    try:
        value = tomllib.loads(_POLICY_PATH.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise RuntimeError(
            f"cannot read release policy at {_POLICY_PATH}: {error}"
        ) from error
    if set(value) != {"cargo", "pypi", "npm", "binary", "archive"}:
        raise RuntimeError("release-policy.toml must define cargo, pypi, npm, binary, and archive")
    if any(not isinstance(value[name], dict) for name in ("cargo", "pypi", "npm", "binary", "archive")):
        raise RuntimeError("release-policy.toml ecosystem contracts must be tables")
    cargo = value["cargo"]
    pypi = value["pypi"]
    npm = value["npm"]
    binary = value["binary"]
    if (
        not isinstance(cargo.get("version_fields"), list)
        or any(not isinstance(field, str) for field in cargo["version_fields"])
        or not isinstance(cargo.get("required_fields"), list)
        or any(not isinstance(field, str) for field in cargo["required_fields"])
        or not isinstance(cargo.get("bump_command"), str)
        or not cargo["bump_command"].strip()
        or not isinstance(cargo.get("bump_scripts"), list)
        or any(not isinstance(path, str) or not path for path in cargo["bump_scripts"])
        or len(cargo["bump_scripts"]) != len(set(cargo["bump_scripts"]))
        or not isinstance(cargo.get("bump_requirements"), list)
        or any(not isinstance(item, str) or not item for item in cargo["bump_requirements"])
        or len(cargo["bump_requirements"]) != len(set(cargo["bump_requirements"]))
        or not isinstance(pypi.get("version_field"), str)
        or not isinstance(pypi.get("build_backend"), str)
        or not isinstance(pypi.get("bump_command"), str)
        or not pypi["bump_command"].strip()
        or not isinstance(npm.get("version_field"), str)
        or not isinstance(npm.get("lockfiles"), list)
        or any(not isinstance(name, str) for name in npm["lockfiles"])
        or len(npm["lockfiles"]) != len(set(npm["lockfiles"]))
        or not isinstance(npm.get("bump_command"), str)
        or not npm["bump_command"].strip()
    ):
        raise RuntimeError("release-policy.toml has an invalid ecosystem contract")
    if set(cargo["required_fields"]) - {
        "name",
        "version",
        "license",
        "repository",
        "readme",
    }:
        raise RuntimeError(
            "release-policy.toml cargo.required_fields contains an unsupported field"
        )
    if set(cargo["version_fields"]) - {"package.version", "workspace.package.version"}:
        raise RuntimeError(
            "release-policy.toml cargo.version_fields contains an unsupported source"
        )
    if any(Path(path).is_absolute() or ".." in Path(path).parts for path in cargo["bump_scripts"]):
        raise RuntimeError("release-policy.toml cargo.bump_scripts must stay within the repository")
    if set(npm["lockfiles"]) - {
        "package-lock.json",
        "npm-shrinkwrap.json",
        "pnpm-lock.yaml",
        "yarn.lock",
        "bun.lock",
        "bun.lockb",
    }:
        raise RuntimeError(
            "release-policy.toml npm.lockfiles contains an unsupported file"
        )
    if (
        not isinstance(binary.get("portable_targets"), list)
        or any(not isinstance(target, str) for target in binary["portable_targets"])
        or len(binary["portable_targets"]) != len(set(binary["portable_targets"]))
        or not isinstance(binary.get("macos_targets"), list)
        or any(not isinstance(target, str) for target in binary["macos_targets"])
        or len(binary["macos_targets"]) != len(set(binary["macos_targets"]))
        or not isinstance(binary.get("linux_arches"), list)
        or any(not isinstance(arch, str) for arch in binary["linux_arches"])
        or not isinstance(binary.get("linux_musl_suffix"), str)
        or not binary["linux_musl_suffix"]
        or not isinstance(binary.get("forbidden_target_markers"), list)
        or any(not isinstance(marker, str) for marker in binary["forbidden_target_markers"])
    ):
        raise RuntimeError("release-policy.toml has an invalid binary contract")
    archive = value["archive"]
    exemptions = archive.get("exemptions")
    if (
        archive.get("format") != "tar.xz"
        or not isinstance(exemptions, list)
        or any(
            not isinstance(entry, dict)
            or any(not isinstance(entry.get(key), str) or not entry[key] for key in ("repository", "pattern", "reason"))
            for entry in exemptions
        )
    ):
        raise RuntimeError("release-policy.toml has an invalid archive contract")
    path_exemptions = archive.get("path_exemptions", [])
    if not isinstance(path_exemptions, list) or any(
        not isinstance(entry, dict)
        or set(entry) != {"repository", "paths", "reason"}
        or not isinstance(entry["repository"], str)
        or len(entry["repository"].split("/")) != 2
        or not all(entry["repository"].split("/"))
        or not isinstance(entry["reason"], str)
        or not entry["reason"].strip()
        or not isinstance(entry["paths"], list)
        or not entry["paths"]
        or any(not isinstance(path, str) or not path or path.startswith("/") for path in entry["paths"])
        for entry in path_exemptions
    ):
        raise RuntimeError(
            "release-policy.toml archive.path_exemptions entries need an OWNER/REPO repository, "
            "relative path globs and a reason"
        )
    return value


_POLICY = _load_policy()
