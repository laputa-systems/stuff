from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from typing import Literal

from repomod.upgrades.baseline import Baseline
from repomod.upgrades.graph import UpgradeEdge, UpgradeGraph
from repomod.upgrades.manifest import Manifest, RepositoryPolicy, Strategy

SCHEMA_VERSION = 1
UPGRADE_MILESTONES = (
    "researched",
    "source-prepared",
    "candidate-built",
    "producer-validated",
    "canaries-passed",
    "landed",
    "published-verified",
    "pins-promoted",
    "consumers-verified",
)
PROPAGATE_MILESTONES = ("source-prepared", "validated", "landed", "consumers-verified")
_SHA = re.compile(r"^[0-9a-f]{40}$")
_MAX_PATH = 8

type ActionKind = Literal["upgrade", "refresh", "rebuild", "bootstrap", "propagate"]
type TargetSource = Literal["explicit", "producer-ahead", "image-repin", "upstream-refresh"]


@dataclass(frozen=True, slots=True)
class Target:
    node: str
    revision: str
    source: TargetSource
    reason: str

    def to_json(self) -> dict[str, str]:
        return {"node": self.node, "revision": self.revision, "source": self.source, "reason": self.reason}


@dataclass(frozen=True, slots=True)
class Cycle:
    nodes: tuple[str, ...]
    edges: tuple[UpgradeEdge, ...]
    bootstrap: str | None

    def to_json(self) -> dict[str, object]:
        return {
            "nodes": list(self.nodes),
            "explained_by": self.bootstrap,
            "edges": [_edge_summary(edge) for edge in self.edges],
        }


@dataclass(frozen=True, slots=True)
class Action:
    id: str
    node: str
    kind: ActionKind
    wave: int
    revision: str | None
    prerequisites: tuple[str, ...]
    canaries: tuple[str, ...]
    foundational: bool
    assessment_required: bool
    milestones: tuple[str, ...]
    blockers: tuple[str, ...]
    status: Literal["eligible", "waiting", "blocked", "held"]
    because: tuple[UpgradeEdge, ...]
    stages: tuple[str, ...] = ()
    tracking: Mapping[str, object] | None = None

    def to_json(self) -> dict[str, object]:
        return {
            "id": self.id,
            "node": self.node,
            "kind": self.kind,
            "wave": self.wave,
            "revision": self.revision,
            "status": self.status,
            "prerequisites": list(self.prerequisites),
            "canaries": list(self.canaries),
            "foundational": self.foundational,
            "assessment_required": self.assessment_required,
            "milestones": list(self.milestones),
            "stages": list(self.stages),
            "tracking": dict(self.tracking) if self.tracking is not None else None,
            "blockers": list(self.blockers),
            "because": [_edge_summary(edge) for edge in self.because],
        }


@dataclass(frozen=True, slots=True)
class Plan:
    id: str
    fingerprints: Mapping[str, str]
    targets: tuple[Target, ...]
    actions: tuple[Action, ...]
    cycles: tuple[Cycle, ...]
    unaffected_failures: tuple[str, ...]
    coverage_gaps: tuple[str, ...]
    concurrency: int

    def to_json(self) -> dict[str, object]:
        return {
            "schema": SCHEMA_VERSION,
            "id": self.id,
            "fingerprints": dict(sorted(self.fingerprints.items())),
            "concurrency": self.concurrency,
            "targets": [target.to_json() for target in self.targets],
            "actions": [action.to_json() for action in self.actions],
            "eligible": [action.id for action in self.actions if action.status == "eligible"],
            "cycles": [cycle.to_json() for cycle in self.cycles],
            "unaffected_failures": list(self.unaffected_failures),
            "coverage_gaps": list(self.coverage_gaps),
        }


def ordering_edges(graph: UpgradeGraph, target: str | None = None) -> tuple[UpgradeEdge, ...]:
    return tuple(edge for edge in graph.edges if edge.kind.orders and _applies(edge, target))


