##! CI snapshot comparison behavior.

use ci

test nearest_rank {
  assert ci.percentile([], 90) == null
  assert ci.percentile([10.0, 1.0, 9.0, 4.0, 2.0, 8.0, 3.0, 7.0, 5.0, 6.0], 90) == 9.0
  assert ci.percentile([5.0], 50) == 5.0
}

test comparisons_classify_flakes_and_queueing {
  let baseline: Map[Str, ci.SnapshotRepository] = {
    "acme/app": {sufficient: true, p90: 600.0, flake_rate: 0.0, queue_p90: 60.0},
    "acme/flake": {sufficient: true, p90: 900.0, flake_rate: 0.0, queue_p90: null},
    "acme/removed": {sufficient: true, p90: 300.0, flake_rate: 0.0, queue_p90: null},
  }
  let current: Map[Str, ci.SnapshotRepository] = {
    "acme/app": {sufficient: true, p90: 900.0, flake_rate: 0.0, queue_p90: 360.0},
    "acme/flake": {sufficient: true, p90: 1200.0, flake_rate: 0.5, queue_p90: null},
    "acme/new": {sufficient: true, p90: 300.0, flake_rate: 0.0, queue_p90: null},
  }
  let rows = ci.check_snapshots(baseline, current)
  assert [row.repository for row in rows] == ["acme/app", "acme/flake", "acme/new", "acme/removed"]
  assert rows[0].failed and rows[0].queueing
  let denied = ci.render_check(rows, false)?
  assert denied.status == 1
  assert "regressed, explained by queueing (queue p90 1.0m -> 6.0m, +5.0m of the rise)" in denied.stdout
  assert "1 of them explained by queueing" in denied.stderr
  let accepted = ci.render_check(rows, true)?
  assert accepted.status == 0
  assert "accepted 1 regression(s) explained by queueing" in accepted.stderr
  assert rows[1].flake and ! rows[1].failed
  assert rows[2].skip == .AbsentBaseline
  assert rows[3].skip == .AbsentCurrent
}

test snapshot_schema_is_checked [fs, error] { |ctx|
  let source = ctx.temp_root / "snapshot.json"
  source.write(
    "{\"schema\":3,\"repositories\":{\"acme/a\":{\"sufficient\":true,\"default_branch\":{\"flaky\":0,\"time_to_green_p90_seconds\":600,\"flake_rate\":0.5},\"queue_p90_seconds\":60}}}",
  )
  let rows = ci.load_snapshot(source)?
  assert rows.get("acme/a")?.p90 == 600.0
  source.write("{\"schema\":2,\"repositories\":{}}")
  assert ci.load_snapshot(source) is Err(_)
}

test observation_reports_regressions_and_promotion_enforces_the_threshold [fs, error] { |ctx|
  let previous = ctx.temp_root / "previous"
  let baseline = ctx.temp_root / "baseline"
  let observed = ctx.temp_root / "observed"
  let source = r"""{"schema":3,"repositories":{"acme/app":{"sufficient":true,"default_branch":{"flaky":0,"time_to_green_p90_seconds":600,"flake_rate":0.0},"queue_p90_seconds":60}}}"""
  previous.write(source)
  baseline.write(source)
  observed.write(source.replace("600", with: "721"))
  let report = ci.snapshot_gate(previous, baseline, observed)?
  assert report.status == 0 and "regressed" in report.stdout
  assert "1 CI regression" in report.stderr
  baseline.write(observed.read_text()?)
  assert ci.snapshot_gate(previous, baseline, observed)?.status == 1
  observed.write(source.replace("600", with: "720"))
  assert ci.snapshot_gate(previous, baseline, observed) is Err(_)
  baseline.write(observed.read_text()?)
  assert ci.snapshot_gate(previous, baseline, observed)?.status == 0
  baseline.write(source)
  observed.write(r"""{"schema":3,"repositories":{}}""")
  assert ci.snapshot_gate(previous, baseline, observed) is Err(_)
  observed.write("{}")
  assert ci.snapshot_gate(previous, baseline, observed) is Err(_)
}

