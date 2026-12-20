##! Merge policy and GitHub behavior against a local fake.

use fleet.intent
use merge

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
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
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
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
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
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ndemo = [\"tool\"]\nbroken = [\"app\"]\n",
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
}

test red_head_is_skipped_without_merge { |ctx|
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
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

  assert merge.gate_reason("SUCCESS") == null
  assert merge.gate_reason("PENDING") == "head checks are not complete"
  assert merge.gate_reason("FAILURE") == "head checks failed"
  assert merge.gate_reason(null) == "head has no CI checks"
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
