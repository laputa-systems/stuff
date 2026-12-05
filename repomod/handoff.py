from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import tempfile
import tomllib
import urllib.parse
import urllib.request
from collections.abc import Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass
from functools import partial
from pathlib import Path
from typing import Any, Literal, cast

import tomlkit

from repomod import audit, github
from repomod.audit import (
    UpgradeTask,
    _cargo_manifests,
    _cargo_req_satisfies,
    _is_outdated,
    _normalize_rust_name,
)
from repomod.dependencies.discover import _FIXTURE_DIRECTORIES
from repomod.git import run_git
from repomod.rules import audit_upgrades, tools_lock
from repomod.types import Finding, RepoId, Repository, Rule, TagPredicate, violation

RULE_ID = "release-handoff"
CRATES_IO_SOURCE = "registry+https://github.com/rust-lang/crates.io-index"
CRATES_IO_INDEX = "sparse+https://index.crates.io/"
_SOURCES_LOCK = "sources.lock.json"
_DEPENDENCY_KINDS = ("dependencies", "dev-dependencies", "build-dependencies")
_UNSCANNED = frozenset({".git", ".work", ".venv", "node_modules", "target", "__pycache__", *_FIXTURE_DIRECTORIES})
_REVISION = re.compile(r"[0-9a-f]{40}")
_RELEASE_ASSET = re.compile(
    r"https://github\.com/(?P<repository>[^/]+/[^/]+)/releases/download/"
    r"release-(?P<revision>[0-9a-f]{40})/(?P<asset>[^/?#]+)"
)
_SOURCE_ARCHIVE = re.compile(r"https://codeload\.github\.com/(?P<repository>[^/]+/[^/]+)/tar\.gz/(?P<revision>[0-9a-f]{40})")
_REQUIREMENT = re.compile(r"(?P<operator>=|\^|~)?\s*(?P<version>\d+(?:\.\d+){0,2})")
_TOKENS = re.compile(r"\d+|\D+")
_VERSION_CONFLICT = re.compile(r"failed to select a version for `([^`]+)`")
_ARCHIVE_TIMEOUT_SECONDS = 120
_ALLOWED_PATHS = (
    "Cargo.toml",
    "**/Cargo.toml",
    "Cargo.lock",
    "**/Cargo.lock",
    _SOURCES_LOCK,
    f"**/{_SOURCES_LOCK}",
    *tools_lock._LOCK_PATHS,
)

type PinKind = Literal["cargo-git", "release-asset", "source-archive", "tools-lock"]
type ApprovedTools = Mapping[str, Mapping[str, Any]]


@dataclass(frozen=True, slots=True)
class CrateSource:
    name: str
    index: str | None


@dataclass(frozen=True, slots=True)
class Producer:
    repository: RepoId
    packages: Mapping[str, str]
    publishes_to_crates_io: bool
    tools: ApprovedTools

    @property
    def url(self) -> str:
        return f"https://github.com/{self.repository}".casefold()


@dataclass(frozen=True, slots=True)
class Pins:
    crates: frozenset[CrateSource]
    kinds: frozenset[PinKind]

    def __bool__(self) -> bool:
        return bool(self.crates or self.kinds)


@dataclass(frozen=True, slots=True)
class ReleaseAsset:
    name: str
    size: int
    sha256: str


@dataclass(frozen=True, slots=True)
class Handoff:
    producer: Producer
    revision: str
    assets: Mapping[str, ReleaseAsset] | None
    crate_versions: Mapping[CrateSource, str]
    package_versions: Mapping[str, str]
    archive_sha256: str | None

    @property
    def tag(self) -> str:
        return f"release-{self.revision}"


@dataclass(frozen=True, slots=True)
class _RegistryDependency:
    source: CrateSource
    requirement: str


@dataclass(frozen=True, slots=True)
class _GitDependency:
    package: str
    rev: str


@dataclass(frozen=True, slots=True)
class _CargoDependency:
    manifest: str
    table: tuple[str, ...]
    key: str
    pin: _RegistryDependency | _GitDependency


@dataclass(frozen=True, slots=True)
class _Locked:
    name: str
    version: str
    source: str


def approved_tools(repository: RepoId) -> dict[str, Mapping[str, Any]]:
    return {
        tool: entry
        for tool, entry in tools_lock._load_policy().items()
        if str(entry["repository"]).casefold() == str(repository).casefold()
    }


