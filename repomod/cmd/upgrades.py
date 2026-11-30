from __future__ import annotations

import argparse
import datetime
import json
import sys
from pathlib import Path
from typing import TYPE_CHECKING

from repomod import paths

from . import common

if TYPE_CHECKING:
    from repomod.upgrades.graph import UpgradeGraph
    from repomod.upgrades.manifest import Manifest

_POLICY_FILES = (
    "owned-tools.toml",
    "tools-lock.toml",
    "buildlib.toml",
    "owned-tools-image.toml",
    "owned-substitutes.toml",
)


def _load(manifest_path: Path | None) -> tuple[Manifest, UpgradeGraph]:
    from repomod import catalog as catalog_module
    from repomod import git, substitutes
    from repomod.dependencies.graph import load_inventory
    from repomod.owned_tools import load_owned_tools
    from repomod.upgrades import graph as graph_module
    from repomod.upgrades.manifest import default_path, load_manifest

    manifest = load_manifest(manifest_path)
    catalog = common.default_catalog()
    owned = load_owned_tools()
    by_name = {str(repository.id): repository for repository in (*catalog.repositories, *catalog.ignored)}

    def read_file(repository: str, commit: str, path: str) -> str | None:
        entry = by_name.get(repository)
        if entry is None:
            return None
        try:
            root = catalog_module.repository_path(catalog, entry)
            result = git.run_git_bytes(
                ["cat-file", "blob", f"{commit}:{path}"], cwd=root, check=False, env={"GIT_NO_LAZY_FETCH": "1"}
            )
        except (OSError, ValueError, git.GitError):
            return None
        return result.stdout.decode("utf-8", "replace") if result.returncode == 0 else None

    substitute_cache: dict[str, str | None] = {}

    def substitute(name: str) -> str | None:
        if name not in substitute_cache:
            matches = substitutes.lookup(name)
            substitute_cache[name] = matches[0].producer if len(matches) == 1 else None
        return substitute_cache[name]

    inputs = graph_module.Inputs(
        catalog=catalog,
        inventory=load_inventory(paths.INVENTORY),
        manifest=manifest,
        owners=frozenset(owner.casefold() for owner in owned.owners),
        upstreams={str(producer.repo): str(producer.upstream) for producer in owned.producers if producer.upstream},
        today=datetime.date.today(),
        read_file=read_file,
        substitute=substitute,
        policy_files=(manifest_path or default_path(), paths.CATALOG, *(paths.POLICY / name for name in _POLICY_FILES)),
    )
    return manifest, graph_module.build(inputs)


def _print_diagnostics(graph: UpgradeGraph) -> None:
    for item in graph.diagnostics:
        print(item.render(), file=sys.stderr)


def _validate(args: argparse.Namespace) -> int:
    from repomod.upgrades.manifest import ManifestError

    try:
        _manifest, graph = _load(args.manifest)
    except ManifestError as error:
        for problem in error.problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    if args.json:
        common.print_json(
            {
                "ok": not graph.errors,
                "diagnostics": [
                    {"level": item.level, "where": item.where, "message": item.message} for item in graph.diagnostics
                ],
                "fingerprints": dict(graph.fingerprints),
            }
        )
    else:
        _print_diagnostics(graph)
        errors = len(graph.errors)
        warnings = len(graph.diagnostics) - errors
        print(f"{len(graph.nodes)} nodes, {len(graph.edges)} edges; {errors} errors, {warnings} warnings")
    return 1 if graph.errors else 0


