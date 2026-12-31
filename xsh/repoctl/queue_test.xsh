##! Repository identity, check provenance and incomplete evidence.
use fleet.github
use outcomes
use queue

type Object = Map[Str, Any]
const name = "example/project"

const server_source = r"""
  use test_support.fake_http as fake
  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let reads = context.require(Int)?
    fail "unexpected write" unless request.method == "GET"
    if request.path.ends_with("/protection") {
      return Ok(fake.Reply(context: reads + 1, response: fake.json_response(200, {})?))
    }
    if "/rules/branches/" in request.path {
      return Ok(fake.Reply(context: reads, response: fake.json_response(200, [])?))
    }
    let branch = if reads < 2 { "main" } else { "other" }
    let repo = {
      id: 7, name: "project", full_name: "example/project", owner: {login: "example", type: "Organization"},
      private: false, visibility: "public", default_branch: branch, archived: false, fork: false,
      html_url: "https://github.com/example/project",
    }
    Ok(fake.Reply(context: reads, response: fake.json_response(200, repo)?))
  }
  cli main(file: Path, ready: Int) {
    let listener = fake.listen(file)?
    net.connect("127.0.0.1", ready, timeout: 5s)?.close()
    fake.serve(listener, 0, route)?
  }
  """

pure repository() -> Object { {
  id: 7, name: "project", full_name: name, owner: {login: "example", type: "Organization"},
  private: false, visibility: "public", default_branch: "main", archived: false, fork: false,
  html_url: "https://github.com/example/project",
} }

pure ok(value: Any) -> github.Reply { github.Reply(status: 200, value:, problem: null) }

test recheck_the_target_after_protection [fs, net, process, env, time, error] { |ctx|
  let script = ctx.temp_root / "server.xsh"
  script.write(server_source)
  let port = ctx.temp_root / "port"
  let ready = net.listen("127.0.0.1", 0)?
  defer { ready.close() }
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port ${ready.port} ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  ready.accept(timeout: 10s)?.close()
  let client = github.Client(base: f"http://127.0.0.1:{port.read_text()?.trim()}", token: "test-token")
  let stable = queue.observe(client, name)?
  assert stable.branch == "main" and stable.protection_status == 200 and stable.rules_status == 200
  assert queue.observe(client, name) is Err(_)
  assert queue.observe(client, name)?.branch == "other"
}

test reject_a_changed_target_but_allow_unrelated_activity [error] {
  let repo = repository()
  queue.verify_target(repo, repo.set("open_issues_count", 10))
  for changed in [
    repo.set("default_branch", "stable"), repo.set("id", 8), repo.set("full_name", "other/project"),
    repo.set("archived", true), repo.set("fork", true), repo.set("visibility", "private"),
    repo.set("private", true), repo.set("owner", {login: "example", type: "User"}),
    repo.set("owner", {login: "other", type: "Organization"}),
  ] {
    assert queue.verify_target(repo, changed) is Err(_)
  }
}

test normalize_check_order_without_losing_app_identity [error] {
  let repo = repository()
  let a: Object = {context: "ci", integration_id: 8, app_id: 5}
  let b: Object = {context: "ci", integration_id: 4, app_id: 6}
  let c: Object = {context: "ci", integration_id: null, app_id: null}
  let base = {type: "required_status_checks", ruleset_id: 2, ruleset_source: name, ruleset_source_type: "Repository"}
  let first = {...base, parameters: {strict_required_status_checks_policy: true, required_status_checks: [a, b, c]}}
  let second = {...base, parameters: {strict_required_status_checks_policy: true, required_status_checks: [c, b, a]}}
  let protection = ok({required_status_checks: {strict: true, checks: [a, b, c]}})
  let reordered = ok({required_status_checks: {strict: true, checks: [c, b, a]}})
  let observed = queue.resolve(name, repo, ok([first]), protection)?
  assert json.encode(observed)? == json.encode(queue.resolve(name, repo, ok([second]), reordered)?)?
  assert queue.resolve(name, repo, ok([first, second]), protection) is Err(_)
}

test effective_and_classic_checks_retain_separate_app_identities [error] {
  let repo = repository()
  let inherited = {
    type: "required_status_checks", ruleset_id: 9, ruleset_source: "example", ruleset_source_type: "Organization",
    parameters: {strict_required_status_checks_policy: true,
      required_status_checks: [{context: "ci", integration_id: 42, extra: "omit"}], extra: "omit"},
    extra: "omit",
  }
  let local = {type: "merge_queue", ruleset_id: 2, ruleset_source: name, ruleset_source_type: "Repository"}
  let classic = ok({required_status_checks: {strict: false, checks: [{context: "ci", app_id: 43, extra: "omit"}], extra: "omit"}})
  let result = queue.resolve(name, repo, ok([inherited, local]), classic)?
  assert result == queue.resolve(name, repo, ok([local, inherited]), classic)?
  assert result == queue.resolve(name, repo, ok([local, {type: "deletion"}, inherited]), classic)?
  assert queue.resolve(name, repo, ok([{...local, ruleset_source_type: "unknown"}]), classic) is Err(_)
  assert queue.resolve(name, repo.set("visibility", "unknown"), ok([]), classic) is Err(_)
  assert result.eligibility == .PublicOrganization
  let encoded = json.encode(result)?
  assert "omit" not in encoded
  assert "\"app_id\":43" in encoded and "\"integration_id\":42" in encoded
  assert "\"queue\":true" in encoded
}

