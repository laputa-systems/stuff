from __future__ import annotations

import datetime as dt
import json
from collections.abc import Mapping
from pathlib import Path

import pytest

from repomod import ci
from repomod.cli import main

type Records = list[dict[str, object]]


def _write(
    root: Path,
    name: str,
    until: str,
    repositories: Mapping[str, tuple[Records, Records]],
    *,
    since: str = "2026-11-01",
    runs_since: str | None = None,
    private: frozenset[str] = frozenset(),
) -> Path:
    dataset = root / name
    dataset.mkdir(parents=True)
    manifest: dict[str, object] = {
        "since": since,
        "until": until,
        "repositories": [
            {"slug": slug, "defaultBranch": "main", "visibility": "private" if slug in private else "public"}
            for slug in repositories
        ],
    }
    if runs_since is not None:
        manifest["runSince"] = runs_since
    (dataset / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
    for slug, (runs, jobs) in repositories.items():
        directory = dataset / "repositories" / slug
        directory.mkdir(parents=True)
        (directory / "window-2026-11-01-2026-12-01.json").write_text(
            json.dumps({"runs": runs, "jobs": jobs}), encoding="utf-8"
        )
    return dataset


def _run(identifier: int, sha: str, created: str, completed: str, **extra: object) -> dict[str, object]:
    day = extra.pop("day", "2026-11-10")
    return {
        "id": identifier,
        "attempt": extra.pop("attempt", 1),
        "name": extra.pop("name", "ci"),
        "event": extra.pop("event", "push"),
        "branch": extra.pop("branch", "main"),
        "sha": sha,
        "conclusion": extra.pop("conclusion", "success"),
        "createdAt": f"{day}T{created}Z",
        "completedAt": f"{day}T{completed}Z",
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


def _commits(prefix: str, count: int, *, day: str, first_id: int) -> Records:
    return [_run(first_id + index, f"{prefix}{index}", "10:00:00", "10:10:00", day=day) for index in range(count)]


def _green_commits(prefix: str, seconds: int, *, first_id: int = 1) -> Records:
    start = dt.datetime(2026, 11, 10, 10, 0)
    created = start.strftime("%H:%M:%S")
    completed = (start + dt.timedelta(seconds=seconds)).strftime("%H:%M:%S")
    return [_run(first_id + index, f"{prefix}{index}", created, completed) for index in range(ci.MIN_COMMITS)]


def _flaky_commit(identifier: int, sha: str) -> Records:
    return [
        _run(identifier, sha, "10:00:00", "10:00:01", conclusion="failure", attempt=1),
        _run(identifier + 1, sha, "10:00:00", "10:00:02", conclusion="success", attempt=2),
    ]


def _baseline(
    path: Path,
    repositories: Mapping[str, tuple[bool, float | None, float | None]],
    *,
    schema: object = ci.SNAPSHOT_SCHEMA,
) -> Path:
    document = {
        "schema": schema,
        "repositories": {
            name: {
                "sufficient": sufficient,
                "default_branch": {
                    "time_to_green_p90_seconds": p90,
                    "flaky": 0 if flake_rate is None else round(flake_rate * ci.MIN_COMMITS),
                    "flake_rate": flake_rate,
                },
            }
            for name, (sufficient, p90, flake_rate) in repositories.items()
        },
    }
    path.write_text(json.dumps(document), encoding="utf-8")
    return path


def _check(baseline: Path, dataset: Path) -> int:
    return main(["ci", "check", "--baseline", str(baseline), "--data", str(dataset)])


def test_check_compares_public_snapshots_without_a_dataset(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    base = _baseline(tmp_path / "before.json", {"acme/app": (True, 600, 0), "acme/flake": (True, 900, 0)})
    current = _baseline(tmp_path / "after.json", {"acme/app": (True, 800, 0), "acme/flake": (True, 1200, 0.5)})

    assert main(["ci", "check", "--baseline", str(base), "--current-snapshot", str(current)]) == 1
    output = capsys.readouterr().out
    assert "regressed" in output
    assert "flake regression" in output


def test_time_to_green_spans_every_workflow_of_a_commit_per_event(tmp_path: Path) -> None:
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

    assert (result.default_branch.count, result.default_branch.green) == (2, 2)
    assert result.default_branch.time_to_green_p90 == 20 * 60
    assert result.default_branch.time_to_green_p50 == 10 * 60
    assert (result.pull_requests.count, result.pull_requests.time_to_green_p90) == (1, 60 * 60)
    assert result.critical is not None
    assert result.critical.name == "ci / test"
    assert result.critical.job_id == 12
    assert result.queue_p90 == 60
    assert round(result.runner_minutes * 60) == 4 * 60 + 19 * 60 + 20 + 9 * 60 + 50 + 60 * 60


def test_failed_commits_lower_the_success_rate_but_not_time_to_green(tmp_path: Path) -> None:
    runs = [
        _run(1, "a", "10:00:00", "10:05:00"),
        _run(2, "b", "11:00:00", "11:01:00", conclusion="failure"),
        _run(3, "b", "11:00:00", "11:40:00", name="lint"),
        _run(4, "c", "12:00:00", "12:02:00", conclusion="failure"),
        _run(5, "c", "12:10:00", "12:30:00"),
    ]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (result,) = ci.rank(dataset)

    assert (result.default_branch.count, result.default_branch.green) == (3, 2)
    assert result.default_branch.success_rate == 2 / 3
    assert result.default_branch.time_to_green_p90 == 30 * 60


def test_a_failed_attempt_that_passed_on_a_rerun_is_flaky(tmp_path: Path) -> None:
    runs = [
        _run(1, "a", "10:00:00", "10:05:00", conclusion="failure", attempt=1),
        _run(1, "a", "10:10:00", "10:15:00", conclusion="success", attempt=2),
    ]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (result,) = ci.rank(dataset)

    assert (result.default_branch.count, result.default_branch.green) == (1, 1)
    assert (result.default_branch.flaky, result.default_branch.flake_rate) == (1, 1.0)
    assert result.default_branch.to_json()["flaky"] == 1
    assert result.default_branch.to_json()["flake_rate"] == 1.0


def test_a_pass_that_failed_on_a_rerun_is_not_flaky(tmp_path: Path) -> None:
    runs = [
        _run(1, "a", "10:00:00", "10:05:00", conclusion="success", attempt=1),
        _run(1, "a", "10:10:00", "10:15:00", conclusion="failure", attempt=2),
    ]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (result,) = ci.rank(dataset)

    assert (result.default_branch.count, result.default_branch.green) == (1, 0)
    assert (result.default_branch.flaky, result.default_branch.flake_rate) == (0, 0.0)


def test_a_rerun_of_a_different_sha_is_not_flaky(tmp_path: Path) -> None:
    runs = [
        _run(1, "a", "10:00:00", "10:05:00", conclusion="failure", attempt=1),
        _run(2, "b", "11:00:00", "11:05:00", conclusion="success", attempt=2),
    ]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (result,) = ci.rank(dataset)

    assert (result.default_branch.count, result.default_branch.green) == (2, 1)
    assert (result.default_branch.flaky, result.default_branch.flake_rate) == (0, 0.0)


def test_a_run_without_an_attempt_is_not_flaky(tmp_path: Path) -> None:
    earlier = _run(1, "a", "10:00:00", "10:05:00", conclusion="failure")
    later = _run(2, "a", "10:10:00", "10:15:00", conclusion="success")
    del earlier["attempt"], later["attempt"]
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": ([earlier, later], [])}))

    (result,) = ci.rank(dataset)

    assert (result.default_branch.count, result.default_branch.green) == (1, 1)
    assert (result.default_branch.flaky, result.default_branch.flake_rate) == (0, 0.0)


def test_time_to_green_outranks_flake_rate_and_flake_rate_breaks_ties(tmp_path: Path) -> None:
    def clean(prefix: str, minutes: int, first_id: int) -> Records:
        return [
            _run(first_id + index, f"{prefix}{index}", "10:00:00", f"10:{minutes:02}:00")
            for index in range(5)
        ]

    flaky = clean("f", 2, 100)
    flaky.append(_run(200, "rerun", "10:00:00", "10:01:00", conclusion="failure", attempt=1))
    flaky.append(_run(200, "rerun", "10:00:00", "10:02:00", conclusion="success", attempt=2))
    dataset = ci.load_dataset(
        _write(
            tmp_path,
            "fleet",
            "2026-12-01",
            {
                "acme/flaky-fast": (flaky, []),
                "acme/fast": (clean("c", 2, 300), []),
                "acme/slow": (clean("s", 30, 400), []),
            },
        )
    )

    assert [item.repository for item in ci.rank(dataset)] == ["acme/slow", "acme/fast", "acme/flaky-fast"]


def test_a_quiet_repository_is_measured_over_the_wider_collected_window(tmp_path: Path) -> None:
    quiet = _commits("q", 2, day="2026-11-27", first_id=1) + _commits("o", 4, day="2026-11-05", first_id=10)
    sparse = _commits("s", 1, day="2026-11-27", first_id=20)
    busy = _commits("b", 6, day="2026-11-27", first_id=30) + _commits("x", 4, day="2026-11-05", first_id=40)
    dataset = ci.load_dataset(
        _write(
            tmp_path,
            "fleet",
            "2026-12-01",
            {"acme/quiet": (quiet, []), "acme/sparse": (sparse, []), "acme/busy": (busy, [])},
            since="2026-11-24",
            runs_since="2026-10-25",
        )
    )

    results = {item.repository: item for item in ci.rank(dataset)}

    assert (results["acme/busy"].window_days, results["acme/busy"].default_branch.count) == (7, 6)
    assert (results["acme/quiet"].window_days, results["acme/quiet"].default_branch.count) == (30, 6)
    assert results["acme/quiet"].sufficient
    assert (results["acme/sparse"].window_days, results["acme/sparse"].sufficient) == (30, False)
    assert [item.repository for item in ci.rank(dataset)][-1] == "acme/sparse"


def test_snapshot_names_every_public_repository_and_totals_private_ones_anonymously(tmp_path: Path) -> None:
    def repository(prefix: str, minutes: int, first_id: int) -> tuple[Records, Records]:
        runs = [
            _run(first_id + index, f"{prefix}{index}", "10:00:00", f"10:{minutes:02}:00") for index in range(5)
        ]
        return runs, [_job(first_id, first_id, "t", "10:00:00", "10:00:00", f"10:{minutes:02}:00")]

    dataset = ci.load_dataset(
        _write(
            tmp_path,
            "fleet",
            "2026-12-01",
            {
                "acme/fast": repository("f", 2, 1),
                "acme/slow": repository("s", 30, 10),
                "acme/secret": repository("p", 50, 20),
                "acme/idle": ([], []),
            },
            private=frozenset({"acme/secret"}),
        )
    )
    public = [slug for slug in dataset.repositories if slug not in dataset.private]

    document = ci.snapshot(ci.rank(dataset), public, dataset.since, dataset.until)

    repositories = document["repositories"]
    assert document["schema"] == 3
    assert isinstance(repositories, dict)
    assert set(repositories) == {"acme/fast", "acme/slow", "acme/idle"}
    assert json.loads(json.dumps(document))["repositories"]["acme/idle"]["sufficient"] is False
    serialized = json.loads(json.dumps(document))["repositories"]["acme/fast"]["default_branch"]
    assert (serialized["flaky"], serialized["flake_rate"]) == (0, 0.0)
    assert document["fleet"] == {
        "repositories": 4,
        "sufficient": 3,
        "runner_minutes": 82.0,
        "median_default_branch_time_to_green_p50_seconds": 30 * 60.0,
        "median_default_branch_time_to_green_p90_seconds": 30 * 60.0,
        "median_pull_request_time_to_green_p90_seconds": None,
        "median_default_branch_success_rate": 1.0,
    }
    assert "secret" not in json.dumps(document)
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
    runs = _commits("n", 5, day="2026-11-27", first_id=1) + _commits("o", 3, day="2026-11-10", first_id=10)
    dataset = ci.load_dataset(_write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])}))

    (whole,) = ci.rank(dataset)
    (recent,) = ci.rank(dataset, days=7)

    assert (whole.default_branch.count, whole.window_days) == (8, 30)
    assert (recent.default_branch.count, recent.window_days) == (5, 7)


