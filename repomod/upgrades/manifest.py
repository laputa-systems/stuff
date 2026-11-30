from __future__ import annotations

import datetime
import tomllib
from collections.abc import Mapping, Sequence
from collections.abc import Set as AbstractSet
from dataclasses import dataclass
from enum import Enum
from pathlib import Path

from repomod import paths
from repomod.upgrades.values import items as as_items
from repomod.upgrades.values import table as as_table

SCHEMA_VERSION = 1


class EdgeKind(Enum):
    BUILD = "build"
    RUNTIME = "runtime"
    TEST = "test"
    DISTRIBUTION = "distribution"
    BOOTSTRAP = "bootstrap"
    CANARY = "canary"
    UPSTREAM = "upstream"

    @property
    def orders(self) -> bool:
        return self not in {EdgeKind.CANARY, EdgeKind.UPSTREAM}


class Strategy(Enum):
    FAST_FORWARD = "fast-forward"
    MERGE = "merge"
    REBASE = "rebase"
    RELEASE_SOURCE = "release-source"
    VENDORED = "vendored"
    HOLD = "hold"


class Promotion(Enum):
    TOOLS_LOCK = "tools-lock"
    BUILDLIB = "buildlib"
    OWNED_TOOLS_IMAGE = "owned-tools-image"
    REGISTRY = "registry"
    GIT_PIN = "git-pin"
    INSTALLER = "installer"
    NONE = "none"


_SUPPLEMENTAL_KINDS = frozenset(kind for kind in EdgeKind if kind not in {EdgeKind.CANARY, EdgeKind.UPSTREAM})


@dataclass(frozen=True, slots=True)
class Component:
    repository: str
    name: str
    summary: str
    paths: tuple[str, ...]
    products: tuple[str, ...]
    images: tuple[str, ...]

    @property
    def node(self) -> str:
        return f"{self.repository}#{self.name}"


@dataclass(frozen=True, slots=True)
class Tracking:
    strategy: Strategy
    upstream: str
    reason: str
    lock: str | None
    input: str | None
    history_rewrite: bool
    recovery_ref: str | None


@dataclass(frozen=True, slots=True)
class Canary:
    consumer: str
    reason: str
    platforms: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class RepositoryPolicy:
    repository: str
    critical: bool
    promotion: Promotion
    tracking: Tracking | None
    canaries: tuple[Canary, ...]
    alternative_validation: str | None


@dataclass(frozen=True, slots=True)
class Evidence:
    path: str
    contains: str


@dataclass(frozen=True, slots=True)
class SupplementalEdge:
    provider: str
    product: str | None
    consumer: str
    kind: EdgeKind
    reason: str
    evidence: Evidence


@dataclass(frozen=True, slots=True)
class Bootstrap:
    name: str
    nodes: tuple[str, ...]
    seed: str
    qualification: str


@dataclass(frozen=True, slots=True)
class Hold:
    repository: str
    input: str | None
    reason: str
    reassess: str
    expires: datetime.date | None


@dataclass(frozen=True, slots=True)
class Override:
    consumer: str
    path: str
    provider: str
    input_blob: str
    reason: str


@dataclass(frozen=True, slots=True)
class Rollout:
    name: str
    order: tuple[str, ...]
    reason: str


@dataclass(frozen=True, slots=True)
class Manifest:
    path: Path
    concurrency: int
    foundational_consumers: int
    components: tuple[Component, ...]
    repositories: Mapping[str, RepositoryPolicy]
    edges: tuple[SupplementalEdge, ...]
    bootstraps: tuple[Bootstrap, ...]
    holds: tuple[Hold, ...]
    overrides: tuple[Override, ...]
    rollouts: tuple[Rollout, ...]

    def policy(self, repository: str) -> RepositoryPolicy | None:
        return self.repositories.get(repository)


class ManifestError(ValueError):
    def __init__(self, problems: list[str]) -> None:
        super().__init__("\n".join(problems))
        self.problems = tuple(problems)


def default_path() -> Path:
    return paths.FLEET / "upgrades.toml"


