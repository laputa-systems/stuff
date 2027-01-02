##! Merge policy and GitHub behavior against a local fake.

use fleet.intent
use merge

const head_sha = "cccccccccccccccccccccccccccccccccccccccc"

const ci_path = ".github/workflows/ci.yml"

pure request(number: Int, branch: Str, sha: Str, repository: Str, draft: Bool) -> intent.Object {
  {
    number: number,
    node_id: "node",
    html_url: f"https://example.invalid/{number}",
    draft: draft,
    merged_at: null,
    auto_merge: null,
    head: {ref: branch, sha: sha, repo: {full_name: repository}},
  }
}

test filters_and_validates_listing {
  let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let sha = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"
  let rows = [
    request(7, branch, sha, "ACME/demo", false),
    request(8, "manual", sha, "acme/demo", false),
    request(9, branch, sha, "acme/fork", false),
    request(10, branch, sha, "acme/demo", true),
  ]
  let found = merge.parse_listing("acme/demo", rows)
  assert found.error == null
  assert found.pulls.len() == 2
  assert found.pulls[0].sha == sha.lower()
  assert found.pulls[1].draft
  assert merge.parse_listing("acme/demo", {}).error == "GitHub returned an invalid pull request page"
  assert merge.parse_listing("acme/demo", [request(0, branch, sha, "acme/demo", false)]).error == "GitHub returned an invalid repomod pull request"
}

test renders_failures_and_summary {
  let pull = merge.Pull(
    number: 3,
    url: "url",
    branch: "branch",
    sha: "cccccccccccccccccccccccccccccccccccccccc",
    draft: false,
    archived: false,
  )
  let listing = merge.Listing(repository: "acme/demo", pulls: [pull], error: null)
  let failed = merge.Listing(repository: "acme/other", pulls: [], error: "boom")
  let outcome = merge.Outcome(repository: "acme/demo", pull:, state: .WouldMerge, detail: null)
  let rendered = merge.render(
    merge.Report(names: ["acme/demo", "acme/other"], listings: [listing, failed], outcomes: [outcome], dry: true),
  )
  assert rendered.code == 1
  assert rendered.stdout == "acme/demo: #3 would merge branch url\nsummary: 1 repomod pull request in 1 repository; would merge 1; skipped 0; failed 0; 1 listing failed\n"
  assert rendered.listing_stderr == "acme/other: failed: boom\n"
}

proc port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake did not start"
}

test merge_pins_head_and_skips_drafts { |ctx|
  let root = test.temp_dir(ctx, name: "merge")?
  let port_file = root / "port"
  let log = root / "log"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let address = port(port_file)?
  let result = env ({GITHUB_API_URL: f"http://127.0.0.1:{address}", GH_ENTERPRISE_TOKEN: "test-token"}) {
    merge.run_merge(["acme/demo"], false, 2)?
  }?
  assert result == 0
  let calls = log.read_text()?
  assert "GET /page2" in calls
  assert "PUT /repos/acme/demo/pulls/7/merge" in calls
  assert "cccccccccccccccccccccccccccccccccccccccc" in calls
  assert "PUT /repos/acme/demo/pulls/8/merge" not in calls
}

