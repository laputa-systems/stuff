##! GitHub API access: metadata observations (GraphQL first, REST when GraphQL does not answer)
##! and single REST reads and writes.

use intent

const metadata_fields = "isArchived isPrivate defaultBranchRef {name target {... on Commit {oid committedDate}}} parent {nameWithOwner defaultBranchRef {name target {... on Commit {oid}}}}"
const pr_fields = "pullRequests(states: OPEN, first: 20, orderBy: {field: CREATED_AT, direction: ASC}) {pageInfo {hasNextPage endCursor} nodes {number url mergeable mergeStateStatus title isDraft}}"
const batch_size = 20
const pull_limit = 20
const page_limit = 100

## API origin and bearer credential using the Python transport's environment precedence.
export type Client = {base: Str, token: Str}

## Read the GitHub API settings without starting a process or contacting GitHub.
export proc client() [env] -> Client {
  let token = e"GH_TOKEN" ?? ""
  let auth = if token == "" { e"GITHUB_TOKEN" ?? "" } else { token }
  let configured = e"GITHUB_API_URL" ?? ""
  var base = if configured == "" { "https://api.github.com" } else { configured }
  while base.ends_with("/") {
    base = base[..base.count_chars() - 1]
  }

  {base, token: auth}
}

type Header = {name: Str, value: Str}

pure headers(token: Str) -> List[Header] {
  [
    {name: "Accept", value: "application/vnd.github+json"},
  ] + (if token == "" { [] } else { [{name: "Authorization", value: "Bearer " + token}] })
}

pure unavailable(name: Str, problem: Str) -> intent.Object {
  {
    repository: name,
    default_branch: null,
    sha: null,
    archived: null,
    error: problem,
    parent: null,
    parent_branch: null,
    parent_sha: null,
    private: null,
    committed_at: null,
  }
}

pure oid(target: intent.Object) -> Result[Str?] {
  let valid = rx"^[0-9a-fA-F]{40}$"
  let raw = intent.field(target, "oid").require(Str) ?? ""
  Ok(if valid.matches(raw) { raw } else { null })
}

pure table(raw: intent.Object, key: Str) -> intent.Object {
  intent.field(raw, key).require(intent.Object) ?? {}
}

pure repository(name: Str, raw: intent.Object, failure: Str?) -> Result[intent.Object] {
  let branch = table(raw, "defaultBranchRef")
  let target = table(branch, "target")
  let parent = table(raw, "parent")
  let parent_branch = table(parent, "defaultBranchRef")
  let parent_ref = table(parent_branch, "target")
  let problem = if branch.is_empty() { "GitHub did not report a default branch" } else { failure }
  Ok({
    repository: name,
    default_branch: intent.field(branch, "name"),
    sha: oid(target)?,
    archived: intent.field(raw, "isArchived"),
    error: problem,
    parent: if parent_branch.is_empty() { null } else { intent.field(parent, "nameWithOwner") },
    parent_branch: intent.field(parent_branch, "name"),
    parent_sha: oid(parent_ref)?,
    private: intent.field(raw, "isPrivate"),
    committed_at: intent.field(target, "committedDate"),
  })
}

pure query(names: List[Str], fields: Str) -> Result[Str] {
  var clauses = []
  for index, name in names {
    let parts = name.split("/")
    let owner = codec.encode("json", parts[0])?
    let repo = codec.encode("json", parts[1])?
    clauses = [@clauses, f"r{index}: repository(owner: {owner}, name: {repo}) " + "{" + fields + "}"]
  }

  codec.encode("json", {query: "query {" + clauses.join(" ") + "}"})
}

## One repository's GraphQL-shaped data and the problems observed while reading it.
export type Observation = {data: intent.Object, errors: List[Str]}

