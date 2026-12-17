from __future__ import annotations

import argparse
from pathlib import Path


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