def handoff_revision(released: str, tools: ApprovedTools) -> str:
    tags = sorted({str(entry["tag"]) for entry in tools.values()})
    if not tags:
        return released
    if len(tags) > 1:
        raise ValueError(f"{tools_lock._POLICY} approves several releases of one producer: {', '.join(tags)}")
    revision = tags[0].removeprefix("release-")
    if revision == tags[0] or _REVISION.fullmatch(revision) is None:
        raise ValueError(f"{tools_lock._POLICY} approves {tags[0]}, which is not a release-<commit> tag")
    return revision


def producer_of(root: Path, repository: Repository, tools: ApprovedTools) -> Producer:
    packages: dict[str, str] = {}
    for manifest in _cargo_manifests(root):
        package = tomllib.loads(manifest.read_text(encoding="utf-8")).get("package")
        if not isinstance(package, dict) or package.get("publish") in (False, []):
            continue
        name = package.get("name")
        if isinstance(name, str) and name:
            packages[_normalize_rust_name(name)] = name
    publishes = "crates-io" in repository.tags and "fork" not in repository.tags
    return Producer(repository.id, packages, publishes, tools)


def moved_requirement(requirement: str, version: str) -> str:
    match = _REQUIREMENT.fullmatch(requirement.strip())
    if match is None:
        raise ValueError(f"cannot move Cargo requirement {requirement!r} to {version}")
    operator = cast(str | None, match["operator"]) or ""
    if operator == "=" or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        return f"{operator}{version}"
    width = len(cast(str, match["version"]).split("."))
    return operator + ".".join(version.split(".")[:width])


def _git_url(url: str) -> str:
    return url.strip().removesuffix("/").removesuffix(".git").casefold()


def _index_key(index: str) -> str:
    return index.removeprefix("sparse+").removeprefix("registry+").rstrip("/").casefold()


def _cargo_registries(root: Path) -> dict[str, str]:
    config = root / ".cargo" / "config.toml"
    if not config.is_file() or config.is_symlink():
        return {}
    registries = tomllib.loads(config.read_text(encoding="utf-8")).get("registries")
    if not isinstance(registries, dict):
        return {}
    return {
        alias: entry["index"]
        for alias, entry in registries.items()
        if isinstance(entry, dict) and isinstance(entry.get("index"), str)
    }


def _dependency_tables(document: Mapping[str, Any]) -> Iterator[tuple[tuple[str, ...], Mapping[str, Any]]]:
    for kind in _DEPENDENCY_KINDS:
        table = document.get(kind)
        if isinstance(table, dict):
            yield (kind,), table
    workspace = document.get("workspace")
    if isinstance(workspace, dict) and isinstance(workspace.get("dependencies"), dict):
        yield ("workspace", "dependencies"), workspace["dependencies"]
    targets = document.get("target")
    if isinstance(targets, dict):
        for name, target in targets.items():
            if not isinstance(target, dict):
                continue
            for kind in _DEPENDENCY_KINDS:
                table = target.get(kind)
                if isinstance(table, dict):
                    yield ("target", name, kind), table
    patches = document.get("patch")
    if isinstance(patches, dict):
        for name, table in patches.items():
            if isinstance(table, dict):
                yield ("patch", name), table


def _dependency(
    key: str, spec: object, producer: Producer, registries: Mapping[str, str]
) -> _RegistryDependency | _GitDependency | None:
    if isinstance(spec, str):
        published = producer.packages.get(_normalize_rust_name(key))
        if published is None or not producer.publishes_to_crates_io:
            return None
        return _RegistryDependency(CrateSource(published, None), spec)
    if not isinstance(spec, dict) or spec.get("workspace") is True:
        return None
    package = spec.get("package", key)
    if not isinstance(package, str):
        return None
    git = spec.get("git")
    if isinstance(git, str):
        rev = spec.get("rev")
        if _git_url(git) != producer.url or not isinstance(rev, str):
            return None
        return _GitDependency(package, rev)
    requirement = spec.get("version")
    published = producer.packages.get(_normalize_rust_name(package))
    if "path" in spec or published is None or not isinstance(requirement, str):
        return None
    alias = spec.get("registry")
    if alias is None:
        if not producer.publishes_to_crates_io:
            return None
        return _RegistryDependency(CrateSource(published, None), requirement)
    if not isinstance(alias, str) or alias not in registries:
        raise ValueError(f"Cargo registry {alias!r} has no configured index")
    return _RegistryDependency(CrateSource(published, registries[alias]), requirement)