pure parse(names: List[Str], body: Bytes, token: Str) -> Result[Map[Str, Observation]] {
  let response = codec.decode("json", body as Str)?.require(intent.Object)?
  let data = table(response, "data")
  let no_errors: List[intent.Object] = []
  let errors = (response.get("errors") ?? no_errors).require(List[intent.Object])?
  var aliases = []
  for index, _ in names {
    aliases = [@aliases, f"r{index}"]
  }

  var rows: Map[Str, Observation] = {}
  for index, name in names {
    let alias = f"r{index}"
    var messages = []
    for row in errors {
      let entry_path = intent.field(row, "path").require(List[Any]) ?? []
      let root = if entry_path.is_empty() { "" } else { entry_path[0].require(Str) ?? "" }
      if root == alias or ! (root in aliases) {
        if let Ok(message) = intent.field(row, "message").require(Str) {
          let clean = rx"(https?://)[^/@\s]+@".replace(message, with: r"""${1}[redacted]@""")
          let redacted = if token == "" { clean } else { clean.replace(token, with: "[redacted]") }
          if ! (redacted in messages) {
            messages = [@messages, redacted]
          }
        }
      }
    }

    let observation: Observation = Observation(table(data, alias), messages)
    rows = rows.set(name, observation)
  }

  Ok(rows)
}

type Answer = {rows: Map[Str, Observation], unanswered: List[Str]}

proc graphql(names: List[Str], connection: Client, fields: Str) -> Result[Answer] {
  return Ok({rows: {}, unanswered: []}) when names.is_empty()
  let request_headers = [
    {name: "Content-Type", value: "application/json"},
  ] + headers(connection.token)
  var batches = []
  var start = 0
  while start < names.len() {
    let end = if start + batch_size < names.len() { start + batch_size } else { names.len() }
    batches = [@batches, names[start..end]]
    start = end
  }

  let requests = [
    {
      method: "POST",
      url: connection.base + "/graphql",
      headers: request_headers,
      body_text: query(batch, fields)?,
      timeout: 8s,
      max_body_bytes: 1048576,
      redirects: 0,
    }
    for batch in batches
  ]
  let replies = net.request_many({requests, concurrency: 8})?
  var rows: Map[Str, Observation] = {}
  var unanswered = []
  for index, batch in batches {
    let reply = replies[index]
    var error = "GitHub GraphQL request failed"
    if let Ok(http) = reply {
      if http.status == 200 {
        if let Ok(observed) = parse(batch, http.body, connection.token) {
          for row in observed {
            rows = rows.set(row.key, row.value)
          }

          continue
        }

        error = "GitHub GraphQL response was invalid"
      } else {
        error = f"GitHub HTTP {http.status}"
      }
    }

    for name in batch {
      let observation: Observation = {data: {}, errors: [error]}
      rows = rows.set(name, observation)
    }

    unanswered = unanswered + batch
  }

  Ok({rows, unanswered})
}

## One REST reply: its HTTP status and decoded JSON, or the problem that prevented reading it.
export type Reply = {status: Int, value: Any, problem: Str?}

## Read REST routes concurrently, reporting each route's status and problem in request order.
export proc fetch(connection: Client, routes: List[Str]) [net, error] -> Result[List[Reply], Error] {
  return Ok([]) when routes.is_empty()
  let request_headers = headers(connection.token)
  let requests = [
    {
      method: "GET",
      url: connection.base + "/" + route,
      headers: request_headers,
      timeout: 8s,
      max_body_bytes: 1048576,
      redirects: 0,
    }
    for route in routes
  ]
  let replies = net.request_many({requests, concurrency: 8})?
  var rows: List[Reply] = []
  for reply in replies {
    var row: Reply = Reply(status: 0, value: null, problem: "GitHub REST request failed")
    if let Ok(http) = reply {
      row = {status: http.status, value: null, problem: f"GitHub HTTP {http.status}"}
      if http.status == 200 {
        row = {status: 200, value: null, problem: "GitHub REST response was invalid"}
        if let Ok(text) = http.body.utf8() {
          if let Ok(value) = codec.decode("json", text) {
            row = {status: 200, value, problem: null}
          }
        }
      }
    }

    rows = [@rows, row]
  }

  Ok(rows)
}

type Listed = {rows: List[Any], next: Str?}

pure next_link(value: Str) -> Str? {
  let form = rx"""<([^<>]+)>;\s*rel="next"[^,]*"""
  if form.matches(value) { form.captures(value)[1] } else { null }
}

