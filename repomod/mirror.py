"""Publish to stuff the registry packages the fleet locks or is about to upgrade to.

The stuff registries mirror only what lockfiles ask for, while audit-upgrades only proposes
versions stuff already serves. Mirroring relocks each repository against the upstream registries
in a disposable copy, and publishes whatever the current and upgraded lockfiles need that stuff
does not serve yet.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import tempfile
import time
import tomllib
from collections.abc import Callable, Iterable, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath

from packaging.specifiers import InvalidSpecifier, SpecifierSet
from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version
from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod import audit, paths
from repomod import catalog as catalog_module
from repomod.dependencies.model import Ecosystem
from repomod.rules import audit_upgrades
from repomod.rules.python_standard import load_approved_python_tool_versions
from repomod.rules.registry_sources import RegistryPolicy, load_registry_policy
from repomod.types import Catalog, Repository

_CRATES_IO_SOURCE = "registry+https://github.com/rust-lang/crates.io-index"
_LOCKFILE_ECOSYSTEM = {"Cargo.lock": Ecosystem.CARGO, "pnpm-lock.yaml": Ecosystem.NPM, "uv.lock": Ecosystem.PYPI}
_NPM_PLATFORMS = {"os": frozenset({"darwin", "linux"}), "cpu": frozenset({"x64", "arm64"})}
_UPSTREAM_REGISTRIES: dict[Ecosystem, frozenset[str | None]] = {
    Ecosystem.CARGO: frozenset({None}),
    Ecosystem.NPM: frozenset({None, audit_upgrades.UPSTREAM_NPM_REGISTRY, "https://registry.npmjs.org"}),
    Ecosystem.PYPI: frozenset({None, audit_upgrades.UPSTREAM_PYTHON_INDEX, "https://pypi.org/simple/"}),
}
_PNPM_PIN = re.compile(r"^pnpm@(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\+.*)?$")
_PRUNED = frozenset({".git", ".work", ".venv", "node_modules", "target", "__pycache__", ".cargo-home"})
_LISTED_UNVERIFIED = 5
_SERVED_TIMEOUT_SECONDS = 300.0
_SERVED_POLL_SECONDS = 15.0
_FLEET_PYTHON = "3.15"
# Patch releases a requires-python bound may need before it admits the fleet's minor release.
_FLEET_PYTHON_PATCHES = tuple(Version(f"{_FLEET_PYTHON}.{patch}") for patch in range(100))

type Runner = Callable[[Sequence[str]], subprocess.CompletedProcess[str]]
type Served = Mapping[Ecosystem, Mapping[str, frozenset[str]]]
type Holds = Mapping[tuple[Ecosystem, str, str], str]


@dataclass(frozen=True, slots=True)
class Package:
    ecosystem: Ecosystem
    name: str
    version: str

    @property
    def label(self) -> str:
        separator = "==" if self.ecosystem is Ecosystem.PYPI else "@"
        return f"{self.ecosystem.value}:{self.name}{separator}{self.version}"


@dataclass(frozen=True, slots=True)
class Lockfile:
    ecosystem: Ecosystem
    project: str
    path: Path
    packages: frozenset[Package]
    unverified: tuple[Package, ...] = ()


@dataclass(frozen=True, slots=True, order=True)
class SkippedLockfile:
    """A uv.lock whose requires-python excludes the fleet's CPython, so nothing it locks is mirrored."""

    repository: str
    path: str
    requires_python: str