def _applies(edge: UpgradeEdge, target: str | None) -> bool:
    if target is None or not edge.conditions:
        return True
    return any(
        condition == f"target == {target}" or not condition.startswith("target == ") for condition in edge.conditions
    )


def strongly_connected(nodes: Iterable[str], edges: Sequence[UpgradeEdge]) -> list[tuple[str, ...]]:
    adjacency: dict[str, list[str]] = {node: [] for node in nodes}
    for edge in edges:
        adjacency.setdefault(edge.provider, []).append(edge.consumer)
        adjacency.setdefault(edge.consumer, [])
    for values in adjacency.values():
        values.sort()
    index: dict[str, int] = {}
    low: dict[str, int] = {}
    stack: list[str] = []
    on_stack: set[str] = set()
    components: list[tuple[str, ...]] = []
    counter = 0
    for root in sorted(adjacency):
        if root in index:
            continue
        work: list[tuple[str, int]] = [(root, 0)]
        while work:
            node, position = work.pop()
            if position == 0:
                index[node] = low[node] = counter
                counter += 1
                stack.append(node)
                on_stack.add(node)
            children = adjacency[node]
            if position < len(children):
                work.append((node, position + 1))
                child = children[position]
                if child not in index:
                    work.append((child, 0))
                elif child in on_stack:
                    low[node] = min(low[node], index[child])
                continue
            if low[node] == index[node]:
                members: list[str] = []
                while True:
                    member = stack.pop()
                    on_stack.discard(member)
                    members.append(member)
                    if member == node:
                        break
                components.append(tuple(sorted(members)))
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])
    return sorted(components)


def cycles(graph: UpgradeGraph, manifest: Manifest, edges: Sequence[UpgradeEdge]) -> tuple[Cycle, ...]:
    bootstraps = {tuple(sorted(item.nodes)): item.name for item in manifest.bootstraps}
    found: list[Cycle] = []
    for component in strongly_connected(graph.nodes, edges):
        if len(component) < 2:
            continue
        members = set(component)
        inside = tuple(edge for edge in edges if edge.provider in members and edge.consumer in members)
        found.append(Cycle(component, inside, bootstraps.get(component)))
    return tuple(found)


def waves(nodes: Iterable[str], edges: Sequence[UpgradeEdge], cycle_list: Sequence[Cycle]) -> dict[str, int]:
    representative: dict[str, str] = {}
    for cycle in cycle_list:
        for node in cycle.nodes:
            representative[node] = cycle.nodes[0]
    selected = {representative.get(node, node) for node in nodes}
    incoming: dict[str, set[str]] = {node: set() for node in selected}
    for edge in edges:
        provider = representative.get(edge.provider, edge.provider)
        consumer = representative.get(edge.consumer, edge.consumer)
        if provider != consumer and provider in selected and consumer in selected:
            incoming[consumer].add(provider)
    level: dict[str, int] = {}
    remaining = dict(incoming)
    wave = 0
    while remaining:
        ready = sorted(node for node, providers in remaining.items() if not providers - level.keys())
        if not ready:
            raise ValueError("ordering graph still has a cycle after condensation")
        for node in ready:
            level[node] = wave
            del remaining[node]
        wave += 1
    return {node: level[representative.get(node, node)] for node in nodes}


def descendants(start: Iterable[str], edges: Sequence[UpgradeEdge]) -> dict[str, set[str]]:
    consumers: dict[str, list[UpgradeEdge]] = {}
    for edge in edges:
        consumers.setdefault(edge.provider, []).append(edge)
    reached: dict[str, set[str]] = {}
    pending = list(start)
    for node in pending:
        reached.setdefault(node, set())
    while pending:
        node = pending.pop()
        for edge in consumers.get(node, []):
            if edge.consumer not in reached:
                reached[edge.consumer] = set()
                pending.append(edge.consumer)
            reached[edge.consumer].add(node)
    return reached