# The next page is followed only on the API origin, so the credential goes nowhere else.
pure listed(connection: Client, status: Int, fields: List[Header], body: Bytes) -> Result[Listed] {
  fail f"GitHub HTTP {status}" unless status == 200
  let rows: List[Any] = codec.decode("json", body as Str)?.require()?
  var next = null
  for header in fields {
    if header.name.lower() == "link" {
      next = next_link(header.value)
    }
  }

  fail "GitHub linked a page outside its API" when next != null and ! next.starts_with(connection.base + "/")
  Ok({rows, next})
}

## Read REST list routes, following every `Link: rel="next"` page. First pages are read
## concurrently; each reply's value is the whole list, in request order.
export proc fetch_pages(connection: Client, routes: List[Str]) [net, error] -> Result[List[Reply], Error] {
  return Ok([]) when routes.is_empty()
  let request_headers = headers(connection.token)
  let requests = [
    {
      method: "GET",
      url: connection.base + "/" + route,
      headers: request_headers,
      timeout: 8s,
      max_body_bytes: 10485760,
      redirects: 0,
    }
    for route in routes
  ]
  let firsts = net.request_many({requests, concurrency: 8})?
  var replies: List[Reply] = []
  for first in firsts {
    var reply = first
    var rows: List[Any] = []
    var row: Reply = Reply(status: 0, value: null, problem: "GitHub listed more pages than this reads")
    for _ in range(page_limit) {
      guard let http = reply else {
        row = {status: 0, value: null, problem: "GitHub REST request failed"}
        break
      }
      let read = listed(connection, http.status, http.headers, http.body)
      guard let page = read else { |problem|
        row = {status: http.status, value: null, problem: problem.message}
        break
      }
      rows = rows + page.rows
      if page.next == null {
        row = {status: 200, value: rows, problem: null}
        break
      }

      reply = net.request({
        method: "GET",
        url: page.next,
        headers: request_headers,
        timeout: 8s,
        max_body_bytes: 10485760,
        redirects: 0,
      })
    }

    replies = [@replies, row]
  }

  Ok(replies)
}

## Send one GraphQL mutation. Null means GitHub applied it; otherwise the reason it did not.
export proc mutate(connection: Client, query: Str, variables: intent.Object) [net, error] -> Result[Str?, Error] {
  let body: intent.Object = {query, variables}
  let reply = send(connection, "POST", "graphql", body)?
  return Ok(reply.problem) when reply.problem != null

  let document: intent.Object = reply.value.require()?
  return Ok(null) when "errors" not in document

  let errors: List[intent.Object] = intent.field(document, "errors").require()?
  let messages = [intent.field(row, "message").require(Str) ?? "unknown error" for row in errors]
  let text = messages.join("; ")
  let redacted = if connection.token == "" { text } else { text.replace(connection.token, with: "[redacted]") }
  Ok(f"GitHub GraphQL: {redacted}")
}

pure refusal(connection: Client, status: Int, body: Bytes) -> Str {
  let empty: intent.Object = {}
  let document = codec.decode("json", body.utf8() ?? "") ?? empty
  let message = intent.field(document.require(intent.Object) ?? empty, "message").require(Str) ?? ""
  return f"GitHub HTTP {status}" when message == ""

  let redacted = if connection.token == "" { message } else { message.replace(connection.token, with: "[redacted]") }
  f"GitHub HTTP {status}: {redacted}"
}

## Send one REST request. Any 2xx status is success; other statuses and transport failures
## come back in `problem` so the caller can tell a refused write from an unanswered one.
export proc send(
  connection: Client,
  method: Str,
  route: Str,
  body: intent.Object? = null,
) [net, error] -> Result[Reply, Error] {
  let url = connection.base + "/" + route
  let request_headers = headers(connection.token)
  let answered = if body == null {
    net.request({method, url, headers: request_headers, timeout: 15s, max_body_bytes: 1048576, redirects: 0})
  } else {
    net.request({
      method,
      url,
      headers: [@request_headers, {name: "Content-Type", value: "application/json"}],
      body_text: codec.encode("json", body)?,
      timeout: 15s,
      max_body_bytes: 1048576,
      redirects: 0,
    })
  }
  guard let http = answered else {
    return Ok(Reply(status: 0, value: null, problem: "GitHub REST request failed"))
  }
  if http.status < 200 or http.status > 299 {
    return Ok(Reply(status: http.status, value: null, problem: refusal(connection, http.status, http.body)))
  }

  return Ok(Reply(status: http.status, value: null, problem: null)) when http.body.is_empty()

  let decoded = codec.decode("json", http.body.utf8() ?? "")
  guard let value = decoded else {
    return Ok(Reply(status: http.status, value: null, problem: "GitHub REST response was invalid"))
  }
  Ok(Reply(status: http.status, value:, problem: null))
}

