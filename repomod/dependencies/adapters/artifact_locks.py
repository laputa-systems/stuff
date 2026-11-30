from __future__ import annotations

import json
import posixpath
import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import ClassVar, cast
from urllib.parse import unquote, urlsplit

from repomod.dependencies.model import (
    AdapterResult,
    Component,
    CoverageKind,
    Ecosystem,
    Edge,
    Evidence,
    InputContent,
    Instance,
    Issue,
    Project,
    Relation,
    Resolution,
    Scope,
    SourceKind,
    project_key,
    purl,
    redact_url,
)

_JSON_LOCKS = frozenset({"tools.lock.json", "sources.lock.json"})
_LINE_LOCKS = frozenset({"python.lock", "setup-dev.lock"})
_RELEASE_URL = re.compile(
    r"^https://github\.com/(?P<owner>[A-Za-z0-9_.-]+)/(?P<repo>[A-Za-z0-9_.-]+)/releases/download/"
    r"(?P<tag>[^/]+)/(?P<asset>[^/?#]+)$"
)
_RELEASE_REVISION = re.compile(r"^release-(?P<sha>[0-9a-f]{40})$")
_WHEEL = re.compile(r"^(?P<name>[A-Za-z0-9_.]+)-(?P<version>[^-]+)-[^-]+-[^-]+-[^-]+\.whl$")
_SHA256 = re.compile(r"^[0-9a-f]{64}$")
_TARGET_WORDS = ("aarch64", "x86_64", "arm64", "amd64", "x64", "universal", "darwin", "linux", "macos")

_ROLE_SCOPES: Mapping[str, Scope] = {
    "source": Scope.BUILD,
    "build-source": Scope.BUILD,
    "bootstrap-oracle": Scope.BUILD,
    "tool": Scope.TOOLCHAIN,
    "toolchain": Scope.TOOLCHAIN,
    "build-tool": Scope.TOOLCHAIN,
    "builder": Scope.IMAGE,
    "rootfs": Scope.IMAGE,
    "sdk": Scope.TOOLCHAIN,
    "executor": Scope.RUNTIME,
    "runtime": Scope.RUNTIME,
    "library": Scope.BUILD,
    "dev-tool": Scope.DEV,
    "check": Scope.TEST,
    "reference": Scope.OPTIONAL,
}


@dataclass(frozen=True, slots=True)
class LockedInput:
    url: str
    role: str
    version: str | None
    sha256: str | None
    target: str | None
    product: str | None
    locator: str


@dataclass(frozen=True, slots=True)
class ArtifactLocksAdapter:
    name: ClassVar[str] = "artifact-locks"

    def matches(self, path: str) -> bool:
        name = path.rsplit("/", 1)[-1]
        return name in _JSON_LOCKS or name in _LINE_LOCKS

    def extract(self, inputs: Sequence[InputContent]) -> AdapterResult:
        projects: dict[str, Project] = {}
        components: dict[str, Component] = {}
        instances: dict[str, Instance] = {}
        edges: list[Edge] = []
        issues: list[Issue] = []
        for content in inputs:
            locked, problems = parse_lock(content.path, content.text)
            issues.extend(problems)
            if not locked:
                continue
            directory = posixpath.dirname(content.path) or "."
            project = Project(project_key(directory, Ecosystem.GENERIC), Ecosystem.GENERIC, directory)
            projects.setdefault(project.id, project)
            for item in locked:
                component, instance = _instance(item, vendored=content.vendored)
                components.setdefault(component.purl, component)
                instances.setdefault(instance.id, instance)
                scope = _ROLE_SCOPES.get(item.role, Scope.BUILD)
                edges.append(
                    Edge(
                        from_id=project.id,
                        to_id=instance.id,
                        relation=Relation.DIRECT,
                        scope=scope,
                        optional=scope is Scope.OPTIONAL,
                        constraint=None,
                        resolved_version=item.version,
                        condition=f"target == {item.target}" if item.target is not None else None,
                        source_kind=instance.source_kind,
                        resolution=Resolution.RESOLVED if item.sha256 is not None else Resolution.DECLARED_ONLY,
                        evidence=(Evidence(content.path, item.locator),),
                    )
                )
        return AdapterResult(
            projects=tuple(projects.values()),
            components=tuple(components.values()),
            instances=tuple(instances.values()),
            edges=tuple(edges),
            issues=tuple(issues),
        )


