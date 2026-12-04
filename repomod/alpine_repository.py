"""The stuff Alpine repository: what `mirror/alpine.toml` serves and how consumers reach it.

`stuff publish mirror` publishes `mirror/alpine.toml` as a signed Alpine repository under the
approved `[artifacts] alpine` URL. Consumers pass `--repository=<alpine><branch>/main` and
`--repository=<alpine><branch>/community` to `apk add` and install the stuff public key into
`/etc/apk/keys`. Every `apk add name=version` pin in a Dockerfile, shell script, Makefile or
workflow is a demand on that repository; `repomod deps apks --write` fills it and the
`alpine-apk-repository` rule reports pins it does not serve.
"""

from __future__ import annotations

import hashlib
import re
import tomllib
from collections.abc import Iterable, Iterator, Mapping
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import cast, override

from repomod import git, install_parse, paths
from repomod.run_cache import cached

MANIFEST = paths.ROOT / "mirror" / "alpine.toml"
ARCHES = ("x86_64", "aarch64")
REPOSITORIES = ("main", "community")
KEYS_DIRECTORY = "/etc/apk/keys"

_SCHEMA_VERSION = 1
_BRANCH = re.compile(r"v[0-9]+\.[0-9]+")
_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9+._-]*")
_VERSION = re.compile(r"[0-9][A-Za-z0-9+._~-]*")
_SHA256 = re.compile(r"[0-9a-f]{64}")
_KEY = re.compile(r"keys/(stuff-[0-9a-f]{8}\.rsa\.pub)")
_PIN_PATHSPECS = (
    ":(glob)**/Dockerfile",
    ":(glob)**/Dockerfile.*",
    ":(glob)**/*.Dockerfile",
    ":(glob)**/Containerfile",
    ":(glob)**/*.sh",
    ":(glob)**/Makefile",
    ":(glob)**/GNUmakefile",
    ":(glob)**/*.mk",
    ":(glob).github/workflows/*.yml",
    ":(glob).github/workflows/*.yaml",
    ":(glob).github/actions/**/action.yml",
    ":(glob).github/actions/**/action.yaml",
)
_EXCLUDED_DIRECTORIES = frozenset({".work", "fixtures", "node_modules", "testdata", "third_party", "vendor"})
_APK = re.compile(r"(?<![\w./$-])apk(?=\s)")
_APK_VALUE_OPTIONS = frozenset(
    {
        "--arch",
        "--cache-dir",
        "--keys-dir",
        "--repositories-file",
        "--repository",
        "--root",
        "--virtual",
        "-X",
        "-p",
        "-t",
    }
)
_SEPARATORS = frozenset({"&&", "||", ";", "|", "&", ")", "(", "then", "do", "fi", "done"})
_DOCKER_ASSIGNMENT = re.compile(r"^\s*(?:ARG|ENV)\s+([A-Za-z_][A-Za-z0-9_]*)=(\S*)", re.IGNORECASE)
_VARIABLE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)")


@dataclass(frozen=True, order=True, slots=True)
class Pin:
    name: str
    version: str

    @override
    def __str__(self) -> str:
        return f"{self.name}={self.version}"


@dataclass(frozen=True, order=True, slots=True)
class Package:
    arch: str
    name: str
    version: str
    repository: str
    url: str
    sha256: str

    @property
    def file_name(self) -> str:
        return f"{self.name}-{self.version}.apk"


@dataclass(frozen=True, slots=True)
class Manifest:
    """The parsed `mirror/alpine.toml`."""

    branch: str
    key: str
    packages: tuple[Package, ...]

    @property
    def key_name(self) -> str:
        return PurePosixPath(self.key).name

    def served(self) -> dict[Pin, frozenset[str]]:
        arches: dict[Pin, set[str]] = {}
        for package in self.packages:
            arches.setdefault(Pin(package.name, package.version), set()).add(package.arch)
        return {pin: frozenset(values) for pin, values in arches.items()}


@dataclass(frozen=True, slots=True)
class AlpineRepository:
    """The published repository as a consumer sees it."""

    base: str
    manifest: Manifest
    key_sha256: str

    @property
    def key_name(self) -> str:
        return self.manifest.key_name

    @property
    def key_url(self) -> str:
        return f"{self.base}keys/{self.key_name}"

    @property
    def key_destination(self) -> str:
        return f"{KEYS_DIRECTORY}/{self.key_name}"

    @property
    def repository_urls(self) -> tuple[str, ...]:
        return tuple(f"{self.base}{self.manifest.branch}/{name}" for name in REPOSITORIES)

    def package_url(self, package: Package) -> str:
        return f"{self.base}{self.manifest.branch}/{package.repository}/{package.arch}/{package.file_name}"

    def missing_arches(self, pin: Pin) -> tuple[str, ...]:
        served = self.manifest.served().get(pin, frozenset())
        return tuple(arch for arch in ARCHES if arch not in served)


