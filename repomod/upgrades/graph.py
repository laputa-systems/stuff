from __future__ import annotations

import datetime
import hashlib
import itertools
import json
import re
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Literal
from urllib.parse import parse_qsl, unquote, urlsplit

from repomod.dependencies.graph import Inventory
from repomod.dependencies.model import Component as InventoryComponent
from repomod.dependencies.model import Ecosystem, Edge, Instance, RepositoryData, RepositoryState, Scope, SourceKind
from repomod.types import Catalog
from repomod.upgrades.manifest import Component, EdgeKind, Manifest, SupplementalEdge

type Level = Literal["error", "warning"]
type ReadFile = Callable[[str, str, str], str | None]

_GITHUB_REPOSITORY = re.compile(
    r"^(?:git\+)?(?:https?://|ssh://git@|git@)(?:codeload\.)?github\.com[/:](?P<owner>[A-Za-z0-9_.-]+)/(?P<repo>[A-Za-z0-9_.-]+?)(?:\.git)?(?:[/?#]|$)"
)
_REGISTRY_ECOSYSTEMS = frozenset({Ecosystem.CARGO, Ecosystem.PYPI, Ecosystem.NPM})
_SUBSTITUTABLE = frozenset({Ecosystem.APK, Ecosystem.SYSTEM, Ecosystem.GITHUB})
_PUBLISHING_TAG = {Ecosystem.CARGO: "crates-io", Ecosystem.PYPI: "pypi", Ecosystem.NPM: "npm"}
_LOCAL_SOURCES = frozenset({SourceKind.WORKSPACE, SourceKind.PATH})
_STUFF_PYPI = "://pypi.17166969.xyz/"
_STUFF_WHEEL = "stuff-wheel"


@dataclass(frozen=True, slots=True)
class Diagnostic:
    level: Level
    where: str
    message: str

    def render(self) -> str:
        return f"{self.level}: {self.where}: {self.message}"


@dataclass(frozen=True, slots=True)
class UpgradeEdge:
    provider: str
    consumer: str
    kind: EdgeKind
    status: Literal["observed", "declared"]
    product: str | None
    path: str
    locator: str
    resolved: str | None = None
    revision: str | None = None
    digests: tuple[str, ...] = ()
    conditions: tuple[str, ...] = ()
    reason: str | None = None

    @property
    def key(self) -> tuple[str, ...]:
        return (self.provider, self.consumer, self.kind.value, self.product or "", self.path)

    def to_json(self) -> dict[str, object]:
        value: dict[str, object] = {
            "provider": self.provider,
            "consumer": self.consumer,
            "kind": self.kind.value,
            "status": self.status,
            "product": self.product,
            "evidence": {"path": self.path, "locator": self.locator},
            "resolved": self.resolved,
            "revision": self.revision,
            "digests": list(self.digests),
            "conditions": list(self.conditions),
        }
        if self.reason is not None:
            value["reason"] = self.reason
        return value


@dataclass(frozen=True, slots=True)
class UpstreamInput:
    repository: str
    name: str
    version: str | None
    url: str
    role: str
    path: str


@dataclass(frozen=True, slots=True)
class Substitution:
    consumer: str
    name: str
    producer: str


@dataclass(frozen=True, slots=True)
class Coverage:
    repository: str
    state: Literal["covered", "partial", "excluded", "held", "missing", "failed", "unavailable"]
    detail: str
    blocks_ordering: bool


@dataclass(frozen=True, slots=True)
class UpgradeGraph:
    nodes: tuple[str, ...]
    repositories: Mapping[str, str]
    boundary: frozenset[str]
    edges: tuple[UpgradeEdge, ...]
    upstream: tuple[UpstreamInput, ...]
    substitutions: tuple[Substitution, ...]
    coverage: tuple[Coverage, ...]
    unresolved: tuple[Diagnostic, ...]
    diagnostics: tuple[Diagnostic, ...]
    fingerprints: Mapping[str, str]
    commits: Mapping[str, str | None] = field(default_factory=dict)

    @property
    def errors(self) -> tuple[Diagnostic, ...]:
        return tuple(item for item in self.diagnostics if item.level == "error")

    def repository_of(self, node: str) -> str:
        return self.repositories[node]


