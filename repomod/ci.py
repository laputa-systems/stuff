from __future__ import annotations

import datetime as dt
import json
import math
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from repomod.upgrades.values import integer, items, table, text

SNAPSHOT_SCHEMA = 3
MIN_COMMITS = 5
FALLBACK_DAYS = 30
REGRESSION_RATIO = 0.20
REGRESSION_FLOOR_SECONDS = 120.0
QUEUE_SHARE = 0.5
_COUNTED = frozenset({"success", "failure"})


@dataclass(frozen=True, slots=True)
class Run:
    id: int
    attempt: int
    workflow: str
    event: str
    branch: str
    sha: str
    conclusion: str | None
    created: dt.datetime
    completed: dt.datetime | None


@dataclass(frozen=True, slots=True)
class Job:
    id: int
    run_id: int
    attempt: int
    workflow: str
    name: str
    labels: tuple[str, ...]
    created: dt.datetime
    started: dt.datetime | None
    completed: dt.datetime | None
    url: str | None

    @property
    def seconds(self) -> float | None:
        if self.started is None or self.completed is None:
            return None
        return max(0.0, (self.completed - self.started).total_seconds())


@dataclass(frozen=True, slots=True)
class RepositoryData:
    repository: str
    default_branch: str
    runs: tuple[Run, ...]
    jobs: tuple[Job, ...]


@dataclass(frozen=True, slots=True)
class Dataset:
    path: Path
    since: dt.date
    until: dt.date
    runs_since: dt.date
    repositories: Mapping[str, RepositoryData]
    private: frozenset[str]


@dataclass(frozen=True, slots=True)
class CriticalJob:
    name: str
    labels: tuple[str, ...]
    p90_seconds: float
    job_id: int
    url: str | None


@dataclass(frozen=True, slots=True)
class Commits:
    """CI outcomes of one event's commits: a commit is green when every workflow's latest attempt succeeded."""

    count: int
    green: int
    flaky: int
    time_to_green_p50: float | None
    time_to_green_p90: float | None

    @property
    def success_rate(self) -> float | None:
        return None if self.count == 0 else self.green / self.count

    @property
    def flake_rate(self) -> float | None:
        return None if self.count == 0 else self.flaky / self.count

    def to_json(self) -> dict[str, object]:
        return {
            "commits": self.count,
            "green": self.green,
            "success_rate": None if self.success_rate is None else round(self.success_rate, 3),
            "flaky": self.flaky,
            "flake_rate": None if self.flake_rate is None else round(self.flake_rate, 3),
            "time_to_green_p50_seconds": _round(self.time_to_green_p50),
            "time_to_green_p90_seconds": _round(self.time_to_green_p90),
        }


@dataclass(frozen=True, slots=True)
class RepositoryCI:
    repository: str
    window_days: int
    default_branch: Commits
    pull_requests: Commits
    queue_p90: float | None
    runner_minutes: float
    critical: CriticalJob | None

    @property
    def sufficient(self) -> bool:
        return self.default_branch.count >= MIN_COMMITS

    def to_json(self, *, with_urls: bool = True) -> dict[str, object]:
        critical: dict[str, object] | None = None
        if self.critical is not None:
            critical = {
                "name": self.critical.name,
                "labels": list(self.critical.labels),
                "p90_seconds": _round(self.critical.p90_seconds),
            }
            if with_urls:
                critical["latest_job_id"] = self.critical.job_id
                critical["latest_job_url"] = self.critical.url
        return {
            "window_days": self.window_days,
            "sufficient": self.sufficient,
            "default_branch": self.default_branch.to_json(),
            "pull_requests": self.pull_requests.to_json(),
            "queue_p90_seconds": _round(self.queue_p90),
            "runner_minutes": _round(self.runner_minutes),
            "critical_job": critical,
        }


@dataclass(frozen=True, slots=True)
class SnapshotRepository:
    repository: str
    sufficient: bool
    time_to_green_p90: float | None
    flake_rate: float | None
    queue_p90: float | None = None