def discover_targets(
    graph: UpgradeGraph, manifest: Manifest, baseline: Baseline, *, images: Mapping[str, str]
) -> tuple[Target, ...]:
    """`images` maps an image reference to its approved `sha256:` digest."""
    pinned: dict[str, set[str]] = {}
    stale_images: dict[tuple[str, str], set[str]] = {}
    for edge in graph.edges:
        if edge.status != "observed":
            continue
        if edge.revision is not None:
            pinned.setdefault(edge.provider, set()).add(edge.revision)
        approved = images.get(edge.product or "")
        if approved is not None and edge.digests and approved.removeprefix("sha256:") not in edge.digests:
            stale_images.setdefault((edge.provider, approved), set()).add(edge.consumer)
    targets: dict[str, Target] = {}
    for (node, approved), consumers in sorted(stale_images.items()):
        targets[node] = Target(
            node,
            approved,
            "image-repin",
            f"approved digest is {approved[:19]}; consumers pinning another: {len(consumers)}",
        )
    for node, revisions in sorted(pinned.items()):
        observed = baseline.get(graph.repository_of(node))
        if observed is None or observed.default_sha is None or observed.default_sha in revisions:
            continue
        targets[node] = Target(
            node,
            observed.default_sha,
            "producer-ahead",
            f"consumers pin {', '.join(sorted(item[:12] for item in revisions))}; "
            f"default branch is {observed.default_sha[:12]}",
        )
    for repository, policy in sorted(manifest.repositories.items()):
        tracking = policy.tracking
        observed = baseline.get(repository)
        if (
            tracking is None
            or tracking.strategy not in {Strategy.FAST_FORWARD, Strategy.MERGE, Strategy.REBASE}
            or observed is None
            or observed.upstream is None
            or (observed.upstream.behind or 0) == 0
            or observed.upstream.sha is None
        ):
            continue
        targets[repository] = Target(
            repository,
            observed.upstream.sha,
            "upstream-refresh",
            f"{tracking.strategy.value} onto {observed.upstream.parent}@{observed.upstream.sha[:12]}; "
            f"{observed.upstream.behind} commits behind",
        )
    return tuple(targets[key] for key in sorted(targets))


def parse_target(value: str) -> Target:
    node, separator, revision = value.partition("=")
    if not separator or not node or not revision:
        raise ValueError(f"--target {value!r}: expected NODE=REVISION with a commit SHA or exact version")
    if revision in {"latest", "HEAD", "main", "master"}:
        raise ValueError(f"--target {value!r}: name a concrete commit SHA or version, not a moving reference")
    return Target(node, revision, "explicit", "selected on the command line")