@dataclass(frozen=True, slots=True)
class Inputs:
    catalog: Catalog
    inventory: Inventory
    manifest: Manifest
    owners: frozenset[str]
    upstreams: Mapping[str, str]
    today: datetime.date
    read_file: ReadFile
    substitute: Callable[[str], str | None]
    policy_files: tuple[Path, ...]


def build(inputs: Inputs) -> UpgradeGraph:
    builder = _Builder(inputs)
    return builder.build()


class _Builder:
    def __init__(self, inputs: Inputs) -> None:
        self.inputs = inputs
        self.manifest = inputs.manifest
        self.diagnostics: list[Diagnostic] = []
        self.unresolved: list[Diagnostic] = []
        managed = {str(repository.id): repository for repository in inputs.catalog.repositories}
        ignored = {str(repository.id): repository for repository in inputs.catalog.ignored}
        self.managed = managed
        self.ignored = ignored
        self.canonical = {name.casefold(): name for name in (*managed, *ignored)}
        self.components: dict[str, list[Component]] = {}
        for component in self.manifest.components:
            self.components.setdefault(component.repository, []).append(component)
        self.products: dict[str, str] = {}
        self.images: dict[str, str] = {}
        self.registry_names = self._registry_names()

    def error(self, where: str, message: str) -> None:
        self.diagnostics.append(Diagnostic("error", where, message))

    def warning(self, where: str, message: str) -> None:
        self.diagnostics.append(Diagnostic("warning", where, message))

    def repo(self, value: str, where: str) -> str | None:
        name = self.canonical.get(value.casefold())
        if name is None:
            self.error(where, f"{value} is not a catalogued repository")
        elif name != value:
            self.error(where, f"{value} must be spelled {name}")
            return None
        return name

    def node(self, value: str, where: str) -> str | None:
        repository, _, component = value.partition("#")
        name = self.repo(repository, where)
        if name is None:
            return None
        if component and component not in {item.name for item in self.components.get(name, [])}:
            self.error(where, f"{name} has no component {component!r}; declare it under [components.\"{name}\"]")
            return None
        return value

    def build(self) -> UpgradeGraph:
        self._validate_components()
        nodes: dict[str, str] = {name: name for name in (*self.managed, *self.ignored)}
        for component in self.manifest.components:
            nodes[component.node] = component.repository
        edges: dict[tuple[str, ...], UpgradeEdge] = {}
        upstream: list[UpstreamInput] = []
        substitutions: set[Substitution] = set()
        for name, data in sorted(self.inputs.inventory.repositories.items()):
            consumer_repo = self.canonical.get(name.casefold())
            if consumer_repo is None:
                continue
            for edge in self._observed(consumer_repo, data, upstream, substitutions):
                existing = edges.get(edge.key)
                edges[edge.key] = edge if existing is None else _merge(existing, edge)
        self._apply_overrides(edges)
        for index, declared in enumerate(self.manifest.edges):
            edge = self._declared(index, declared, edges)
            if edge is not None:
                edges[edge.key] = edge
        for repository, policy in sorted(self.manifest.repositories.items()):
            where = f"repos.{repository}"
            if self.repo(repository, where) is None:
                continue
            self._validate_tracking(repository, where)
            for index, canary in enumerate(policy.canaries):
                consumer = self.node(canary.consumer, f"{where}.canaries[{index}].consumer")
                if consumer is None:
                    continue
                if consumer.partition("#")[0] == repository:
                    self.error(f"{where}.canaries[{index}]", "a producer cannot be its own canary")
                    continue
                edge = UpgradeEdge(
                    provider=repository,
                    consumer=consumer,
                    kind=EdgeKind.CANARY,
                    status="declared",
                    product=None,
                    path=str(self.manifest.path.name),
                    locator=f"{where}.canaries[{index}]",
                    conditions=tuple(f"target == {platform}" for platform in canary.platforms),
                    reason=canary.reason,
                )
                edges[edge.key] = edge
            if policy.alternative_validation is not None and repository not in self.managed:
                self.error(f"{where}.alternative_validation", "applies only to managed repositories")
        self._validate_bootstraps_holds_rollouts()
        ordered = tuple(sorted(edges.values(), key=lambda item: item.key))
        coverage = self._coverage()
        return UpgradeGraph(
            nodes=tuple(sorted(nodes)),
            repositories=nodes,
            boundary=frozenset(self.ignored),
            edges=ordered,
            upstream=tuple(sorted(upstream, key=lambda item: (item.repository, item.path, item.name, item.url))),
            substitutions=tuple(sorted(substitutions, key=lambda item: (item.consumer, item.name))),
            coverage=coverage,
            unresolved=tuple(sorted(set(self.unresolved), key=lambda item: (item.where, item.message))),
            diagnostics=tuple(self.diagnostics),
            fingerprints=self._fingerprints(),
            commits={name: entry.commit for name, entry in self.inputs.inventory.entries.items()},
        )

    def _validate_components(self) -> None:
        for component in self.manifest.components:
            where = f"components.{component.repository}.{component.name}"
            if self.repo(component.repository, where) is None:
                continue
            for product in component.products:
                owner = self.products.setdefault(product, component.node)
                if owner != component.node:
                    message = f"product {product!r} is also claimed by {owner}; a product needs one producer"
                    self.error(f"{where}.products", message)
            for image in component.images:
                owner = self.images.setdefault(image, component.node)
                if owner != component.node:
                    self.error(f"{where}.images", f"image {image!r} is also claimed by {owner}")
        for repository, components in self.components.items():
            prefixes = sorted((prefix, component.name) for component in components for prefix in component.paths)
            for (left, left_name), (right, right_name) in itertools.pairwise(prefixes):
                if left_name != right_name and right.startswith(left):
                    self.error(
                        f"components.{repository}",
                        f"path {right!r} of {right_name} lies inside {left!r} of {left_name}; "
                        "component paths must not overlap",
                    )

    def _registry_names(self) -> dict[tuple[Ecosystem | str, str], set[str]]:
        names: dict[tuple[Ecosystem | str, str], set[str]] = {}
        for name, data in self.inputs.inventory.repositories.items():
            repository = self.canonical.get(name.casefold())
            if repository is None or "fork" in self._tags(repository):
                continue
            tags = set(self._tags(repository))
            components = {component.purl: component for component in data.components}
            for instance in data.instances:
                component = components.get(instance.component)
                if component is None or not instance.first_party or instance.source_kind not in _LOCAL_SOURCES:
                    continue
                key = _package_key(component.name)
                if component.ecosystem in _REGISTRY_ECOSYSTEMS and _PUBLISHING_TAG[component.ecosystem] in tags:
                    names.setdefault((component.ecosystem, key), set()).add(repository)
                if component.ecosystem in {Ecosystem.LOCAL, Ecosystem.PYPI}:
                    names.setdefault((_STUFF_WHEEL, key), set()).add(repository)
        return names

    def _tags(self, repository: str) -> tuple[str, ...]:
        found = self.managed.get(repository) or self.ignored.get(repository)
        return found.tags if found is not None else ()

    def _observed(
        self,
        consumer_repo: str,
        data: RepositoryData,
        upstream: list[UpstreamInput],
        substitutions: set[Substitution],
    ) -> Iterable[UpgradeEdge]:
        instances = {instance.id: instance for instance in data.instances}
        components = {component.purl: component for component in data.components}
        for edge in data.edges:
            instance = instances.get(edge.to_id)
            if instance is None:
                continue
            component = components.get(instance.component)
            context = _context(instance.context)
            role = context.get("role")
            if role == "reference":
                continue
            evidence = edge.evidence[0] if edge.evidence else None
            path = evidence.path if evidence is not None else ""
            locator = evidence.locator if evidence is not None else ""
            provider_repo, product = self._provider(consumer_repo, instance, component, context, path)
            if provider_repo is None:
                if role in {"source", "bootstrap-oracle"} and component is not None:
                    upstream.append(
                        UpstreamInput(
                            repository=consumer_repo,
                            name=component.name,
                            version=instance.version,
                            url=_qualifiers(instance.purl).get("download_url", instance.purl),
                            role=role,
                            path=path,
                        )
                    )
                elif component is not None and component.ecosystem in _SUBSTITUTABLE:
                    producer = self.inputs.substitute(component.name)
                    if producer is not None and producer != consumer_repo:
                        substitutions.add(Substitution(consumer_repo, component.name, producer))
                continue
            consumer = self._consumer_node(consumer_repo, path)
            provider = self._provider_node(provider_repo, product, instance)
            if provider == consumer:
                continue
            yield UpgradeEdge(
                provider=provider,
                consumer=consumer,
                kind=_kind(edge, role),
                status="observed",
                product=product,
                path=path,
                locator=locator if context.get("target") is None else locator.rsplit(".assets.", 1)[0],
                resolved=instance.version,
                revision=instance.commit,
                digests=_digests(instance.purl),
                conditions=(edge.condition,) if edge.condition is not None else (),
            )

    def _provider(
        self,
        consumer_repo: str,
        instance: Instance,
        component: InventoryComponent | None,
        context: Mapping[str, str],
        path: str,
    ) -> tuple[str | None, str | None]:
        product = context.get("product")
        qualifiers = _qualifiers(instance.purl)
        github = component is not None and component.ecosystem is Ecosystem.GITHUB
        if component is not None and github and instance.purl.startswith("pkg:github/"):
            parts = component.name.split("/")
            if len(parts) >= 2:
                candidate = self._owned(f"{parts[0]}/{parts[1]}", consumer_repo, path)
                subpath = instance.purl.partition("#")[2]
                return candidate, product if product is not None else (subpath or None)
        if component is not None and component.ecosystem is Ecosystem.DOCKER:
            host = urlsplit(qualifiers.get("repository_url", "")).hostname
            reference = f"{host}/{component.name}" if host is not None else component.name
            node = self.images.get(reference)
            if node is not None:
                return node.partition("#")[0], reference
            return None, None
        urls = (instance.repository_url, instance.vcs_url, qualifiers.get("download_url"), qualifiers.get("vcs_url"))
        for url in urls:
            if url is None:
                continue
            match = _GITHUB_REPOSITORY.match(url)
            if match is None:
                continue
            owned = self._owned(f"{match['owner']}/{match['repo']}", consumer_repo, path)
            if owned is not None:
                return owned, product or (component.name if component is not None else None)
            return None, None
        if component is not None and component.ecosystem in _REGISTRY_ECOSYSTEMS:
            key = _package_key(component.name)
            producers = set(self.registry_names.get((component.ecosystem, key), set()))
            if component.ecosystem is Ecosystem.PYPI and _STUFF_PYPI in qualifiers.get("download_url", ""):
                producers |= self.registry_names.get((_STUFF_WHEEL, key), set())
            producers -= {consumer_repo}
            if len(producers) == 1:
                return next(iter(producers)), component.name
            if len(producers) > 1:
                self.unresolved.append(
                    Diagnostic(
                        "warning",
                        f"{consumer_repo}:{path}",
                        f"{component.ecosystem.value} package {component.name} has several producers: "
                        + ", ".join(sorted(producers)),
                    )
                )
        return None, None

    def _owned(self, repository: str, consumer_repo: str, path: str) -> str | None:
        owner = repository.partition("/")[0].casefold()
        if owner not in self.inputs.owners:
            return None
        name = self.canonical.get(repository.casefold())
        if name is None:
            self.unresolved.append(
                Diagnostic("warning", f"{consumer_repo}:{path}", f"owned provider {repository} is not catalogued")
            )
        return name

    def _consumer_node(self, repository: str, path: str) -> str:
        best: tuple[int, str] | None = None
        for component in self.components.get(repository, []):
            for prefix in component.paths:
                matched = path == prefix.rstrip("/") or path.startswith(prefix)
                if matched and (best is None or len(prefix) > best[0]):
                    best = (len(prefix), component.node)
        return best[1] if best is not None else repository

    def _provider_node(self, repository: str, product: str | None, instance: Instance) -> str:
        if product is not None:
            node = self.products.get(product) or self.images.get(product)
            if node is not None and node.partition("#")[0] == repository:
                return node
        return repository

    def _apply_overrides(self, edges: dict[tuple[str, ...], UpgradeEdge]) -> None:
        for index, override in enumerate(self.manifest.overrides):
            where = f"overrides[{index}]"
            consumer = self.repo(override.consumer, f"{where}.consumer")
            provider = self.repo(override.provider, f"{where}.provider")
            if consumer is None or provider is None:
                continue
            data = self.inputs.inventory.repositories.get(consumer)
            blob = next((item.blob for item in data.inputs if item.path == override.path), None) if data else None
            if blob != override.input_blob:
                self.error(
                    where,
                    f"stale: {override.path} in {consumer} is now blob {blob or 'absent'}, not {override.input_blob}; "
                    "recheck the relationship and update or remove the override",
                )
                continue
            matched = [
                key
                for key, edge in edges.items()
                if edge.consumer.partition("#")[0] == consumer
                and edge.provider.partition("#")[0] == provider
                and edge.path == override.path
            ]
            if not matched:
                self.error(where, f"stale: no observed edge from {provider} to {consumer} at {override.path}")
            for key in matched:
                del edges[key]

    def _declared(
        self, index: int, declared: SupplementalEdge, edges: Mapping[tuple[str, ...], UpgradeEdge]
    ) -> UpgradeEdge | None:
        where = f"edges[{index}]"
        provider = self.node(declared.provider, f"{where}.provider")
        consumer = self.node(declared.consumer, f"{where}.consumer")
        if provider is None or consumer is None:
            return None
        if provider == consumer:
            self.error(where, "provider and consumer are the same node")
            return None
        consumer_repo = consumer.partition("#")[0]
        entry = self.inputs.inventory.entries.get(consumer_repo)
        commit = entry.commit if entry is not None else None
        text = self.inputs.read_file(consumer_repo, commit, declared.evidence.path) if commit is not None else None
        if text is None:
            self.warning(
                where, f"unverified: cannot read {declared.evidence.path} from {consumer_repo}'s inventoried commit"
            )
        elif declared.evidence.contains not in text:
            self.error(
                where,
                f"stale: {consumer_repo}:{declared.evidence.path} no longer contains {declared.evidence.contains!r}",
            )
            return None
        if any(
            edge.status == "observed"
            and edge.provider == provider
            and edge.consumer == consumer
            and edge.kind is declared.kind
            for edge in edges.values()
        ):
            self.warning(where, "redundant: the inventory already observes this relationship; remove the declaration")
        return UpgradeEdge(
            provider=provider,
            consumer=consumer,
            kind=declared.kind,
            status="declared",
            product=declared.product,
            path=declared.evidence.path,
            locator=f"contains {declared.evidence.contains!r}",
            reason=declared.reason,
        )

    def _validate_tracking(self, repository: str, where: str) -> None:
        policy = self.manifest.repositories[repository]
        tracking = policy.tracking
        if tracking is None:
            return
        declared = self.inputs.upstreams.get(repository)
        if declared is not None and declared.casefold() != tracking.upstream.casefold():
            self.error(
                f"{where}.tracking.upstream",
                f"{tracking.upstream} contradicts fleet/policy/owned-tools.toml upstream {declared}",
            )
        if tracking.lock is None:
            return
        data = self.inputs.inventory.repositories.get(repository)
        if data is not None and tracking.lock not in {item.path for item in data.inputs}:
            self.error(f"{where}.tracking.lock", f"{tracking.lock} is not a dependency input of {repository}")
            return
        entry = self.inputs.inventory.entries.get(repository)
        if tracking.input is None or entry is None or entry.commit is None:
            return
        text = self.inputs.read_file(repository, entry.commit, tracking.lock)
        if text is None:
            self.warning(f"{where}.tracking.input", f"unverified: cannot read {tracking.lock} from {repository}")
        elif tracking.input not in _lock_input_names(text):
            self.error(f"{where}.tracking.input", f"{tracking.lock} has no input named {tracking.input!r}")

    def _validate_bootstraps_holds_rollouts(self) -> None:
        for index, bootstrap in enumerate(self.manifest.bootstraps):
            for node in bootstrap.nodes:
                self.node(node, f"bootstrap[{index}].nodes")
        for index, hold in enumerate(self.manifest.holds):
            where = f"holds[{index}]"
            repository = self.repo(hold.repository, f"{where}.repository")
            if hold.expires is not None and hold.expires < self.inputs.today:
                self.error(where, f"expired on {hold.expires.isoformat()}; reassess: {hold.reassess}")
            if repository is None or hold.input is None:
                continue
            data = self.inputs.inventory.repositories.get(repository)
            names = {component.name for component in data.components} if data else set()
            products = {_context(instance.context).get("product") for instance in data.instances} if data else set()
            if data is not None and hold.input not in names | products:
                self.error(f"{where}.input", f"stale: {repository} no longer consumes {hold.input!r}")
        for index, rollout in enumerate(self.manifest.rollouts):
            for node in rollout.order:
                self.node(node, f"rollouts[{index}].order")

    def _coverage(self) -> tuple[Coverage, ...]:
        held = {hold.repository for hold in self.manifest.holds if hold.input is None}
        result: list[Coverage] = []
        for repository in sorted((*self.managed, *self.ignored)):
            entry = self.inputs.inventory.entries.get(repository)
            policy = self.manifest.repositories.get(repository)
            fork_note = (
                "; fork without a tracking policy"
                if "fork" in self._tags(repository) and (policy is None or policy.tracking is None)
                else ""
            )
            if repository in self.ignored:
                result.append(Coverage(repository, "excluded", "catalog IGNORE tag", False))
            elif repository in held:
                result.append(Coverage(repository, "held", "whole-repository hold in the manifest", False))
            elif entry is None:
                result.append(Coverage(repository, "missing", "no inventory record; run repomod deps snapshot", True))
            elif entry.state is RepositoryState.UNAVAILABLE:
                result.append(Coverage(repository, "unavailable", "checkout unavailable to the inventory", True))
            elif entry.state is RepositoryState.FAILED:
                data = self.inputs.inventory.repositories.get(repository)
                errors = [issue for issue in data.issues if issue.severity == "error"] if data else []
                detail = (
                    f"{len(errors)} extraction errors, first: {errors[0].path}: {errors[0].kind.value}"
                    if errors
                    else "failed"
                )
                result.append(Coverage(repository, "failed", detail + fork_note, True))
            elif entry.state is RepositoryState.PARTIAL:
                detail = "covered with recorded extraction gaps" + fork_note
                result.append(Coverage(repository, "partial", detail, False))
            else:
                result.append(Coverage(repository, "covered", "complete" + fork_note, False))
        return tuple(result)

    def _fingerprints(self) -> dict[str, str]:
        inventory = {
            name: entry.inputs_fingerprint for name, entry in sorted(self.inputs.inventory.entries.items())
        }
        digest = hashlib.sha256()
        for path in self.inputs.policy_files:
            digest.update(path.name.encode())
            digest.update(b"\0")
            digest.update(path.read_bytes() if path.exists() else b"<absent>")
            digest.update(b"\0")
        return {
            "inventory": _sha256_json(inventory),
            "policy": digest.hexdigest(),
        }


