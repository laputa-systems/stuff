from __future__ import annotations

import datetime as dt
import json
import math
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

from repomod.upgrades.values import items, table, text

SNAPSHOT_SCHEMA = 1
_COUNTED = frozenset({"success", "failure"})


@dataclass(frozen=True, slots=True)
class Run:
    id: int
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
    repositories: Mapping[str, RepositoryData]


@dataclass(frozen=True, slots=True)
class CriticalJob:
    name: str
    labels: tuple[str, ...]
    p90_seconds: float
    job_id: int
    url: str | None


@dataclass(frozen=True, slots=True)
class RepositoryCI:
    repository: str
    commits: int
    time_to_green_p50: float | None
    time_to_green_p90: float | None
    queue_p90: float | None
    runner_minutes: float
    critical: CriticalJob | None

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
            "commits": self.commits,
            "time_to_green_p50_seconds": _round(self.time_to_green_p50),
            "time_to_green_p90_seconds": _round(self.time_to_green_p90),
            "queue_p90_seconds": _round(self.queue_p90),
            "runner_minutes": _round(self.runner_minutes),
            "critical_job": critical,
        }


def load_dataset(path: Path) -> Dataset:
    manifest = table(json.loads((path / "manifest.json").read_text(encoding="utf-8")))
    since, until = text(manifest.get("since")), text(manifest.get("until"))
    if since is None or until is None:
        raise ValueError(f"{path}/manifest.json has no since/until range")
    repositories: dict[str, RepositoryData] = {}
    for raw in items(manifest.get("repositories")):
        entry = table(raw)
        slug = text(entry.get("slug"))
        if slug is None:
            continue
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
    return Dataset(path, dt.date.fromisoformat(since), dt.date.fromisoformat(until), repositories)


def measure(data: RepositoryData, since: dt.date, until: dt.date) -> RepositoryCI:
    start = dt.datetime.combine(since, dt.time(), dt.UTC)
    end = dt.datetime.combine(until, dt.time(), dt.UTC)
    in_window = [run for run in data.runs if start <= run.created < end]
    default_runs = [
        run
        for run in in_window
        if run.event == "push" and run.branch == data.default_branch and run.conclusion in _COUNTED
    ]
    by_commit: dict[str, list[Run]] = {}
    for run in default_runs:
        by_commit.setdefault(run.sha, []).append(run)
    jobs_by_run: dict[int, list[Job]] = {}
    for job in data.jobs:
        jobs_by_run.setdefault(job.run_id, []).append(job)
    durations: list[float] = []
    slowest: list[Job] = []
    queues: list[float] = []
    for runs in by_commit.values():
        completed = [run.completed for run in runs if run.completed is not None]
        if not completed:
            continue
        durations.append((max(completed) - min(run.created for run in runs)).total_seconds())
        commit_jobs = [job for run in runs for job in jobs_by_run.get(run.id, []) if job.seconds is not None]
        if commit_jobs:
            slowest.append(max(commit_jobs, key=lambda job: (job.seconds or 0.0, job.id)))
        queues.extend(
            (job.started - job.created).total_seconds()
            for run in runs
            for job in jobs_by_run.get(run.id, [])
            if job.started is not None
        )
    window_run_ids = {run.id for run in in_window}
    runner_seconds = sum(
        job.seconds or 0.0 for job in data.jobs if job.run_id in window_run_ids
    )
    return RepositoryCI(
        repository=data.repository,
        commits=len(durations),
        time_to_green_p50=percentile(durations, 50),
        time_to_green_p90=percentile(durations, 90),
        queue_p90=percentile(queues, 90),
        runner_minutes=runner_seconds / 60,
        critical=_critical(slowest),
    )


def rank(dataset: Dataset, *, days: int | None = None) -> tuple[RepositoryCI, ...]:
    since = dataset.since if days is None else max(dataset.since, dataset.until - dt.timedelta(days=days))
    measured = [measure(data, since, dataset.until) for data in dataset.repositories.values()]
    return tuple(
        sorted(measured, key=lambda item: (-(item.time_to_green_p90 or -1.0), item.repository))
    )


def snapshot(
    ranked: Iterable[RepositoryCI], public: Iterable[str], since: dt.date, until: dt.date
) -> dict[str, object]:
    visible = set(public)
    return {
        "schema": SNAPSHOT_SCHEMA,
        "window": {"since": since.isoformat(), "until": until.isoformat()},
        "repositories": {
            item.repository: item.to_json(with_urls=False)
            for item in sorted(ranked, key=lambda entry: entry.repository)
            if item.repository in visible and item.commits > 0
        },
    }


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
    unique: dict[int, Run] = {}
    for run in runs:
        unique[run.id] = run
    return tuple(sorted(unique.values(), key=lambda run: run.id))


def _latest_jobs(jobs: Iterable[Job]) -> tuple[Job, ...]:
    unique: dict[int, Job] = {}
    for job in jobs:
        unique[job.id] = job
    return tuple(sorted(unique.values(), key=lambda job: job.id))


def _run(raw: object) -> Run | None:
    entry = table(raw)
    identifier, created = entry.get("id"), _time(entry.get("createdAt"))
    if not isinstance(identifier, int) or created is None:
        return None
    return Run(
        id=identifier,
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


def _round(value: float | None) -> float | None:
    return None if value is None else round(value, 1)