def build_plan(
    graph: UpgradeGraph,
    manifest: Manifest,
    baseline: Baseline | None,
    targets: Sequence[Target],
    *,
    platform: str | None = None,
) -> Plan:
    known = set(graph.nodes)
    for target in targets:
        if target.node not in known:
            raise ValueError(f"target {target.node} is not a graph node; see `repomod upgrades graph`")
    edges = ordering_edges(graph, platform)
    cycle_list = cycles(graph, manifest, edges)
    in_cycle = {node: cycle for cycle in cycle_list for node in cycle.nodes}
    target_by_node = {target.node: target for target in targets}
    reach = descendants(target_by_node, edges)
    affected = set(reach)
    level = waves(affected, edges, cycle_list)
    consumers_of: dict[str, list[UpgradeEdge]] = {}
    for edge in edges:
        consumers_of.setdefault(edge.provider, []).append(edge)
    transitive = descendants_count(graph.nodes, edges)
    canary_edges = [edge for edge in graph.edges if edge.kind.value == "canary"]
    coverage = {item.repository: item for item in graph.coverage}
    holds = {hold.repository: hold for hold in manifest.holds if hold.input is None}
    seeds = {item.name: item.seed for item in manifest.bootstraps}

    drafts: dict[str, Action] = {}
    for node in sorted(affected, key=lambda item: (level[item], item)):
        repository = graph.repository_of(node)
        policy = manifest.policy(repository)
        target = target_by_node.get(node)
        has_affected_consumers = any(edge.consumer in affected for edge in consumers_of.get(node, []))
        cycle = in_cycle.get(node)
        if cycle is not None and cycle.bootstrap is not None:
            kind: ActionKind = "bootstrap"
        elif target is not None:
            kind = "refresh" if target.source == "upstream-refresh" else "upgrade"
        elif has_affected_consumers:
            kind = "rebuild"
        else:
            kind = "propagate"
        critical = policy is not None and policy.critical
        foundational = critical or transitive.get(node, 0) >= manifest.foundational_consumers
        canaries = tuple(sorted({edge.consumer for edge in canary_edges if edge.provider == repository}))
        same_cycle = set(cycle.nodes) if cycle is not None and cycle.bootstrap is not None else {node}
        providers = sorted(provider for provider in reach.get(node, set()) if provider not in same_cycle)
        prerequisites = [
            f"{_prefix(target_by_node, provider, affected, consumers_of, in_cycle)}:{provider}"
            for provider in providers
        ]
        for rollout in manifest.rollouts:
            if node in rollout.order:
                position = rollout.order.index(node)
                prerequisites.extend(
                    f"{_prefix(target_by_node, earlier, affected, consumers_of, in_cycle)}:{earlier}"
                    for earlier in rollout.order[:position]
                    if earlier in affected
                )
        blockers: list[str] = []
        hold = holds.get(repository)
        if hold is not None:
            blockers.append(f"held: {hold.reason} (reassess: {hold.reassess})")
        if cycle is not None and cycle.bootstrap is None:
            blockers.append("unexplained cycle with " + ", ".join(item for item in cycle.nodes if item != node))
        covered = coverage.get(repository)
        if covered is not None and covered.blocks_ordering:
            blockers.append(f"inventory coverage {covered.state}: {covered.detail}")
        if repository in graph.boundary:
            blockers.append("boundary repository: catalogued as IGNORE, so the fleet does not upgrade it")
        if kind != "propagate" and foundational and not canaries and target is not None:
            blockers.append(f"foundational producer has no canaries in {manifest.path.name}")
        alternative = policy.alternative_validation if policy is not None else None
        blockers.extend(_baseline_blockers(baseline, repository, alternative, "", target))
        if kind != "propagate":
            for canary in canaries:
                canary_repo = graph.repository_of(canary)
                canary_policy = manifest.policy(canary_repo)
                blockers.extend(
                    _baseline_blockers(
                        baseline,
                        canary_repo,
                        canary_policy.alternative_validation if canary_policy else None,
                        f"canary {canary}: ",
                        None,
                    )
                )
        because = tuple(
            edge for edge in edges if edge.consumer == node and edge.provider in affected and edge.provider != node
        )
        stages = (
            (
                f"retain seed: {seeds[cycle.bootstrap]}",
                "build the candidate with the retained seed",
                "self-host or qualify consumers with the candidate",
                "replace the seed only after qualification passes",
            )
            if cycle is not None and cycle.bootstrap is not None
            else ()
        )
        drafts[node] = Action(
            id=f"{kind}:{node}",
            node=node,
            kind=kind,
            wave=level[node],
            revision=target.revision if target is not None else None,
            prerequisites=tuple(dict.fromkeys(prerequisites)),
            canaries=canaries if kind != "propagate" else (),
            foundational=foundational,
            assessment_required=kind == "refresh" or (kind in {"upgrade", "bootstrap"} and foundational),
            milestones=PROPAGATE_MILESTONES if kind == "propagate" else UPGRADE_MILESTONES,
            blockers=tuple(blockers),
            status="held" if hold is not None else "blocked" if blockers else "eligible",
            because=because,
            stages=stages,
            tracking=_tracking(policy) if kind == "refresh" else None,
        )
    actions = _settle(drafts)
    failing = sorted(
        name
        for name, observed in (baseline.repositories.items() if baseline is not None else ())
        if name not in {graph.repository_of(node) for node in affected}
        and not observed.qualified(_alternative(manifest, name))
    )
    gaps = tuple(
        f"{item.repository}: {item.state}: {item.detail}"
        for item in graph.coverage
        if item.state in {"missing", "failed", "unavailable"} or "fork without a tracking policy" in item.detail
    ) + tuple(item.render() for item in graph.unresolved)
    fingerprints = dict(graph.fingerprints)
    fingerprints["baseline"] = baseline.fingerprint if baseline is not None else "none"
    fingerprints["targets"] = _sha256_json([target.to_json() for target in targets] + [platform or "all"])
    plan_id = _sha256_json(fingerprints)[:16]
    return Plan(
        id=plan_id,
        fingerprints=fingerprints,
        targets=tuple(targets),
        actions=actions,
        cycles=tuple(cycle for cycle in cycle_list if set(cycle.nodes) & affected) if targets else cycle_list,
        unaffected_failures=(
            tuple(f"{name}: {baseline.repositories[name].detail}" for name in failing) if baseline is not None else ()
        ),
        coverage_gaps=gaps,
        concurrency=manifest.concurrency,
    )


