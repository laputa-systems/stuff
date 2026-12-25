##! GitHub API access: metadata observations (GraphQL first, REST when GraphQL does not answer)
##! and single REST reads and writes.

use intent

const metadata_fields = "isArchived isPrivate defaultBranchRef {name target {... on Commit {oid committedDate}}} parent {nameWithOwner defaultBranchRef {name target {... on Commit {oid}}}}"
const pr_fields = "pullRequests(states: OPEN, first: 20, orderBy: {field: CREATED_AT, direction: ASC}) {pageInfo {hasNextPage endCursor} nodes {number url mergeable mergeStateStatus title isDraft}}"

## The API origin of github.com.
export const public_api = "https://api.github.com"

const enterprise_rest = "/api/v3"
const loopback_hosts = ["127.0.0.1", "[::1]", "localhost"]
const batch_size = 20
const pull_limit = 20
const page_limit = 100

## The error reported for a repository that GitHub answered about without showing it.
export const inaccessible = "repository not found or not accessible"

const attempts = 3
const retryable = [429, 500, 502, 503, 504]
const retry_pauses = [250, 500, 1000]
const rollup_fields = "totalCount pageInfo { hasNextPage endCursor } nodes { __typename "
  + "... on CheckRun { databaseId name status conclusion startedAt completedAt detailsUrl "
  + "checkSuite { databaseId app { databaseId slug name } "
  + "workflowRun { databaseId runNumber runAttempt workflow { name } } } } "
  + "... on StatusContext { context state targetUrl createdAt updatedAt creator { __typename login } } }"
const rollup_pages = 20

## Whether a release from a REST listing can be a repository's newest: published, and not a
## `portable-` build, which XSH publishes beside the `release-` one for a single old laptop.
export pure current_release(release: intent.Object) -> Bool {
  let tag = intent.field(release, "tag_name").require(Str) ?? ""
  ! (intent.field(release, "draft") is true) and ! tag.starts_with("portable-")
}

## REST API origin and the bearer credential for that host.
export type Client = {base: Str, token: Str}

## The API origin these settings select, without a trailing slash: github.com unless
## `GITHUB_API_URL` names another.
export proc api_base() [env] -> Str {
  var base = e"GITHUB_API_URL" ?? ""
  while base.ends_with("/") {
    base = base[..base.count_chars() - 1]
  }

  if base == "" { public_api } else { base }
}

## The lowercase host of an authority or URL, brackets kept for an IPv6 literal, without its port.
## Empty for one with userinfo or a backslash, which clients read differently.
export pure host_of(address: Str) -> Str {
  let rest = if "://" in address { address.split("://")[1] } else { address }
  let authority = rest.split("/")[0]
  return "" when "@" in authority or "\\" in authority

  let host = if authority.starts_with("[") { authority.split("]")[0] + "]" } else { authority.split(":")[0] }
  host.lower()
}

## The host `GITHUB_API_URL` selects when it names a forge, so a clone of the forge can be told from
## one of github.com. Empty for github.com.
export proc forge_host() [env] -> Str {
  let base = api_base()
  return "" when base == public_api
  host_of(base)
}

## Read the GitHub API settings. As in `gh`, `GH_TOKEN` and `GITHUB_TOKEN` belong to
## github.com, and any other host takes `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN`.
## Without a token or a configured origin, the public API uses the `gh` login for github.com.
export proc client() [process, env] -> Client {
  let configured = e"GITHUB_API_URL" ?? ""
  let base = api_base()
  var auth = if base == public_api { e"GH_TOKEN" ?? "" } else { e"GH_ENTERPRISE_TOKEN" ?? "" }
  if auth == "" {
    auth = if base == public_api { e"GITHUB_TOKEN" ?? "" } else { e"GITHUB_ENTERPRISE_TOKEN" ?? "" }
  }

  if auth == "" and configured == "" {
    if let Ok(executable) = process.which("gh") {
      if let Ok(login) = try run.capture --text --timeout=10s $executable auth token --hostname github.com {
        if login.status.ok {
          auth = login.stdout.trim()
        }
      }
    }
  }

  {base, token: auth}
}

## How to supply a token for this connection's host.
export pure token_advice(connection: Client) -> Str {
  if connection.base == public_api {
    "set GH_TOKEN or GITHUB_TOKEN, or sign in with gh auth login"
  } else {
    "set GH_ENTERPRISE_TOKEN or GITHUB_ENTERPRISE_TOKEN"
  }
}

