##! Inspect and publish repomod fix pull requests with auto-merge safeguards.

use fleet.github
use fleet.intent

const branch_pattern = rx"\Arepomod/fix/[0-9a-f]{32}\z"
const hex = "0123456789ABCDEF"
const enable_query = "mutation($pullRequestId: ID!) { enablePullRequestAutoMerge(input: { pullRequestId: $pullRequestId, mergeMethod: REBASE }) { pullRequest { url autoMergeRequest { enabledAt } } } }"
const disable_query = "mutation($pullRequestId: ID!) { disablePullRequestAutoMerge(input: { pullRequestId: $pullRequestId }) { pullRequest { url } } }"

## Review status for one fix branch.
export type Review = {state: Str, url: Str?}

## Auto-merge outcome; failed and skipped outcomes carry a reason.
export type AutoMerge = {state: Str, reason: Str?, disabled_existing: Bool}

## Published pull request and its auto-merge outcome.
export type FixPullRequest = {url: Str, auto_merge: AutoMerge}

type Pull = {url: Str, node_id: Str, head: Str, state: Str?, merged: Bool, auto_merge: Bool}

type Graph = {data: intent.Object, errors: List[Str]}

pure encode(value: Str, plus: Bool) -> Str {
  let data = bytes.from_text(value)
  var result = ""
  for index in range(data.len()) {
    let byte = data.byte_at(index) ?? 0
    if (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or (byte >= 48 and byte <= 57) or byte in [
      45,
      46,
      95,
      126,
    ] {
      result += data[index..index + 1].utf8() ?? ""
    } else if byte == 32 and plus {
      result += "+"
    } else {
      result += "%" + hex[byte / 16..byte / 16 + 1] + hex[byte % 16..byte % 16 + 1]
    }
  }

  result
}

pure redact(connection: github.Client, message: Str) -> Str {
  let safe = if connection.token == "" { message } else { message.replace(connection.token, with: "[redacted]") }
  rx"(https?://)[^/@\s]+@".replace(safe, with: r"${1}[redacted]@")
}

pure repo_path(repository: Str) -> Result[Str, Error] {
  let parts = repository.split("/")
  fail "repository is not owner/name" unless parts.len() == 2 and parts[0] != "" and parts[1] != ""
  Ok("repos/" + encode(parts[0], false) + "/" + encode(parts[1], false))
}

pure pull(raw: Any) -> Result[Pull, Error] {
  guard let item = raw.require(intent.Object) else { fail "GitHub returned invalid pull request data" }
  let number = intent.field(item, "number")
  let node_id = intent.field(item, "node_id").require(Str) ?? { |_|
    fail "GitHub returned invalid pull request data: node_id"
  }
  let url = intent.field(item, "html_url").require(Str) ?? { |_|
    fail "GitHub returned invalid pull request data: html_url"
  }
  guard let head = intent.field(item, "head").require(intent.Object) else {
    fail "GitHub returned invalid pull request data: head"
  }
  let ref = intent.field(head, "ref").require(Str) ?? { |_| fail "GitHub returned invalid pull request data: head.ref" }
  fail "GitHub returned invalid pull request data: number" unless number is Int
  fail "GitHub returned invalid pull request data: head.sha" unless intent.field(head, "sha") is Str
  fail "GitHub returned invalid pull request data: head.repo" unless "repo" in head
  let head_repo = intent.field(head, "repo")
  if head_repo != null {
    guard let details = head_repo.require(intent.Object) else {
      fail "GitHub returned invalid pull request data: head.repo"
    }
    fail "GitHub returned invalid pull request data: head.repo.full_name" unless intent.field(details, "full_name") is Str
    if "archived" in details {
      fail "GitHub returned invalid pull request data: head.repo.archived" unless intent.field(details, "archived") is Bool
    }
  }

  fail "GitHub returned invalid pull request data: merged_at" unless "merged_at" in item and (intent.field(
    item,
    "merged_at",
  ) == null or intent.field(item, "merged_at") is Str)
  fail "GitHub returned invalid pull request data: auto_merge" unless "auto_merge" in item and (intent.field(
    item,
    "auto_merge",
  ) == null or intent.field(item, "auto_merge") is intent.Object)
  if "draft" in item {
    fail "GitHub returned invalid pull request data: draft" unless intent.field(item, "draft") is Bool
  }

  var state = null
  if "state" in item {
    let found = intent.field(item, "state").require(Str) ?? ""
    fail "GitHub returned invalid pull request data: state" unless found in ["open", "closed"]
    state = found
  }

  Ok(
    Pull(
      url:,
      node_id:,
      head: ref,
      state:,
      merged: intent.field(item, "merged_at") != null,
      auto_merge: intent.field(item, "auto_merge") != null,
    ),
  )
}

proc read_pulls(connection: github.Client, route: Str) -> Result[List[Pull], Error] {
  let reply = github.exchange(connection, [github.Call(path: route, query: null)])?[0]
  if let problem = reply.error { fail redact(connection, problem) }
  guard let rows = reply.value.require(List[Any]) else {
    fail "GitHub returned an invalid pull request list: expected a list"
  }
  var result: List[Pull] = [pull(item)? for item in rows]
  Ok(result)
}

## Determine whether a valid fix branch was merged, is open, closed or unpublished.
export proc fix_branch_review(repository: Str, branch: Str, connection: github.Client) -> Result[Review, Error] {
  fail "fix branch name is invalid" unless branch_pattern.matches(branch)
  let endpoint = repo_path(repository)?
  let owner = repository.split("/")[0]
  let head = encode(owner + ":" + branch, true)
  let route = f"{endpoint}/pulls?state=all&head={head}&per_page=100"
  let rows = [item for item in read_pulls(connection, route)? if item.head == branch]
  for item in rows { return Ok(Review(state: "merged", url: null)) when item.merged }
  for item in rows { fail "GitHub returned a pull request without a state" when item.state == null }
  for item in rows { return Ok(Review(state: "open", url: item.url)) when item.state == "open" }
  return Ok(Review(state: "closed", url: rows[0].url)) unless rows.is_empty()
  Ok(Review(state: "unpublished", url: null))
}

pure outcome(state: Str, reason: Str? = null, disabled_existing = false) -> AutoMerge {
  AutoMerge(state:, reason:, disabled_existing:)
}

proc get_object(connection: github.Client, route: Str) -> Result[intent.Object, Error] {
  let reply = github.exchange(connection, [github.Call(path: route, query: null)])?[0]
  if let problem = reply.error { fail redact(connection, problem) }
  guard let value = reply.value.require(intent.Object) else { fail "GitHub returned an invalid object" }
  Ok(value)
}

pure validate_repository(data: intent.Object) -> Result[Bool, Error] {
  for key in ["id"] { fail f"GitHub returned an invalid repository.{key}" unless intent.field(data, key) is Int }
  for key in ["name", "full_name", "default_branch", "html_url"] {
    fail f"GitHub returned an invalid repository.{key}" unless intent.field(data, key) is Str
  }

  for key in ["private", "archived", "fork"] {
    fail f"GitHub returned an invalid repository.{key}" unless intent.field(data, key) is Bool
  }

  guard let owner = intent.field(data, "owner").require(intent.Object) else {
    fail "GitHub returned an invalid repository.owner"
  }
  fail "GitHub returned an invalid repository.owner.login" unless intent.field(owner, "login") is Str
  if "visibility" in data {
    fail "GitHub returned an invalid repository.visibility" unless intent.field(data, "visibility") is Str
  }

  if "allow_auto_merge" in data {
    fail "GitHub returned an invalid repository.allow_auto_merge" unless intent.field(data, "allow_auto_merge") is Bool
  }

  Ok(intent.field(data, "allow_auto_merge") is true)
}

pure protection_checks(protection: intent.Object) -> Result[Bool, Error] {
  return Ok(false) when "required_status_checks" not in protection
  guard let checks = intent.field(protection, "required_status_checks").require(intent.Object) else {
    fail "invalid branch protection required_status_checks"
  }
  guard let contexts = intent.field(checks, "contexts").require(List[Any]) else {
    fail "invalid branch protection contexts"
  }
  guard let rules = intent.field(checks, "checks").require(List[Any]) else { fail "invalid branch protection checks" }
  fail "invalid branch protection contexts" unless [item for item in contexts if ! (item is Str)].is_empty()
  if "enforcement_level" in checks {
    fail "invalid branch protection enforcement level" unless intent.field(checks, "enforcement_level") is Str
  }

  for item in rules {
    guard let row = item.require(intent.Object) else { fail "invalid branch protection check" }
    fail "invalid branch protection check" unless intent.field(row, "context") is Str and "app_id" in row and (intent.field(
      row,
      "app_id",
    ) == null or intent.field(row, "app_id") is Int)
  }

  Ok(! [item for item in contexts if item != ""].is_empty() or ! rules.is_empty())
}

pure rule_checks(raw: List[Any]) -> Result[Bool, Error] {
  var required = false
  for item in raw {
    guard let row = item.require(intent.Object) else { fail "invalid branch rules" }
    guard let kind = intent.field(row, "type").require(Str) else { fail "invalid branch rule type" }
    if "ruleset_id" in row { fail "invalid branch rule id" unless intent.field(row, "ruleset_id") is Int }
    continue unless kind == "required_status_checks"
    for key in ["ruleset_source_type", "ruleset_source"] {
      if key in row { fail "invalid required status checks rule source" unless intent.field(row, key) is Str }
    }

    guard let parameters = intent.field(row, "parameters").require(intent.Object) else {
      fail "invalid required status checks rule parameters"
    }
    fail "invalid required status checks policy" unless intent.field(parameters, "strict_required_status_checks_policy") is Bool
    guard let checks = intent.field(parameters, "required_status_checks").require(List[Any]) else {
      fail "invalid required status checks"
    }
    for check_item in checks {
      guard let check = check_item.require(intent.Object) else { fail "invalid required status check" }
      fail "invalid required status check context" unless intent.field(check, "context") is Str
      if "integration_id" in check {
        fail "invalid required status check integration" unless intent.field(check, "integration_id") == null or intent.field(
          check,
          "integration_id",
        ) is Int
      }
    }

    if ! checks.is_empty() { required = true }
  }

  Ok(required)
}

type CheckStatus = {required: Bool, reason: Str?}

proc required_checks(connection: github.Client, endpoint: Str, base_branch: Str) -> CheckStatus {
  let quoted = encode(base_branch, false)
  let protection = get_object(connection, f"{endpoint}/branches/{quoted}/protection")
  var protection_error = null
  match protection {
    Ok(data) => {
      match protection_checks(data) {
        Ok(yes) => return CheckStatus(true, null) when yes
        Err(problem) => protection_error = problem.message
      }
    }
    Err(problem) => protection_error = problem.message
  }

  let route = f"{endpoint}/rules/branches/{quoted}?per_page=100"
  let rules = github.read_list(connection, route, "branch rules")
  match rules {
    Ok(rows) => {
      match rule_checks(rows) {
        Ok(yes) => return CheckStatus(true, null) when yes
        Err(problem) => {
          let problem_text = redact(connection, problem.message)
          let details = if protection_error == null { problem_text } else { protection_error + "; " + problem_text }
          return CheckStatus(false, f"cannot verify required status checks: {details}")
        }
      }
    }
    Err(problem) => {
      let problem_text = redact(connection, problem.message)
      let details = if protection_error == null { problem_text } else { protection_error + "; " + problem_text }
      return CheckStatus(false, f"cannot verify required status checks: {details}")
    }
  }

  CheckStatus(false, "the default branch has no required status checks")
}

proc graphql(connection: github.Client, query: Str, node_id: Str) -> Result[Graph, Error] {
  let variables: intent.Object = {pullRequestId: node_id}
  let body: intent.Object = {query, variables}
  let reply = github.send(connection, "POST", "graphql", body)?
  if let problem = reply.problem { fail redact(connection, problem) }
  guard let document = reply.value.require(intent.Object) else { fail "GitHub returned an invalid GraphQL response" }
  var errors = []
  let raw_errors = intent.field(document, "errors")
  if raw_errors != null {
    guard let rows = raw_errors.require(List[Any]) else { fail "GitHub returned invalid GraphQL errors" }
    for item in rows {
      guard let error_row = item.require(intent.Object) else { fail "GitHub returned invalid GraphQL error" }
      guard let message = intent.field(error_row, "message").require(Str) else {
        fail "GitHub returned invalid GraphQL error message"
      }
      errors += [redact(connection, message)]
    }
  }

  guard let data = intent.field(document, "data").require(intent.Object) else {
    let reason = if errors.is_empty() { "GraphQL returned no data" } else { errors.join("; ") }
    fail f"GitHub GraphQL: {reason}"
  }
  Ok(Graph(data:, errors:))
}

pure enable_response(data: intent.Object) -> Bool {
  let payload = intent.field(data, "enablePullRequestAutoMerge").require(intent.Object) ?? {}
  let pr = intent.field(payload, "pullRequest").require(intent.Object) ?? {}
  intent.field(pr, "url") is Str
}

proc auto_merge_outcome(
  connection: github.Client,
  endpoint: Str,
  node_id: Str,
  base_branch: Str,
  already_enabled: Bool,
  auto_merge: Bool,
) -> AutoMerge {
  guard auto_merge else {
    return outcome("held") unless already_enabled
    match graphql(connection, disable_query, node_id) {
      Err(problem) => return outcome("failed", f"cannot disable the existing auto-merge request: {problem.message}")
      Ok(result) => {
        guard result.errors.is_empty() else {
          return outcome("failed", "GitHub refused to disable the existing auto-merge request")
        }
        return outcome("held", disabled_existing: true)
      }
    }
  }
  return outcome("enabled") when already_enabled
  let metadata = get_object(connection, endpoint)
  guard let repository = metadata else { |problem| return outcome("failed", problem.message) }
  let setting = validate_repository(repository)
  guard let enabled = setting else { |problem| return outcome("failed", problem.message) }
  return outcome("skipped", "repository setting is disabled") unless enabled
  let checks = required_checks(connection, endpoint, base_branch)
  return outcome("skipped", checks.reason ?? "required status checks could not be confirmed") unless checks.required
  match graphql(connection, enable_query, node_id) {
    Err(problem) => outcome("failed", problem.message)
    Ok(result) => {
      return outcome("failed", result.errors[0]) unless result.errors.is_empty()
      return outcome("failed", "GitHub returned an invalid auto-merge response") unless enable_response(result.data)
      outcome("enabled")
    }
  }
}

proc existing_pull(connection: github.Client, endpoint: Str, head: Str, base_branch: Str) -> Result[Pull?, Error] {
  let encoded_head = encode(head, true)
  let encoded_base = encode(base_branch, true)
  let rows = read_pulls(connection, f"{endpoint}/pulls?state=open&head={encoded_head}&base={encoded_base}&per_page=100")?
  fail "GitHub returned multiple open pull requests for one fix branch" when rows.len() > 1
  if rows.is_empty() { Ok(null) } else { Ok(rows[0]) }
}

pure make_result(existing: Pull, merge: AutoMerge) -> FixPullRequest { FixPullRequest(existing.url, merge) }

## Reuse or create the fix pull request, then apply the requested auto-merge policy.
export proc ensure_fix_pull_request(
  repository: Str,
  branch: Str,
  base_branch: Str,
  auto_merge: Bool,
  connection: github.Client,
) -> Result[FixPullRequest, Error] {
  fail "fix branch name is invalid" unless branch_pattern.matches(branch)
  let endpoint = repo_path(repository)?
  let head = repository.split("/")[0] + ":" + branch
  let existing = existing_pull(connection, endpoint, head, base_branch)?
  if existing != null {
    let merge = auto_merge_outcome(connection, endpoint, existing.node_id, base_branch, existing.auto_merge, auto_merge)
    return Ok(make_result(existing, merge))
  }

  let payload: intent.Object = {
    title: "chore(repomod): apply automatic fixes",
    head,
    base: base_branch,
    body: "repomod applied automatic fixes on this branch. Each successful fixer has its own commit. Review the changes before merging.",
  }
  let reply = github.send(connection, "POST", endpoint + "/pulls", payload)?
  if reply.status < 200 or reply.status >= 300 {
    let raced = existing_pull(connection, endpoint, head, base_branch)?
    if raced != null {
      let merge = auto_merge_outcome(connection, endpoint, raced.node_id, base_branch, raced.auto_merge, auto_merge)
      return Ok(make_result(raced, merge))
    }

    fail redact(connection, reply.problem ?? "GitHub pull request creation failed")
  }

  if let problem = reply.problem { fail redact(connection, problem) }
  let created = pull(reply.value)?
  let merge = auto_merge_outcome(connection, endpoint, created.node_id, base_branch, false, auto_merge)
  Ok(make_result(created, merge))
}