test measure_commit_attempts_and_jobs {
  let runs: List[ci.Run] = [
    {
      id: 1,
      attempt: 1,
      workflow: "build",
      event: .Push,
      branch: "main",
      sha: "a",
      conclusion: .Failure,
      created: 1000000,
      completed: 11000000,
    },
    {
      id: 1,
      attempt: 2,
      workflow: "build",
      event: .Push,
      branch: "main",
      sha: "a",
      conclusion: .Success,
      created: 12000000,
      completed: 42000000,
    },
    {
      id: 2,
      attempt: 1,
      workflow: "test",
      event: .Push,
      branch: "main",
      sha: "a",
      conclusion: .Success,
      created: 2000000,
      completed: 22000000,
    },
    {
      id: 3,
      attempt: 1,
      workflow: "build",
      event: .PullRequest,
      branch: "topic",
      sha: "b",
      conclusion: .Success,
      created: 3000000,
      completed: 9000000,
    },
  ]
  let jobs: List[ci.Job] = [
    {
      id: 10,
      run_id: 1,
      attempt: 1,
      workflow: "build",
      name: "compile",
      labels: [
        "linux",
      ],
      conclusion: .Failure,
      created: 1000000,
      started: 2000000,
      completed: 11000000,
      url: null,
    },
    {
      id: 11,
      run_id: 1,
      attempt: 2,
      workflow: "build",
      name: "compile",
      labels: [
        "linux",
      ],
      conclusion: .Success,
      created: 12000000,
      started: 14000000,
      completed: 42000000,
      url: null,
    },
  ]
  let row = ci.measure("acme/a", "main", runs, jobs, 0, 50000000, 1)
  assert row.default_branch.count == 1
  assert row.default_branch.green == 1
  assert row.default_branch.flaky == 1
  assert row.default_branch.p90 == 41.0
  assert row.pull_requests.p90 == 6.0
  assert row.queue_p90 == 2.0
  assert row.critical != null
  assert row.critical.p90 == 28.0
  assert row.critical.job_id == 11
}

pure pull_run(id: Int, sha: Str, conclusion: ci.Conclusion, completed: Int) -> ci.Run {
  {
    id,
    attempt: 1,
    workflow: f"flow{id}",
    event: .PullRequest,
    branch: "topic",
    sha,
    conclusion,
    created: 1000000,
    completed,
  }
}

pure finished_job(run_id: Int, name: Str, conclusion: ci.Conclusion, completed: Int) -> ci.Job {
  {
    id: completed,
    run_id,
    attempt: 1,
    workflow: f"flow{run_id}",
    name,
    labels: [],
    conclusion,
    created: 1000000,
    started: 1000000,
    completed,
    url: null,
  }
}

test pull_request_waits_end_at_the_verdict_or_the_first_failure {
  let runs = [
    pull_run(1, "trial", .Success, 90000000),
    pull_run(2, "trial", .Success, 31000000),
    pull_run(3, "plain", .Success, 11000000),
    pull_run(4, "broken", .Failure, 61000000),
    pull_run(5, "broken", .Success, 5000000),
    pull_run(6, "superseded", .OtherConclusion, 2000000),
  ]
  let jobs = [
    finished_job(1, "ci result", .Success, 41000000),
    finished_job(1, "optional trial", .Success, 90000000),
    finished_job(4, "slow", .Failure, 61000000),
    finished_job(4, "quick", .Failure, 21000000),
    finished_job(4, "lint", .Success, 3000000),
  ]
  let verdicts = ci.measure("acme/a", "main", runs, jobs, 0, 100000000, 1).verdicts
  assert verdicts.passed == 2
  assert verdicts.passed_p50 == 10.0
  assert verdicts.passed_p90 == 40.0
  assert verdicts.failed == 1
  assert verdicts.failed_p90 == 20.0
}