## The URL of a REST route or of `graphql`. GitHub Enterprise serves GraphQL at /api/graphql,
## beside its /api/v3 REST base rather than under it.
export pure endpoint(connection: Client, route: Str) -> Str {
  return connection.base + "/" + route unless route == "graphql" and connection.base.ends_with(enterprise_rest)
  connection.base[..connection.base.count_chars() - enterprise_rest.count_chars()] + "/api/graphql"
}

## Whether a bearer token may be sent to this API origin: HTTPS, or plain HTTP to a loopback
## host. Userinfo and backslashes are refused because clients disagree about the host they name.
export pure carries_token(base: Str) -> Bool {
  return true when base.starts_with("https://")
  return false unless base.starts_with("http://")
  let authority = base["http://".count_chars()..].split("/")[0]
  return false when "@" in authority or "\\" in authority

  let host = if authority.starts_with("[") { authority.split("]")[0] + "]" } else { authority.split(":")[0] }
  return false unless host.lower() in loopback_hosts
  let port = authority[host.count_chars()..]
  rx"^(:[0-9]*)?$".matches(port)
}

## One request header.
export type Header = {name: Str, value: Str}

## The only source of the `Authorization` header: empty without a token, and an error for an
## origin that would expose one. Every request that sends the token builds its headers here.
export pure authorization(connection: Client) -> Result[List[Header], Error] {
  return Ok([]) when connection.token == ""
  fail f"refusing to send a GitHub token to {redact(connection.base)}; the API URL must use https" unless carries_token(
    connection.base,
  )
  Ok([{name: "Authorization", value: "Bearer " + connection.token}])
}