def _graph(args: argparse.Namespace) -> int:
    from repomod.upgrades import plan as plan_module

    manifest, graph = _load(args.manifest)
    edges = plan_module.ordering_edges(graph, args.platform)
    cycle_list = plan_module.cycles(graph, manifest, edges)
    level = plan_module.waves(graph.nodes, edges, cycle_list)
    counts = plan_module.descendants_count(graph.nodes, edges)
    if args.json:
        common.print_json(
            {
                "fingerprints": dict(graph.fingerprints),
                "nodes": [
                    {
                        "node": node,
                        "wave": level[node],
                        "transitive_consumers": counts[node],
                        "boundary": node in graph.boundary,
                    }
                    for node in graph.nodes
                ],
                "edges": [edge.to_json() for edge in graph.edges],
                "cycles": [cycle.to_json() for cycle in cycle_list],
                "upstream": [
                    {
                        "repository": item.repository,
                        "name": item.name,
                        "version": item.version,
                        "url": item.url,
                        "role": item.role,
                        "path": item.path,
                    }
                    for item in graph.upstream
                ],
                "substitutions": [
                    {"consumer": item.consumer, "name": item.name, "producer": item.producer}
                    for item in graph.substitutions
                ],
                "coverage": [
                    {
                        "repository": item.repository,
                        "state": item.state,
                        "detail": item.detail,
                        "blocks_ordering": item.blocks_ordering,
                    }
                    for item in graph.coverage
                ],
                "unresolved": [item.render() for item in graph.unresolved],
                "diagnostics": [item.render() for item in graph.diagnostics],
            }
        )
        return 1 if graph.errors else 0
    _print_diagnostics(graph)
    by_wave: dict[int, list[str]] = {}
    for node in graph.nodes:
        if counts[node] or any(edge.consumer == node for edge in edges):
            by_wave.setdefault(level[node], []).append(node)
    for wave in sorted(by_wave):
        print(f"wave {wave}:")
        for node in by_wave[wave]:
            print(f"  {node} ({counts[node]} transitive consumers)")
    for cycle in cycle_list:
        state = f"bootstrap {cycle.bootstrap}" if cycle.bootstrap is not None else "UNEXPLAINED"
        print(f"cycle ({state}): {', '.join(cycle.nodes)}")
        for edge in cycle.edges:
            print(f"  {edge.provider} -> {edge.consumer} [{edge.kind.value}] {edge.path} {edge.locator}")
    gaps = [item for item in graph.coverage if item.state not in {"covered", "partial"}]
    print(f"coverage: {len(graph.coverage) - len(gaps)} covered or partial, {len(gaps)} other")
    for item in gaps:
        print(f"  {item.repository}: {item.state}: {item.detail}")
    return 1 if graph.errors else 0


def _approved_images() -> dict[str, str]:
    from repomod import owned_tools_image

    policy = owned_tools_image.image_policy()
    reference, digest = policy.get("reference"), policy.get("digest")
    if not isinstance(reference, str) or not isinstance(digest, str):
        raise ValueError("fleet/policy/owned-tools-image.toml needs string reference and digest")
    return {reference: digest}


def _plan(args: argparse.Namespace) -> int:
    from repomod.upgrades import baseline as baseline_module
    from repomod.upgrades import plan as plan_module

    manifest, graph = _load(args.manifest)
    if graph.errors:
        _print_diagnostics(graph)
        return 1
    baseline = baseline_module.load(args.baseline) if args.baseline else None
    targets = [plan_module.parse_target(value) for value in args.target]
    if args.discover:
        if baseline is None:
            raise ValueError("--discover needs --baseline")
        explicit = {target.node for target in targets}
        discovered = plan_module.discover_targets(graph, manifest, baseline, images=_approved_images())
        targets.extend(target for target in discovered if target.node not in explicit)
    if args.repo:
        selected = {value.casefold() for value in args.repo}
        targets = [target for target in targets if graph.repository_of(target.node).casefold() in selected]
    plan = plan_module.build_plan(graph, manifest, baseline, targets, platform=args.platform)
    if args.json:
        common.print_json(plan.to_json())
    else:
        print(
            f"plan {plan.id}: {len(plan.targets)} targets, {len(plan.actions)} actions, "
            f"concurrency {plan.concurrency}"
        )
        for action in plan.actions:
            revision = f" @ {action.revision[:12]}" if action.revision is not None else ""
            print(f"  wave {action.wave} {action.status:8} {action.id}{revision}")
            for blocker in action.blockers:
                print(f"      blocker: {blocker}")
        for cycle in plan.cycles:
            state = f"bootstrap {cycle.bootstrap}" if cycle.bootstrap is not None else "UNEXPLAINED"
            print(f"cycle ({state}): {', '.join(cycle.nodes)}")
        if plan.unaffected_failures:
            print(f"unrelated baseline failures: {len(plan.unaffected_failures)}")
            for item in plan.unaffected_failures:
                print(f"  {item}")
        print(f"coverage gaps: {len(plan.coverage_gaps)}")
    if plan.actions and not any(action.status in {"eligible", "waiting"} for action in plan.actions):
        return 1
    return 0