@dataclass(frozen=True, slots=True)
class CheckRow:
    repository: str
    baseline_p90: float | None
    current_p90: float | None
    baseline_flake_rate: float | None
    current_flake_rate: float | None
    skip: str | None = None
    flake: bool = False
    baseline_queue_p90: float | None = None
    current_queue_p90: float | None = None

    @property
    def delta(self) -> float | None:
        if self.baseline_p90 is None or self.current_p90 is None:
            return None
        return self.current_p90 - self.baseline_p90

    @property
    def threshold(self) -> float | None:
        if self.baseline_p90 is None:
            return None
        return max(self.baseline_p90 * REGRESSION_RATIO, REGRESSION_FLOOR_SECONDS)

    @property
    def failed(self) -> bool:
        delta, threshold = self.delta, self.threshold
        if self.skip is not None or self.flake or delta is None or threshold is None:
            return False
        return delta > threshold

    @property
    def queue_delta(self) -> float | None:
        if self.baseline_queue_p90 is None or self.current_queue_p90 is None:
            return None
        return self.current_queue_p90 - self.baseline_queue_p90

    @property
    def queueing(self) -> bool:
        delta, queue = self.delta, self.queue_delta
        return self.failed and delta is not None and queue is not None and queue >= delta * QUEUE_SHARE


def load_dataset(path: Path) -> Dataset:
    manifest = table(json.loads((path / "manifest.json").read_text(encoding="utf-8")))
    since, until = text(manifest.get("since")), text(manifest.get("until"))
    if since is None or until is None:
        raise ValueError(f"{path}/manifest.json has no since/until range")
    runs_since = text(manifest.get("runSince")) or since
    repositories: dict[str, RepositoryData] = {}
    private: set[str] = set()
    for raw in items(manifest.get("repositories")):
        entry = table(raw)
        slug = text(entry.get("slug"))
        if slug is None:
            continue
        if text(entry.get("visibility")) != "public":
            private.add(slug)
        runs: list[Run] = []
        jobs: list[Job] = []
        directory = path / "repositories" / slug
        for window in sorted(directory.glob("window-*.json")) if directory.is_dir() else ():
            document = table(json.loads(window.read_text(encoding="utf-8")))
            runs.extend(run for raw_run in items(document.get("runs")) if (run := _run(raw_run)) is not None)
            jobs.extend(job for raw_job in items(document.get("jobs")) if (job := _job(raw_job)) is not None)
        repositories[slug] = RepositoryData(
            slug, text(entry.get("defaultBranch")) or "main", _latest_runs(runs), _latest_jobs(jobs)
        )
    return Dataset(
        path,
        dt.date.fromisoformat(since),
        dt.date.fromisoformat(until),
        dt.date.fromisoformat(runs_since),
        repositories,
        frozenset(private),
    )


def measure(data: RepositoryData, since: dt.date, until: dt.date) -> RepositoryCI:
    start = dt.datetime.combine(since, dt.time(), dt.UTC)
    end = dt.datetime.combine(until, dt.time(), dt.UTC)
    in_window = [run for run in data.runs if start <= run.created < end and run.conclusion in _COUNTED]
    default_commits = _by_commit(
        run for run in in_window if run.event == "push" and run.branch == data.default_branch
    )
    pull_commits = _by_commit(run for run in in_window if run.event == "pull_request")
    jobs_by_run: dict[tuple[int, int], list[Job]] = {}
    for job in data.jobs:
        jobs_by_run.setdefault((job.run_id, job.attempt), []).append(job)
    slowest: list[Job] = []
    queues: list[float] = []
    for runs in default_commits.values():
        commit_jobs = [
            job for run in runs for job in jobs_by_run.get((run.id, run.attempt), []) if job.seconds is not None
        ]
        if commit_jobs:
            slowest.append(max(commit_jobs, key=lambda job: (job.seconds or 0.0, job.id)))
        queues.extend(
            (job.started - job.created).total_seconds()
            for run in runs
            for job in jobs_by_run.get((run.id, run.attempt), [])
            if job.started is not None
        )
    window_run_ids = {run.id for run in data.runs if start <= run.created < end}
    runner_seconds = sum(job.seconds or 0.0 for job in data.jobs if job.run_id in window_run_ids)
    return RepositoryCI(
        repository=data.repository,
        window_days=(until - since).days,
        default_branch=_commits(default_commits),
        pull_requests=_commits(pull_commits),
        queue_p90=percentile(queues, 90),
        runner_minutes=runner_seconds / 60,
        critical=_critical(slowest),
    )