def test_check_passes_a_stable_repository(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 600), [])})

    assert _check(baseline, dataset) == 0

    output = capsys.readouterr().out
    assert "acme/app" in output
    assert "stable" in output


def test_check_passes_an_improvement(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 1200.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 600), [])})

    assert _check(baseline, dataset) == 0

    assert "improved" in capsys.readouterr().out


def test_check_fails_a_rise_beyond_the_threshold(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 780), [])})

    assert _check(baseline, dataset) == 1

    captured = capsys.readouterr()
    assert "regressed" in captured.out
    assert "+3.0m" in captured.out
    assert "1 CI regression(s)" in captured.err


def test_check_passes_a_rise_under_both_thresholds(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 660), [])})

    assert _check(baseline, dataset) == 0

    assert "within threshold" in capsys.readouterr().out


def test_check_allows_a_rise_of_exactly_two_minutes(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 720), [])})

    assert _check(baseline, dataset) == 0

    assert "within threshold" in capsys.readouterr().out


def test_check_reports_a_flake_explained_rise(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    runs = (
        _green_commits("g", 840)[:2] + _flaky_commit(10, "c") + _flaky_commit(20, "d") + _flaky_commit(30, "e")
    )
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])})

    assert _check(baseline, dataset) == 0

    output = capsys.readouterr().out
    assert "flake regression" in output
    assert "0% -> 60% flake" in output