def descendants_count(nodes: Iterable[str], edges: Sequence[UpgradeEdge]) -> dict[str, int]:
    consumers: dict[str, set[str]] = {}
    for edge in edges:
        consumers.setdefault(edge.provider, set()).add(edge.consumer)
    counts: dict[str, int] = {}
    for node in nodes:
        seen: set[str] = set()
        pending = [node]
        while pending:
            current = pending.pop()
            for consumer in consumers.get(current, ()):
                if consumer not in seen and consumer != node:
                    seen.add(consumer)
                    pending.append(consumer)
        counts[node] = len(seen)
    return counts


def _prefix(
    targets: Mapping[str, Target],
    node: str,
    affected: set[str],
    consumers_of: Mapping[str, list[UpgradeEdge]],
    in_cycle: Mapping[str, Cycle],
) -> str:
    cycle = in_cycle.get(node)
    if cycle is not None and cycle.bootstrap is not None:
        return "bootstrap"
    target = targets.get(node)
    if target is not None:
        return "refresh" if target.source == "upstream-refresh" else "upgrade"
    if any(edge.consumer in affected for edge in consumers_of.get(node, [])):
        return "rebuild"
    return "propagate"


def _baseline_blockers(
    baseline: Baseline | None,
    repository: str,
    alternative: str | None,
    label: str,
    target: Target | None,
) -> list[str]:
    if baseline is None:
        return [f"{label}no baseline: run fleet-green and `repomod upgrades baseline`"]
    observed = baseline.get(repository)
    if observed is None:
        return [f"{label}baseline has no entry for {repository}"]
    blockers: list[str] = []
    if not observed.qualified(alternative):
        detail = observed.detail
        if observed.state.value == "exempt":
            detail += "; declare alternative_validation in fleet/upgrades.toml to qualify it"
        blockers.append(f"{label}baseline {observed.state.value}: {detail}")
    if observed.conflicts:
        blockers.append(f"{label}conflicting pull requests: {', '.join(f'#{number}' for number in observed.conflicts)}")
    if (
        target is not None
        and target.source != "upstream-refresh"
        and _SHA.match(target.revision)
        and observed.default_sha is not None
        and target.revision != observed.default_sha
    ):
        blockers.append(
            f"{label}target {target.revision[:12]} is not the observed default-branch head {observed.default_sha[:12]}"
        )
    return blockers