pure tip_route(name: Str) -> Str {
  f"repos/{name}/commits?per_page=1"
}

pure tip(reply: Reply) -> intent.Object {
  let commits = reply.value.require(List[intent.Object]) ?? []
  return {} when commits.is_empty()
  let commit = table(commits[0], "commit")
  {oid: intent.field(commits[0], "sha"), committedDate: intent.field(table(commit, "committer"), "date")}
}

## Shape a REST repository document and its branch tips like the GraphQL repository node.
## An unreadable parent tip leaves `parent_sha` unknown without failing the repository, as
## GraphQL omits a parent it cannot read; Claude Cloud sessions cannot read unattached parents.
export pure rest_repository(document: intent.Object, head: Reply, upstream: Reply) -> Observation {
  var problems = []
  var branch: Any = null
  if head.status != 409 {
    var target: intent.Object = {}
    if head.problem == null {
      target = tip(head)
    } else {
      problems = [@problems, head.problem + " reading the default branch"]
    }

    branch = {name: intent.field(document, "default_branch"), target}
  }

  let source = table(document, "parent")
  var parent: Any = null
  if ! source.is_empty() {
    let target = if upstream.problem == null { tip(upstream) } else { {} }
    parent = {
      nameWithOwner: intent.field(source, "full_name"),
      defaultBranchRef: {name: intent.field(source, "default_branch"), target},
    }
  }

  {
    data: {
      isArchived: intent.field(document, "archived"),
      isPrivate: intent.field(document, "private"),
      defaultBranchRef: branch,
      parent,
    },
    errors: problems,
  }
}

proc rest_metadata(names: List[Str], connection: Client) -> Result[Map[Str, Observation]] {
  return Ok({}) when names.is_empty()
  let documents = fetch(connection, [f"repos/{name}" for name in names])?
  var found: Map[Str, intent.Object] = {}
  var rows: Map[Str, Observation] = {}
  var routes = []
  for index, name in names {
    let reply = documents[index]
    if reply.problem == null {
      if let Ok(document) = reply.value.require(intent.Object) {
        found = found.set(name, document)
        let parent = intent.field(table(document, "parent"), "full_name").require(Str) ?? ""
        for route in [tip_route(name), @if parent == "" { [] } else { [tip_route(parent)] }] {
          if ! (route in routes) {
            routes = [@routes, route]
          }
        }

        continue
      }
    }

    let problems = if reply.status == 404 { [] } else { [reply.problem ?? "GitHub REST response was invalid"] }
    let observation: Observation = {data: {}, errors: problems}
    rows = rows.set(name, observation)
  }

  let tips = fetch(connection, routes)?
  let missing: Reply = Reply(status: 0, value: null, problem: "GitHub REST reply was missing")
  var replies: Map[Str, Reply] = {}
  for index, route in routes {
    replies = replies.set(route, tips[index])
  }

  for item in found {
    let parent = intent.field(table(item.value, "parent"), "full_name").require(Str) ?? ""
    let upstream = replies.get(tip_route(parent)) ?? missing
    rows = rows.set(item.key, rest_repository(item.value, replies.get(tip_route(item.key)) ?? missing, upstream))
  }

  Ok(rows)
}

pure combine(names: List[Str], answer: Answer, rest: Map[Str, Observation]) -> Result[Map[Str, Observation]] {
  var rows: Map[Str, Observation] = {}
  for name in names {
    rows = rows.set(name, rest.get(name) ?? answer.rows.get(name)?)
  }

  Ok(rows)
}