test dry_run_and_listing_failure_do_not_write { |ctx|
  let root = test.temp_dir(ctx, name: "dry")?
  let port_file = root / "port"
  let log = root / "log"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let address = port(port_file)?
  let result = env ({GITHUB_API_URL: f"http://127.0.0.1:{address}", GH_ENTERPRISE_TOKEN: "test-token"}) {
    merge.run_merge(["acme/demo", "acme/broken"], true, 2)?
  }?
  assert result == 1
  assert "PUT " not in log.read_text()?
  assert merge.run_merge([], false, 0) is Err(_)
  let file = root / "catalog.toml"
  file.write_atomic(
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ndemo = [\"tool\"]\nbroken = [\"app\"]\nreject = [\"app\"]\n[policy.'acme/demo']\nstanding = 'continuous'\ntier = 1\n[policy.'acme/reject']\nstanding = 'continuous'\ntier = 1\n",
  )
  let base = f"http://127.0.0.1:{address}"
  let cli = ctx.file.parent() / "cli.xsh"
  let dry = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    merge \
    --dry-run --tag tool --catalog $file
  assert dry.status.exit_code()? == 0, dry.stderr
  assert dry.stdout == "acme/demo: #7 would merge repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa https://example.invalid/7\nsummary: 2 repomod pull requests in 1 repository; would merge 1; skipped 1; failed 0\n", dry.stdout
  assert dry.stderr == "Listing repomod pull requests in 1 repository...\nListing repomod pull requests: 1/1 complete\nFound 2 repomod pull requests across 1 repository.\nacme/demo: #8 skipped: pull request is a draft https://example.invalid/8\n", dry.stderr
  assert "PUT " not in log.read_text()?

  let red = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    merge \
    --dry-run --repo acme/reject --catalog $file
  assert "would merge 0; skipped 1" in red.stdout, red.stdout + red.stderr
}

test a_lost_merge_response_is_reconciled_once { |ctx|
  let root = test.temp_dir(ctx, name: "lost")?
  let port_file = root / "port"
  let log = root / "log"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{port(port_file)?}"
  let file = root / "catalog.toml"
  file.write_atomic(
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\nlost = [\"tool\"]\n[policy.'acme/lost']\nstanding = 'continuous'\ntier = 1\n",
  )
  let cli = ctx.file.parent() / "cli.xsh"
  let first = run.capture --text --timeout=60s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    merge --catalog $file
  assert first.status.exit_code()? == 0, first.stdout + first.stderr
  assert "acme/lost: #6 merged eeeeeeeeeeee" in first.stdout, first.stdout
  let writes = log.read_text()?.split("PUT ").len()
  let again = run.capture --text --timeout=60s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    merge --catalog $file
  assert again.status.exit_code()? == 0, again.stdout + again.stderr
  assert again.stdout == "summary: no repomod pull requests in 1 repository\n", again.stdout
  assert log.read_text()?.split("PUT ").len() == writes
}

test only_a_merge_of_the_same_head_counts {
  let landed: intent.Object = {merged: true, merge_commit_sha: "dddddddddddddddddddddddddddddddddddddddd", head: {sha: head_sha}}
  assert merge.merged_commit(landed, head_sha) == "dddddddddddddddddddddddddddddddddddddddd"
  assert merge.merged_commit(landed.set("merged", false), head_sha) == null
  assert merge.merged_commit(landed.set("merge_commit_sha", null), head_sha) == null
  assert merge.merged_commit(landed, "dddddddddddddddddddddddddddddddddddddddd") == null
}

test red_head_is_skipped_without_merge { |ctx|
  let root = test.temp_dir(ctx, name: "reject")?
  let port_file = root / "port"
  let log = root / "log"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let address = port(port_file)?
  let result = env ({GITHUB_API_URL: f"http://127.0.0.1:{address}", GH_ENTERPRISE_TOKEN: "test-token"}) {
    merge.run_merge(["acme/reject"], false, 1)?
  }?
  assert result == 0
  let calls = log.read_text()?
  assert "/repos/acme/reject/commits/cccccccccccccccccccccccccccccccccccccccc/check-runs" in calls
  assert "PUT /repos/acme/reject/pulls/5/merge" not in calls
}

pure workflow_run(path: Str, number: Int, status: Str, conclusion: Str?) -> intent.Object {
  {path: path, run_number: number, status: status, conclusion: conclusion}
}

pure check(conclusion: Str) -> intent.Object { {status: "completed", conclusion: conclusion} }

pure evidence(checked: List[intent.Object], ran: List[intent.Object], expected: List[Str]) -> merge.Head {
  let pull: intent.Object = {
    state: "open",
    mergeable: true,
    rebaseable: true,
    mergeable_state: "clean",
    head: {sha: head_sha},
  }
  let statuses: intent.Object = {state: "pending", total_count: 0}
  let checks: intent.Object = {total_count: checked.len(), check_runs: checked}
  let runs: intent.Object = {total_count: ran.len(), workflow_runs: ran}
  merge.Head(pull:, statuses:, checks:, runs:, expected:)
}

test gate_separates_expected_workflows_from_optional_skips [error] {
  let passed = workflow_run(ci_path, 1, "completed", "success")
  let docs = workflow_run(".github/workflows/docs.yml", 1, "completed", "skipped")
  let green = [check("success"), check("skipped")]
  assert merge.gate_reason(evidence(green, [passed, docs], [ci_path]), head_sha)? == null

  let missing = evidence([check("success")], [docs], [ci_path])
  assert merge.gate_reason(missing, head_sha)? == ".github/workflows/ci.yml has not run on this head"
  let skipped = evidence(green, [workflow_run(ci_path, 1, "completed", "skipped"), docs], [ci_path])
  assert merge.gate_reason(skipped, head_sha)? == ".github/workflows/ci.yml concluded skipped"
  assert merge.gate_reason(evidence([check("skipped")], [docs], []), head_sha)? == "every head check was skipped"
  assert merge.gate_reason(evidence([], [], []), head_sha)? == "head has no CI checks"
}

test gate_reads_runs_that_have_no_check_runs [error] {
  let green = [check("success")]
  let queued = evidence(green, [workflow_run(ci_path, 1, "queued", null)], [])
  assert merge.gate_reason(queued, head_sha)? == ".github/workflows/ci.yml has not completed"
  let cancelled = evidence(green, [workflow_run(ci_path, 1, "completed", "cancelled")], [])
  assert merge.gate_reason(cancelled, head_sha)? == ".github/workflows/ci.yml concluded cancelled"
  let broken = evidence(green, [workflow_run(ci_path, 1, "completed", "startup_failure")], [])
  assert merge.gate_reason(broken, head_sha)? == ".github/workflows/ci.yml concluded startup_failure"
  let superseded = [
    workflow_run(ci_path, 2, "completed", "success"),
    workflow_run(ci_path, 1, "completed", "cancelled"),
  ]
  assert merge.gate_reason(evidence(green, superseded, [ci_path]), head_sha)? == null
  assert merge.gate_reason(evidence([check("failure")], [], []), head_sha)? == "head checks failed"
}

pure reported(mergeable: Bool?, rebaseable: Bool, state: Str) -> merge.Head {
  let green = evidence([check("success")], [], [])
  let pull: intent.Object = {
    state: "open",
    mergeable: mergeable,
    rebaseable: rebaseable,
    mergeable_state: state,
    head: {sha: head_sha},
  }
  merge.Head(pull:, statuses: green.statuses, checks: green.checks, runs: green.runs, expected: [])
}

test gate_rejects_a_pull_request_github_would_not_merge [error] {
  assert merge.gate_reason(reported(true, true, "clean"), head_sha)? == null
  assert merge.gate_reason(reported(false, true, "dirty"), head_sha)? == "conflicts with its base"
  assert merge.gate_reason(reported(true, false, "clean"), head_sha)? == "cannot be rebased onto its base"
  assert merge.gate_reason(reported(true, true, "blocked"), head_sha)? == "branch rules block the merge"
  assert merge.gate_reason(reported(null, true, "unknown"), head_sha)? == "GitHub has not computed mergeability; retry"
  let moved = "dddddddddddddddddddddddddddddddddddddddd"
  assert merge.gate_reason(reported(true, true, "clean"), moved)? == "head moved after listing"
}

test filtered_workflows_are_optional [error] {
  for source in [
    "on: pull_request",
    "on: [push, pull_request]",
    "on:\n  pull_request:\n",
    "on:\n  pull_request:\n    branches: [main]\n",
    "on:\n  pull_request:\n    types: [opened, synchronize]\n",
    "on:\n  pull_request:\n    paths-ignore: [docs/**, work/**]\n",
  ] {
    assert merge.runs_always(source.trim() + "\njobs:\n  test: {}\n", "main")?
  }

  for source in [
    "on: push",
    "on: [push]",
    "on:\n  push:\n",
    "on:\n  pull_request:\n    paths: [docs/**]\n",
    "on:\n  pull_request:\n    paths-ignore: [src/**, work/**]\n",
    "on:\n  pull_request:\n    branches: [release]\n",
    "on:\n  pull_request:\n    types: [labeled]\n",
  ] {
    assert ! merge.runs_always(source.trim() + "\njobs:\n  test: {}\n", "main")?
  }

  let optional = "on: pull_request\njobs:\n  macos:\n    if: contains(github.event.pull_request.labels.*.name, 'macos-ci')\n"
  assert ! merge.runs_always(optional, "main")?
  assert merge.runs_always(optional + "  linux: {}\n", "main")?
}

test no_requests_and_failure_summary {
  let empty = merge.Listing(repository: "acme/demo", pulls: [], error: null)
  let failure = merge.Listing(repository: "acme/other", pulls: [], error: "boom")
  let result = merge.render(
    merge.Report(names: ["acme/demo", "acme/other"], listings: [empty, failure], outcomes: [], dry: false),
  )
  assert result.code == 1
  assert result.stdout == "summary: no repomod pull requests in 1 repository; 1 listing failed\n"
}

test listing_rejects_invalid_metadata_and_invalid_head {
  let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let good_sha = "cccccccccccccccccccccccccccccccccccccccc"
  let bad = request(4, branch, "not-a-sha", "acme/demo", false)
  assert merge.parse_listing("acme/demo", [bad]).error == "GitHub returned an invalid repomod pull request"
  let missing: intent.Object = {number: 4, head: {ref: branch, sha: good_sha, repo: {full_name: "acme/demo"}}}
  assert merge.parse_listing("acme/demo", [missing]).error == "GitHub returned an invalid pull request page"
}

test required_policy_check_belongs_to_the_current_workflow_suite [error] {
  let path = ".github/workflows/fleet-policy.yml"
  let run_row: intent.Object = {
    path, run_number: 4, status: "completed", conclusion: "success", event: "pull_request",
    head_sha, check_suite_id: 81,
  }
  let job: intent.Object = {
    name: "fleet-policy", app: {id: 15368}, head_sha, check_suite: {id: 81},
    status: "completed", conclusion: "success",
  }
  let ok = evidence([job], [run_row], [path])
  assert merge.gate_reason(ok, head_sha, policy_required: true)? == null
  let qualified = evidence([job], [run_row.set("path", f"{path}@refs/pull/15/merge")], [path])
  assert merge.gate_reason(qualified, head_sha, policy_required: true)? == null
  let duplicate = evidence([job, job], [run_row], [path])
  assert merge.gate_reason(duplicate, head_sha, policy_required: true)? != null
  let newer = run_row.set("check_suite_id", 82).set("run_number", 5)
  let stale = evidence([job], [newer, run_row], [path])
  assert merge.gate_reason(stale, head_sha, policy_required: true)? != null
  let unrelated = workflow_run(ci_path, 1, "completed", "success")
  let missing = evidence([job], [unrelated], [ci_path])
  assert merge.gate_reason(missing, head_sha, policy_required: true)? != null
  for other in [
    job.set("check_suite", {id: 80}), job.set("app", {id: 42}), job.set("head_sha", "other"),
    job.set("name", "other"), job.set("conclusion", "skipped"),
  ] {
    let wrong = evidence([other, check("success")], [run_row], [path])
    assert merge.gate_reason(wrong, head_sha, policy_required: true)? != null
  }
  for other in [
    run_row.set("event", "push"), run_row.set("head_sha", "other"), run_row.set("check_suite_id", 0),
    run_row.set("path", ci_path),
  ] {
    let wrong = evidence([job], [other], [])
    assert merge.gate_reason(wrong, head_sha, policy_required: true)? != null
  }
}
