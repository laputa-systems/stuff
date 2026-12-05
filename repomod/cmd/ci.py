from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import subprocess
import sys
from pathlib import Path
from typing import TYPE_CHECKING

from repomod import paths

from . import common

if TYPE_CHECKING:
    from repomod.ci import CheckRow, Dataset, RepositoryCI

_RATE_RESERVE = 1500
_COLLECTOR = "joshuarli/github-actions-report"


def _data_root() -> Path:
    return paths.WORK / "ci-report" / "data"


def _collector() -> Path:
    from repomod import catalog as catalog_module

    override = os.environ.get("CI_REPORT_REPO")
    if override is not None and override != "":
        root = Path(override)
    else:
        catalog = common.default_catalog()
        root = catalog_module.repository_path(catalog, catalog_module.find_repository(catalog, _COLLECTOR))
    cli = root / "src" / "cli.mts"
    if not cli.is_file():
        raise ValueError(f"missing {cli}; run `uv run repomod sync --repo {_COLLECTOR}` or set CI_REPORT_REPO")
    return cli


def _refresh(args: argparse.Namespace) -> int:
    if args.days < 1:
        raise ValueError("--days must be positive")
    cli = _collector()
    catalog = common.default_catalog()
    repositories = sorted(str(repository.id) for repository in catalog.repositories)
    until = dt.datetime.now(dt.UTC).date() + dt.timedelta(days=1)
    since = until - dt.timedelta(days=args.days)
    work = paths.WORK / "ci-report"
    work.mkdir(parents=True, exist_ok=True)
    listing = work / "repos.txt"
    listing.write_text("".join(f"{name}\n" for name in repositories), encoding="utf-8")
    dataset = f"fleet-{since.isoformat()}-{until.isoformat()}"
    data = _data_root()
    subprocess.run(
        [
            "node", str(cli), "backfill", f"--dataset={dataset}", f"--repos-from={listing}",
            f"--since={since.isoformat()}", f"--until={until.isoformat()}",
            f"--rate-reserve={_RATE_RESERVE}", f"--data={data}",
        ],
        cwd=cli.parent.parent,
        check=True,
    )
    if args.html:
        subprocess.run(
            ["node", str(cli), "build", f"--dataset={dataset}", f"--data={data}", f"--out={work / 'index.html'}"],
            cwd=cli.parent.parent,
            check=True,
        )
    print(f"wrote {data / dataset}")
    return 0


def _load(args: argparse.Namespace) -> tuple[Dataset, tuple[RepositoryCI, ...]]:
    from repomod import ci

    dataset = ci.load_dataset(args.data if args.data is not None else ci.latest_dataset(_data_root()))
    return dataset, ci.rank(dataset, days=args.days)


def _rank(args: argparse.Namespace) -> int:
    from repomod import ci

    dataset, ranked = _load(args)
    rows = [item for item in ranked if item.default_branch.count > 0 or item.pull_requests.count > 0]
    if args.limit is not None:
        rows = rows[: args.limit]
    if args.json:
        common.print_json(
            {
                "dataset": str(dataset.path),
                "until": dataset.until.isoformat(),
                "repositories": {item.repository: item.to_json() for item in rows},
            }
        )
        return 0
    print(
        f"{'repository':40} {'days':>4} {'commits':>7} {'green':>5} {'flaky':>5} {'flake':>5} {'p50':>7} {'p90':>7} "
        f"{'prs':>4} {'pr-p90':>7} {'queue90':>7} {'runner-min':>10}  critical job"
    )
    for item in rows:
        critical = f"{item.critical.name} ({_minutes(item.critical.p90_seconds)})" if item.critical else "-"
        main, pulls = item.default_branch, item.pull_requests
        marker = "" if item.sufficient else "*"
        print(
            f"{item.repository + marker:40} {item.window_days:>4} {main.count:>7} {_percent(main.success_rate):>5} "
            f"{main.flaky:>5} {_percent(main.flake_rate):>5} "
            f"{_minutes(main.time_to_green_p50):>7} {_minutes(main.time_to_green_p90):>7} "
            f"{pulls.count:>4} {_minutes(pulls.time_to_green_p90):>7} {_minutes(item.queue_p90):>7} "
            f"{item.runner_minutes:>10.0f}  {critical}"
        )
    if any(not item.sufficient for item in rows):
        print(f"* fewer than {ci.MIN_COMMITS} default-branch commits even over the widened window")
    return 0