def _merge(left: UpgradeEdge, right: UpgradeEdge) -> UpgradeEdge:
    return UpgradeEdge(
        provider=left.provider,
        consumer=left.consumer,
        kind=left.kind,
        status=left.status,
        product=left.product,
        path=left.path,
        locator=", ".join(sorted(set(left.locator.split(", ")) | set(right.locator.split(", ")))),
        resolved=left.resolved,
        revision=left.revision,
        digests=tuple(sorted(set(left.digests) | set(right.digests))),
        conditions=tuple(sorted(set(left.conditions) | set(right.conditions))),
        reason=left.reason,
    )


def _lock_input_names(text: str) -> set[str]:
    try:
        document = json.loads(text)
    except json.JSONDecodeError:
        return set()
    entries = document.get("inputs") if isinstance(document, dict) else None
    if not isinstance(entries, list):
        return set()
    return {name for entry in entries if isinstance(entry, dict) and isinstance(name := entry.get("name"), str)}


def _package_key(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).casefold()


def _kind(edge: Edge, role: str | None) -> EdgeKind:
    if role == "bootstrap-oracle":
        return EdgeKind.BOOTSTRAP
    if edge.scope in {Scope.TEST, Scope.DEV}:
        return EdgeKind.TEST
    if edge.scope in {Scope.RUNTIME, Scope.PEER}:
        return EdgeKind.RUNTIME
    return EdgeKind.BUILD


def _context(value: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for part in value.split(";"):
        key, separator, item = part.partition("=")
        if separator:
            result[key] = item
    return result


def _digests(purl: str) -> tuple[str, ...]:
    qualifiers = _qualifiers(purl)
    found = {qualifiers[key].removeprefix("sha256:") for key in ("checksum", "digest") if key in qualifiers}
    return tuple(sorted(found))


def _qualifiers(value: str) -> dict[str, str]:
    query = value.partition("?")[2].partition("#")[0]
    return {key: unquote(item) for key, item in parse_qsl(query, keep_blank_values=True)}


def _sha256_json(value: object) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