test queue_parameters_are_evidence_not_defaults [error] {
  let base = {type: "merge_queue", ruleset_id: 4, ruleset_source: "example", ruleset_source_type: "Organization"}
  let settings = {
    merge_method: "SQUASH", grouping_strategy: "ALLGREEN", max_entries_to_build: 3,
    min_entries_to_merge: 1, max_entries_to_merge: 5, min_entries_to_merge_wait_minutes: 0,
    check_response_timeout_minutes: 42,
  }
  let repo = repository()
  let classic = ok({})
  let result = queue.resolve(name, repo, ok([{...base, parameters: {...settings, extra: "omit"}}]), classic)?
  let encoded = json.encode(result)?
  assert "\"settings\":" + json.encode(settings)? in encoded
  assert "omit" not in encoded
  assert "\"settings\":null" in json.encode(queue.resolve(name, repo, ok([base]), classic)?)?
  for invalid in [{...settings, min_entries_to_merge: 6}, {...settings, grouping_strategy: "UNKNOWN"},
                  {...settings, check_response_timeout_minutes: 0}, {...settings, min_entries_to_merge_wait_minutes: -1}] {
    assert queue.resolve(name, repo, ok([{...base, parameters: invalid}]), classic) is Err(_)
  }
  assert queue.resolve(name, repo, ok([{...base, parameters: {merge_method: "MERGE"}}]), classic) is Err(_)
}

test missing_evidence_is_distinct_from_an_empty_rule_set [error] {
  let repo = repository()
  let denied = github.Reply(status: 403, value: null, problem: "forbidden")
  let missing = github.Reply(status: 404, value: null, problem: "unknown")
  let result = queue.resolve(name, repo, denied, missing)?
  assert result.effective == null and result.rules_status == 403
  assert result.classic == null and result.protection_status == 404
  let user = repo.set("owner", {login: "example", type: "User"})
  let personal = queue.resolve(name, user, ok([]), missing)?
  assert personal.eligibility == .Personal and personal.effective != null
  let private_repo = repo.set("private", true).set("visibility", "private")
  assert queue.resolve(name, private_repo, denied, missing)?.eligibility == .Unverified
  let partial = github.Reply(status: 200, value: [], problem: "incomplete")
  assert queue.resolve(name, repo, partial, missing) is Err(_)
  assert queue.resolve(name, repo, denied, partial) is Err(_)
  assert queue.resolve(name, repo, ok([{type: "merge_queue"}]), missing) is Err(_)
  assert queue.resolve("other/project", repo, denied, missing) is Err(_)
}
pure snapshot() -> outcomes.Snapshot {
  outcomes.Snapshot(available: true, pull: .Open, head: "head", entry: null, group: null)
}

pure queued() -> outcomes.Entry {
  outcomes.Entry(head: "head", state: .Waiting, combined: null)
}

test submission_is_once_and_ambiguous_absence_is_not_eviction [error] {
  let empty = snapshot()
  assert outcomes.classify("head", .Unattempted, empty)? == .Submit
  assert outcomes.classify("head", .Ambiguous, empty)? == .Observe
  assert outcomes.classify("head", .Accepted, empty)? == .Observe
  assert outcomes.classify("head", .Seen, empty)? == .Removed
  assert outcomes.classify("head", .Ambiguous, {...empty, entry: queued()})? == .Queued
}

test follow_entry_and_check_the_combined_sha [error] {
  let entry = queued()
  let base = snapshot()
  assert outcomes.classify("head", .Seen, {...base, entry: entry})? == .Queued
  let building: outcomes.Entry = {...entry, state: .Building, combined: "group-1"}
  assert outcomes.classify("head", .Seen, {...base, entry: building})? == .Rebuilding
  let success = outcomes.Group(sha: "group-1", checks: .Passed)
  assert outcomes.classify("head", .Seen, {...base, entry: building, group: success})? == .Queued
  let failure = outcomes.Group(sha: "group-1", checks: .ChecksFailed)
  assert outcomes.classify("head", .Seen, {...base, entry: building, group: failure})? == .Failed
  let pending: outcomes.Checks = .Pending
  assert outcomes.classify("head", .Seen, {...base, entry: building, group: {...success, checks: pending}})? == .Rebuilding
  assert outcomes.classify("head", .Seen, {...base, entry: building, group: {...failure, sha: "head"}})? == .Rebuilding
  assert outcomes.classify("head", .Seen, {...base, entry: {...building, combined: "group-2"}, group: success})? == .Rebuilding
}

test terminal_pull_state_and_missing_evidence [error] {
  let base = snapshot()
  let merged: outcomes.Pull = .PullMerged
  let closed: outcomes.Pull = .PullClosed
  assert outcomes.classify("head", .Seen, {...base, pull: merged})? == .Merged
  assert outcomes.classify("head", .Seen, {...base, pull: closed})? == .Closed
  assert outcomes.classify("head", .Seen, {...base, head: "new"})? == .Stale
  assert outcomes.classify("head", .Seen, {...base, pull: merged, head: "new"})? == .Stale
  assert outcomes.classify("head", .Seen, {...base, entry: {...queued(), head: "old"}})? == .Stale
  assert outcomes.classify("head", .Seen, {...base, available: false})? == .Unavailable
  assert outcomes.classify("", .Seen, base) is Err(_)
}