def _steps(args: argparse.Namespace) -> int:
    from repomod import ghapi, github
    from repomod.types import RepoId

    _dataset, ranked = _load(args)
    entry = next((item for item in ranked if item.repository == args.repo), None)
    if entry is None or entry.critical is None:
        print(f"repomod: no default-branch CI for {args.repo} in the dataset", file=sys.stderr)
        return 1
    job = github.workflow_job(RepoId.parse(args.repo), entry.critical.job_id)
    timed: list[tuple[ghapi.WorkflowStep, float | None]] = []
    for step in job.get("steps", []):
        started, completed = step.get("started_at"), step.get("completed_at")
        seconds = None
        if started is not None and completed is not None:
            seconds = (
                dt.datetime.fromisoformat(completed) - dt.datetime.fromisoformat(started)
            ).total_seconds()
        timed.append((step, seconds))
    if args.json:
        steps = [
            {"number": step["number"], "name": step["name"], "seconds": seconds, "conclusion": step["conclusion"]}
            for step, seconds in timed
        ]
        common.print_json({"repository": args.repo, "job": entry.critical.name, "url": job["html_url"],
                           "steps": steps})
        return 0
    print(f"{args.repo}: {entry.critical.name} {job['html_url']}")
    for step, seconds in sorted(timed, key=lambda item: -(item[1] or 0)):
        print(f"  {_minutes(seconds):>7}  {step['name']}")
    return 0


def _snapshot(args: argparse.Namespace) -> int:
    from repomod import ci

    dataset, ranked = _load(args)
    public = [slug for slug in dataset.repositories if slug not in dataset.private]
    document = ci.snapshot(ranked, public, ci.window_since(dataset, args.days), dataset.until)
    target = paths.FLEET / "ci" / "v1" / "index.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(document, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"wrote {target.relative_to(paths.ROOT)}")
    return 0


def _check(args: argparse.Namespace) -> int:
    from repomod import ci

    baseline = ci.load_snapshot(args.baseline)
    if args.current_snapshot is not None:
        rows = ci.check_snapshots(baseline, ci.load_snapshot(args.current_snapshot))
    else:
        data = args.data if args.data is not None else ci.latest_dataset(_data_root())
        rows = ci.check(baseline, ci.rank(ci.load_dataset(data)))
    print(f"{'repository':40} {'baseline':>9} {'current':>9} {'delta':>9}  verdict")
    for row in rows:
        print(
            f"{row.repository:40} {_minutes(row.baseline_p90):>9} {_minutes(row.current_p90):>9} "
            f"{_signed_minutes(row.delta):>9}  {_verdict(row)}"
        )
    queueing = [row for row in rows if row.queueing]
    failed = [row for row in rows if row.failed and not (args.acknowledge_queueing and row.queueing)]
    if failed:
        print(f"repomod: {len(failed)} CI regression(s) beyond the threshold", file=sys.stderr)
    if queueing and args.acknowledge_queueing:
        print(
            f"repomod: accepted {len(queueing)} regression(s) explained by queueing (--acknowledge-queueing)",
            file=sys.stderr,
        )
    elif queueing:
        print(
            f"repomod: {len(queueing)} of them explained by queueing; pass --acknowledge-queueing to accept those",
            file=sys.stderr,
        )
    return 1 if failed else 0


def _verdict(row: CheckRow) -> str:
    if row.skip is not None:
        return f"skip ({row.skip})"
    if row.flake:
        flake = f"{_percent(row.baseline_flake_rate)} -> {_percent(row.current_flake_rate)} flake"
        return f"flake regression ({flake})"
    if row.queueing:
        queue = f"queue p90 {_minutes(row.baseline_queue_p90)} -> {_minutes(row.current_queue_p90)}"
        return f"regressed, explained by queueing ({queue}, {_signed_minutes(row.queue_delta)} of the rise)"
    if row.failed:
        return "regressed"
    delta = row.delta or 0.0
    if delta < 0:
        return "improved"
    if delta == 0:
        return "stable"
    return "within threshold"


def _percent(rate: float | None) -> str:
    return "-" if rate is None else f"{rate:.0%}"


def _minutes(seconds: float | None) -> str:
    return "-" if seconds is None else f"{seconds / 60:.1f}m"