def parse_manifest(source: str) -> Manifest:
    try:
        document = tomllib.loads(source)
    except tomllib.TOMLDecodeError as error:
        raise ValueError(f"alpine.toml is invalid TOML: {error}") from error
    unknown = set(document) - {"schema_version", "branch", "key", "package"}
    if unknown:
        raise ValueError(f"alpine.toml has unknown keys: {', '.join(sorted(unknown))}")
    if document.get("schema_version") != _SCHEMA_VERSION:
        raise ValueError(f"alpine.toml schema_version must be {_SCHEMA_VERSION}")
    branch = document.get("branch")
    if not isinstance(branch, str) or _BRANCH.fullmatch(branch) is None:
        raise ValueError("alpine.toml branch must look like v3.24")
    key = document.get("key")
    if not isinstance(key, str) or _KEY.fullmatch(key) is None:
        raise ValueError("alpine.toml key must be keys/stuff-<8 hex>.rsa.pub")
    raw = document.get("package", [])
    if not isinstance(raw, list):
        raise ValueError("alpine.toml package must be an array of tables")
    packages: list[Package] = []
    seen: set[tuple[str, str, str]] = set()
    for index, entry in enumerate(raw):
        label = f"alpine.toml package {index + 1}"
        if not isinstance(entry, dict):
            raise ValueError(f"{label} must be a table")
        package = _parse_package(cast(dict[str, object], entry), label)
        identity = (package.arch, package.name, package.version)
        if identity in seen:
            raise ValueError(f"alpine.toml lists {package.arch} {package.name}={package.version} twice")
        seen.add(identity)
        packages.append(package)
    return Manifest(branch, key, tuple(sorted(packages)))


def _parse_package(entry: dict[str, object], label: str) -> Package:
    fields = ("repository", "arch", "name", "version", "url", "sha256")
    values = {field: value for field, value in entry.items() if isinstance(value, str)}
    if set(entry) != set(fields) or set(values) != set(fields):
        raise ValueError(f"{label} must contain only string {', '.join(fields)}")
    if values["repository"] not in REPOSITORIES:
        raise ValueError(f"{label} repository must be main or community")
    if values["arch"] not in ARCHES:
        raise ValueError(f"{label} arch must be x86_64 or aarch64")
    if _NAME.fullmatch(values["name"]) is None or _VERSION.fullmatch(values["version"]) is None:
        raise ValueError(f"{label} is not an Alpine package name and version")
    if not values["url"].startswith("https://") or any(character.isspace() for character in values["url"]):
        raise ValueError(f"{label} url must be an https URL")
    if _SHA256.fullmatch(values["sha256"]) is None:
        raise ValueError(f"{label} sha256 must be 64 lowercase hexadecimal characters")
    return Package(
        values["arch"], values["name"], values["version"], values["repository"], values["url"], values["sha256"]
    )


def render_manifest(manifest: Manifest) -> str:
    lines = [
        "# Generated by `repomod deps apks --write` from every pinned `apk add name=version` in the",
        "# catalog and the musl toolchain lock, plus each pin's dependency closure. Entries are",
        "# append-only: the mirror drop guard refuses a generation that stops serving a version.",
        "# Edit only branch and key by hand.",
        "",
        f"schema_version = {_SCHEMA_VERSION}",
        f'branch = "{manifest.branch}"',
        f'key = "{manifest.key}"',
    ]
    for package in sorted(manifest.packages):
        lines.extend(
            [
                "",
                "[[package]]",
                f'repository = "{package.repository}"',
                f'arch = "{package.arch}"',
                f'name = "{package.name}"',
                f'version = "{package.version}"',
                f'url = "{package.url}"',
                f'sha256 = "{package.sha256}"',
            ]
        )
    return "\n".join(lines) + "\n"


def load(base: str, manifest_path: Path = MANIFEST) -> AlpineRepository:
    """Read the committed manifest and the public key it names."""
    if manifest_path.is_symlink():
        raise ValueError(f"alpine.toml is a symlink: {manifest_path}")
    try:
        manifest = parse_manifest(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError) as error:
        raise ValueError(f"cannot read {manifest_path}: {error}") from error
    key_path = manifest_path.parent / manifest.key
    if key_path.is_symlink():
        raise ValueError(f"Alpine public key is a symlink: {key_path}")
    try:
        key = key_path.read_bytes()
    except OSError as error:
        raise ValueError(f"cannot read the Alpine public key: {error}") from error
    return AlpineRepository(base, manifest, hashlib.sha256(key).hexdigest())