def _cargo_dependencies(root: Path, producer: Producer) -> list[_CargoDependency]:
    registries = _cargo_registries(root)
    found: list[_CargoDependency] = []
    for manifest in _cargo_manifests(root):
        relative = manifest.relative_to(root).as_posix()
        document = tomllib.loads(manifest.read_text(encoding="utf-8"))
        for table_path, table in _dependency_tables(document):
            for key, spec in table.items():
                pin = _dependency(key, spec, producer, registries)
                if pin is not None:
                    found.append(_CargoDependency(relative, table_path, key, pin))
    return found


def _lock_directories(root: Path) -> list[Path]:
    directories = {manifest.parent for manifest in _cargo_manifests(root)}
    return sorted(
        directory
        for directory in directories
        if (directory / "Cargo.lock").is_file() and not (directory / "Cargo.lock").is_symlink()
    )


def _locked(lock: Path) -> list[_Locked]:
    packages = tomllib.loads(lock.read_text(encoding="utf-8")).get("package", [])
    return [
        _Locked(entry["name"], entry["version"], entry["source"])
        for entry in packages
        if isinstance(entry, dict)
        and isinstance(entry.get("name"), str)
        and isinstance(entry.get("version"), str)
        and isinstance(entry.get("source"), str)
    ]


def _git_lock_revision(source: str, producer: Producer) -> str | None:
    if not source.startswith("git+"):
        return None
    location, _, commit = source.removeprefix("git+").partition("#")
    url, _, query = location.partition("?")
    if _git_url(url) != producer.url or "rev" not in urllib.parse.parse_qs(query):
        return None
    return commit


def _source_matches(source: str, crate: CrateSource) -> bool:
    if crate.index is None:
        return source == CRATES_IO_SOURCE
    return _index_key(source) == _index_key(crate.index)


def _stale_entries(
    locked: Iterable[_Locked],
    handoff: Handoff,
    requirements: Mapping[CrateSource, frozenset[str]],
) -> list[tuple[_Locked, str]]:
    stale: list[tuple[_Locked, str]] = []
    for entry in locked:
        commit = _git_lock_revision(entry.source, handoff.producer)
        if commit is not None:
            if commit != handoff.revision:
                stale.append((entry, handoff.revision))
            continue
        for crate, accepted in requirements.items():
            version = _target_version(handoff, crate)
            if (
                _normalize_rust_name(entry.name) == _normalize_rust_name(crate.name)
                and _source_matches(entry.source, crate)
                and _is_outdated(entry.version, version)
                and any(_cargo_req_satisfies(requirement, entry.version) for requirement in accepted)
            ):
                stale.append((entry, version))
    return stale


def _target_version(handoff: Handoff, crate: CrateSource) -> str:
    version = handoff.crate_versions.get(crate)
    if version is None:
        raise ValueError(f"no release of {crate.name} on {crate.index or CRATES_IO_INDEX} was resolved")
    return version


def _requirements(dependencies: Iterable[_CargoDependency]) -> dict[CrateSource, frozenset[str]]:
    found: dict[CrateSource, set[str]] = {}
    for dependency in dependencies:
        if isinstance(dependency.pin, _RegistryDependency):
            found.setdefault(dependency.pin.source, set()).add(dependency.pin.requirement)
    return {source: frozenset(values) for source, values in found.items()}


def _cargo_findings(root: Path, repository: Repository, handoff: Handoff) -> list[Finding]:
    dependencies = _cargo_dependencies(root, handoff.producer)
    findings: list[Finding] = []
    for dependency in dependencies:
        pin = dependency.pin
        if isinstance(pin, _GitDependency):
            if pin.rev != handoff.revision:
                findings.append(violation(
                    repository, RULE_ID, dependency.manifest,
                    f"{dependency.manifest} pins {pin.package} at {pin.rev[:12]}; "
                    f"{handoff.producer.repository} released {handoff.revision[:12]}",
                    fixable=True,
                ))
            continue
        version = _target_version(handoff, pin.source)
        if not _cargo_req_satisfies(pin.requirement, version):
            findings.append(violation(
                repository, RULE_ID, dependency.manifest,
                f"{dependency.manifest} requires {pin.source.name} {pin.requirement}; "
                f"{handoff.producer.repository} released {version}",
                fixable=True,
            ))
    requirements = _requirements(dependencies)
    for directory in _lock_directories(root):
        relative = (directory / "Cargo.lock").relative_to(root).as_posix()
        for entry, target in _stale_entries(_locked(directory / "Cargo.lock"), handoff, requirements):
            findings.append(violation(
                repository, RULE_ID, relative,
                f"{relative} locks {entry.name} {entry.version}; "
                f"{handoff.producer.repository} released {target[:12] if _REVISION.fullmatch(target) else target}",
                fixable=True,
            ))
    return findings