def rank(dataset: Dataset, *, days: int | None = None) -> tuple[RepositoryCI, ...]:
    """Measure each repository over `days` (default: the dataset range), widening to `FALLBACK_DAYS` of
    the collected runs for one with fewer than `MIN_COMMITS` default-branch commits."""
    since = window_since(dataset, days)
    wide = max(dataset.runs_since, dataset.until - dt.timedelta(days=FALLBACK_DAYS))
    measured: list[RepositoryCI] = []
    for data in dataset.repositories.values():
        result = measure(data, since, dataset.until)
        if not result.sufficient and wide < since:
            result = measure(data, wide, dataset.until)
        measured.append(result)
    return tuple(
        sorted(
            measured,
            key=lambda item: (
                not item.sufficient,
                -(item.default_branch.time_to_green_p90 or -1.0),
                item.default_branch.flake_rate or 0.0,
                item.repository,
            ),
        )
    )


def window_since(dataset: Dataset, days: int | None) -> dt.date:
    return dataset.since if days is None else max(dataset.runs_since, dataset.until - dt.timedelta(days=days))


def snapshot(
    ranked: Iterable[RepositoryCI], public: Iterable[str], since: dt.date, until: dt.date
) -> dict[str, object]:
    """Public repositories by name; every measured repository, private ones included, only in `fleet` totals."""
    visible = set(public)
    entries = sorted(ranked, key=lambda entry: entry.repository)
    sufficient = [entry for entry in entries if entry.sufficient]

    def median(values: Iterable[float | None]) -> float | None:
        return _round(percentile([value for value in values if value is not None], 50))

    return {
        "schema": SNAPSHOT_SCHEMA,
        "window": {"since": since.isoformat(), "until": until.isoformat(), "fallback_days": FALLBACK_DAYS},
        "min_commits": MIN_COMMITS,
        "fleet": {
            "repositories": len(entries),
            "sufficient": len(sufficient),
            "runner_minutes": _round(sum(entry.runner_minutes for entry in entries)),
            "median_default_branch_time_to_green_p50_seconds": median(
                entry.default_branch.time_to_green_p50 for entry in sufficient
            ),
            "median_default_branch_time_to_green_p90_seconds": median(
                entry.default_branch.time_to_green_p90 for entry in sufficient
            ),
            "median_pull_request_time_to_green_p90_seconds": median(
                entry.pull_requests.time_to_green_p90 for entry in entries if entry.pull_requests.count >= MIN_COMMITS
            ),
            "median_default_branch_success_rate": median(entry.default_branch.success_rate for entry in sufficient),
        },
        "repositories": {
            entry.repository: entry.to_json(with_urls=False) for entry in entries if entry.repository in visible
        },
    }


def load_snapshot(path: Path) -> Mapping[str, SnapshotRepository]:
    document = table(json.loads(path.read_text(encoding="utf-8")))
    if document.get("schema") != SNAPSHOT_SCHEMA:
        raise ValueError(f"{path}: not a CI snapshot (expected schema {SNAPSHOT_SCHEMA})")
    raw = document.get("repositories")
    if not isinstance(raw, dict):
        raise ValueError(f"{path}: CI snapshot has no repositories table")
    repositories: dict[str, SnapshotRepository] = {}
    for name, entry in raw.items():
        if not isinstance(name, str):
            raise ValueError(f"{path}: malformed CI snapshot entry {name!r}")
        repositories[name] = _snapshot_repository(path, name, entry)
    return repositories