class _Reader:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.problems: list[str] = []

    def fail(self, where: str, message: str) -> None:
        self.problems.append(f"{self.path.name}: {where}: {message}")

    def table(
        self, value: object, where: str, allowed: AbstractSet[str] | None, required: AbstractSet[str] = frozenset()
    ) -> Mapping[str, object]:
        if not isinstance(value, dict):
            self.fail(where, "must be a table")
            return {}
        entry = as_table(value)
        if allowed is not None:
            for key in sorted(set(entry) - allowed):
                self.fail(f"{where}.{key}", f"unknown field; allowed: {', '.join(sorted(allowed))}")
        for key in sorted(required - set(entry)):
            self.fail(f"{where}.{key}", "is required")
        return entry

    def text(self, table: Mapping[str, object], key: str, where: str, *, required: bool = True) -> str | None:
        value = table.get(key)
        if value is None:
            if required:
                self.fail(f"{where}.{key}", "is required")
            return None
        if not isinstance(value, str) or not value.strip():
            self.fail(f"{where}.{key}", "must be a non-empty string")
            return None
        return value

    def texts(self, table: Mapping[str, object], key: str, where: str) -> tuple[str, ...]:
        value = table.get(key, [])
        entries = [item for item in as_items(value) if isinstance(item, str) and item]
        if not isinstance(value, list) or len(entries) != len(value):
            self.fail(f"{where}.{key}", "must be a list of non-empty strings")
            return ()
        if len(set(entries)) != len(entries):
            self.fail(f"{where}.{key}", "has duplicate entries")
        return tuple(entries)

    def boolean(self, table: Mapping[str, object], key: str, where: str) -> bool:
        value = table.get(key, False)
        if not isinstance(value, bool):
            self.fail(f"{where}.{key}", "must be true or false")
            return False
        return value

    def choice[E: Enum](
        self, table: Mapping[str, object], key: str, where: str, kind: type[E], default: E | None
    ) -> E | None:
        value = table.get(key)
        if value is None:
            if default is None:
                self.fail(f"{where}.{key}", "is required")
            return default
        try:
            return kind(value)
        except ValueError:
            choices = ", ".join(str(item.value) for item in kind)
            self.fail(f"{where}.{key}", f"must be one of: {choices}")
            return None

    def items(self, value: object, where: str) -> Sequence[object]:
        if value is None:
            return ()
        if not isinstance(value, list):
            self.fail(where, "must be an array of tables")
            return ()
        return as_items(value)


