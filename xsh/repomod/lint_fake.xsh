use fleet.intent
use test_support.fake_http as fake

proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
  let node: intent.Object = {isPrivate: false}
  let known = request.path == "/graphql"
  let body: intent.Object = if known { {data: {r0: node}} } else { {message: "not found"} }
  Ok(fake.Reply(context:, response: fake.json_response(if known { 200 } else { 404 }, body)?))
}

# The benchmark asks the same loopback fixture for a complete, deterministic status observation.
# No route changes the repository or accepts a REST write; unexpected requests fail explicitly.
proc status_route(context: Any, request: fake.Request) -> Result[fake.Reply, Error] {
  let sha = context.require(Str)?
  let released = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let repository = "laputa-systems/stuff"
  let page = {hasNextPage: false, endCursor: null}
  let query = intent.field(request.body, "query").require(Str) ?? ""
  var value: Any = {message: "unexpected status benchmark request"}
  var code = 404
  if request.method == "POST" and request.path == "/graphql" and query.starts_with("query {")
    and "repository(owner: \"laputa-systems\", name: \"stuff\")" in query {
    var node: intent.Object = {}
    if "isArchived isPrivate defaultBranchRef" in query {
      node = {isArchived: false, isPrivate: false, defaultBranchRef: {name: "main", target: {oid: sha, committedDate: "2026-01-01T00:00:00Z"}}, parent: null}
    } else if "pullRequests(states: OPEN" in query {
      node = {pullRequests: {pageInfo: page, nodes: [{number: 7, url: "https://example.invalid/pull/7", mergeable: "CONFLICTING", mergeStateStatus: "DIRTY", title: "fixture", isDraft: false}]}}
    } else if "statusCheckRollup" in query and sha in query {
      node = {object: {statusCheckRollup: {contexts: {totalCount: 1, pageInfo: page, nodes: [{__typename: "StatusContext", context: "test", state: "FAILURE", creator: {login: "fixture"}}]}}}}
    }
    if ! node.is_empty() {
      code = 200
      value = {data: {r0: node}}
    }
  } else if request.method == "GET" {
    if request.path == f"/repos/{repository}/actions/runs?per_page=100" {
      value = {workflow_runs: [{id: 1, workflow_id: 1, name: "Test", path: ".github/workflows/test.yml", head_branch: "main", run_number: 1, run_attempt: 1, created_at: "2026-01-01", status: "completed", conclusion: "failure"}]}
      code = 200
    } else if request.path == f"/repos/{repository}/releases?per_page=20" {
      value = [{tag_name: "v1.0.0", target_commitish: released, draft: false, prerelease: false}]
      code = 200
    } else if request.path == f"/repos/{repository}/compare/{released}...{sha}" {
      value = {status: "ahead", ahead_by: 12, behind_by: 0}
      code = 200
    }
  }
  Ok(fake.Reply(context:, response: fake.json_response(code, value)?))
}

cli main(port_file: Path, status_sha = "") {
  if status_sha == "" {
    fake.serve(fake.listen(port_file)?, 0, route)
  } else {
    fake.serve(fake.listen(port_file)?, status_sha, status_route)
  }
}