def check(baseline: Mapping[str, SnapshotRepository], current: Iterable[RepositoryCI]) -> tuple[CheckRow, ...]:
    measured = {
        item.repository: SnapshotRepository(
            item.repository,
            item.sufficient,
            item.default_branch.time_to_green_p90,
            item.default_branch.flake_rate,
            item.queue_p90,
        )
        for item in current
    }
    return check_snapshots(baseline, measured)


def check_snapshots(
    baseline: Mapping[str, SnapshotRepository], current: Mapping[str, SnapshotRepository],
) -> tuple[CheckRow, ...]:
    return tuple(
        _check_repository(name, baseline.get(name), current.get(name))
        for name in sorted(set(baseline) | set(current))
    )


def _check_repository(
    name: str, baseline: SnapshotRepository | None, current: SnapshotRepository | None
) -> CheckRow:
    baseline_p90 = baseline.time_to_green_p90 if baseline is not None else None
    baseline_flake = baseline.flake_rate if baseline is not None else None
    current_p90 = current.time_to_green_p90 if current is not None else None
    current_flake = current.flake_rate if current is not None else None
    skip = _skip_reason(baseline, current)
    flake = False
    if skip is None and baseline is not None and baseline_p90 is not None and current_p90 is not None:
        delta = current_p90 - baseline_p90
        if delta > max(baseline_p90 * REGRESSION_RATIO, REGRESSION_FLOOR_SECONDS):
            flake = _flake_explained(baseline_flake, current_flake, baseline_p90, delta)
    return CheckRow(
        name,
        baseline_p90,
        current_p90,
        baseline_flake,
        current_flake,
        skip,
        flake,
        baseline.queue_p90 if baseline is not None else None,
        current.queue_p90 if current is not None else None,
    )


def _skip_reason(baseline: SnapshotRepository | None, current: SnapshotRepository | None) -> str | None:
    if baseline is None:
        return "absent from baseline"
    if current is None:
        return "absent from dataset"
    if not baseline.sufficient:
        return "insufficient baseline"
    if baseline.time_to_green_p90 is None:
        return "no baseline p90"
    if not current.sufficient:
        return "insufficient current window"
    if current.time_to_green_p90 is None:
        return "no current p90"
    return None


def _flake_explained(
    baseline_flake_rate: float | None, current_flake_rate: float | None, baseline_p90: float, delta: float
) -> bool:
    added = (current_flake_rate or 0.0) - (baseline_flake_rate or 0.0)
    return delta <= added * baseline_p90


def _snapshot_repository(path: Path, name: str, raw: object) -> SnapshotRepository:
    entry = table(raw)
    default = entry.get("default_branch")
    sufficient = entry.get("sufficient")
    if not isinstance(default, dict) or not isinstance(sufficient, bool) or integer(default.get("flaky")) is None:
        raise ValueError(f"{path}: malformed CI snapshot entry {name}")
    return SnapshotRepository(
        name,
        sufficient,
        _optional_seconds(path, name, default.get("time_to_green_p90_seconds")),
        _optional_seconds(path, name, default.get("flake_rate")),
        _optional_seconds(path, name, entry.get("queue_p90_seconds")),
    )


def _optional_seconds(path: Path, name: str, value: object) -> float | None:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{path}: malformed CI snapshot entry {name}")
    return float(value)


def percentile(values: Sequence[float], rank_percent: int) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = max(0, math.ceil(rank_percent / 100 * len(ordered)) - 1)
    return ordered[index]


def latest_dataset(root: Path) -> Path:
    candidates = [path.parent for path in root.glob("*/manifest.json")]
    if not candidates:
        raise ValueError(f"no CI dataset under {root}; run `repomod ci refresh`")
    return max(candidates, key=lambda path: (_until(path), path.name))


def _until(path: Path) -> str:
    return text(table(json.loads((path / "manifest.json").read_text(encoding="utf-8"))).get("until")) or ""


def _by_commit(runs: Iterable[Run]) -> dict[str, list[Run]]:
    grouped: dict[str, list[Run]] = {}
    for run in runs:
        if run.completed is not None:
            grouped.setdefault(run.sha, []).append(run)
    return grouped