test dataset_loads_and_deduplicates_attempts [fs, time, error] { |ctx|
  let root = ctx.temp_root / "data"
  let directory = root / "repositories" / "acme" / "app"
  directory.mkdir()
  (root / "manifest.json").write(
    "{\"since\":\"2026-11-01\",\"until\":\"2026-12-01\",\"repositories\":[{\"slug\":\"acme/app\",\"defaultBranch\":\"main\",\"visibility\":\"public\"}]}",
  )
  (directory / "window-1.json").write(
    "{\"runs\":[{\"id\":1,\"attempt\":1,\"name\":\"ci\",\"event\":\"push\",\"branch\":\"main\",\"sha\":\"a\",\"conclusion\":\"failure\",\"createdAt\":\"2026-11-10T10:00:00Z\",\"completedAt\":\"2026-11-10T10:01:00Z\"}],\"jobs\":[]}",
  )
  (directory / "window-2.json").write(
    "{\"runs\":[{\"id\":1,\"attempt\":1,\"name\":\"ci\",\"event\":\"push\",\"branch\":\"main\",\"sha\":\"a\",\"conclusion\":\"success\",\"createdAt\":\"2026-11-10T10:00:00Z\",\"completedAt\":\"2026-11-10T10:02:00Z\"}],\"jobs\":[]}",
  )
  let dataset = ci.load_dataset(root)?
  let repo = dataset.repositories.get("acme/app")?
  assert repo.runs.len() == 1
  assert repo.runs[0].conclusion == .Success
  let result = ci.measure(repo.repository, repo.default_branch, repo.runs, repo.jobs, dataset.since, dataset.until, 30)
  assert result.default_branch.p90 == 120.0
  assert dataset.private.is_empty()
  let ranked = ci.rank(dataset, 7)
  assert ranked[0].window_days == 30
  assert ranked[0].default_branch.p90 == 120.0
  let text = ci.render_rank(ci.displayed(ranked, null))?
  assert "acme/app*" in text
  assert "100%" in text
  assert "fewer than 5 default-branch commits" in text
  let projected = ci.snapshot(dataset, ranked, 7)?
  let entries = projected.get("repositories")?.require(Map[Str, Any])?
  assert "acme/app" in entries
  let hidden = ci.Dataset(
    source: root,
    since: dataset.since,
    until: dataset.until,
    runs_since: dataset.runs_since,
    repositories: dataset.repositories,
    private: set.from(["acme/app"]),
  )
  let private_snapshot = ci.snapshot(hidden, ranked, 7)?
  let visible = private_snapshot.get("repositories")?.require(Map[Str, Any])?
  assert visible.is_empty()
  let fleet = private_snapshot.get("fleet")?.require(Map[Str, Any])?
  assert fleet.get("repositories")? is 1
}

