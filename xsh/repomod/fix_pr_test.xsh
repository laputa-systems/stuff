##! Fix pull request review and publication against a loopback fake.

use fix_pr
use fleet.github

const branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

const server_source = r"""
use test_support.fake_http as fake

type Context = {log: Str, log_file: Path, raced: Bool}

proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
  let current = context.require(Context)?
  let method = request.method
  let target = request.path
  let body_text = request.raw_body
  let body = request.body
  let log = current.log + method + " " + target + " " + body_text + "\n"
  current.log_file.write_atomic(log)?
  var raced = current.raced
    let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let head = {ref: branch, sha: "0123456789012345678901234567890123456789", repo: {full_name: "acme/repo"}}
    let open: Map[Str, Any] = {number: 1, node_id: "node", html_url: "https://example.invalid/1", merged_at: null, auto_merge: null, state: "open", head}
    let enabled: Map[Str, Any] = {number: 2, node_id: "enabled", html_url: "https://example.invalid/2", merged_at: null, auto_merge: {}, state: "open", head}
    let exposed: Map[Str, Any] = {number: 8, node_id: "exposed", html_url: "https://example.invalid/8", merged_at: null, auto_merge: null, state: "open", head}
    let rejected: Map[Str, Any] = {number: 5, node_id: "denied", html_url: "https://example.invalid/5", merged_at: null, auto_merge: {}, state: "open", head}
    let invalid: Map[Str, Any] = {number: 6, node_id: "invalid", html_url: "https://example.invalid/6", merged_at: null, auto_merge: null, state: "open", head}
    let no_state: Map[Str, Any] = {number: 7, node_id: "none", html_url: "https://example.invalid/7", merged_at: null, auto_merge: null, head}
    let closed: Map[Str, Any] = {number: 3, node_id: "closed", html_url: "https://example.invalid/3", merged_at: null, auto_merge: null, state: "closed", head}
    let merged: Map[Str, Any] = {number: 4, node_id: "merged", html_url: "https://example.invalid/4", merged_at: "2026-01-01T00:00:00Z", auto_merge: null, state: "closed", head}
    let meta = {id: 1, name: "repo", full_name: "acme/repo", owner: {login: "acme"}, private: false, default_branch: "main", archived: false, fork: false, html_url: "https://example.invalid/repo", allow_auto_merge: true}
    var status = 200
    var value: Any = []
    if target.starts_with("/repos/acme/merged/pulls?") { value = [open, merged] } else if target.starts_with("/repos/acme/open/pulls?") { value = [closed, open] } else if target.starts_with("/repos/acme/closed/pulls?") { value = [closed] } else if target.starts_with("/repos/acme/exposed/pulls?") { value = [exposed] } else if target.starts_with("/repos/acme/nostate/pulls?") { value = [no_state] } else if target.starts_with("/repos/acme/denied/pulls?") { value = [rejected] } else if target.starts_with("/repos/acme/invalid/pulls?") { value = [invalid] } else if target.starts_with("/repos/acme/disabled/pulls?") { value = [open] } else if target.starts_with("/repos/acme/empty/pulls?") { value = [] } else if target.starts_with("/repos/acme/reuse/pulls?") { value = [enabled] } else if target.starts_with("/repos/acme/multiple/pulls?") { value = [open, enabled] } else if target.starts_with("/repos/acme/rulesbad/pulls?") { value = [open] } else if target.starts_with("/repos/acme/checked/pulls?") { value = [open] } else if target.starts_with("/repos/acme/unprotected/pulls?") { value = [open] } else if target.starts_with("/repos/acme/ruleset/pulls?") { value = [open] } else if target.starts_with("/repos/acme/race/pulls?") { value = if raced { [enabled] } else { [] } } else if target.starts_with("/repos/acme/created/pulls?") { value = [] } else if target == "/repos/acme/created/pulls" and method == "POST" { status = 201; value = open } else if target == "/repos/acme/race/pulls" and method == "POST" { status = 422; value = {message: "already exists"}; raced = true } else if target in ["/repos/acme/checked", "/repos/acme/unprotected", "/repos/acme/ruleset", "/repos/acme/invalid", "/repos/acme/exposed", "/repos/acme/rulesbad"] { value = meta } else if target == "/repos/acme/disabled" { value = {id: 1, name: "repo", full_name: "acme/repo", owner: {login: "acme"}, private: false, default_branch: "main", archived: false, fork: false, html_url: "https://example.invalid/repo", allow_auto_merge: false} } else if target == "/repos/acme/exposed/branches/main/protection" { value = {required_status_checks: {contexts: ["CI"], checks: []}} } else if target == "/repos/acme/invalid/branches/main/protection" { value = {required_status_checks: {contexts: ["CI"], checks: []}} } else if target == "/repos/acme/checked/branches/main/protection" { value = {required_status_checks: {contexts: ["CI"], checks: []}} } else if target == "/repos/acme/unprotected/branches/main/protection" { value = {} } else if target == "/repos/acme/rulesbad/branches/main/protection" { status = 404; value = {message: "not protected"} } else if target == "/repos/acme/ruleset/branches/main/protection" { status = 404; value = {message: "not protected"} } else if target == "/repos/acme/unprotected/rules/branches/main?per_page=100" { value = [] } else if target == "/repos/acme/rulesbad/rules/branches/main?per_page=100" { value = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "CI"}], strict_required_status_checks_policy: false}, ruleset_source: 7}] } else if target == "/repos/acme/ruleset/rules/branches/main?per_page=100" { value = [{type: "required_status_checks", parameters: {required_status_checks: [{context: "CI"}], strict_required_status_checks_policy: false}}] } else if target == "/graphql" {
      let query = (body.get("query") ?? null).require(Str) ?? ""
      let variables = (body.get("variables") ?? null).require(Map[Str, Any]) ?? {}
      let id = (variables.get("pullRequestId") ?? null).require(Str) ?? ""
      if id == "exposed" { value = {data: {}, errors: [{message: "https://user:secret@example.invalid/ test-token"}]} } else if id == "denied" { value = {data: {}, errors: [{message: "not allowed"}]} } else if id == "invalid" { value = {data: {}} } else if "disablePullRequestAutoMerge" in query { value = {data: {disablePullRequestAutoMerge: {pullRequest: {url: "https://example.invalid/2"}}}} } else { value = {data: {enablePullRequestAutoMerge: {pullRequest: {url: "https://example.invalid/1", autoMergeRequest: {enabledAt: "2026-01-01T00:00:00Z"}}}}} }
    }
  let next = Context(log:, log_file: current.log_file, raced:)
  Ok(fake.Reply(context: next, response: fake.json_response(status, value)?))
}

cli main(port_file: Path, log_file: Path) {
  let listener = fake.listen(port_file)?
  fake.serve(listener, Context(log: "", log_file:, raced: false), route)?
}
"""