def _edit_manifest(path: Path, edits: Iterable[_CargoDependency], handoff: Handoff) -> bool:
    content = path.read_text(encoding="utf-8")
    document: Any = tomlkit.parse(content)
    roundtrip = tomlkit.dumps(document)
    for dependency in edits:
        table = document
        for part in dependency.table:
            table = table[part]
        pin = dependency.pin
        spec = table[dependency.key]
        if isinstance(pin, _GitDependency):
            spec["rev"] = handoff.revision
            continue
        requirement = moved_requirement(pin.requirement, _target_version(handoff, pin.source))
        if isinstance(spec, str):
            table[dependency.key] = requirement
        else:
            spec["version"] = requirement
    rendered = tomlkit.dumps(document)
    if rendered == roundtrip:
        return False
    if roundtrip != content:
        raise ValueError(f"cannot preserve the layout of {path.name}")
    path.write_text(rendered, encoding="utf-8")
    return True


def _manifest_edits(dependencies: Iterable[_CargoDependency], handoff: Handoff) -> dict[str, list[_CargoDependency]]:
    edits: dict[str, list[_CargoDependency]] = {}
    for dependency in dependencies:
        pin = dependency.pin
        moved = (
            pin.rev != handoff.revision
            if isinstance(pin, _GitDependency)
            else not _cargo_req_satisfies(pin.requirement, _target_version(handoff, pin.source))
        )
        if moved:
            edits.setdefault(dependency.manifest, []).append(dependency)
    return edits


def _cargo_update(directory: Path, arguments: list[str]) -> None:
    audit_upgrades._run_upgrade_task(UpgradeTask(directory, ["cargo", "update", *arguments], "cargo"), directory)


def _package_spec(entry: _Locked) -> str:
    return f"{entry.source.partition('#')[0]}#{entry.name}@{entry.version}"


def _refresh_lock(directory: Path, handoff: Handoff, requirements: Mapping[CrateSource, frozenset[str]]) -> None:
    attempted: set[_Locked] = set()
    unlocked: set[str] = set()
    while stale := _stale_entries(_locked(directory / "Cargo.lock"), handoff, requirements):
        entry, precise = stale[0]
        if entry in attempted:
            raise RuntimeError(f"cargo update left {entry.name} {entry.version} in Cargo.lock")
        attempted.add(entry)
        try:
            _cargo_update(directory, ["--package", _package_spec(entry), "--precise", precise])
        except RuntimeError as error:
            conflict = _VERSION_CONFLICT.search(str(error))
            if conflict is None or conflict[1] in unlocked:
                raise
            unlocked.add(conflict[1])
            attempted.discard(entry)
            _cargo_update(directory, ["--package", conflict[1]])


def _cargo_plan(root: Path, handoff: Handoff) -> dict[str, str]:
    dependencies = _cargo_dependencies(root, handoff.producer)
    edits = _manifest_edits(dependencies, handoff)
    requirements = _requirements(dependencies)
    locks = [
        directory.relative_to(root)
        for directory in _lock_directories(root)
        if _stale_entries(_locked(directory / "Cargo.lock"), handoff, requirements)
    ]
    if not edits and not locks:
        return {}
    if locks and shutil.which("cargo") is None:
        raise RuntimeError("cargo is required to refresh Cargo.lock and was not found")
    plan: dict[str, str] = {}
    with tempfile.TemporaryDirectory(prefix="repomod-handoff-") as temporary:
        work = Path(temporary) / "sandbox" / root.name
        audit_upgrades._copy_tree(root, work)
        audit_upgrades._copy_siblings(root, work)
        for relative, manifest_edits in edits.items():
            _edit_manifest(work / relative, manifest_edits, handoff)
        for directory in locks:
            _refresh_lock(work / directory, handoff, requirements)
        for relative in [*edits, *((directory / "Cargo.lock").as_posix() for directory in locks)]:
            updated = (work / relative).read_text(encoding="utf-8")
            if updated != (root / relative).read_text(encoding="utf-8"):
                plan[relative] = updated
    return plan