def _settle(drafts: Mapping[str, Action]) -> tuple[Action, ...]:
    by_id = {action.id: action for action in drafts.values()}
    settled: dict[str, Action] = {}
    for action in sorted(by_id.values(), key=lambda item: (item.wave, item.id)):
        blocked = [
            item for item in action.prerequisites if item in settled and settled[item].status in {"blocked", "held"}
        ]
        status = action.status
        blockers = action.blockers
        if blocked:
            blockers = (*blockers, "blocked by " + ", ".join(blocked))
            status = "held" if status == "held" else "blocked"
        elif status == "eligible" and action.prerequisites:
            status = "waiting"
        settled[action.id] = Action(
            id=action.id,
            node=action.node,
            kind=action.kind,
            wave=action.wave,
            revision=action.revision,
            prerequisites=action.prerequisites,
            canaries=action.canaries,
            foundational=action.foundational,
            assessment_required=action.assessment_required,
            milestones=action.milestones,
            blockers=blockers,
            status=status,
            because=action.because,
            stages=action.stages,
            tracking=action.tracking,
        )
    return tuple(settled.values())


@dataclass(frozen=True, slots=True)
class Explanation:
    producer: str
    consumer: str
    paths: tuple[tuple[UpgradeEdge, ...], ...]
    canaries: tuple[UpgradeEdge, ...]
    substitution_only: tuple[str, ...]

    @property
    def related(self) -> bool:
        return bool(self.paths or self.canaries)

    def to_json(self) -> dict[str, object]:
        return {
            "producer": self.producer,
            "consumer": self.consumer,
            "related": self.related,
            "paths": [[edge.to_json() for edge in path] for path in self.paths],
            "canary": [edge.to_json() for edge in self.canaries],
            "substitution_only": list(self.substitution_only),
        }


def explain(graph: UpgradeGraph, producer: str, consumer: str, *, limit: int = 20) -> Explanation:
    outgoing: dict[str, list[UpgradeEdge]] = {}
    for edge in ordering_edges(graph):
        outgoing.setdefault(edge.provider, []).append(edge)
    paths: list[tuple[UpgradeEdge, ...]] = []
    starts = sorted(node for node in graph.nodes if matches(node, producer))
    pending: list[tuple[str, tuple[UpgradeEdge, ...]]] = [(node, ()) for node in reversed(starts)]
    while pending and len(paths) < limit:
        node, path = pending.pop()
        for edge in sorted(outgoing.get(node, []), key=lambda item: item.key, reverse=True):
            if any(step.provider == edge.consumer for step in path) or matches(edge.consumer, producer):
                continue
            extended = (*path, edge)
            if matches(edge.consumer, consumer):
                paths.append(extended)
            elif len(extended) < _MAX_PATH:
                pending.append((edge.consumer, extended))
    canaries = tuple(
        edge
        for edge in graph.edges
        if edge.kind.value == "canary" and matches(edge.provider, producer) and matches(edge.consumer, consumer)
    )
    substitutions = tuple(
        item.name for item in graph.substitutions if item.producer == producer and matches(item.consumer, consumer)
    )
    return Explanation(producer, consumer, tuple(paths), canaries, substitutions)


def matches(node: str, wanted: str) -> bool:
    return node == wanted or node.partition("#")[0] == wanted


def _tracking(policy: RepositoryPolicy | None) -> Mapping[str, object] | None:
    if policy is None or policy.tracking is None:
        return None
    tracking = policy.tracking
    return {
        "strategy": tracking.strategy.value,
        "upstream": tracking.upstream,
        "history": "rewrite" if tracking.history_rewrite else "preserve",
        "recovery_ref": tracking.recovery_ref,
        "lock": tracking.lock,
        "input": tracking.input,
        "reason": tracking.reason,
    }


def _alternative(manifest: Manifest, repository: str) -> str | None:
    policy = manifest.policy(repository)
    return policy.alternative_validation if policy is not None else None


def _edge_summary(edge: UpgradeEdge) -> dict[str, object]:
    return edge.to_json()


def _sha256_json(value: object) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