def parse_lock(path: str, text: str) -> tuple[tuple[LockedInput, ...], tuple[Issue, ...]]:
    name = path.rsplit("/", 1)[-1]
    if name in _JSON_LOCKS:
        try:
            document = json.loads(text)
        except json.JSONDecodeError as error:
            return (), (Issue(CoverageKind.PARSE_ERROR, f"invalid JSON: {error.msg}", path, f"L{error.lineno}"),)
        if not isinstance(document, dict):
            return (), (Issue(CoverageKind.PARSE_ERROR, "lock document must be an object", path),)
        if name == "tools.lock.json":
            return _tools_lock(path, _table(document))
        return _sources_lock(path, _table(document))
    return _line_lock(path, text)


def _tools_lock(path: str, document: Mapping[str, object]) -> tuple[tuple[LockedInput, ...], tuple[Issue, ...]]:
    tools = document.get("tools")
    if not isinstance(tools, dict):
        return (), (Issue(CoverageKind.PARSE_ERROR, "tools.lock.json has no tools table", path),)
    items: list[LockedInput] = []
    issues: list[Issue] = []
    for key, raw in sorted(_table(tools).items()):
        locator = f"tools.{key}"
        entry = _table(raw)
        repository, tag, assets = _text(entry.get("repository")), _text(entry.get("tag")), entry.get("assets")
        if repository is None or "/" not in repository or tag is None or not isinstance(assets, dict):
            issues.append(Issue(CoverageKind.PARSE_ERROR, "tool entry needs repository, tag and assets", path, locator))
            continue
        product = _text(entry.get("product")) or key
        version = _text(entry.get("version"))
        for target, raw_asset in sorted(_table(assets).items()):
            asset = _table(raw_asset)
            asset_name, digest = _text(asset.get("name")), _text(asset.get("sha256"))
            if asset_name is None or digest is None or not _is_sha256(digest):
                issues.append(
                    Issue(CoverageKind.PARSE_ERROR, "asset needs a name and sha256", path, f"{locator}.assets.{target}")
                )
                continue
            items.append(
                LockedInput(
                    url=f"https://github.com/{repository}/releases/download/{tag}/{asset_name}",
                    role="tool",
                    version=version or tag,
                    sha256=digest,
                    target=target,
                    product=product,
                    locator=f"{locator}.assets.{target}",
                )
            )
    return tuple(items), tuple(issues)


def _sources_lock(path: str, document: Mapping[str, object]) -> tuple[tuple[LockedInput, ...], tuple[Issue, ...]]:
    raw_inputs = document.get("inputs")
    if not isinstance(raw_inputs, list):
        return (), (Issue(CoverageKind.PARSE_ERROR, "sources.lock.json has no inputs list", path),)
    items: list[LockedInput] = []
    issues: list[Issue] = []
    for index, raw in enumerate(_items(raw_inputs)):
        locator = f"inputs[{index}]"
        entry = _table(raw)
        name = _text(entry.get("name"))
        urls = [_text(value) for value in _items(entry.get("urls"))] or [_text(entry.get("url"))]
        url = next((value for value in urls if value is not None and value.startswith("https://")), None)
        image = _text(entry.get("image"))
        if image is not None:
            url = f"oci://{image}"
        if name is None or url is None:
            message = "input needs a name and an https URL or image"
            issues.append(Issue(CoverageKind.PARSE_ERROR, message, path, locator))
            continue
        digest = _text(entry.get("sha256"))
        items.append(
            LockedInput(
                url=url,
                role=_text(entry.get("role")) or "source",
                version=_text(entry.get("version")),
                sha256=digest if digest is not None and _is_sha256(digest) else None,
                target=_text(entry.get("target")),
                product=_text(entry.get("tool")),
                locator=locator,
            )
        )
    for tool, raw in sorted(_table(document.get("darwin_tools")).items()):
        entry = _table(raw)
        url = _text(entry.get("url"))
        if url is None:
            issues.append(Issue(CoverageKind.PARSE_ERROR, "darwin tool needs a URL", path, f"darwin_tools.{tool}"))
            continue
        digest = _text(entry.get("sha256"))
        items.append(
            LockedInput(
                url=url,
                role="build-tool",
                version=None,
                sha256=digest if digest is not None and _is_sha256(digest) else None,
                target="aarch64-apple-darwin",
                product=tool,
                locator=f"darwin_tools.{tool}",
            )
        )
    return tuple(items), tuple(issues)