def _raise(error: OSError) -> None:
    raise error


def _source_locks(root: Path) -> list[Path]:
    found: list[Path] = []
    for directory, names, files in os.walk(root, onerror=_raise):
        names[:] = sorted(name for name in names if name not in _UNSCANNED)
        path = Path(directory) / _SOURCES_LOCK
        if _SOURCES_LOCK in files and not path.is_symlink():
            found.append(path)
    return found


def _url_entries(node: object) -> Iterator[dict[str, Any]]:
    if isinstance(node, dict):
        if isinstance(node.get("url"), str):
            yield cast(dict[str, Any], node)
        for value in node.values():
            yield from _url_entries(value)
    elif isinstance(node, list):
        for item in node:
            yield from _url_entries(item)


def _pinned_release(entry: Mapping[str, Any], producer: Producer) -> tuple[PinKind, re.Match[str]] | None:
    url = entry["url"]
    for kind, pattern in (("release-asset", _RELEASE_ASSET), ("source-archive", _SOURCE_ARCHIVE)):
        match = pattern.fullmatch(url)
        if match is not None and match["repository"].casefold() == str(producer.repository).casefold():
            return kind, match
    return None


def _matching_asset(name: str, assets: Mapping[str, ReleaseAsset]) -> ReleaseAsset:
    if name in assets:
        return assets[name]
    shape = re.sub(r"\d+", "#", name)
    candidates = [asset for asset in assets.values() if re.sub(r"\d+", "#", asset.name) == shape]
    if len(candidates) != 1:
        found = "no asset" if not candidates else "several assets"
        raise ValueError(f"the release has {found} matching {name}")
    return candidates[0]


def _moved_version(version: str, old_asset: str, new_asset: str) -> str:
    old = cast(list[str], _TOKENS.findall(old_asset))
    new = cast(list[str], _TOKENS.findall(new_asset))
    starts = [sum(len(token) for token in old[:index]) for index in range(len(old) + 1)]
    for begin in range(len(old)):
        for end in range(begin + 1, len(old) + 1):
            if old_asset[starts[begin]:starts[end]] == version:
                return "".join(new[begin:end])
    raise ValueError(f"cannot derive the new version of {old_asset}: {version} is not part of its name")


def _moved_fields(
    entry: Mapping[str, Any],
    match: re.Match[str],
    handoff: Handoff,
    url: str,
    digest: str,
    size: int | None,
    version: Callable[[str], str],
) -> dict[str, Any]:
    old_revision = match["revision"]
    moved: dict[str, Any] = {}
    for key, value in entry.items():
        if key == "url":
            moved[key] = url
        elif key == "sha256":
            moved[key] = digest
        elif key == "size" and size is not None:
            moved[key] = size
        elif key in {"sha512", "size"}:
            raise ValueError(f"release metadata cannot verify the {key} pin of {entry['url']}")
        elif value == f"release-{old_revision}":
            moved[key] = handoff.tag
        elif value == old_revision:
            moved[key] = handoff.revision
        elif key == "version" and isinstance(value, str):
            moved[key] = version(value)
        else:
            moved[key] = value
    return moved


def _moved_asset_entry(entry: Mapping[str, Any], match: re.Match[str], handoff: Handoff) -> dict[str, Any]:
    if handoff.assets is None:
        raise ValueError(f"{handoff.tag} is not published")
    asset = _matching_asset(match["asset"], handoff.assets)
    url = f"https://github.com/{match['repository']}/releases/download/{handoff.tag}/{asset.name}"
    return _moved_fields(
        entry,
        match,
        handoff,
        url,
        asset.sha256,
        asset.size,
        lambda value: _moved_version(value, match["asset"], asset.name),
    )