@dataclass(slots=True)
class Plan:
    lockfiles: list[Lockfile] = field(default_factory=list)
    missing: set[Package] = field(default_factory=set)
    held: dict[Package, str] = field(default_factory=dict)
    failures: list[str] = field(default_factory=list)
    skipped: list[SkippedLockfile] = field(default_factory=list)

    def lockfiles_for(self, ecosystem: Ecosystem) -> list[Lockfile]:
        return [
            lockfile
            for lockfile in self.lockfiles
            if lockfile.ecosystem is ecosystem and not lockfile.packages.isdisjoint(self.missing)
        ]

    def missing_in(self, ecosystem: Ecosystem) -> list[Package]:
        return sorted(
            (package for package in self.missing if package.ecosystem is ecosystem),
            key=lambda package: (package.name, package.version),
        )

    def held_in(self, ecosystem: Ecosystem) -> list[tuple[Package, str]]:
        return sorted(
            ((package, reason) for package, reason in self.held.items() if package.ecosystem is ecosystem),
            key=lambda item: (item[0].name, item[0].version),
        )


@dataclass(slots=True)
class Report:
    published: set[Package] = field(default_factory=set)
    unserved: set[Package] = field(default_factory=set)
    failures: list[str] = field(default_factory=list)


def parse_cargo_lock(text: str) -> frozenset[Package]:
    document = tomllib.loads(text)
    found = set()
    for raw in document.get("package", []):
        if not isinstance(raw, dict):
            continue
        name, version, source = raw.get("name"), raw.get("version"), raw.get("source")
        if isinstance(name, str) and isinstance(version, str) and source == _CRATES_IO_SOURCE:
            found.add(Package(Ecosystem.CARGO, name, version))
    return frozenset(found)


def _is_stuff_cargo_registry(source: object) -> bool:
    """The sources `stuff publish cargo --lockfile` mirrors and therefore requires a checksum for."""
    return isinstance(source, str) and source.startswith("registry+") and (
        "index.crates.io" in source or source == _CRATES_IO_SOURCE
    )


def _cargo_lockfile(path: Path, project: str, scratch: Path) -> Lockfile:
    """Read a Cargo.lock, leaving out the crates.io packages that carry no checksum.

    Without a checksum stuff cannot check the downloaded archive against the lock, so it rejects the
    whole lockfile. Those packages are never published; the others are published from a copy of the
    lockfile that holds only their verifiable entries.
    """
    text = path.read_text(encoding="utf-8")
    entries = [
        raw
        for raw in tomllib.loads(text).get("package", [])
        if isinstance(raw, dict) and _is_stuff_cargo_registry(raw.get("source"))
    ]
    unverified = [raw for raw in entries if not isinstance(raw.get("checksum"), str)]
    if not unverified:
        return Lockfile(Ecosystem.CARGO, project, path, parse_cargo_lock(text))
    verified = [raw for raw in entries if isinstance(raw.get("checksum"), str)]
    fields = ("name", "version", "source", "checksum")
    rendered = "version = 4\n" + "".join(
        "\n[[package]]\n" + "".join(f"{key} = {json.dumps(raw[key])}\n" for key in fields) for raw in verified
    )
    copy = scratch / "verified-cargo-locks" / hashlib.sha256(str(path).encode()).hexdigest()[:16] / "Cargo.lock"
    copy.parent.mkdir(parents=True, exist_ok=True)
    copy.write_text(rendered, encoding="utf-8")
    skipped = tuple(
        sorted(
            {Package(Ecosystem.CARGO, str(raw["name"]), str(raw["version"])) for raw in unverified},
            key=lambda package: (package.name, package.version),
        )
    )
    return Lockfile(Ecosystem.CARGO, project, copy, parse_cargo_lock(rendered), skipped)


def parse_uv_lock(text: str) -> frozenset[Package]:
    document = tomllib.loads(text)
    found = set()
    for raw in document.get("package", []):
        if not isinstance(raw, dict):
            continue
        name, version, source = raw.get("name"), raw.get("version"), raw.get("source")
        if isinstance(name, str) and isinstance(version, str) and isinstance(source, dict) and "registry" in source:
            found.add(Package(Ecosystem.PYPI, canonicalize_name(name), version))
    return frozenset(found)