def _explain(args: argparse.Namespace) -> int:
    from repomod.upgrades import plan as plan_module

    _manifest, graph = _load(args.manifest)
    result = plan_module.explain(graph, args.producer, args.consumer)
    if args.json:
        common.print_json(result.to_json())
        return 0 if result.related else 1
    if not result.related:
        print(f"{args.consumer} does not consume {args.producer} through any recorded relationship")
        if result.substitution_only:
            print(f"substitution opportunity only, not consumption: {', '.join(result.substitution_only)}")
    for index, path in enumerate(result.paths, start=1):
        print(f"path {index}:")
        for edge in path:
            pinned = f" pinned {edge.resolved}" if edge.resolved is not None else ""
            conditions = f" when {' or '.join(edge.conditions)}" if edge.conditions else ""
            print(
                f"  {edge.provider} -> {edge.consumer} [{edge.kind.value}, {edge.status}] "
                f"{edge.product or ''}{pinned}{conditions}: {edge.path} {edge.locator}"
            )
    for edge in result.canaries:
        print(f"canary: {edge.consumer} qualifies {edge.provider} candidates: {edge.reason}")
    return 0 if result.related else 1


def _baseline(args: argparse.Namespace) -> int:
    from repomod.upgrades import baseline as baseline_module

    rows = json.loads(Path(args.status).read_text(encoding="utf-8"))
    baseline = baseline_module.from_status(rows)
    common.print_json(baseline.to_json())
    return 0


def _check(args: argparse.Namespace) -> int:
    from repomod.upgrades import baseline as baseline_module
    from repomod.upgrades import evidence as evidence_module

    _manifest, graph = _load(args.manifest)
    plan = json.loads(Path(args.plan).read_text(encoding="utf-8"))
    evidence = json.loads(Path(args.evidence).read_text(encoding="utf-8"))
    baseline = baseline_module.load(args.baseline) if args.baseline else None
    result = evidence_module.check(plan, evidence, current_fingerprints=graph.fingerprints, baseline=baseline)
    if args.json:
        common.print_json(result.to_json())
    else:
        for item in (*result.stale_inputs, *result.record_problems):
            print(f"error: {item}", file=sys.stderr)
        for state in result.actions:
            reached = state.reached[-1] if state.reached else "nothing"
            print(f"{state.id}: reached {reached}; next {state.next or 'done'}")
            for problem in state.problems:
                print(f"  problem: {problem}")
        print("eligible: " + (", ".join(result.eligible) or "none"))
    return 0 if result.ok else 1


def _upgrades(args: argparse.Namespace) -> int:
    from repomod.upgrades.manifest import ManifestError

    operation = {
        "validate": _validate,
        "graph": _graph,
        "plan": _plan,
        "explain": _explain,
        "baseline": _baseline,
        "check": _check,
    }[args.operation]
    try:
        return operation(args)
    except ManifestError as error:
        for problem in error.problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1