def _signed_minutes(seconds: float | None) -> str:
    return "-" if seconds is None else f"{seconds / 60:+.1f}m"


def _ci(args: argparse.Namespace) -> int:
    return {
        "refresh": _refresh,
        "rank": _rank,
        "steps": _steps,
        "snapshot": _snapshot,
        "check": _check,
    }[args.operation](args)


def register[P: argparse.ArgumentParser](commands: argparse._SubParsersAction[P]) -> None:
    ci = commands.add_parser(
        "ci",
        epilog="Examples:\n  repomod ci refresh\n  repomod ci rank --limit 20",
        help="collect, rank and snapshot fleet CI timings",
    )
    operations = ci.add_subparsers(dest="operation", required=True)
    refresh = operations.add_parser(
        "refresh",
        epilog="Examples:\n  repomod ci refresh --html\n  repomod ci refresh --days 30",
        help="backfill recent GitHub Actions timings for every catalogued repository",
        description=(
            "Run the owned github-actions-report collector into a new dataset under "
            ".work/ci-report/data covering the last DAYS days through today."
        ),
    )
    refresh.add_argument("--days", type=int, default=7, help="days of history to collect")
    refresh.add_argument("--html", action="store_true", help="also build the offline HTML report")

    def window(parser: argparse.ArgumentParser) -> None:
        parser.add_argument("--data", type=Path, metavar="PATH", help="dataset directory (default: newest)")
        parser.add_argument("--days", type=int, help="rank only the last DAYS days of the dataset")

    rank = operations.add_parser(
        "rank",
        epilog="Examples:\n  repomod ci rank --limit 20\n  repomod ci rank --json",
        help="rank repositories by default-branch time-to-green from saved data, offline",
        description=(
            "Time-to-green is a green commit's earliest run creation to latest completion, for "
            "default-branch pushes and separately for pull-request heads; a commit is green when every "
            "workflow's latest attempt succeeded. A commit is flaky when a workflow failed an attempt and "
            "a later attempt on the same SHA succeeded; flake rate is reported and breaks time-to-green ties. "
            "A repository with fewer than 5 default-branch commits in the window is measured over the last "
            "30 days of collected runs. The critical job is the slowest job of a default-branch commit."
        ),
    )
    window(rank)
    rank.add_argument("--limit", type=int, help="show only the slowest N repositories")
    rank.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    steps = operations.add_parser(
        "steps",
        epilog="Examples:\n  repomod ci steps --repo joshuarli/kache",
        help="fetch step timings of a repository's latest critical-path job",
    )
    window(steps)
    steps.add_argument("--repo", required=True, metavar="OWNER/REPO", help="repository (required)")
    steps.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    snapshot = operations.add_parser(
        "snapshot",
        epilog="Examples:\n  repomod ci snapshot",
        help="write public repositories' CI aggregates and fleet-wide totals to fleet/ci/v1/index.json",
    )
    window(snapshot)
    check = operations.add_parser(
        "check",
        epilog="Examples:\n  repomod ci check --baseline fleet/ci/v1/index.json",
        help="fail when a repository's default-branch time-to-green p90 regresses beyond the threshold",
        description=(
            "Compare a dataset or public snapshot with a committed baseline. A sufficient repository fails "
            "when its default-branch time-to-green p90 rises by more than the larger of 20% or 2 minutes. A rise is "
            "reported as a flake regression instead when it is no larger than the increase in flake rate "
            "applied to the baseline p90, because added rerun wait explains it. Repositories absent from "
            "either side, or without a sufficient default-branch sample or p90, are skipped with a reason. A "
            "regression whose repository queue p90 rose by at least half of its time-to-green rise is reported "
            "as explained by queueing and still fails unless --acknowledge-queueing is given."
        ),
    )
    check.add_argument("--baseline", required=True, type=Path, metavar="PATH", help="committed CI snapshot (required)")
    current = check.add_mutually_exclusive_group()
    current.add_argument("--data", type=Path, metavar="PATH", help="dataset directory (default: newest)")
    current.add_argument("--current-snapshot", type=Path, metavar="PATH", help="current public CI snapshot")
    check.add_argument(
        "--acknowledge-queueing",
        action="store_true",
        help="exit 0 for regressions explained by queueing; they are still reported",
    )