def uv_lock_requires_python(text: str) -> str | None:
    """The top-level requires-python of a uv.lock, or None when the lock records none.

    Raises ValueError when it is not a valid PEP 440 specifier set.
    """
    value = tomllib.loads(text).get("requires-python")
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError(f"requires-python must be a string, not {type(value).__name__}")
    try:
        SpecifierSet(value)
    except InvalidSpecifier as error:
        raise ValueError(f"requires-python {value!r} is not a valid specifier set: {error}") from error
    return value


def admits_fleet_python(requires_python: str) -> bool:
    """Whether the specifier set admits some CPython 3.15 release, the fleet's Python floor."""
    specifiers = SpecifierSet(requires_python)
    return any(specifiers.contains(version, prereleases=True) for version in _FLEET_PYTHON_PATCHES)


def _npm_targeted(os: object, cpu: object) -> bool:
    """Whether stuff's npm mirror, which serves only macOS and Linux on x64 and arm64, hosts the package."""
    for values, served in ((os, _NPM_PLATFORMS["os"]), (cpu, _NPM_PLATFORMS["cpu"])):
        if not isinstance(values, list) or not values:
            continue
        allowed = {value for value in values if isinstance(value, str) and not value.startswith("!")}
        denied = {value[1:] for value in values if isinstance(value, str) and value.startswith("!")}
        if (allowed and allowed.isdisjoint(served)) or (not allowed and served <= denied):
            return False
    return True


def parse_pnpm_lock(text: str, registries: Iterable[str]) -> frozenset[Package]:
    """Return registry packages stuff mirrors; tarballs count only when they come from one of registries."""
    try:
        documents = list(YAML(typ="safe", pure=True).load_all(text))
    except YAMLError as error:
        raise ValueError(f"pnpm-lock.yaml is not valid YAML: {error}") from error
    packages: dict[object, object] = {}
    for document in documents:
        section = document.get("packages") if isinstance(document, dict) else None
        if isinstance(section, dict):
            packages.update(section)
    prefixes = tuple(registries)
    found = set()
    for key, raw in packages.items():
        if not isinstance(key, str) or not isinstance(raw, dict):
            continue
        name, separator, version = key.rpartition("@")
        resolution = raw.get("resolution")
        if not separator or not name or not isinstance(resolution, dict) or "integrity" not in resolution:
            continue
        tarball = resolution.get("tarball")
        if tarball is not None and not (isinstance(tarball, str) and tarball.startswith(prefixes)):
            continue
        if not _npm_targeted(raw.get("os"), raw.get("cpu")):
            continue
        locked_version = raw.get("version")
        if "://" in version and isinstance(locked_version, str):
            version = locked_version
        found.add(Package(Ecosystem.NPM, name, version))
    return frozenset(found)


def _parse_lockfile(path: Path, policy: RegistryPolicy) -> frozenset[Package]:
    text = path.read_text(encoding="utf-8")
    ecosystem = _LOCKFILE_ECOSYSTEM[path.name]
    if ecosystem is Ecosystem.CARGO:
        return parse_cargo_lock(text)
    if ecosystem is Ecosystem.PYPI:
        return parse_uv_lock(text)
    return parse_pnpm_lock(text, (policy.npm_registry, audit_upgrades.UPSTREAM_NPM_REGISTRY))


def _key(package: Package) -> tuple[str, str]:
    if package.ecosystem is Ecosystem.PYPI:
        try:
            version = str(Version(package.version))
        except InvalidVersion:
            version = package.version
        return canonicalize_name(package.name), version
    if package.ecosystem is Ecosystem.CARGO:
        return package.name.replace("_", "-").casefold(), package.version
    return package.name.casefold(), package.version


def mirror_holds_file() -> Path:
    return paths.POLICY / "mirror-holds.toml"