def test_check_fails_a_large_rise_with_only_a_small_flake_increase(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)})
    runs = _green_commits("g", 1800)[:4] + _flaky_commit(10, "c")
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (runs, [])})

    assert _check(baseline, dataset) == 1

    output = capsys.readouterr().out
    assert "regressed" in output
    assert "flake regression" not in output


def test_check_skips_repositories_missing_from_either_side(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/old": (True, 600.0, 0.0)})
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/new": (_green_commits("n", 600), [])})

    assert _check(baseline, dataset) == 0

    output = capsys.readouterr().out
    assert "skip (absent from baseline)" in output
    assert "skip (absent from dataset)" in output


def test_check_skips_insufficient_repositories(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _baseline(
        tmp_path / "baseline.json",
        {"acme/quiet": (True, 600.0, 0.0), "acme/thin-baseline": (False, 600.0, None)},
    )
    dataset = _write(
        tmp_path,
        "fleet",
        "2026-12-01",
        {
            "acme/quiet": (_green_commits("q", 600)[:2], []),
            "acme/thin-baseline": (_green_commits("t", 600), []),
        },
    )

    assert _check(baseline, dataset) == 0

    output = capsys.readouterr().out
    assert "skip (insufficient current window)" in output
    assert "skip (insufficient baseline)" in output


def test_check_rejects_a_mismatched_schema(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    baseline = _baseline(tmp_path / "baseline.json", {"acme/app": (True, 600.0, 0.0)}, schema=2)
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 600), [])})

    assert _check(baseline, dataset) == 2

    assert "expected schema 3" in capsys.readouterr().err