def _commits(grouped: Mapping[str, Sequence[Run]]) -> Commits:
    durations: list[float] = []
    flaky = 0
    for runs in grouped.values():
        latest: dict[str, Run] = {}
        for run in sorted(runs, key=lambda item: (item.attempt, item.created, item.id)):
            latest[run.workflow] = run
        if _is_flaky(runs):
            flaky += 1
        if all(run.conclusion == "success" for run in latest.values()):
            completed = max(run.completed for run in runs if run.completed is not None)
            durations.append((completed - min(run.created for run in runs)).total_seconds())
    return Commits(len(grouped), len(durations), flaky, percentile(durations, 50), percentile(durations, 90))


def _is_flaky(runs: Sequence[Run]) -> bool:
    by_workflow: dict[str, list[Run]] = {}
    for run in runs:
        by_workflow.setdefault(run.workflow, []).append(run)
    for workflow_runs in by_workflow.values():
        failed = min((run.attempt for run in workflow_runs if run.conclusion == "failure"), default=None)
        if failed is not None and any(
            run.conclusion == "success" and run.attempt > failed for run in workflow_runs
        ):
            return True
    return False


def _critical(slowest: Sequence[Job]) -> CriticalJob | None:
    if not slowest:
        return None
    names: dict[str, list[Job]] = {}
    for job in slowest:
        names.setdefault(f"{job.workflow} / {job.name}", []).append(job)
    name, jobs = max(names.items(), key=lambda item: (len(item[1]), item[0]))
    latest = max(jobs, key=lambda job: (job.created, job.id))
    p90 = percentile([job.seconds or 0.0 for job in jobs], 90) or 0.0
    return CriticalJob(name, latest.labels, p90, latest.id, latest.url)


def _latest_runs(runs: Iterable[Run]) -> tuple[Run, ...]:
    unique: dict[tuple[int, int], Run] = {}
    for run in runs:
        unique[(run.id, run.attempt)] = run
    return tuple(sorted(unique.values(), key=lambda run: (run.id, run.attempt)))


def _latest_jobs(jobs: Iterable[Job]) -> tuple[Job, ...]:
    unique: dict[tuple[int, int], Job] = {}
    for job in jobs:
        unique[(job.id, job.attempt)] = job
    return tuple(sorted(unique.values(), key=lambda job: (job.id, job.attempt)))


def _run(raw: object) -> Run | None:
    entry = table(raw)
    identifier, created = entry.get("id"), _time(entry.get("createdAt"))
    if not isinstance(identifier, int) or created is None:
        return None
    return Run(
        id=identifier,
        attempt=_attempt(entry.get("attempt")),
        workflow=text(entry.get("name")) or "",
        event=text(entry.get("event")) or "",
        branch=text(entry.get("branch")) or "",
        sha=text(entry.get("sha")) or "",
        conclusion=text(entry.get("conclusion")),
        created=created,
        completed=_time(entry.get("completedAt")),
    )


def _job(raw: object) -> Job | None:
    entry = table(raw)
    identifier, run_id, created = entry.get("id"), entry.get("runId"), _time(entry.get("createdAt"))
    if not isinstance(identifier, int) or not isinstance(run_id, int) or created is None:
        return None
    return Job(
        id=identifier,
        run_id=run_id,
        attempt=_attempt(entry.get("attempt")),
        workflow=text(entry.get("workflow")) or "",
        name=text(entry.get("name")) or "",
        labels=tuple(label for label in items(entry.get("labels")) if isinstance(label, str)),
        created=created,
        started=_time(entry.get("startedAt")),
        completed=_time(entry.get("completedAt")),
        url=text(entry.get("url")),
    )


def _time(value: object) -> dt.datetime | None:
    raw = text(value)
    if raw is None:
        return None
    return dt.datetime.fromisoformat(raw)


def _attempt(value: object) -> int:
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 1 else 1


def _round(value: float | None) -> float | None:
    return None if value is None else round(value, 1)