def load_mirror_holds(path: Path | None = None) -> dict[tuple[Ecosystem, str, str], str]:
    """Read the versions the mirror must not try to publish, each with the reason it cannot."""
    target = mirror_holds_file() if path is None else path
    try:
        document = tomllib.loads(target.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, tomllib.TOMLDecodeError) as error:
        raise ValueError(f"cannot read mirror holds at {target}: {error}") from error
    mirrored = set(_LOCKFILE_ECOSYSTEM.values())
    holds: dict[tuple[Ecosystem, str, str], str] = {}
    for section, entries in document.items():
        ecosystem = next((item for item in mirrored if item.value == section), None)
        if ecosystem is None or not isinstance(entries, list):
            raise ValueError(f"{target}: [[{section}]] is not a list of holds for a mirrored ecosystem")
        for entry in entries:
            if (
                not isinstance(entry, dict)
                or set(entry) != {"name", "version", "reason"}
                or not all(isinstance(value, str) and value.strip() for value in entry.values())
            ):
                raise ValueError(f"{target}: each [[{section}]] hold needs exactly a name, a version and a reason")
            key = (ecosystem, *_key(Package(ecosystem, entry["name"], entry["version"])))
            if key in holds:
                raise ValueError(f"{target}: {section} {entry['name']} {entry['version']} is held twice")
            holds[key] = entry["reason"]
    return holds


def is_served(package: Package, served: Served) -> bool:
    name, version = _key(package)
    return version in served.get(package.ecosystem, {}).get(name, frozenset())


def read_served(policy: RegistryPolicy) -> dict[Ecosystem, dict[str, frozenset[str]]]:
    registries = {
        Ecosystem.CARGO: policy.cargo_source,
        Ecosystem.NPM: policy.npm_registry,
        Ecosystem.PYPI: policy.python_index,
    }
    served: dict[Ecosystem, dict[str, frozenset[str]]] = {}
    for ecosystem, registry in registries.items():
        catalog = audit.read_mirror_catalog(registry)
        versions: dict[str, set[str]] = {}
        for name, listed in catalog.items():
            for version in listed:
                key_name, key_version = _key(Package(ecosystem, name, version))
                versions.setdefault(key_name, set()).add(key_version)
        served[ecosystem] = {name: frozenset(values) for name, values in versions.items()}
    return served


def _mirrored_ecosystems(root: Path, repository: Repository, policy: RegistryPolicy) -> frozenset[Ecosystem]:
    """Ecosystems the repository resolves, or the registry-sources fixer will make it resolve, from stuff.

    A repository on another registry, such as an allowed work proxy, keeps it; one exempt from
    registry-sources stays on the public registries.
    """
    configured = audit_upgrades._configured_sources(root)
    moving = "registry-sources" not in repository.ignored_rules
    found = set()
    for ecosystem, current, stuff in (
        (Ecosystem.CARGO, configured.cargo if configured else None, policy.cargo_source),
        (Ecosystem.NPM, configured.npm if configured else None, policy.npm_registry),
        (Ecosystem.PYPI, configured.python if configured else None, policy.python_index),
    ):
        if current == stuff or (moving and current in _UPSTREAM_REGISTRIES[ecosystem]):
            found.add(ecosystem)
    return frozenset(found)


def _lockfiles_in(tree: Path, ecosystems: frozenset[Ecosystem]) -> list[Path]:
    """Every lockfile Git sees in the tree, since CI may build nested fixtures against the same registry.

    Ignored files are the host's own scratch, such as an upstream checkout a build extracted, which
    no CI run or consumer resolves. A tree outside Git, such as the relock sandbox copied from the
    Git-visible paths, is walked whole.
    """
    names = {name for name, ecosystem in _LOCKFILE_ECOSYSTEM.items() if ecosystem in ecosystems}
    visible = audit_upgrades._git_visible_paths(tree)
    if visible is not None:
        return [
            tree / relative
            for relative in visible
            if PurePosixPath(relative).name in names
            and not _PRUNED.intersection(PurePosixPath(relative).parts[:-1])
            and (tree / relative).is_file()
            and not (tree / relative).is_symlink()
        ]
    found = []
    for directory, subdirectories, files in os.walk(tree):
        subdirectories[:] = sorted(name for name in subdirectories if name not in _PRUNED)
        base = Path(directory)
        found.extend(
            base / name for name in sorted(files) if name in names and not (base / name).is_symlink()
        )
    return found