pure headers(connection: Client) -> Result[List[Header]] {
  Ok([{name: "Accept", value: "application/vnd.github+json"}] + authorization(connection)?)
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
  ] + headers(connection)?
  var batches = []
  for indexes in batch_indices(names.len()) {
    batches = [@batches, [names[index] for index in indexes]]
  }

  let requests = [
    {
      method: "POST",
      url: endpoint(connection, "graphql"),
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
export proc fetch(
  connection: Client,
  routes: List[Str],
  body_limit = 1048576,
) [net, error] -> Result[List[Reply], Error] {
  return Ok([]) when routes.is_empty()
  let request_headers = headers(connection)?
  let requests = [
    {
      method: "GET",
      url: connection.base + "/" + route,
      headers: request_headers,
      timeout: 8s,
      max_body_bytes: body_limit,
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

type Listed = {rows: List[Any], next: Str?, document: intent.Object?}

pure next_link(value: Str) -> Str? {
  let form = rx"""<([^<>]+)>;\s*rel="next"[^,]*"""
  if form.matches(value) { form.captures(value)[1] } else { null }
}

# The next page is followed only on the API origin, so the credential goes nowhere else.
pure listed(connection: Client, status: Int, fields: List[Header], body: Bytes, items_key: Str?) -> Result[Listed] {
  fail f"GitHub HTTP {status}" unless status == 200
  let value = codec.decode("json", body as Str)?
  var rows = []
  var document: intent.Object? = null
  if items_key == null {
    let found: List[Any] = value.require()?
    rows = found
  } else {
    let object: intent.Object = value.require()?
    let found: List[Any] = intent.field(object, items_key).require()?
    rows = found
    document = object
  }

  var next = null
  for header in fields {
    if header.name.lower() == "link" {
      next = next_link(header.value)
    }
  }

  fail "GitHub linked a page outside its API" when next != null and ! next.starts_with(connection.base + "/")
  Ok({rows, next, document})
}

## Read REST list routes, following every `Link: rel="next"` page. First pages are read
## concurrently; each reply's value is the whole list, in request order. When `items_key` is
## given, pages are objects carrying that array and the reply combines them into one document.
export proc fetch_pages(
  connection: Client,
  routes: List[Str],
  items_key: Str? = null,
  respect_limits = false,
) [net, time, error] -> Result[List[Reply], Error] {
  return Ok([]) when routes.is_empty()
  let request_headers = headers(connection)?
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
  for index, first in firsts {
    var request = requests[index]
    var reply = first
    var rows: List[Any] = []
    var document: intent.Object = {}
    var row: Reply = Reply(status: 0, value: null, problem: "GitHub listed more pages than this reads")
    for _ in range(page_limit) {
      for attempt in range(attempts - 1) {
        guard let limited = reply else { break }
        break unless limited.status in [403, 429]
        let delay = if respect_limits {
          content_retry_delay(limited.status, limited.headers, limited.body, attempt, time.now())
        } else {
          retry_delay(limited.status, limited.headers, attempt)
        }
        guard let pause = delay else { break }
        time.sleep(time.millis(pause))
        reply = net.request(request)
      }

      guard let http = reply else {
        row = {status: 0, value: null, problem: "GitHub REST request failed"}
        break
      }
      let read = listed(connection, http.status, http.headers, http.body, items_key)
      guard let page = read else { |problem|
        row = {status: http.status, value: null, problem: problem.message}
        break
      }
      if page.document != null {
        let current = page.document ?? {}
        if document.is_empty() {
          document = current
        }

        if intent.field(current, "incomplete_results") is true {
          document = document.set("incomplete_results", true)
        }
      }

      rows = rows + page.rows
      if page.next == null {
        if items_key == null {
          row = {status: 200, value: rows, problem: null}
        } else {
          row = {status: 200, value: document.set("items", rows), problem: null}
        }

        break
      }

      request.url = page.next
      reply = net.request(request)
    }

    replies = [@replies, row]
  }

  Ok(replies)
}

## Read one GitHub search route, following every page and combining its items and metadata.
export proc fetch_search(connection: Client, route: Str) [net, time, error] -> Result[Reply, Error] {
  let replies = fetch_pages(connection, [route], "items")?
  Ok(replies[0])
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
  let answered = net.request(rest_request(connection, method, route, body)?)
  guard let http = answered else { return Ok(transport_failure()) }
  Ok(rest_reply(connection, http.status, http.body))
}

## Send a REST request for a serial issue mirror. Pace writes and retry only explicit
## rate-limit refusals, which GitHub returned before accepting the mutation.
export proc send_serial(
  connection: Client,
  method: Str,
  route: Str,
  body: intent.Object? = null,
) [net, time, error] -> Result[Reply, Error] {
  let request = rest_request(connection, method, route, body)?
  if method != "GET" {
    time.sleep(1s)
  }

  var answered = net.request(request)
  for attempt in range(attempts - 1) {
    guard let http = answered else { break }
    let delay = content_retry_delay(http.status, http.headers, http.body, attempt, time.now())
    guard let pause = delay else { break }
    time.sleep(time.millis(if method != "GET" and pause < 1000 { 1000 } else { pause }))
    answered = net.request(request)
  }

  guard let http = answered else { return Ok(transport_failure()) }
  Ok(rest_reply(connection, http.status, http.body))
}

pure rest_request(connection: Client, method: Str, route: Str, body: intent.Object?) -> Result[Record] {
  let url = endpoint(connection, route)
  let request_headers = headers(connection)?
  if body == null {
    return Ok({method, url, headers: request_headers, timeout: 15s, max_body_bytes: 1048576, redirects: 0})
  }

  Ok({
    method,
    url,
    headers: [@request_headers, {name: "Content-Type", value: "application/json"}],
    body_text: codec.encode("json", body)?,
    timeout: 15s,
    max_body_bytes: 1048576,
    redirects: 0,
  })
}

pure transport_failure() -> Reply {
  Reply(status: 0, value: null, problem: "GitHub REST request failed")
}

pure rest_reply(connection: Client, status: Int, body: Bytes) -> Reply {
  if status < 200 or status > 299 {
    return Reply(status, value: null, problem: refusal(connection, status, body))
  }

  return Reply(status, value: null, problem: null) when body.is_empty()
  let decoded = codec.decode("json", body.utf8() ?? "")
  guard let value = decoded else {
    return Reply(status, value: null, problem: "GitHub REST response was invalid")
  }
  Reply(status, value:, problem: null)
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

## Fetch metadata in bounded, ordered batches with explicit partial errors. With
## `hidden_is_inaccessible`, a repository GraphQL answered with no data reports `inaccessible`
## instead of the GraphQL message, as the Python status command does.
export proc metadata(
  names: List[Str],
  connection: Client,
  hidden_is_inaccessible = false,
) [net, error] -> Result[intent.Object, Error] {
  let answer = graphql(names, connection, metadata_fields)?
  let observed = combine(names, answer, rest_metadata(answer.unanswered, connection)?)?
  let rows: intent.Object = {
    item.key: if item.value.data.is_empty() {
      unavailable(
        item.key,
        if item.value.errors.is_empty() or (hidden_is_inaccessible and ! (item.key in answer.unanswered)) {
          inaccessible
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
  let request_headers = headers(connection)?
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

## One GitHub exchange: a GET path, or a GraphQL query posted to it.
export type Call = {path: Str, query: Str?}

## GitHub's decoded reply, or the problem in the Python transport's words. Status 0 means no reply.
export type Response = {value: Any, error: Str?, status: Int, date: Int?, next: Str?}

proc response_date(received: List[Header]) -> Result[Int?, Error] {
  let value = header_value(received, "date")
  guard let text = value else { return Ok(null) }
  let form = rx"^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$"
  return Ok(null) unless form.matches(text)
  let parts = form.captures(text)
  let months: Map[Str, Int] = {
    Jan: 1,
    Feb: 2,
    Mar: 3,
    Apr: 4,
    May: 5,
    Jun: 6,
    Jul: 7,
    Aug: 8,
    Sep: 9,
    Oct: 10,
    Nov: 11,
    Dec: 12,
  }
  let month = months.get(parts[2]) ?? 0
  return Ok(null) when month == 0
  let nanoseconds = time.from_calendar(
    parts[3] as Int,
    month,
    parts[1] as Int,
    hour: parts[4] as Int,
    minute: parts[5] as Int,
    second: parts[6] as Int,
    utc: true,
  )?
  Ok(nanoseconds / 1000000000)
}

## Split a count into consecutive index groups of at most 20 items.
export pure batch_indices(count: Int) -> List[List[Int]] {
  var groups = []
  var start = 0
  while start < count {
    let end = if start + batch_size < count { start + batch_size } else { count }
    groups = [@groups, [start + offset for offset in range(end - start)]]
    start = end
  }

  groups
}

pure header_value(sent: List[Header], wanted: Str) -> Str? {
  for item in sent {
    return item.value when item.name.lower() == wanted
  }

  null
}

pure retry_delay(status: Int, received: List[Header], attempt: Int) -> Int? {
  let after = header_value(received, "retry-after")
  let limited = status == 403 and (after != null or header_value(received, "x-ratelimit-remaining") is "0")
  return null unless status in retryable or limited
  var delay = retry_pauses[attempt]
  if after != null {
    if let Ok(seconds) = after.parse_uint() {
      delay = seconds * 1000
    }
  }

  if delay > 60000 { null } else { delay }
}

pure content_retry_delay(status: Int, received: List[Header], body: Bytes, attempt: Int, now: Int) -> Int? {
  return null unless status in [403, 429]
  let after = header_value(received, "retry-after")
  let exhausted = header_value(received, "x-ratelimit-remaining") is "0"
  let message = failure_text(body).lower()
  return null unless status == 429 or after != null or exhausted or "rate limit" in message
  if let Ok(seconds) = (after ?? "").parse_uint() {
    return seconds * 1000
  }

  if exhausted {
    let reset = (header_value(received, "x-ratelimit-reset") ?? "").parse_uint() ?? 0
    let delay = reset * 1000 - now
    return delay + 1000 when delay >= 0
  }

  60000 * (attempt + 1)
}

pure failure_text(body: Bytes) -> Str {
  guard let decoded = body.utf8() else { return "" }
  if let Ok(value) = codec.decode("json", decoded) {
    let document = value.require(intent.Object) ?? {}
    return intent.field(document, "message").require(Str) ?? ""
  }

  let trimmed = decoded.trim()
  if trimmed.count_chars() > 200 { trimmed[..200] } else { trimmed }
}

pure redact(message: Str) -> Str {
  rx"(https?://)[^/@\s]+@".replace(message, with: r"""${1}[redacted]@""")
}

## A REST resource to replace with an idempotent PUT.
export type Write = {path: Str, body: intent.Object}

type Request = {method: Str, path: Str, body: Str?}

pure call_response(call: Request, status: Int, body: Bytes, date: Int?, next: Str?) -> Response {
  if status < 200 or status >= 300 {
    let problem = f"GitHub {call.method} {call.path}: HTTP {status}: {failure_text(body)}"
    return {value: null, error: redact(problem), status, date, next}
  }

  if let Ok(decoded) = body.utf8() {
    return {value: null, error: null, status, date, next} when decoded.trim() == ""
    if let Ok(value) = codec.decode("json", decoded) {
      return {value, error: null, status, date, next}
    }
  }

  {value: null, error: "GitHub returned malformed JSON", status, date, next}
}

proc wire(connection: Client, call: Request) -> Result[Record] {
  let sent = [
    {name: "User-Agent", value: "repomod-ghapi"},
    {name: "X-GitHub-Api-Version", value: "2022-11-28"},
  ] + headers(connection)?
  let target = endpoint(connection, call.path)
  if call.body == null {
    return Ok({method: "GET", url: target, headers: sent, timeout: 30s, max_body_bytes: 33554432, redirects: 3})
  }

  Ok(
    {
      method: call.method,
      url: target,
      headers: sent + [{name: "Content-Type", value: "application/json"}],
      body_text: call.body,
      timeout: 30s,
      max_body_bytes: 33554432,
      redirects: 0,
    },
  )
}

## Send calls with bounded concurrency and the Python client's retry policy, preserving order.
export proc exchange(connection: Client, calls: List[Call]) [net, time, error] -> Result[List[Response], Error] {
  exchange_bounded(connection, calls, 16)
}

## Fetch REST and GraphQL reads with at most jobs requests in flight.
export proc exchange_bounded(
  connection: Client,
  calls: List[Call],
  jobs: Int,
) [net, time, error] -> Result[List[Response], Error] {
  var batch = []
  for call in calls {
    let request = if let query_text = call.query {
      Request(method: "POST", path: call.path, body: codec.encode("json", {query: query_text})?)
    } else {
      Request(method: "GET", path: call.path, body: null)
    }
    batch = [@batch, request]
  }

  execute(connection, batch, jobs)
}

## Fetch a paginated REST array using the same retries and diagnostics as single reads.
export proc read_list(connection: Client, route: Str, kind: Str) [net, time, error] -> Result[List[Any], Error] {
  let prefix = connection.base + "/"
  var current = route
  var rows = []
  for _ in range(page_limit) {
    let reply = exchange(connection, [Call(path: current, query: null)])?[0]
    if let problem = reply.error { fail problem }
    guard let page = reply.value.require(List[Any]) else { fail f"GitHub returned an invalid {kind} page" }
    rows = rows + page
    guard let next = reply.next else { return Ok(rows) }
    fail "GitHub returned a pagination link outside the API host" unless next.starts_with(prefix)
    current = next[prefix.count_chars()..]
  }

  fail f"GitHub {route}: pagination exceeded {page_limit} pages"
}

## Replace REST resources under the same retry policy as reads, preserving input order.
export proc write_bounded(
  connection: Client,
  calls: List[Write],
  jobs: Int,
) [net, time, error] -> Result[List[Response], Error] {
  let batch = [Request(method: "PUT", path: call.path, body: codec.encode("json", call.body)?) for call in calls]
  execute(connection, batch, jobs)
}

proc execute(connection: Client, calls: List[Request], jobs: Int) -> Result[List[Response]] {
  fail "jobs must be at least one" when jobs < 1
  let concurrency = if jobs > 16 { 16 } else { jobs }
  var finished: Map[Str, Response] = {}
  var waiting = [index for index in range(calls.len())]
  for attempt in range(attempts) {
    break when waiting.is_empty()
    let requests = [wire(connection, calls[index])? for index in waiting]
    let replies = net.request_many({requests, concurrency})?
    var again = []
    var pause = 0
    for position, index in waiting {
      let call = calls[index]
      let reply = replies[position]
      var delay = null
      if let Ok(http) = reply {
        delay = retry_delay(http.status, http.headers, attempt)
        var date = null
        if let Ok(found) = response_date(http.headers) {
          date = found
        }

        var next = null
        for header in http.headers {
          if header.name.lower() == "link" { next = next_link(header.value) }
        }

        finished = finished.set(f"{index}", call_response(call, http.status, http.body, date, next))
      } else if let Err(problem) = reply {
        delay = retry_pauses[attempt]
        let failure = f"GitHub {call.method} {call.path}: {problem.message}"
        finished = finished.set(
          f"{index}",
          Response(value: null, error: redact(failure), status: 0, date: null, next: null),
        )
      }

      if delay != null and attempt < attempts - 1 {
        again = [@again, index]
        if delay > pause {
          pause = delay
        }
      }
    }

    waiting = again
    if ! waiting.is_empty() {
      time.sleep(time.millis(pause))
    }
  }

  Ok([finished.get(f"{index}")? for index in range(calls.len())])
}

## One check run or commit status from a commit's rollup.
export type Check = {
  name: Str,
  state: Str,
  url: Str?,
  source: Str?,
  updated_at: Str?,
  suite: Str?,
  run: Str?,
  attempt: Int?,
  workflow_name: Str?,
}

## Checks per repository; a repository with a partial or failed read is listed in `errors`.
export type Rollups = {checks: Map[Str, List[Check]], errors: Map[Str, Str]}

pure string_field(value: Any) -> Str? {
  if let Ok(found) = value.require(Str) { found } else { null }
}

pure first_of(preferred: Str?, fallback: Str?) -> Str? {
  if preferred == null { fallback } else { preferred }
}

pure database_id(node: intent.Object) -> Str? {
  if let Ok(identity) = intent.field(node, "databaseId").require(Int) { f"{identity}" } else { null }
}

pure check_result(node: intent.Object) -> Result[Check] {
  if intent.field(node, "__typename") is "CheckRun" {
    let suite = table(node, "checkSuite")
    let workflow_run = table(suite, "workflowRun")
    let outcome = string_field(intent.field(node, "conclusion")) ?? intent.field(node, "status").require(Str)?
    let attempt: Int? = if let Ok(value) = intent.field(workflow_run, "runAttempt").require(Int) { value } else { null }
    let completed = string_field(intent.field(node, "completedAt"))
    let started = string_field(intent.field(node, "startedAt"))
    return Ok(
      Check(
        name: intent.field(node, "name").require()?,
        state: outcome.lower(),
        url: string_field(intent.field(node, "detailsUrl")),
        source: string_field(intent.field(table(suite, "app"), "name")),
        updated_at: first_of(completed, started),
        suite: database_id(suite),
        run: database_id(workflow_run),
        attempt:,
        workflow_name: string_field(intent.field(table(workflow_run, "workflow"), "name")),
      ),
    )
  }

  let creator = string_field(intent.field(table(node, "creator"), "login")) ?? "unknown"
  let updated = string_field(intent.field(node, "updatedAt"))
  let created = string_field(intent.field(node, "createdAt"))
  Ok(
    Check(
      name: intent.field(node, "context").require()?,
      state: intent.field(node, "state").require(Str)?.lower(),
      url: string_field(intent.field(node, "targetUrl")),
      source: f"status:{creator}",
      updated_at: first_of(updated, created),
      suite: null,
      run: null,
      attempt: null,
      workflow_name: null,
    ),
  )
}

type Commit = {name: Str, sha: Str}

pure rollup_query(batch: List[Commit], cursors: Map[Str, Str]) -> Result[Str] {
  var clauses = []
  for index, commit in batch {
    let parts = commit.name.split("/")
    let owner = codec.encode("json", parts[0])?
    let repo = codec.encode("json", parts[1])?
    let target = codec.encode("json", commit.sha)?
    let after = if commit.name in cursors { codec.encode("json", cursors.get(commit.name)?)? } else { "null" }
    let opening = f"r{index}: repository(owner: {owner}, name: {repo}) " + f"{{ object(oid: {target}) "
    let contexts = "{ ... on Commit { statusCheckRollup { contexts(first: 100, after: " + f"{after}) "
    clauses = [@clauses, opening + contexts + "{ " + rollup_fields + " } } } } }"]
  }

  Ok("query { " + clauses.join(" ") + " }")
}

type Page = {checks: List[Check], next: Str?, error: Str?}

pure rollup_page(name: Str, raw: Any) -> Page {
  let none: List[Check] = []
  let invalid = Page(checks: none, next: null, error: f"GitHub returned an invalid status checks for {name}")
  let missing = Page(checks: none, next: null, error: "GitHub did not return the requested commit")
  return missing when raw == null
  guard let found_repository = raw.require(intent.Object) else { return invalid }
  let target = intent.field(found_repository, "object")
  return missing when target == null
  guard let commit = target.require(intent.Object) else { return invalid }
  let summary = intent.field(commit, "statusCheckRollup")
  return Page(checks: none, next: null, error: null) when summary == null
  let contexts = table(summary.require(intent.Object) ?? {}, "contexts")
  guard let nodes = intent.field(contexts, "nodes").require(List[intent.Object]) else { return invalid }
  var checks: List[Check] = []
  for node in nodes {
    guard let found = check_result(node) else { return invalid }
    checks = [@checks, found]
  }

  let page = table(contexts, "pageInfo")
  return Page(checks:, next: null, error: null) unless intent.field(page, "hasNextPage") is true
  let cursor = string_field(intent.field(page, "endCursor")) ?? ""
  if cursor == "" {
    Page(checks:, next: null, error: "GitHub returned an invalid check pagination cursor")
  } else {
    Page(checks:, next: cursor, error: null)
  }
}

## The messages of one aliased root field's errors, including errors that name no alias.
export pure root_errors(errors: List[intent.Object], alias: Str, aliases: List[Str]) -> Str? {
  var messages = []
  for row in errors {
    let entry_path = intent.field(row, "path").require(List[Any]) ?? []
    let root = if entry_path.is_empty() { "" } else { entry_path[0].require(Str) ?? "" }
    if root == alias or ! (root in aliases) {
      let message = redact(intent.field(row, "message").require(Str) ?? "")
      if ! (message in messages) {
        messages = [@messages, message]
      }
    }
  }

  if messages.is_empty() { null } else { messages.join("; ") }
}

type CheckOrder = {a: Str, b: Str, c: Str}

pure check_order(check: Check) -> CheckOrder {
  CheckOrder(a: check.name.lower(), b: check.state, c: check.updated_at ?? "")
}

## Read every check context of each repository's commit, in batches of 20 and up to 20 pages.
export proc check_contexts(connection: Client, commits: Map[Str, Str]) [net, time, error] -> Result[Rollups, Error] {
  var checks: Map[Str, List[Check]] = {}
  var errors: Map[Str, Str] = {}
  var cursors: Map[Str, Str] = {}
  var active = [Commit(name: item.key, sha: item.value) for item in commits]
  for commit in active {
    let none: List[Check] = []
    checks = checks.set(commit.name, none)
  }

  for _ in range(rollup_pages) {
    break when active.is_empty()
    var batches = []
    for indexes in batch_indices(active.len()) {
      batches = [@batches, [active[index] for index in indexes]]
    }

    let calls = [Call(path: "graphql", query: rollup_query(batch, cursors)?) for batch in batches]
    let answers = exchange(connection, calls)?
    var more = []
    for position, batch in batches {
      let answer = answers[position]
      let response = answer.value.require(intent.Object) ?? {}
      let data = table(response, "data")
      let no_errors: List[intent.Object] = []
      let reported = intent.field(response, "errors").require(List[intent.Object]) ?? no_errors
      var request_error = answer.error
      if request_error == null and data.is_empty() {
        let messages = [intent.field(row, "message").require(Str) ?? "" for row in reported]
        let joined = if messages.is_empty() { "GraphQL returned no data" } else { messages.join("; ") }
        request_error = redact("GitHub GraphQL: " + joined)
      }

      let aliases = [f"r{index}" for index in range(batch.len())]
      for index, commit in batch {
        guard request_error == null else {
          errors = errors.set(commit.name, request_error)
          continue
        }

        let failed = root_errors(reported, f"r{index}", aliases)
        if failed != null {
          errors = errors.set(commit.name, failed)
          continue
        }

        let page = rollup_page(commit.name, intent.field(data, f"r{index}"))
        checks = checks.set(commit.name, checks.get(commit.name)? + page.checks)
        if page.error != null {
          errors = errors.set(commit.name, page.error)
        } else if page.next != null {
          cursors = cursors.set(commit.name, page.next)
          more = [@more, commit]
        }
      }
    }

    active = more
  }

  for commit in active {
    errors = errors.set(commit.name, "GitHub check pagination exceeded 2,000 results")
  }

  let ordered: Map[Str, List[Check]] = {
    item.key: item.value |> sort-by(check_order) |> collect()
    for item in checks
  }

  Ok({checks: ordered, errors})
}