def test_check_rejects_a_malformed_snapshot_entry(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = tmp_path / "baseline.json"
    baseline.write_text(
        json.dumps(
            {
                "schema": 3,
                "repositories": {
                    "acme/app": {
                        "sufficient": True,
                        "default_branch": {
                            "time_to_green_p90_seconds": "slow",
                            "flaky": 0,
                            "flake_rate": 0.0,
                        },
                    }
                },
            }
        ),
        encoding="utf-8",
    )
    dataset = _write(tmp_path, "fleet", "2026-12-01", {"acme/app": (_green_commits("a", 600), [])})

    assert _check(baseline, dataset) == 2

    assert "malformed CI snapshot entry acme/app" in capsys.readouterr().err


def _queue_snapshot(path: Path, repositories: dict[str, tuple[float, float]]) -> Path:
    document = {
        "schema": ci.SNAPSHOT_SCHEMA,
        "repositories": {
            name: {
                "sufficient": True,
                "queue_p90_seconds": queue,
                "default_branch": {"time_to_green_p90_seconds": p90, "flaky": 0, "flake_rate": 0.0},
            }
            for name, (p90, queue) in repositories.items()
        },
    }
    path.write_text(json.dumps(document), encoding="utf-8")
    return path


def _check_snapshots(baseline: Path, current: Path, *extra: str) -> int:
    return main(["ci", "check", "--baseline", str(baseline), "--current-snapshot", str(current), *extra])


def test_check_explains_a_queue_dominated_regression_and_fails_until_acknowledged(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _queue_snapshot(tmp_path / "before.json", {"acme/app": (600.0, 60.0)})
    current = _queue_snapshot(tmp_path / "after.json", {"acme/app": (1200.0, 360.0)})

    assert _check_snapshots(baseline, current) == 1

    captured = capsys.readouterr()
    assert "regressed, explained by queueing (queue p90 1.0m -> 6.0m, +5.0m of the rise)" in captured.out
    assert "1 CI regression(s) beyond the threshold" in captured.err
    assert "1 of them explained by queueing; pass --acknowledge-queueing to accept those" in captured.err

    assert _check_snapshots(baseline, current, "--acknowledge-queueing") == 0

    captured = capsys.readouterr()
    assert "explained by queueing (queue p90 1.0m -> 6.0m" in captured.out
    assert "accepted 1 regression(s) explained by queueing (--acknowledge-queueing)" in captured.err


def test_acknowledging_queueing_keeps_other_regressions_failing(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    baseline = _queue_snapshot(
        tmp_path / "before.json", {"acme/queued": (600.0, 60.0), "acme/slower": (600.0, 60.0)}
    )
    current = _queue_snapshot(
        tmp_path / "after.json", {"acme/queued": (1200.0, 360.0), "acme/slower": (1200.0, 359.0)}
    )

    assert _check_snapshots(baseline, current, "--acknowledge-queueing") == 1

    lines = {line.split()[0]: line for line in capsys.readouterr().out.splitlines()[1:]}
    assert "explained by queueing" in lines["acme/queued"]
    assert lines["acme/slower"].endswith("  regressed")


def test_queueing_needs_both_queue_measurements(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    baseline = _baseline(tmp_path / "before.json", {"acme/app": (True, 600.0, 0.0)})
    current = _queue_snapshot(tmp_path / "after.json", {"acme/app": (1200.0, 900.0)})

    assert _check_snapshots(baseline, current, "--acknowledge-queueing") == 1

    assert "explained by queueing" not in capsys.readouterr().out