## Fetch metadata in bounded, ordered batches with explicit partial errors.
export proc metadata(names: List[Str], connection: Client) [net, error] -> Result[intent.Object, Error] {
  let answer = graphql(names, connection, metadata_fields)?
  let observed = combine(names, answer, rest_metadata(answer.unanswered, connection)?)?
  let rows: intent.Object = {
    item.key: if item.value.data.is_empty() {
      unavailable(
        item.key,
        if item.value.errors.is_empty() {
          "repository not found or not accessible"
        } else {
          item.value.errors.join("; ")
        },
      )
    } else {
      repository(
        item.key,
        item.value.data,
        if item.value.errors.is_empty() {
          null
        } else {
          item.value.errors.join("; ")
        },
      )?
    }
    for item in observed
  }
  Ok(rows)
}

## Partial pull request observations and coverage errors, keyed by repository.
export type Pulls = {rows: Map[Str, List[intent.Object]], errors: Map[Str, Str]}

pure pull(node: intent.Object) -> Result[intent.Object] {
  let number = intent.field(node, "number").require(Int)?
  let url = intent.field(node, "url").require(Str)?
  let title = intent.field(node, "title").require(Str)?
  let draft = intent.field(node, "isDraft").require(Bool)?
  let mergeable = intent.field(node, "mergeable").require(Str) ?? "UNKNOWN"
  let merge_state = intent.field(node, "mergeStateStatus").require(Str) ?? "UNKNOWN"
  Ok({
    number,
    url,
    title,
    draft,
    mergeable: if mergeable in ["MERGEABLE", "CONFLICTING"] { mergeable } else { "UNKNOWN" },
    merge_state: if merge_state == "" { "UNKNOWN" } else { merge_state },
  })
}

pure pull_rows(raw: intent.Object) -> Result[List[intent.Object]] {
  let nodes = raw.get("nodes")?.require(List[intent.Object])?
  Ok([pull(node)? for node in nodes])
}

## Shape a REST pull request list item and its detail like a GraphQL pull request node.
export pure rest_pull(item: intent.Object, detail: Reply) -> intent.Object {
  let empty: intent.Object = {}
  let document = detail.value.require(intent.Object) ?? empty
  let mergeable = intent.field(document, "mergeable")
  let state = intent.field(document, "mergeable_state").require(Str) ?? ""
  {
    number: intent.field(item, "number"),
    url: intent.field(item, "html_url"),
    title: intent.field(item, "title"),
    isDraft: intent.field(item, "draft"),
    mergeable: if mergeable is true { "MERGEABLE" } else if mergeable is false { "CONFLICTING" } else { "UNKNOWN" },
    mergeStateStatus: if state == "" { "UNKNOWN" } else { state.upper() },
  }
}

## Shape one REST open pull request list like the GraphQL pullRequests connection.
export pure rest_pulls_node(list: Reply, details: Map[Str, Reply], name: Str) -> Observation {
  return {data: {}, errors: [list.problem]} when list.problem != null
  let items = list.value.require(List[intent.Object]) ?? []
  let shown = if items.len() > pull_limit { items[..pull_limit] } else { items }
  let missing: Reply = Reply(status: 0, value: null, problem: "GitHub REST reply was missing")
  let nodes = [
    rest_pull(item, details.get(f"repos/{name}/pulls/{intent.field(item, "number").require(Int) ?? 0}") ?? missing)
    for item in shown
  ]
  {
    data: {pullRequests: {pageInfo: {hasNextPage: items.len() > pull_limit, endCursor: null}, nodes}},
    errors: [],
  }
}

proc rest_pulls(names: List[Str], connection: Client) -> Result[Map[Str, Observation]] {
  return Ok({}) when names.is_empty()
  let lists = fetch(
    connection,
    [
      f"repos/{name}/pulls?state=open&sort=created&direction=asc&per_page={pull_limit + 1}"
      for name in names
    ],
  )?
  var routes = []
  for index, name in names {
    let items = lists[index].value.require(List[intent.Object]) ?? []
    let shown = if items.len() > pull_limit { items[..pull_limit] } else { items }
    for item in shown {
      if let Ok(number) = intent.field(item, "number").require(Int) {
        routes = [@routes, f"repos/{name}/pulls/{number}"]
      }
    }
  }

  let fetched = fetch(connection, routes)?
  var details: Map[Str, Reply] = {}
  for index, route in routes {
    details = details.set(route, fetched[index])
  }

  var rows: Map[Str, Observation] = {}
  for index, name in names {
    rows = rows.set(name, rest_pulls_node(lists[index], details, name))
  }

  Ok(rows)
}