def current() -> AlpineRepository:
    """The repository the approved `[artifacts] alpine` URL publishes from `mirror/alpine.toml`."""
    from repomod.rules.registry_sources import load_registry_policy

    return cached(("alpine-repository",), lambda: load(load_registry_policy().artifact_alpine))


@dataclass(frozen=True, order=True, slots=True)
class PinSite:
    """One package token of an `apk add`; `pin` is None when a variable leaves it unresolved."""

    path: str
    line: int
    token: str
    pin: Pin | None


def _variables(text: str) -> dict[str, str]:
    values = dict(install_parse.assignments(text))
    for raw in text.splitlines():
        match = _DOCKER_ASSIGNMENT.match(raw)
        if match is not None:
            value = match.group(2)
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                value = value[1:-1]
            values[match.group(1)] = value
    return values


def _expand(token: str, variables: Mapping[str, str]) -> str:
    for _ in range(4):
        expanded = _VARIABLE.sub(lambda match: variables.get(match.group(1) or match.group(2), match.group(0)), token)
        if expanded == token:
            break
        token = expanded
    return token


def _command_tokens(rest: str) -> Iterator[str]:
    """Yield `apk add` arguments up to the end of the shell command or of the quoted script."""
    for raw in rest.split():
        if raw in _SEPARATORS:
            return
        token = raw
        last = False
        if "\\n" in token:
            token = token.split("\\n", 1)[0]
            last = True
        stripped = token.rstrip("'\";)`")
        last = last or stripped != token
        token = stripped.lstrip("'\"(`")
        if token:
            yield token
        if last:
            return


def logical_lines(text: str) -> list[tuple[int, str]]:
    """Join backslash continuations, dropping comment lines inside them as Dockerfiles do."""
    lines: list[tuple[int, str]] = []
    pending: str | None = None
    start = 0
    for number, raw in enumerate(text.splitlines(), start=1):
        if pending is not None and raw.lstrip().startswith("#"):
            continue
        if pending is None:
            pending = ""
            start = number
        pending += install_parse.strip_comment(raw)
        if pending.rstrip().endswith("\\"):
            pending = pending.rstrip()[:-1] + " "
            continue
        lines.append((start, pending))
        pending = None
    if pending is not None:
        lines.append((start, pending))
    return lines


def pins_in_text(text: str) -> list[tuple[int, str, Pin | None]]:
    """Return `(line, token, pin)` for every versioned package token of every `apk add`."""
    variables = _variables(text)
    found: list[tuple[int, str, Pin | None]] = []
    for number, line in logical_lines(text):
        for match in _APK.finditer(line):
            tokens = iter(_command_tokens(line[match.end() :]))
            for token in tokens:
                if token == "add":
                    break
                if not token.startswith("-"):
                    tokens = iter(())
                    break
                if "=" not in token and token in _APK_VALUE_OPTIONS:
                    next(tokens, None)
            else:
                continue
            for token in tokens:
                if token.startswith("-"):
                    if "=" not in token and token in _APK_VALUE_OPTIONS:
                        next(tokens, None)
                    continue
                for word in _expand(token, variables).split():
                    name, separator, version = word.partition("=")
                    if not separator or any(marker in name for marker in "<>~"):
                        continue
                    if "$" in word:
                        found.append((number, token, None))
                    elif _NAME.fullmatch(name) and _VERSION.fullmatch(version):
                        found.append((number, token, Pin(name, version)))
    return found


def pin_files(root: Path) -> tuple[str, ...]:
    return tuple(
        relative
        for relative in git.tracked_paths(root, _PIN_PATHSPECS)
        if not _EXCLUDED_DIRECTORIES.intersection(PurePosixPath(relative).parts[:-1])
    )


def pins_in_checkout(root: Path) -> list[PinSite]:
    sites: list[PinSite] = []
    for relative in pin_files(root):
        path = root / relative
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        if "apk" not in text:
            continue
        sites.extend(PinSite(relative, line, token, pin) for line, token, pin in pins_in_text(text))
    return sorted(sites)


def demanded(sites: Iterable[PinSite]) -> list[Pin]:
    return sorted({site.pin for site in sites if site.pin is not None})