test refresh_runs_owned_collector_with_sorted_repositories [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  let cli = root / "collector" / "src" / "cli.mts"
  cli.dirname().mkdir()
  cli.write("")
  let fake = root / "node"
  let log = root / "commands"
  fake.write(f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> '{log}'\n")
  let mode = run.capture --text chmod +x $fake
  assert mode.status.ok
  let now = time.from_calendar(2026, 12, 17, utc: true)? / 1000000
  let work = root / "ci-report"
  let result = ci.refresh(cli, ["z/b", "a/c"], work, 7, true, now, fake)?
  assert f"{result}" == f"{work}/data/fleet-2026-12-11-2026-12-18"
  assert (work / "repos.txt").read_text()? == "a/c\nz/b\n"
  let calls = log.read_text()?
  assert "--rate-reserve=1500" in calls
  assert "build --dataset=fleet-2026-12-11-2026-12-18" in calls
  assert ci.refresh(cli, [], work, 0, false, now, fake) is Err(_)
  let catalog = root / "fleet" / "catalog.toml"
  catalog.parent().mkdir()
  catalog.write(
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\napp = [\"tool\"]\nignored = [\"IGNORE\"]\npending = []\n",
  )
  let command = ctx.file.parent() / "cli.xsh"
  let collector = root / "collector"
  let refreshed = run.capture --text --timeout=30s PATH=$root REPOMOD_CATALOG=$catalog CI_REPORT_REPO=$collector \
    ${ctx.xsh_bin} $command ci refresh --days 1 --html
  assert refreshed.status.ok, refreshed.stderr
  assert (root / ".work" / "ci-report" / "repos.txt").read_text()? == "acme/app\n"
  assert log.read_text()?.split("backfill").len() == 3
  let invalid = run.capture --text --timeout=30s PATH=$root REPOMOD_CATALOG=$catalog CI_REPORT_REPO=$collector \
    ${ctx.xsh_bin} $command ci refresh --days 0
  assert invalid.status.exit_code()? == 2
}

test step_view_keeps_api_order_on_ties {
  let report = ci.StepReport(
    repository: "acme/app",
    job: "ci / build",
    url: "https://example.invalid/job",
    steps: [
      {number: 1, name: "setup", seconds: 60.0, conclusion: "success"},
      {number: 2, name: "test", seconds: 120.0, conclusion: "success"},
      {number: 3, name: "cleanup", seconds: null, conclusion: null},
      {number: 4, name: "package", seconds: 120.0, conclusion: "success"},
    ],
  )
  assert ci.render_steps(report)? == "acme/app: ci / build https://example.invalid/job\n     2.0m  test\n     2.0m  package\n     1.0m  setup\n        -  cleanup\n"
}

test latest_dataset_uses_date_then_name [fs, error] { |ctx|
  let root = ctx.temp_root / "data"
  for name in ["older", "a", "b"] { (root / name).mkdir() }
  (root / "older" / "manifest.json").write("{\"until\":\"2026-11-01\"}")
  (root / "a" / "manifest.json").write("{\"until\":\"2026-12-01\"}")
  (root / "b" / "manifest.json").write("{\"until\":\"2026-12-01\"}")
  assert ci.latest_dataset(root)? == root / "b"
  assert ci.latest_dataset(ctx.temp_root / "missing") is Err(_)
}

test decode_steps_preserves_timestamps_and_missing_completion [time, error] {
  let values: List[Any] = [
    {
      number: 1,
      name: "test",
      started_at: "2026-11-10T10:00:00.125Z",
      completed_at: "2026-11-10T11:01:00.375+01:00",
      conclusion: "success",
    },
    {
      number: 2,
      name: "queued",
      started_at: null,
      completed_at: null,
      conclusion: null,
    },
  ]
  let data: Map[Str, Any] = {html_url: "https://example.invalid/job", steps: values}
  let report = ci.parse_steps("acme/app", "ci / test", data)?
  assert report.steps[0].seconds == 60.25
  assert report.steps[1].seconds == null
}

test regression_threshold_and_skip_cases {
  let baseline: Map[Str, ci.SnapshotRepository] = {
    floor: {sufficient: true, p90: 300.0, flake_rate: 0.0, queue_p90: null},
    ratio: {sufficient: true, p90: 1000.0, flake_rate: 0.0, queue_p90: 0.0},
    small: {sufficient: false, p90: 100.0, flake_rate: 0.0, queue_p90: null},
    missing: {sufficient: true, p90: null, flake_rate: 0.0, queue_p90: null},
  }
  let current: Map[Str, ci.SnapshotRepository] = {
    floor: {sufficient: true, p90: 420.0, flake_rate: 0.0, queue_p90: null},
    ratio: {sufficient: true, p90: 1201.0, flake_rate: 0.01, queue_p90: null},
    small: {sufficient: true, p90: 400.0, flake_rate: 0.0, queue_p90: null},
    missing: {sufficient: true, p90: 400.0, flake_rate: 0.0, queue_p90: null},
  }
  let rows = ci.check_snapshots(baseline, current)
  assert ! rows[0].failed and rows[0].delta == 120.0
  assert rows[1].skip == .MissingBaselineP90
  assert rows[2].failed and ! rows[2].queueing and ! rows[2].flake
  assert rows[3].skip == .InsufficientBaseline
  assert ci.render_check(rows, true)?.status == 1
}

test a_failed_latest_attempt_is_not_green_or_flaky {
  let runs: List[ci.Run] = [
    {
      id: 1,
      attempt: 1,
      workflow: "ci",
      event: .Push,
      branch: "main",
      sha: "a",
      conclusion: .Success,
      created: 0,
      completed: 1000000,
    },
    {
      id: 1,
      attempt: 2,
      workflow: "ci",
      event: .Push,
      branch: "main",
      sha: "a",
      conclusion: .Failure,
      created: 2000000,
      completed: 3000000,
    },
    {
      id: 2,
      attempt: 2,
      workflow: "ci",
      event: .Push,
      branch: "main",
      sha: "b",
      conclusion: .Success,
      created: 0,
      completed: 1000000,
    },
  ]
  let result = ci.measure("acme/a", "main", runs, [], 0, 10000000, 1)
  assert result.default_branch.count == 2
  assert result.default_branch.green == 1
  assert result.default_branch.flaky == 0
  assert result.default_branch.p90 == 1.0
}

test cli_ranking_and_private_snapshot [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "dataset"
  let catalog = ctx.temp_root / "fleet" / "catalog.toml"
  let cli = ctx.file.parent() / "cli.xsh"
  let names = ["acme/a", "acme/b", "acme/secret"]
  root.mkdir()
  let entries = [{slug: name, visibility: if name == "acme/secret" { "private" } else { "public" }} for name in names]
  (root / "manifest.json").write(
    codec.encode("json", {since: "2026-11-01", until: "2026-12-01", repositories: entries})?,
  )
  for name in names {
    let directory = root / "repositories" / name
    directory.mkdir()
    let completed = if name == "acme/a" { "2026-11-30T00:01:00Z" } else { "2026-11-30T00:02:00Z" }
    let runs = [
      {
        id: n,
        name: "build",
        branch: "main",
        event: "push",
        sha: f"commit{n}",
        conclusion: "success",
        createdAt: "2026-11-30T00:00:00Z",
        completedAt: completed,
      }
      for n in range(5)
    ]
    (directory / "window-test.json").write(codec.encode("json", {runs})?)
  }

  let ranked = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli ci rank --data $root --days 2 --limit 2
  assert ranked.status.ok, ranked.stderr
  assert ranked.stdout.split("\n")[1].starts_with("acme/b"), ranked.stdout
  assert ranked.stdout.split("\n")[2].starts_with("acme/secret")
  let saved = run.capture --text --timeout=30s REPOMOD_CATALOG=$catalog ${ctx.xsh_bin} $cli ci snapshot --data $root
  assert saved.status.ok, saved.stderr
  let snapshot = catalog.parent() / "ci" / "v1" / "index.json"
  let text = snapshot.read_text()?
  assert ! ("acme/secret" in text)
  assert "\"repositories\": 3" in text
  let checked = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli ci check --baseline $snapshot --current-snapshot \
    $snapshot
  assert checked.status.ok, checked.stderr
  assert "stable" in checked.stdout
  let invalid = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli ci check --baseline $snapshot --current-snapshot \
    $snapshot --data $root
  assert invalid.status.exit_code()? == 2
}

test critical_job_fetches_the_selected_steps [fs, net, process, env, time, error] { |ctx|
  let server = ctx.temp_root / "steps.xsh"
  server.write(
    r"""
    use test_support.fake_http as fake

    proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
      fail "unexpected job" unless request.method == "GET" and request.path == "/repos/acme/app/actions/jobs/42"
      let step = {number: 1, name: "compile", status: "completed", conclusion: "success", started_at: "2026-11-30T10:00:00Z", completed_at: "2026-11-30T10:02:00Z"}
      Ok(fake.Reply(context:, response: fake.json_response(200, {html_url: "https://example.invalid/job", steps: [step]})?))
    }

    cli main(port_file: Path) {
      let listener = fake.listen(port_file)?
      fake.serve(listener, {}, route)?
    }
    """,
  )
  let modules = ctx.core_dir
  let port = ctx.temp_root / "port"
  let child = spawn run XSH_MODULE_PATH=$modules ${ctx.xsh_bin} $server $port ?
  defer { child.cancel(signal: "KILL", kill_after: 0ms) }
  for _ in range(500) {
    break when port.exists()
    time.sleep(10ms)
  }

  let base = f"http://127.0.0.1:{port.read_text()?}"
  let root = ctx.temp_root / "data"
  let dir = root / "repositories" / "acme" / "app"
  dir.mkdir()
  (root / "manifest.json").write(
    codec.encode("json", {since: "2026-11-01", until: "2026-12-01", repositories: [{slug: "acme/app"}]})?,
  )
  let start = "2026-11-30T10:00:00Z"
  let end = "2026-11-30T10:02:00Z"
  let runs = [
    {
      id: 1,
      name: "ci",
      branch: "main",
      event: "push",
      sha: "abc",
      conclusion: "success",
      createdAt: start,
      completedAt: end,
    },
  ]
  let jobs = [{id: 42, runId: 1, workflow: "ci", name: "test", createdAt: start, startedAt: start, completedAt: end}]
  (dir / "window-job.json").write(codec.encode("json", {runs, jobs})?)
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} \
    $cli ci steps \
    --data $root --repo acme/app --json
  assert result.status.ok, result.stderr
  assert result.stdout == "{\"job\":\"ci / test\",\"repository\":\"acme/app\",\"steps\":[{\"conclusion\":\"success\",\"name\":\"compile\",\"number\":1,\"seconds\":120.0}],\"url\":\"https://example.invalid/job\"}\n", result.stdout
}