def load_manifest(path: Path | None = None) -> Manifest:
    source = path or default_path()
    try:
        document = tomllib.loads(source.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        raise ManifestError([f"{source}: manifest not found"]) from error
    except tomllib.TOMLDecodeError as error:
        raise ManifestError([f"{source.name}: invalid TOML: {error}"]) from error
    reader = _Reader(source)
    root = reader.table(
        document,
        "<root>",
        {"version", "defaults", "components", "repos", "edges", "bootstrap", "holds", "overrides", "rollouts"},
        {"version"},
    )
    version = root.get("version")
    if version is not None and version != SCHEMA_VERSION:
        message = f"{source.name}: version: unsupported schema version {version!r}; expected {SCHEMA_VERSION}"
        raise ManifestError([message])
    defaults = reader.table(root.get("defaults", {}), "defaults", {"concurrency", "foundational_consumers"})
    concurrency = _positive(reader, defaults, "concurrency", "defaults", 1)
    foundational = _positive(reader, defaults, "foundational_consumers", "defaults", 5)
    manifest = Manifest(
        path=source,
        concurrency=concurrency,
        foundational_consumers=foundational,
        components=_components(reader, root.get("components", {})),
        repositories=_repositories(reader, root.get("repos", {})),
        edges=tuple(
            _edge(reader, raw, f"edges[{index}]")
            for index, raw in enumerate(reader.items(root.get("edges"), "edges"))
        ),
        bootstraps=tuple(
            _bootstrap(reader, raw, f"bootstrap[{index}]")
            for index, raw in enumerate(reader.items(root.get("bootstrap"), "bootstrap"))
        ),
        holds=tuple(
            _hold(reader, raw, f"holds[{index}]")
            for index, raw in enumerate(reader.items(root.get("holds"), "holds"))
        ),
        overrides=tuple(
            _override(reader, raw, f"overrides[{index}]")
            for index, raw in enumerate(reader.items(root.get("overrides"), "overrides"))
        ),
        rollouts=tuple(
            _rollout(reader, raw, f"rollouts[{index}]")
            for index, raw in enumerate(reader.items(root.get("rollouts"), "rollouts"))
        ),
    )
    if reader.problems:
        raise ManifestError(reader.problems)
    return manifest


def _positive(reader: _Reader, table: Mapping[str, object], key: str, where: str, default: int) -> int:
    value = table.get(key, default)
    if not isinstance(value, int) or isinstance(value, bool) or value < 1:
        reader.fail(f"{where}.{key}", "must be a positive integer")
        return default
    return value


def _components(reader: _Reader, raw: object) -> tuple[Component, ...]:
    components: list[Component] = []
    repositories = reader.table(raw, "components", None)
    for repository, entries in sorted(repositories.items()):
        named = reader.table(entries, f"components.{repository}", None)
        for name, value in sorted(named.items()):
            where = f"components.{repository}.{name}"
            table = reader.table(value, where, {"summary", "paths", "products", "images"}, {"summary", "paths"})
            component = Component(
                repository=repository,
                name=name,
                summary=reader.text(table, "summary", where) or "",
                paths=reader.texts(table, "paths", where),
                products=reader.texts(table, "products", where),
                images=reader.texts(table, "images", where),
            )
            if not component.paths:
                reader.fail(f"{where}.paths", "must name at least one path prefix")
            components.append(component)
    return tuple(components)


def _repositories(reader: _Reader, raw: object) -> dict[str, RepositoryPolicy]:
    policies: dict[str, RepositoryPolicy] = {}
    entries = reader.table(raw, "repos", None)
    for repository, value in sorted(entries.items()):
        where = f"repos.{repository}"
        table = reader.table(value, where, {"critical", "promotion", "tracking", "canaries", "alternative_validation"})
        tracking = _tracking(reader, table["tracking"], f"{where}.tracking") if "tracking" in table else None
        canaries = tuple(
            _canary(reader, item, f"{where}.canaries[{index}]")
            for index, item in enumerate(reader.items(table.get("canaries"), f"{where}.canaries"))
        )
        policies[repository] = RepositoryPolicy(
            repository=repository,
            critical=reader.boolean(table, "critical", where),
            promotion=reader.choice(table, "promotion", where, Promotion, Promotion.NONE) or Promotion.NONE,
            tracking=tracking,
            canaries=canaries,
            alternative_validation=reader.text(table, "alternative_validation", where, required=False),
        )
    return policies


def _tracking(reader: _Reader, raw: object, where: str) -> Tracking | None:
    table = reader.table(
        raw,
        where,
        {"strategy", "upstream", "reason", "lock", "input", "history", "recovery_ref"},
        {"strategy", "upstream", "reason"},
    )
    strategy = reader.choice(table, "strategy", where, Strategy, None)
    history = table.get("history", "preserve")
    if history not in {"preserve", "rewrite"}:
        reader.fail(f"{where}.history", "must be preserve or rewrite")
    lock = reader.text(table, "lock", where, required=False)
    if strategy in {Strategy.RELEASE_SOURCE, Strategy.VENDORED} and lock is None:
        reader.fail(f"{where}.lock", f"is required for strategy {strategy.value}")
    recovery = reader.text(table, "recovery_ref", where, required=False)
    if history == "rewrite" and recovery is None:
        reader.fail(f"{where}.recovery_ref", "is required when history = rewrite")
    if history == "rewrite" and strategy is not Strategy.REBASE:
        reader.fail(f"{where}.history", "rewrite is only meaningful for strategy rebase")
    upstream = reader.text(table, "upstream", where) or ""
    reason = reader.text(table, "reason", where) or ""
    if strategy is None:
        return None
    return Tracking(
        strategy=strategy,
        upstream=upstream,
        reason=reason,
        lock=lock,
        input=reader.text(table, "input", where, required=False),
        history_rewrite=history == "rewrite",
        recovery_ref=recovery,
    )


def _canary(reader: _Reader, raw: object, where: str) -> Canary:
    table = reader.table(raw, where, {"consumer", "reason", "platforms"}, {"consumer", "reason"})
    return Canary(
        consumer=reader.text(table, "consumer", where) or "",
        reason=reader.text(table, "reason", where) or "",
        platforms=reader.texts(table, "platforms", where),
    )


def _edge(reader: _Reader, raw: object, where: str) -> SupplementalEdge:
    table = reader.table(
        raw,
        where,
        {"provider", "product", "consumer", "kind", "reason", "evidence"},
        {"provider", "consumer", "kind", "reason", "evidence"},
    )
    kind = reader.choice(table, "kind", where, EdgeKind, None) or EdgeKind.BUILD
    if kind not in _SUPPLEMENTAL_KINDS:
        reader.fail(f"{where}.kind", "canary and upstream relationships belong in repos.<name>.canaries and tracking")
    evidence = reader.table(table.get("evidence", {}), f"{where}.evidence", {"path", "contains"}, {"path", "contains"})
    return SupplementalEdge(
        provider=reader.text(table, "provider", where) or "",
        product=reader.text(table, "product", where, required=False),
        consumer=reader.text(table, "consumer", where) or "",
        kind=kind,
        reason=reader.text(table, "reason", where) or "",
        evidence=Evidence(
            path=reader.text(evidence, "path", f"{where}.evidence") or "",
            contains=reader.text(evidence, "contains", f"{where}.evidence") or "",
        ),
    )


def _bootstrap(reader: _Reader, raw: object, where: str) -> Bootstrap:
    fields = {"name", "nodes", "seed", "qualification"}
    table = reader.table(raw, where, fields, fields)
    nodes = reader.texts(table, "nodes", where)
    if not nodes:
        reader.fail(f"{where}.nodes", "must name the nodes of the cycle it explains")
    return Bootstrap(
        name=reader.text(table, "name", where) or "",
        nodes=tuple(sorted(nodes)),
        seed=reader.text(table, "seed", where) or "",
        qualification=reader.text(table, "qualification", where) or "",
    )


def _hold(reader: _Reader, raw: object, where: str) -> Hold:
    table = reader.table(
        raw, where, {"repository", "input", "reason", "reassess", "expires"}, {"repository", "reason", "reassess"}
    )
    expires = table.get("expires")
    if expires is not None and not (isinstance(expires, datetime.date) and not isinstance(expires, datetime.datetime)):
        reader.fail(f"{where}.expires", "must be a TOML date such as 2027-01-31")
        expires = None
    return Hold(
        repository=reader.text(table, "repository", where) or "",
        input=reader.text(table, "input", where, required=False),
        reason=reader.text(table, "reason", where) or "",
        reassess=reader.text(table, "reassess", where) or "",
        expires=expires if isinstance(expires, datetime.date) else None,
    )


def _override(reader: _Reader, raw: object, where: str) -> Override:
    table = reader.table(
        raw,
        where,
        {"consumer", "path", "provider", "input_blob", "reason"},
        {"consumer", "path", "provider", "input_blob", "reason"},
    )
    return Override(
        consumer=reader.text(table, "consumer", where) or "",
        path=reader.text(table, "path", where) or "",
        provider=reader.text(table, "provider", where) or "",
        input_blob=reader.text(table, "input_blob", where) or "",
        reason=reader.text(table, "reason", where) or "",
    )


def _rollout(reader: _Reader, raw: object, where: str) -> Rollout:
    table = reader.table(raw, where, {"name", "order", "reason"}, {"name", "order", "reason"})
    order = reader.texts(table, "order", where)
    if len(order) < 2:
        reader.fail(f"{where}.order", "must name at least two nodes")
    return Rollout(
        name=reader.text(table, "name", where) or "", order=order, reason=reader.text(table, "reason", where) or ""
    )
