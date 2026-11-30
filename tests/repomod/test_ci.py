from __future__ import annotations

import datetime as dt
import json
from pathlib import Path

from repomod import ci

type Records = list[dict[str, object]]


def _write(root: Path, name: str, until: str, repositories: dict[str, tuple[Records, Records]]) -> Path:
    dataset = root / name
    dataset.mkdir(parents=True)
    (dataset / "manifest.json").write_text(
        json.dumps(
            {
                "since": "2026-11-01",
                "until": until,
                "repositories": [{"slug": slug, "defaultBranch": "main"} for slug in repositories],
            }
        ),
        encoding="utf-8",
    )
    for slug, (runs, jobs) in repositories.items():
        directory = dataset / "repositories" / slug
        directory.mkdir(parents=True)
        (directory / "window-2026-11-01-2026-12-01.json").write_text(
            json.dumps({"runs": runs, "jobs": jobs}), encoding="utf-8"
        )
    return dataset


def _run(identifier: int, sha: str, created: str, completed: str, **extra: object) -> dict[str, object]:
    return {
        "id": identifier,
        "name": extra.pop("name", "ci"),
        "event": extra.pop("event", "push"),
        "branch": extra.pop("branch", "main"),
        "sha": sha,
        "conclusion": extra.pop("conclusion", "success"),
        "createdAt": f"2026-11-10T{created}Z",
        "completedAt": f"2026-11-10T{completed}Z",
    }


def _job(identifier: int, run_id: int, name: str, created: str, started: str, completed: str) -> dict[str, object]:
    return {
        "id": identifier,
        "runId": run_id,
        "workflow": "ci",
        "name": name,
        "labels": ["ubuntu-26.04"],
        "createdAt": f"2026-11-10T{created}Z",
        "startedAt": f"2026-11-10T{started}Z",
        "completedAt": f"2026-11-10T{completed}Z",
        "url": f"https://example.invalid/job/{identifier}",
    }


def test_time_to_green_spans_every_workflow_of_a_default_branch_commit(tmp_path: Path) -> None:
    runs = [
        _run(1, "a", "10:00:00", "10:05:00"),
        _run(2, "a", "10:00:30", "10:20:00", name="lint"),
        _run(3, "b", "11:00:00", "11:10:00"),
        _run(4, "c", "12:00:00", "13:00:00", event="pull_request", branch="feature"),
        _run(5, "d", "14:00:00", "14:30:00", conclusion="cancelled"),
    ]
    jobs = [
        _job(10, 1, "test", "10:00:00", "10:01:00", "10:05:00"),
        _job(11, 2, "lint", "10:00:30", "10:00:40", "10:20:00"),
        _job(12, 3, "test", "11:00:00", "11:00:10", "11:10:00"),
        _job(13, 4, "pr", "12:00:00", "12:00:00", "13:00:00"),
    ]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, jobs)}))

    (result,) = ci.rank(dataset)

    assert result.commits == 2
    assert result.time_to_green_p90 == 20 * 60
    assert result.time_to_green_p50 == 10 * 60
    assert result.critical is not None
    assert result.critical.name == "ci / test"
    assert result.critical.job_id == 12
    assert result.queue_p90 == 60
    assert round(result.runner_minutes * 60) == 4 * 60 + 19 * 60 + 20 + 9 * 60 + 50 + 60 * 60


def test_rank_orders_slowest_first_and_snapshot_keeps_only_public_repositories(tmp_path: Path) -> None:
    fast = ([_run(1, "a", "10:00:00", "10:02:00")], [_job(10, 1, "t", "10:00:00", "10:00:00", "10:02:00")])
    slow = ([_run(2, "b", "10:00:00", "10:30:00")], [_job(20, 2, "t", "10:00:00", "10:00:00", "10:30:00")])
    dataset = ci.load_dataset(
        _write(tmp_path, "fleet", "2026-12-01", {"acme/fast": fast, "acme/slow": slow, "acme/secret": slow})
    )

    ranked = ci.rank(dataset)
    document = ci.snapshot(ranked, ["acme/fast", "acme/slow"], dataset.since, dataset.until)

    assert [item.repository for item in ranked][-1] == "acme/fast"
    repositories = document["repositories"]
    assert isinstance(repositories, dict)
    assert set(repositories) == {"acme/fast", "acme/slow"}
    assert "latest_job_url" not in json.dumps(document)


def test_latest_dataset_is_the_newest_window(tmp_path: Path) -> None:
    _write(tmp_path, "fleet-old", "2026-11-23", {})
    newest = _write(tmp_path, "fleet-new", "2026-12-01", {})

    assert ci.latest_dataset(tmp_path) == newest


def test_percentile_uses_nearest_rank() -> None:
    assert ci.percentile([], 90) is None
    assert ci.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 90) == 9
    assert ci.percentile([5], 50) == 5


def test_days_narrows_the_window(tmp_path: Path) -> None:
    runs = [_run(1, "a", "10:00:00", "10:05:00")]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (result,) = ci.rank(dataset, days=7)

    assert result.commits == 0
    assert dataset.until - dt.timedelta(days=7) == dt.date(2026, 11, 24)
