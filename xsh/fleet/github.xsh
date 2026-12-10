##! Read-only GitHub GraphQL metadata observations.

use intent

const metadata_fields = "isArchived isPrivate defaultBranchRef {name target {... on Commit {oid committedDate}}} parent {nameWithOwner defaultBranchRef {name target {... on Commit {oid}}}}"
const pr_fields = "pullRequests(states: OPEN, first: 20, orderBy: {field: CREATED_AT, direction: ASC}) {pageInfo {hasNextPage endCursor} nodes {number url mergeable mergeStateStatus title isDraft}}"
const batch_size = 20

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

type Observation = {data: intent.Object, errors: List[Str]}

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

    let observation: Observation = {data: table(data, alias), errors: messages}
    rows = rows.set(name, observation)
  }

  Ok(rows)
}

proc graphql(names: List[Str], connection: Client, fields: Str) -> Result[Map[Str, Observation]] {
  return Ok({}) when names.is_empty()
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
  }

  Ok(rows)
}

## Fetch metadata in bounded, ordered batches with explicit partial errors.
export proc metadata(names: List[Str], connection: Client) [net, error] -> Result[intent.Object, Error] {
  let observed = graphql(names, connection, metadata_fields)?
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

## Fetch the first 20 open pull requests and distinguish partial coverage.
export proc pull_requests(names: List[Str], connection: Client) [net, error] -> Result[Pulls, Error] {
  let observed = graphql(names, connection, pr_fields)?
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