def _line_lock(path: str, text: str) -> tuple[tuple[LockedInput, ...], tuple[Issue, ...]]:
    items: list[LockedInput] = []
    issues: list[Issue] = []
    role = "bootstrap-oracle" if path.rsplit("/", 1)[-1] == "python.lock" else "dev-tool"
    for number, raw in enumerate(text.splitlines(), start=1):
        fields = raw.split()
        if not fields or fields[0].startswith("#"):
            continue
        locator = f"L{number}"
        match fields:
            case ["release", _tag] | ["uv_version", _tag]:
                continue
            case ["wheel", url, digest]:
                items.append(
                    LockedInput(url, "library", None, digest if _is_sha256(digest) else None, None, None, locator)
                )
            case [tool, target, url, _size, digest] if url.startswith("https://"):
                items.append(
                    LockedInput(url, role, None, digest if _is_sha256(digest) else None, target, tool, locator)
                )
            case _:
                issues.append(Issue(CoverageKind.UNSUPPORTED_FORMAT, "unrecognized lock line", path, locator))
    return tuple(items), tuple(issues)


def release_reference(url: str) -> tuple[str, str, str] | None:
    match = _RELEASE_URL.match(url)
    if match is None:
        return None
    return f"{match['owner']}/{match['repo']}", unquote(match["tag"]), unquote(match["asset"])


def release_revision(tag: str) -> str | None:
    return tag.removeprefix("release-") if _RELEASE_REVISION.match(tag) is not None else None


def _instance(item: LockedInput, *, vendored: bool) -> tuple[Component, Instance]:
    source_kind = SourceKind.VENDORED if vendored else SourceKind.URL
    if item.url.startswith("oci://"):
        reference = item.url.removeprefix("oci://")
        image, _, digest = reference.partition("@")
        name = image.rsplit(":", 1)[0] if ":" in image.rsplit("/", 1)[-1] else image
        component = Component(purl(Ecosystem.DOCKER, name), Ecosystem.DOCKER, name, name)
        instance_purl = purl(Ecosystem.DOCKER, name, digest or None, qualifiers=_qualifiers(item, None))
        return component, Instance(
            id=f"{instance_purl}#{item.role}",
            purl=instance_purl,
            component=component.purl,
            version=digest or item.version,
            source_kind=SourceKind.IMAGE,
            context=_context(item),
        )
    target = redact_url(item.url, drop_query_and_fragment=True)
    filename = urlsplit(target).path.rstrip("/").rsplit("/", 1)[-1] or "artifact"
    wheel = _WHEEL.match(filename)
    if wheel is not None:
        name = wheel["name"].replace("_", "-").lower()
        component = Component(purl(Ecosystem.PYPI, name), Ecosystem.PYPI, name, name)
        instance_purl = purl(Ecosystem.PYPI, name, wheel["version"], qualifiers=_qualifiers(item, target))
        return component, Instance(
            id=f"{instance_purl}#{item.role}",
            purl=instance_purl,
            component=component.purl,
            version=wheel["version"],
            source_kind=source_kind,
            context=_context(item),
        )
    release = release_reference(target)
    component = Component(purl(Ecosystem.ARTIFACT, filename), Ecosystem.ARTIFACT, filename, filename)
    instance_purl = purl(Ecosystem.ARTIFACT, filename, qualifiers=_qualifiers(item, target))
    return component, Instance(
        id=f"{instance_purl}#{item.role}",
        purl=instance_purl,
        component=component.purl,
        version=item.version or (release[1] if release is not None else None),
        source_kind=source_kind,
        context=_context(item),
        repository_url=f"https://github.com/{release[0]}" if release is not None else None,
        commit=release_revision(release[1]) if release is not None else None,
    )


def _qualifiers(item: LockedInput, url: str | None) -> dict[str, str]:
    qualifiers: dict[str, str] = {}
    if url is not None:
        qualifiers["download_url"] = url
    if item.sha256 is not None:
        qualifiers["checksum"] = f"sha256:{item.sha256}"
    return qualifiers


def _context(item: LockedInput) -> str:
    product = item.product or _product_from_asset(item.url)
    parts = [f"role={item.role}"]
    if product is not None:
        parts.append(f"product={product}")
    if item.target is not None:
        parts.append(f"target={item.target}")
    return ";".join(parts)


def _product_from_asset(url: str) -> str | None:
    release = release_reference(url)
    if release is None:
        return None
    stem = release[2]
    pieces: list[str] = []
    for piece in stem.split("-"):
        if not piece or piece[0].isdigit() or piece.startswith(_TARGET_WORDS):
            break
        pieces.append(piece)
    return "-".join(pieces) or None


def _is_sha256(value: str) -> bool:
    return _SHA256.fullmatch(value) is not None


def _table(value: object) -> Mapping[str, object]:
    if isinstance(value, dict):
        return cast("dict[str, object]", value)
    return {}


def _items(value: object) -> Sequence[object]:
    if isinstance(value, list):
        return cast("list[object]", value)
    return ()


def _text(value: object) -> str | None:
    return value if isinstance(value, str) and value != "" else None