def _moved_archive_entry(entry: Mapping[str, Any], match: re.Match[str], handoff: Handoff) -> dict[str, Any]:
    if handoff.archive_sha256 is None:
        raise ValueError(f"the source archive of {handoff.revision} was not resolved")
    name = entry.get("name")

    def version(value: str) -> str:
        found = handoff.package_versions.get(_normalize_rust_name(name)) if isinstance(name, str) else None
        if found is None:
            raise ValueError(f"cannot derive the version {value} of {name!r} at {handoff.revision[:12]}")
        return found

    url = f"https://codeload.github.com/{match['repository']}/tar.gz/{handoff.revision}"
    return _moved_fields(entry, match, handoff, url, handoff.archive_sha256, None, version)


def _render_json(original: str, document: object, relative: str) -> str:
    parsed = json.loads(original)
    for ensure_ascii in (True, False):
        if json.dumps(parsed, indent=2, ensure_ascii=ensure_ascii) + "\n" == original:
            return json.dumps(document, indent=2, ensure_ascii=ensure_ascii) + "\n"
    raise ValueError(f"cannot preserve the layout of {relative}")


def _source_lock_pins(root: Path, producer: Producer) -> Iterator[tuple[str, dict[str, Any], PinKind, re.Match[str]]]:
    for path in _source_locks(root):
        relative = path.relative_to(root).as_posix()
        for entry in _url_entries(json.loads(path.read_text(encoding="utf-8"))):
            pinned = _pinned_release(entry, producer)
            if pinned is not None:
                yield relative, entry, *pinned


def _source_lock_findings(root: Path, repository: Repository, handoff: Handoff) -> list[Finding]:
    findings: list[Finding] = []
    for relative, entry, kind, match in _source_lock_pins(root, handoff.producer):
        if match["revision"] == handoff.revision:
            continue
        published = handoff.assets is not None if kind == "release-asset" else handoff.archive_sha256 is not None
        findings.append(violation(
            repository, RULE_ID, relative,
            f"{relative} pins {entry['url']}; {handoff.producer.repository} released {handoff.tag}"
            + ("" if published else ", which is not published"),
            fixable=published,
        ))
    return findings


def _source_lock_plan(root: Path, handoff: Handoff) -> dict[str, str]:
    plan: dict[str, str] = {}
    for path in _source_locks(root):
        relative = path.relative_to(root).as_posix()
        original = path.read_text(encoding="utf-8")
        document = json.loads(original)
        changed = False
        for entry in _url_entries(document):
            pinned = _pinned_release(entry, handoff.producer)
            if pinned is None or pinned[1]["revision"] == handoff.revision:
                continue
            kind, match = pinned
            moved = (
                _moved_asset_entry(entry, match, handoff)
                if kind == "release-asset"
                else _moved_archive_entry(entry, match, handoff)
            )
            entry.clear()
            entry.update(moved)
            changed = True
        if changed:
            plan[relative] = _render_json(original, document, relative)
    return plan


def _tool_locks(root: Path) -> Iterator[tuple[str, Mapping[str, Any]]]:
    for relative, path in tools_lock._lock_files(root):
        document = json.loads(path.read_text(encoding="utf-8"))
        tools = document.get("tools") if isinstance(document, dict) else None
        if isinstance(tools, dict):
            yield relative, tools


def _tools_findings(root: Path, repository: Repository, handoff: Handoff) -> list[Finding]:
    return [
        violation(
            repository, RULE_ID, relative,
            f"{relative} pins {tool} at {tools[tool].get('tag') if isinstance(tools[tool], dict) else None!r}; "
            f"{tools_lock._POLICY} approves {approved['tag']!r}",
            fixable=True,
        )
        for relative, tools in _tool_locks(root)
        for tool, approved in handoff.producer.tools.items()
        if tool in tools and tools[tool] != approved
    ]


def pins(root: Path, producer: Producer) -> Pins:
    crates: set[CrateSource] = set()
    kinds: set[PinKind] = set()
    for dependency in _cargo_dependencies(root, producer):
        if isinstance(dependency.pin, _GitDependency):
            kinds.add("cargo-git")
        else:
            crates.add(dependency.pin.source)
    kinds.update(kind for _relative, _entry, kind, _match in _source_lock_pins(root, producer))
    if any(tool in tools for _relative, tools in _tool_locks(root) for tool in producer.tools):
        kinds.add("tools-lock")
    return Pins(frozenset(crates), frozenset(kinds))


def _check(handoff: Handoff, root: Path, repository: Repository) -> list[Finding]:
    return [
        *_cargo_findings(root, repository, handoff),
        *_source_lock_findings(root, repository, handoff),
        *_tools_findings(root, repository, handoff),
    ]