## Fetch the first 20 open pull requests and distinguish partial coverage.
export proc pull_requests(names: List[Str], connection: Client) [net, error] -> Result[Pulls, Error] {
  let answer = graphql(names, connection, pr_fields)?
  let observed = combine(names, answer, rest_pulls(answer.unanswered, connection)?)?
  var rows: Map[Str, List[intent.Object]] = {}
  var errors: Map[Str, Str] = {}
  for item in observed {
    let requests = table(item.value.data, "pullRequests")
    var problems = item.value.errors
    if let Ok(found) = pull_rows(requests) {
      rows = rows.set(item.key, found)
      let page = table(requests, "pageInfo")
      if intent.field(page, "hasNextPage") is true {
        problems = [@problems, "open pull request coverage is partial (first 20)"]
      } else if page.is_empty() {
        problems = [@problems, "open pull request pagination is unverified"]
      }
    } else {
      rows = rows.set(item.key, [])
      problems = [@problems, "GitHub returned invalid pull request data"]
    }

    if ! problems.is_empty() {
      errors = errors.set(item.key, problems.join("; "))
    }
  }

  Ok({rows, errors})
}

## Read bounded GitHub REST documents, preserving partial errors for the caller.
export proc get(connection: Client, endpoints: List[Str]) [net, error] -> Result[Map[Str, Any], Error] {
  return Ok({}) when endpoints.is_empty()
  let request_headers = headers(connection.token)
  let requests = [
    {
      method: "GET",
      url: connection.base + "/" + route,
      headers: request_headers,
      timeout: 8s,
      max_body_bytes: 1048576,
      redirects: 0,
    }
    for route in endpoints
  ]
  let replies = net.request_many({requests, concurrency: 8})?
  var documents: Map[Str, Any] = {}
  for index, route in endpoints {
    if let Ok(reply) = replies[index] {
      if reply.status == 200 {
        if let Ok(body) = reply.body.utf8() {
          if let Ok(value) = codec.decode("json", body) {
            documents = documents.set(route, value)
          }
        }
      }
    }
  }

  Ok(documents)
}

## Combine REST commit statuses and check runs into GitHub's GraphQL rollup state, or null when none ran.
export pure rollup(statuses: intent.Object, checks: intent.Object) -> Result[Str?, Error] {
  let runs = intent.field(checks, "check_runs").require(List[intent.Object])?
  let total = intent.field(checks, "total_count").require(Int)?
  fail "GitHub reported more check runs than one page holds" when total > runs.len()
  var states = []
  let contexts = intent.field(statuses, "total_count").require(Int)?
  if contexts > 0 {
    let combined = intent.field(statuses, "state").require(Str)?
    fail f"GitHub reported an unknown commit status state {combined}" unless combined in [
      "success",
      "failure",
      "error",
      "pending",
    ]
    states = [@states, combined.upper()]
  }

  for check_run in runs {
    let status = intent.field(check_run, "status").require(Str)?
    let conclusion = intent.field(check_run, "conclusion").require(Str) ?? ""
    states = [
      @states,
      if status != "completed" {
        "PENDING"
      } else if conclusion in [
        "success",
        "neutral",
        "skipped",
      ] {
        "SUCCESS"
      } else {
        "FAILURE"
      },
    ]
  }

  return Ok(null) when states.is_empty()
  Ok(
    if "FAILURE" in states or "ERROR" in states {
      "FAILURE"
    } else if "PENDING" in states {
      "PENDING"
    } else {
      "SUCCESS"
    },
  )
}

## Read a commit's CI rollup through REST when GraphQL does not answer.
export proc rest_rollup(connection: Client, repository: Str, sha: Str) [net, error] -> Result[Str?, Error] {
  let replies = fetch(
    connection,
    [f"repos/{repository}/commits/{sha}/status", f"repos/{repository}/commits/{sha}/check-runs?per_page=100"],
  )?
  for reply in replies {
    fail reply.problem when reply.problem != null
  }

  rollup(replies[0].value.require()?, replies[1].value.require()?)
}