test review_and_publication_safeguards [fs, net, process, env, time, error] { |ctx|
  let script = ctx.temp_root / "server.xsh"
  let modules = ctx.core_dir
  let port_file = ctx.temp_root / "port"
  let log = ctx.temp_root / "log"
  script.write_atomic(server_source)
  let server = spawn run XSH_MODULE_PATH=$modules ${ctx.xsh_bin} $script $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  for _ in range(500) {
    break when port_file.exists()
    time.sleep(20ms)
  }

  let connection = github.Client(base: f"http://127.0.0.1:{port_file.read_text()?.trim()}", token: "test-token")
  assert fix_pr.fix_branch_review("acme/merged", branch, connection)? == fix_pr.Review(state: "merged", url: null)
  assert fix_pr.fix_branch_review("acme/open", branch, connection)? == fix_pr.Review(
    state: "open",
    url: "https://example.invalid/1",
  )
  assert fix_pr.fix_branch_review("acme/closed", branch, connection)? == fix_pr.Review(
    state: "closed",
    url: "https://example.invalid/3",
  )
  assert fix_pr.fix_branch_review("acme/empty", branch, connection)? == fix_pr.Review(state: "unpublished", url: null)
  assert fix_pr.fix_branch_review("acme/empty", "untrusted", connection) is Err(_)
  assert fix_pr.fix_branch_review("acme/empty", branch + "\n", connection) is Err(_)
  assert "POST " not in log.read_text()?
  let reused = fix_pr.ensure_fix_pull_request("acme/reuse", branch, "main", true, connection)?
  assert reused.auto_merge.state == "enabled"
  assert "POST /graphql" not in log.read_text()?
  let encoded = fix_pr.ensure_fix_pull_request("acme/reuse", branch, "release/rc 1", true, connection)?
  assert encoded.auto_merge.state == "enabled"
  assert "base=release%2Frc+1" in log.read_text()?
  let held = fix_pr.ensure_fix_pull_request("acme/reuse", branch, "main", false, connection)?
  assert held.auto_merge.state == "held" and held.auto_merge.disabled_existing
  let created = fix_pr.ensure_fix_pull_request("acme/created", branch, "main", false, connection)?
  assert created.url == "https://example.invalid/1" and created.auto_merge.state == "held" and ! created.auto_merge.disabled_existing
  assert fix_pr.ensure_fix_pull_request("acme/multiple", branch, "main", true, connection) is Err(_)
  let raced = fix_pr.ensure_fix_pull_request("acme/race", branch, "main", true, connection)?
  assert raced.url == "https://example.invalid/2" and raced.auto_merge.state == "enabled"
  let checked = fix_pr.ensure_fix_pull_request("acme/checked", branch, "main", true, connection)?
  assert checked.auto_merge.state == "enabled"
  let before_unprotected = log.read_text()?.split("enablePullRequestAutoMerge").len()
  let unprotected = fix_pr.ensure_fix_pull_request("acme/unprotected", branch, "main", true, connection)?
  assert unprotected.auto_merge.state == "skipped" and unprotected.auto_merge.reason == "the default branch has no required status checks"
  assert log.read_text()?.split("enablePullRequestAutoMerge").len() == before_unprotected
  let ruleset = fix_pr.ensure_fix_pull_request("acme/ruleset", branch, "main", true, connection)?
  assert ruleset.auto_merge.state == "enabled"
  assert fix_pr.fix_branch_review("acme/nostate", branch, connection) is Err(_)
  let denied = fix_pr.ensure_fix_pull_request("acme/denied", branch, "main", false, connection)?
  assert denied.auto_merge.state == "failed" and denied.auto_merge.reason == "GitHub refused to disable the existing auto-merge request"
  let before_disabled = log.read_text()?.split("enablePullRequestAutoMerge").len()
  let disabled = fix_pr.ensure_fix_pull_request("acme/disabled", branch, "main", true, connection)?
  assert disabled.auto_merge.state == "skipped" and disabled.auto_merge.reason == "repository setting is disabled"
  assert log.read_text()?.split("enablePullRequestAutoMerge").len() == before_disabled
  let invalid = fix_pr.ensure_fix_pull_request("acme/invalid", branch, "main", true, connection)?
  assert invalid.auto_merge.state == "failed" and invalid.auto_merge.reason == "GitHub returned an invalid auto-merge response"
  let unsafe_rules = fix_pr.ensure_fix_pull_request("acme/rulesbad", branch, "main", true, connection)?
  assert unsafe_rules.auto_merge.state == "skipped"
  assert (unsafe_rules.auto_merge.reason ?? "").starts_with("cannot verify required status checks:")
  let exposed = fix_pr.ensure_fix_pull_request("acme/exposed", branch, "main", true, connection)?
  assert exposed.auto_merge.state == "failed"
  assert exposed.auto_merge.reason == "https://[redacted]@example.invalid/ [redacted]"
  let requests = log.read_text()?
  assert "head=acme%3Arepomod%2Ffix%2F" in requests
  assert "chore(repomod): apply automatic fixes" in requests
  assert "Each successful fixer has its own commit" in requests
  assert "disablePullRequestAutoMerge" in requests
  assert "enablePullRequestAutoMerge" in requests and "mergeMethod: REBASE" in requests
}