def _fix(handoff: Handoff, root: Path, repository: Repository) -> dict[str, str]:
    return {
        **_source_lock_plan(root, handoff),
        **tools_lock.pin_approved(root, handoff.producer.tools),
        **_cargo_plan(root, handoff),
    }


def handoff_rule(handoff: Handoff) -> Rule:
    return Rule(
        RULE_ID,
        f"Move the pins of {handoff.producer.repository} to {handoff.tag}",
        TagPredicate(),
        partial(_check, handoff),
        partial(_fix, handoff),
        f"build(deps): adopt {handoff.producer.repository.name} {handoff.revision[:12]}",
        _ALLOWED_PATHS,
    )


def _published_assets(repository: RepoId, tag: str) -> tuple[ReleaseAsset, ...] | None:
    records = github.release_assets(repository, tag)
    if records is None:
        return None
    assets: list[ReleaseAsset] = []
    for record in records:
        digest = record.get("digest")
        if not isinstance(digest, str) or not digest.startswith("sha256:"):
            raise ValueError(f"{repository} {tag} publishes {record['name']} without a SHA-256 digest")
        assets.append(ReleaseAsset(record["name"], record["size"], digest.removeprefix("sha256:")))
    return tuple(assets)


def _archive_sha256(repository: RepoId, revision: str) -> str:
    request = urllib.request.Request(
        f"https://codeload.github.com/{repository}/tar.gz/{revision}", headers={"User-Agent": "repomod"}
    )
    digest = hashlib.sha256()
    with urllib.request.urlopen(request, timeout=_ARCHIVE_TIMEOUT_SECONDS) as response:
        while chunk := response.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def _package_versions_at(root: Path, revision: str) -> dict[str, str]:
    if run_git(["rev-parse", "--verify", "--quiet", f"{revision}^{{commit}}"], cwd=root, check=False).returncode:
        raise ValueError(f"the {root.name} checkout does not have commit {revision}; sync it first")
    documents: list[dict[str, Any]] = []
    for manifest in _cargo_manifests(root):
        shown = run_git(["show", f"{revision}:{manifest.relative_to(root).as_posix()}"], cwd=root, check=False)
        if shown.returncode == 0:
            documents.append(tomllib.loads(shown.stdout))
    shared = None
    for document in documents:
        workspace = document.get("workspace")
        package = workspace.get("package") if isinstance(workspace, dict) else None
        if isinstance(package, dict) and isinstance(package.get("version"), str):
            shared = package["version"]
    versions: dict[str, str] = {}
    for document in documents:
        package = document.get("package")
        if not isinstance(package, dict) or not isinstance(package.get("name"), str):
            continue
        version = package.get("version")
        if isinstance(version, dict) and version.get("workspace") is True:
            version = shared
        if isinstance(version, str):
            versions[_normalize_rust_name(package["name"])] = version
    return versions


def resolve(
    producer: Producer,
    revision: str,
    found: Iterable[Pins],
    *,
    producer_root: Path,
    published_assets: Callable[[RepoId, str], tuple[ReleaseAsset, ...] | None] = _published_assets,
    latest: Callable[[str, str], str | None] = audit._latest_crates,
    archive_sha256: Callable[[RepoId, str], str] = _archive_sha256,
) -> Handoff:
    consumed = tuple(found)
    kinds = frozenset(kind for pins_found in consumed for kind in pins_found.kinds)
    assets: dict[str, ReleaseAsset] | None = None
    if "release-asset" in kinds:
        published = published_assets(producer.repository, f"release-{revision}")
        assets = None if published is None else {asset.name: asset for asset in published}
    versions: dict[CrateSource, str] = {}
    for crate in sorted({crate for pins_found in consumed for crate in pins_found.crates}, key=repr):
        index = crate.index or CRATES_IO_INDEX
        version = latest(crate.name, index)
        if version is None:
            raise ValueError(f"{crate.name} has no release on {index}")
        versions[crate] = version
    package_versions: dict[str, str] = {}
    archive: str | None = None
    if "source-archive" in kinds:
        package_versions = _package_versions_at(producer_root, revision)
        archive = archive_sha256(producer.repository, revision)
    return Handoff(producer, revision, assets, versions, package_versions, archive)