def _project_id(repository: Repository, tree: Path, lockfile: Path) -> str:
    relative = lockfile.parent.relative_to(tree).as_posix()
    base = f"{repository.id.owner}-{repository.id.name}"
    return base if relative == "." else f"{base}-{relative.replace('/', '-')}"


def eligible(repositories: Iterable[Repository]) -> list[Repository]:
    """Repositories audit-upgrades would upgrade."""
    return [
        repository
        for repository in repositories
        if not repository.private
        and "fork" not in repository.tags
        and "audit-upgrades" not in repository.ignored_rules
    ]


def _pinned_pnpm_versions(root: Path, ecosystems: frozenset[Ecosystem]) -> set[str]:
    """pnpm releases the repository's package.json files pin in packageManager beside a pnpm lockfile."""
    versions = set()
    for lockfile in _lockfiles_in(root, ecosystems):
        if lockfile.name != "pnpm-lock.yaml":
            continue
        try:
            manifest = json.loads((lockfile.parent / "package.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        pin = manifest.get("packageManager") if isinstance(manifest, dict) else None
        found = _PNPM_PIN.match(pin) if isinstance(pin, str) else None
        if found:
            versions.add(str(found.group(1)))
    return versions


def _pnpm_exe_lockfile(version: str, scratch: Path) -> Lockfile:
    """Resolve @pnpm/exe at version upstream into a scratch lockfile.

    A pnpm older than the pin switches to the pinned release by fetching @pnpm/exe, which no
    repository lockfile records, so the mirror resolves it on its own.
    """
    directory = scratch / f"pnpm-exe-{version}"
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "package.json").write_text(
        json.dumps({"name": "pnpm-exe", "private": True, "dependencies": {"@pnpm/exe": version}}), encoding="utf-8"
    )
    audit_upgrades._run_upgrade_task(
        audit.UpgradeTask(
            directory,
            [
                "pnpm",
                "install",
                "--lockfile-only",
                "--ignore-scripts",
                f"--registry={audit_upgrades.UPSTREAM_NPM_REGISTRY}",
            ],
            "pnpm",
        ),
        scratch,
    )
    path = directory / "pnpm-lock.yaml"
    packages = parse_pnpm_lock(path.read_text(encoding="utf-8"), (audit_upgrades.UPSTREAM_NPM_REGISTRY,))
    return Lockfile(Ecosystem.NPM, f"pnpm-exe-{version}", path, packages)


def _repository_lockfiles(
    catalog: Catalog, repository: Repository, policy: RegistryPolicy, scratch: Path
) -> tuple[list[Lockfile], str | None, set[str], set[SkippedLockfile]]:
    """Return the lockfiles to mirror, why the upstream relock failed if it did, the pinned pnpm releases,
    and the uv.lock files left out because their requires-python excludes the fleet's CPython.

    A failed relock still mirrors the current lockfiles. A uv.lock whose requires-python is not a
    valid specifier set fails the repository rather than being skipped.
    """
    root = catalog_module.repository_path(catalog, repository)
    if not root.is_dir():
        raise RuntimeError("checkout is missing; run repomod sync")
    ecosystems = _mirrored_ecosystems(root, repository, policy)
    if not ecosystems:
        return [], None, set(), set()
    pinned = _pinned_pnpm_versions(root, ecosystems)
    trees = [root]
    work = scratch / f"{repository.id.owner}-{repository.id.name}" / "sandbox" / root.name
    relock_error = None
    try:
        if audit_upgrades.upgrade_in_sandbox(root, repository, work, upstream=True):
            trees.append(work)
    except Exception as error:
        relock_error = f"upstream relock failed: {error}"
    lockfiles = []
    skipped = set()
    for tree in trees:
        for path in _lockfiles_in(tree, ecosystems):
            project = _project_id(repository, tree, path)
            if path.name == "Cargo.lock":
                lockfiles.append(_cargo_lockfile(path, project, scratch))
                continue
            if path.name == "uv.lock":
                relative = path.relative_to(tree).as_posix()
                try:
                    requires_python = uv_lock_requires_python(path.read_text(encoding="utf-8"))
                except ValueError as error:
                    raise ValueError(f"{relative}: {error}") from error
                if requires_python is not None and not admits_fleet_python(requires_python):
                    skipped.add(SkippedLockfile(str(repository.id), relative, requires_python))
                    continue
            lockfiles.append(Lockfile(_LOCKFILE_ECOSYSTEM[path.name], project, path, _parse_lockfile(path, policy)))
    return lockfiles, relock_error, pinned, skipped


def plan(
    catalog: Catalog,
    repositories: Sequence[Repository],
    policy: RegistryPolicy,
    served: Served,
    scratch: Path,
    *,
    workers: int = 8,
    holds: Holds | None = None,
) -> Plan:
    result = Plan()
    pnpm_pins: dict[str, list[str]] = {}
    with ThreadPoolExecutor(max_workers=max(1, min(workers, len(repositories) or 1))) as pool:
        futures = {
            pool.submit(_repository_lockfiles, catalog, repository, policy, scratch): repository
            for repository in repositories
        }
        for future in as_completed(futures):
            repository = futures[future]
            try:
                lockfiles, relock_error, pinned, skipped = future.result()
            except Exception as error:
                result.failures.append(f"{repository.id}: {error}")
                continue
            result.lockfiles.extend(lockfiles)
            result.skipped.extend(skipped)
            for version in pinned:
                pnpm_pins.setdefault(version, []).append(str(repository.id))
            if relock_error is not None:
                result.failures.append(f"{repository.id}: {relock_error}")
    for version, pinners in sorted(pnpm_pins.items()):
        try:
            result.lockfiles.append(_pnpm_exe_lockfile(version, scratch))
        except Exception as error:
            result.failures.append(f"{', '.join(sorted(pinners))}: @pnpm/exe@{version} (packageManager pin): {error}")
    result.lockfiles.sort(key=lambda lockfile: (lockfile.ecosystem.value, lockfile.project, str(lockfile.path)))
    result.failures.sort()
    result.skipped.sort()
    wanted = {package for lockfile in result.lockfiles for package in lockfile.packages}
    if any(lockfile.ecosystem is Ecosystem.PYPI for lockfile in result.lockfiles):
        wanted.update(
            Package(Ecosystem.PYPI, name, version) for name, version in load_approved_python_tool_versions().items()
        )
    unserved = {package for package in wanted if not is_served(package, served)}
    for package in unserved:
        reason = (holds or {}).get((package.ecosystem, *_key(package)))
        if reason is not None:
            result.held[package] = reason
    result.missing = unserved - result.held.keys()
    return result


def _stuff(runner: Runner, arguments: Sequence[str]) -> str | None:
    completed = runner(["stuff", "publish", *arguments])
    if completed.returncode == 0:
        return None
    detail = (completed.stderr or completed.stdout or "").strip()
    return detail.splitlines()[-1] if detail else f"exited with status {completed.returncode}"


def _ignore(_failure: str) -> None:
    return None


def _publish_batches(
    runner: Runner,
    batches: Sequence[tuple[str, Sequence[str]]],
    combined: Sequence[str] | None,
    on_failure: Callable[[str], None],
) -> list[str]:
    """Run the combined command when given, falling back to each batch to isolate failures."""
    if combined is not None and len(batches) > 1 and _stuff(runner, combined) is None:
        return []
    failures = []
    for label, arguments in batches:
        error = _stuff(runner, arguments)
        if error is not None:
            failures.append(f"{label}: {error}")
            on_failure(failures[-1])
    return failures


def publish(selected: Plan, runner: Runner, on_failure: Callable[[str], None] = _ignore) -> list[str]:
    """Publish the plan's missing packages, reporting each failure as it happens."""
    failures = []
    cargo = selected.lockfiles_for(Ecosystem.CARGO)
    if cargo:
        failures.extend(
            _publish_batches(
                runner,
                [(f"cargo {lockfile.project}", ["cargo", "--lockfile", str(lockfile.path)]) for lockfile in cargo],
                ["cargo", *(argument for lockfile in cargo for argument in ("--lockfile", str(lockfile.path)))],
                on_failure,
            )
        )
    failures.extend(
        _publish_batches(
            runner,
            [
                (f"npm {lockfile.project}", ["npm", "--lockfile", str(lockfile.path), "--project", lockfile.project])
                for lockfile in selected.lockfiles_for(Ecosystem.NPM)
            ],
            None,
            on_failure,
        )
    )
    python = [f"{package.name}=={package.version}" for package in selected.missing_in(Ecosystem.PYPI)]
    if python:
        failures.extend(
            _publish_batches(
                runner, [(f"pypi {spec}", ["pypi", spec]) for spec in python], ["pypi", *python], on_failure
            )
        )
    return failures


def wait_until_served(
    missing: Iterable[Package],
    read: Callable[[], Served],
    *,
    timeout: float = _SERVED_TIMEOUT_SECONDS,
    interval: float = _SERVED_POLL_SECONDS,
    clock: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
) -> set[Package]:
    """Poll the stuff catalogs until every package is served; return those still missing."""
    pending: set[Package] = set(missing)
    deadline = clock() + timeout
    while pending:
        served = read()
        pending = {package for package in pending if not is_served(package, served)}
        if not pending or clock() >= deadline:
            return pending
        sleep(interval)
    return pending


def _run(arguments: Sequence[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        list(arguments), capture_output=True, text=True, encoding="utf-8", errors="replace", check=False
    )


def mirror(
    catalog: Catalog,
    repositories: Sequence[Repository],
    *,
    dry_run: bool,
    workers: int = 8,
    runner: Runner = _run,
    policy: RegistryPolicy | None = None,
    read: Callable[[RegistryPolicy], Served] = read_served,
    wait: Callable[[Iterable[Package], Callable[[], Served]], set[Package]] = wait_until_served,
    on_plan: Callable[[Plan], None] | None = None,
    on_failure: Callable[[str], None] = _ignore,
    holds: Holds | None = None,
) -> Report:
    policy = policy or load_registry_policy()
    holds = load_mirror_holds() if holds is None else holds
    report = Report()
    with tempfile.TemporaryDirectory(prefix="repomod-mirror-") as temporary:
        selected = plan(
            catalog, eligible(repositories), policy, read(policy), Path(temporary), workers=workers, holds=holds
        )
        if on_plan is not None:
            on_plan(selected)
        report.failures.extend(selected.failures)
        for failure in selected.failures:
            on_failure(failure)
        if dry_run or not selected.missing:
            return report
        report.failures.extend(publish(selected, runner, on_failure))
    report.unserved = wait(selected.missing, lambda: read(policy))
    report.published = selected.missing - report.unserved
    if report.published:
        audit.forget_latest((policy.cargo_source, policy.npm_registry, policy.python_index))
    return report


def _crate_closure_lockfile(packages: Sequence[Package], scratch: Path) -> Lockfile:
    """Resolve the given crates.io releases and everything they depend on into a scratch lockfile.

    A release no repository locks yet has no lockfile for the mirror to publish from.
    """
    directory = scratch / "crates"
    (directory / "src").mkdir(parents=True)
    (directory / "src" / "lib.rs").write_text("", encoding="utf-8")
    dependencies = "".join(
        f"{json.dumps(package.name)} = {json.dumps('=' + package.version)}\n" for package in packages
    )
    (directory / "Cargo.toml").write_text(
        '[package]\nname = "repomod-mirror-crates"\nversion = "0.0.0"\nedition = "2021"\npublish = false\n\n'
        f"[dependencies]\n{dependencies}",
        encoding="utf-8",
    )
    audit_upgrades._run_upgrade_task(audit.UpgradeTask(directory, ["cargo", "generate-lockfile"], "cargo"), scratch)
    return _cargo_lockfile(directory / "Cargo.lock", "repomod-mirror-crates", scratch)


def mirror_crates(
    packages: Sequence[Package],
    *,
    runner: Runner = _run,
    policy: RegistryPolicy | None = None,
    read: Callable[[RegistryPolicy], Served] = read_served,
    wait: Callable[[Iterable[Package], Callable[[], Served]], set[Package]] = wait_until_served,
    holds: Holds | None = None,
) -> Report:
    """Publish crates.io releases that stuff does not serve yet, with their dependencies."""
    policy = policy or load_registry_policy()
    holds = load_mirror_holds() if holds is None else holds
    report = Report()
    served = read(policy)
    wanted = [package for package in packages if not is_served(package, served)]
    if not wanted:
        return report
    with tempfile.TemporaryDirectory(prefix="repomod-mirror-") as temporary:
        lockfile = _crate_closure_lockfile(wanted, Path(temporary))
        selected = Plan(lockfiles=[lockfile])
        for package in lockfile.packages:
            if is_served(package, served):
                continue
            reason = holds.get((package.ecosystem, *_key(package)))
            if reason is None:
                selected.missing.add(package)
            else:
                selected.held[package] = reason
        report.failures.extend(
            f"{package.label} held, not published: {reason}" for package, reason in selected.held_in(Ecosystem.CARGO)
        )
        if not selected.missing:
            return report
        report.failures.extend(publish(selected, runner))
    report.unserved = wait(selected.missing, lambda: read(policy))
    report.published = selected.missing - report.unserved
    return report


def _unverified_lines(selected: Plan) -> list[str]:
    skipped: dict[str, set[Package]] = {}
    for lockfile in selected.lockfiles:
        if lockfile.unverified:
            skipped.setdefault(lockfile.project, set()).update(lockfile.unverified)
    lines = []
    for project, packages in sorted(skipped.items()):
        ordered = sorted(packages, key=lambda package: (package.name, package.version))
        names = ", ".join(f"{package.name} {package.version}" for package in ordered[:_LISTED_UNVERIFIED])
        more = f", and {len(ordered) - _LISTED_UNVERIFIED} more" if len(ordered) > _LISTED_UNVERIFIED else ""
        lines.append(f"  {project}: {len(ordered)} without a Cargo.lock checksum, not published: {names}{more}")
    return ["cargo: lockfile entries stuff cannot verify, left out of publication", *lines] if lines else []


def summary(selected: Plan) -> list[str]:
    lines = []
    for ecosystem in (Ecosystem.CARGO, Ecosystem.NPM, Ecosystem.PYPI):
        missing = selected.missing_in(ecosystem)
        if missing:
            lines.append(f"{ecosystem.value}: {len(missing)} missing on stuff")
            lines.extend(f"  {package.name} {package.version}" for package in missing)
        held = selected.held_in(ecosystem)
        if held:
            lines.append(f"{ecosystem.value}: {len(held)} held, not published")
            lines.extend(f"  {package.name} {package.version}: {reason}" for package, reason in held)
    lines.extend(_unverified_lines(selected))
    lines = lines or ["stuff already serves every locked and upgradable version"]
    if selected.skipped:
        lines.append(
            f"pypi: {len(selected.skipped)} uv.lock skipped, requires-python excludes Python {_FLEET_PYTHON}"
        )
        lines.extend(f"  {skip.repository}: {skip.path} ({skip.requires_python})" for skip in selected.skipped)
    return lines