def register[P: argparse.ArgumentParser](commands: argparse._SubParsersAction[P]) -> None:
    upgrades = commands.add_parser(
        "upgrades",
        epilog=(
            "Examples:\n  repomod upgrades validate\n"
            "  repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover"
        ),
        help="plan dependency-ordered fleet upgrades and check their qualification evidence",
    )
    operations = upgrades.add_subparsers(dest="operation", required=True)

    def manifest_option(parser: argparse.ArgumentParser) -> None:
        parser.add_argument(
            "--manifest", type=Path, metavar="PATH", help="upgrade manifest (default fleet/upgrades.toml)"
        )

    validate = operations.add_parser(
        "validate",
        epilog="Examples:\n  repomod upgrades validate --json",
        help="validate fleet/upgrades.toml against the catalog, inventory and policy",
    )
    manifest_option(validate)
    validate.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    graph = operations.add_parser(
        "graph",
        epilog="Examples:\n  repomod upgrades graph --json --platform aarch64-apple-darwin",
        help="print provider-to-consumer relationships, waves, cycles and coverage",
    )
    manifest_option(graph)
    graph.add_argument("--platform", help="keep only relationships that apply to this target triple")
    graph.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    plan = operations.add_parser(
        "plan",
        epilog=(
            "Examples:\n  repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover --json\n"
            "  repomod upgrades plan --target laputa-systems/python-build=<sha> --baseline PATH"
        ),
        help="order the actions for selected upgrades; reads captured inputs only",
        description=(
            "Compute actions, waves, prerequisites, canaries and blockers for the selected targets. "
            "Reads the inventory, policy, manifest and a captured baseline; never fetches, executes, "
            "publishes or merges. Exit 0 when a plan was produced and some action can proceed, 1 when "
            "inputs are invalid or every action is blocked."
        ),
    )
    manifest_option(plan)
    plan.add_argument("--baseline", type=Path, metavar="PATH", help="baseline JSON from `repomod upgrades baseline`")
    plan.add_argument(
        "--target",
        action="append",
        default=[],
        metavar="NODE=REV",
        help="producer node and concrete revision (repeatable)",
    )
    plan.add_argument(
        "--discover",
        action="store_true",
        help="add producers ahead of their consumers' pins and forks behind upstream",
    )
    plan.add_argument(
        "--repo", action="append", default=[], help="keep only targets in this owner/repository (repeatable)"
    )
    plan.add_argument("--platform", help="keep only relationships that apply to this target triple")
    plan.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    explain = operations.add_parser(
        "explain",
        epilog=(
            "Examples:\n"
            "  repomod upgrades explain --producer laputa-systems/python-build --consumer laputa-systems/stuff"
        ),
        help="show the evidence that orders a producer before a consumer",
    )
    manifest_option(explain)
    explain.add_argument("--producer", required=True, metavar="OWNER/REPO", help="producer node (required)")
    explain.add_argument("--consumer", required=True, metavar="OWNER/REPO", help="consumer node (required)")
    explain.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    baseline = operations.add_parser(
        "baseline",
        epilog="Examples:\n  repomod upgrades baseline --status .work/tmp/fleet-green/status.json",
        help="classify a captured `repomod status --json` into an upgrade baseline",
    )
    baseline.add_argument("--status", required=True, type=Path, metavar="PATH", help="status JSON file (required)")

    check = operations.add_parser(
        "check",
        epilog="Examples:\n  repomod upgrades check --plan PLAN --evidence EVIDENCE --baseline BASELINE",
        help="validate qualification evidence against a plan and report the next eligible actions",
    )
    manifest_option(check)
    check.add_argument("--plan", required=True, type=Path, metavar="PATH", help="plan JSON (required)")
    check.add_argument("--evidence", required=True, type=Path, metavar="PATH", help="evidence JSON (required)")
    check.add_argument("--baseline", type=Path, metavar="PATH", help="fresh baseline to revalidate heads against")
    check.add_argument("--json", action="store_true", help="write structured JSON to stdout")
