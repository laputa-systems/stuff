##! A loopback stand-in for the GitHub REST routes that claims use, for native tests.
##!
##! Refs move as GitHub moves them: creating an existing ref is refused in every namespace, but
##! only a ref under `refs/heads/` refuses an update without `force` that is not a
##! fast-forward. GraphQL `updateRefs` deletes a ref only while `beforeOid` still matches it.
##! Matching refs are paged with `Link` headers. Numbers below 500 are issues, numbers below 900
##! are pull requests, and higher numbers do not exist. `POST _fake/control` injects a competing
##! writer, holds ref reads until several arrive, shrinks pages, or breaks routes.

use intent

type Commit = {message: Str, tree: Str, parents: List[Str], author: Any}

type Note = {repository: Str, number: Str, id: Int, body: Str}

type World = {
  commits: Map[Str, Commit],
  refs: Map[Str, Str],
  labels: List[Str],
  marks: Map[Str, List[Str]],
  notes: List[Note],
  log: List[Str],
  competitor: Str?,
  broken: Str?,
  barrier: Int,
  next_id: Int,
  base: Str,
  page: Int,
  changes: intent.Object,
}

type Request = {method: Str, path: Str, token: Str, body: intent.Object}

type Response = {status: Int, value: Any, link: Str?, date: Str?}

type Served = {world: World, response: Response}

type Waiting = {fd: Int, response: Response}

type Stored = {world: World, sha: Str}

pure server_date(world: World) -> Str? {
  if let Ok(found) = intent.field(world.changes, "date").require(Str) { found } else { null }
}

pure answer(world: World, status: Int, value: Any) -> Served {
  Served(world:, response: Response(status:, value:, link: null, date: server_date(world)))
}

pure refuse(world: World, status: Int, message: Str) -> Served {
  answer(world, status, {message})
}

pure descends(world: World, sha: Str, ancestor: Str) -> Result[Bool] {
  var queue = [sha]
  while ! queue.is_empty() {
    let next = queue[0]
    queue = queue[1..]
    return Ok(true) when next == ancestor
    if next in world.commits {
      queue = queue + world.commits.get(next)?.parents
    }
  }

  Ok(false)
}

pure store(world: World, commit: Commit) -> Result[Stored] {
  let wire = codec.encode("json", commit)?
  let sha = hash.sha256(bytes.from_text(wire)).hex()[..40]
  var next = world
  next.commits[sha] = commit
  Ok({world: next, sha})
}

pure reference(name: Str, sha: Str) -> intent.Object {
  {ref: f"refs/{name}", object: {sha, type: "commit"}}
}

pure compete(world: World, key: Str, message: Str) -> Result[World] {
  let parents = if key in world.refs { [world.refs.get(key)?] } else { [] }
  let author: intent.Object = {name: "competitor"}
  let stored = store(world, Commit(message:, tree: "competitor", parents:, author:))?
  var next = stored.world
  next.refs[key] = stored.sha
  next.competitor = null
  Ok(next)
}

pure write_ref(world: World, repository: Str, name: Str, request: Request) -> Result[Served] {
  let key = f"{repository} {name}"
  var next = world
  if next.competitor != null {
    next = compete(next, key, next.competitor)?
  }

  let sha = intent.field(request.body, "sha").require(Str)?
  return Ok(refuse(next, 422, "Object does not exist")) when sha not in next.commits
  if request.method == "POST" {
    return Ok(refuse(next, 422, "Reference already exists")) when key in next.refs
    next.refs[key] = sha
    return Ok(answer(next, 201, reference(name, sha)))
  }

  return Ok(refuse(next, 422, "Reference does not exist")) when key not in next.refs
  let forced = intent.field(request.body, "force") is true
  let checked = name.starts_with("heads/") and ! forced
  return Ok(refuse(next, 422, "Update is not a fast forward")) when checked and ! descends(
    next,
    sha,
    next.refs.get(key)?,
  )
  next.refs[key] = sha
  Ok(answer(next, 200, reference(name, sha)))
}

pure update_refs(world: World, request: Request) -> Result[Served] {
  let input = intent.object_at(intent.object_at(request.body, "variables")?, "input")?
  let repository = intent.field(input, "repositoryId").require(Str)?[2..]
  let update = intent.field(input, "refUpdates").require(List[intent.Object])?[0]
  let key = f"{repository} {intent.field(update, "name").require(Str)?[5..]}"
  var next = world
  if next.competitor != null {
    next = compete(next, key, next.competitor)?
  }

  let before = intent.field(update, "beforeOid").require(Str)?
  if key not in next.refs or next.refs.get(key)? != before {
    let errors = [{message: "Something went wrong while executing your query."}]
    return Ok(answer(next, 200, {errors}))
  }

  fail "only deletion is modelled" unless intent.field(update, "afterOid") == "0000000000000000000000000000000000000000"
  next.refs = next.refs.remove(key)
  Ok(answer(next, 200, {data: {updateRefs: {clientMutationId: null}}}))
}

pure matching(world: World, repository: Str, parts: List[Str], query: Str) -> Result[Served] {
  let prefix = parts[1..].join("/")
  var rows: List[intent.Object] = []
  for row in world.refs {
    let fields = row.key.split(" ")
    if fields[0] == repository and fields[1].starts_with(prefix) {
      rows = [@rows, reference(fields[1], row.value)]
    }
  }

  var page = 1
  var size = 30
  for pair in query.split("&") {
    let fields = pair.split("=")
    if fields[0] == "per_page" {
      size = fields[1] as Int
    } else if fields[0] == "page" {
      page = fields[1] as Int
    }
  }

  let shown = if world.page > 0 and world.page < size { world.page } else { size }
  let start = (page - 1) * shown
  var served = answer(world, 200, rows[start..start + shown])
  if start + shown < rows.len() {
    let following = f"{world.base}/repos/{repository}/git/matching-refs/{prefix}/"
    served.response.link = f"<{following}?per_page={size}&page={page + 1}>; rel=\"next\""
  }

  Ok(served)
}

pure git_route(world: World, repository: Str, parts: List[Str], query: Str, request: Request) -> Result[Served] {
  let kind = parts[0]
  if kind == "commits" and request.method == "POST" {
    let message = intent.field(request.body, "message").require(Str)?
    let tree = intent.field(request.body, "tree").require(Str)?
    let no_parents: List[Str] = []
    let parents = (request.body.get("parents") ?? no_parents).require(List[Str])?
    let author = intent.field(request.body, "author")
    let stored = store(world, Commit(message:, tree:, parents:, author:))?
    return Ok(answer(stored.world, 201, {sha: stored.sha}))
  }

  if kind == "commits" {
    return Ok(refuse(world, 404, "Not Found")) when parts[1] not in world.commits
    let found = world.commits.get(parts[1])?
    return Ok(
      answer(
        world,
        200,
        {
          sha: parts[1],
          message: found.message,
          parents: [{sha: parent} for parent in found.parents],
        },
      ),
    )
  }

  if kind == "ref" {
    let name = parts[1..].join("/")
    let key = f"{repository} {name}"
    return Ok(refuse(world, 404, "Not Found")) when key not in world.refs
    return Ok(answer(world, 200, reference(name, world.refs.get(key)?)))
  }

  return Ok(matching(world, repository, parts, query)?) when kind == "matching-refs"

  return Ok(write_ref(world, repository, parts[1..].join("/"), request)?) when kind == "refs" and parts.len() > 1
  return Ok(write_ref(world, repository, intent.field(request.body, "ref").require(Str)?[5..], request)?) when kind == "refs"
  Ok(refuse(world, 404, "Not Found"))
}

pure issue_route(world: World, repository: Str, parts: List[Str], query: Str, request: Request) -> Result[Served] {
  if parts[0] == "comments" {
    let id = parts[1] as Int
    let body = intent.field(request.body, "body").require(Str)?
    var next = world
    next.notes = [
      if note.id == id { Note(repository: note.repository, number: note.number, id:, body:) } else { note }
      for note in world.notes
    ]
    return Ok(answer(next, 200, {id, body}))
  }

  let number = parts[0]
  let target = f"{repository}#{number}"
  if parts.len() == 1 {
    let value = number as Int
    return Ok(refuse(world, 404, "Not Found")) when value >= 900
    let issue: intent.Object = {number: value}
    return Ok(answer(world, 200, if value >= 500 { issue.set("pull_request", {url: target}) } else { issue }))
  }

  var marks = world.marks.get(target) ?? []
  var next = world
  if parts[1] == "labels" {
    if request.method == "DELETE" {
      return Ok(refuse(world, 404, "Label does not exist")) when parts[2] not in marks
      next.marks[target] = [name for name in marks if name != parts[2]]
      return Ok(answer(next, 200, []))
    }

    for name in intent.field(request.body, "labels").require(List[Str])? {
      marks = [@marks, name] when name not in marks
    }

    next.marks[target] = marks
    return Ok(answer(next, 200, []))
  }

  if request.method == "POST" {
    let body = intent.field(request.body, "body").require(Str)?
    next.next_id += 1
    next.notes = [@next.notes, Note(repository:, number:, id: next.next_id, body:)]
    return Ok(answer(next, 201, {id: next.next_id, body}))
  }

  let posted = [note for note in world.notes if note.repository == repository and note.number == number]
  let page = if "page=" in query { query.split("page=")[-1] as Int } else { 1 }
  let start = (page - 1) * 100
  let rows = [{id: note.id, body: note.body} for note in posted]
  Ok(answer(world, 200, rows[start..start + 100]))
}

pure control(world: World, request: Request) -> Result[Served] {
  var next = world
  if "competitor" in request.body {
    next.competitor = intent.field(request.body, "competitor").require(Str)?
  }

  if "barrier" in request.body {
    next.barrier = intent.field(request.body, "barrier").require(Int)?
  }

  if "page" in request.body {
    next.page = intent.field(request.body, "page").require(Int)?
  }

  if "broken" in request.body {
    next.broken = intent.field(request.body, "broken").require(Str)?
  }

  if "changes" in request.body {
    if let Ok(found) = intent.field(request.body, "changes").require(intent.Object) {
      next.changes = found
    }
  }

  Ok(answer(next, 200, {}))
}

pure query_value(query: Str, name: Str) -> Str {
  var found = ""
  for pair in query.split("&") {
    let fields = pair.split("=")
    if fields[0] == name and fields.len() > 1 {
      found = fields[1]
    }
  }

  found
}

pure changes_rows(world: World, key: Str) -> List[intent.Object] {
  intent.field(world.changes, key).require(List[intent.Object]) ?? []
}

pure changes_text(raw: intent.Object, key: Str) -> Str? {
  if let Ok(found) = intent.field(raw, key).require(Str) { found } else { null }
}

pure search_item(world: World, raw: intent.Object) -> intent.Object {
  let repository = changes_text(raw, "repository") ?? ""
  let number = intent.field(raw, "number").require(Int) ?? 0
  let pull = intent.field(raw, "pull") is true
  let title = changes_text(raw, "title") ?? f"Item {number}"
  let kind_word = if pull { "pulls" } else { "issues" }
  let page = changes_text(raw, "url") ?? f"https://github.com/{repository}/{kind_word}/{number}"
  let created = changes_text(raw, "created_at") ?? ""
  let updated = changes_text(raw, "updated_at") ?? created
  let closed = changes_text(raw, "closed_at")
  let merged = changes_text(raw, "merged_at")
  var item: intent.Object = {
    number,
    node_id: f"PR:{repository}:{number}",
    title,
    html_url: page,
    repository_url: f"{world.base}/repos/{repository}",
    url: f"{world.base}/repos/{repository}/issues/{number}",
    state: if closed == null { "open" } else { "closed" },
    created_at: created,
    updated_at: updated,
    closed_at: closed,
  }
  if pull {
    item = item.set("draft", intent.field(raw, "draft") is true)
    item = item.set(
      "pull_request",
      {
        url: f"{world.base}/repos/{repository}/pulls/{number}",
        html_url: page,
        merged_at: merged,
      },
    )
  }

  item
}

pure decode_query(value: Str) -> Str {
  var out = value.replace("+", with: " ")
  out = out.replace("%3E", with: ">")
  out = out.replace("%3D", with: "=")
  out
}

pure search_matches(raw: intent.Object, owner: Str, updated: Str) -> Bool {
  if owner != "" {
    let repository = changes_text(raw, "repository") ?? ""
    return false unless repository.starts_with(owner + "/")
  }

  if updated != "" {
    let stamp_value = changes_text(raw, "updated_at") ?? changes_text(raw, "created_at") ?? ""
    return false when stamp_value < updated
  }

  true
}

pure search_route(world: World, query: Str) -> Served {
  let terms = decode_query(query_value(query, "q")).split(" ")
  var owner = ""
  var updated = ""
  for term in terms {
    if term.starts_with("user:") {
      owner = term["user:".count_chars()..]
    } else if term.starts_with("updated:>=") {
      updated = term["updated:>=".count_chars()..]
    }
  }

  let all = [
    search_item(world, raw)
    for raw in changes_rows(world, "issues")
    if search_matches(raw, owner, updated)
  ]
  let requested = query_value(query, "per_page")
  let size = if requested == "" { 30 } else { requested.parse_uint() ?? 0 }
  let shown = if world.page > 0 and world.page < size { world.page } else { size }
  let page = if query_value(query, "page") == "" { 1 } else { query_value(query, "page").parse_uint() ?? 0 }
  let start = (page - 1) * shown
  let end = if start + shown < all.len() { start + shown } else { all.len() }
  let rows = if start >= all.len() { [] } else { all[start..end] }
  let total = intent.field(world.changes, "search_total").require(Int) ?? all.len()
  let incomplete_pages = intent.field(world.changes, "search_incomplete_pages").require(List[Int]) ?? []
  let incomplete = intent.field(world.changes, "search_incomplete") is true or page in incomplete_pages
  var served = answer(
    world,
    200,
    {total_count: total, incomplete_results: incomplete, items: rows},
  )
  if start + shown < all.len() {
    let q = query_value(query, "q")
    let next = f"{world.base}/search/issues?q={q}&per_page={size}&page={page + 1}"
    served.response.link = f"<{next}>; rel=\"next\""
  }

  served
}

pure release_node(raw: intent.Object) -> intent.Object {
  let tag = changes_text(raw, "tag_name") ?? ""
  {
    tagName: tag,
    name: changes_text(raw, "name") ?? tag,
    url: changes_text(raw, "url") ?? f"https://github.com/release/{tag}",
    publishedAt: changes_text(raw, "published_at"),
  }
}

pure claim_nodes(world: World, repository: Str) -> List[intent.Object] {
  var rows: List[intent.Object] = []
  for item in world.refs {
    let fields = item.key.split(" ")
    continue unless fields.len() == 2 and fields[0] == repository and fields[1].starts_with("heads/claims/")
    if let Ok(commit) = world.commits.get(item.value) {
      var parent_nodes: List[intent.Object] = []
      if ! commit.parents.is_empty() {
        if let Ok(parent) = world.commits.get(commit.parents[0]) {
          parent_nodes = [{message: parent.message}]
        }
      }

      rows = [
        @rows,
        {
          name: fields[1]["heads/claims/".count_chars()..],
          target: {
            oid: item.value,
            message: commit.message,
            parents: {
              nodes: parent_nodes,
            },
          },
        },
      ]
    }
  }

  rows
}

pure repository_config(world: World, repository: Str) -> intent.Object? {
  for raw in changes_rows(world, "repos") {
    return raw when changes_text(raw, "full_name") == repository
  }

  null
}

pure graphql_repositories(world: World, query: Str) -> intent.Object {
  let alias_form = rx"""(r\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\)"""
  var data: intent.Object = {}
  var errors = []
  for hit in alias_form.find(query) {
    let parts = alias_form.captures(hit.text)
    let alias = parts[1]
    let repository = f"{parts[2]}/{parts[3]}"
    let found = repository_config(world, repository)
    if found == null {
      data = data.set(alias, null)
      errors = [@errors, {path: [alias], message: f"Could not resolve to a Repository with the name '{repository}'."}]
      continue
    }

    let config = found ?? {}
    if let Ok(problem) = intent.field(config, "error").require(Str) {
      errors = [@errors, {path: [alias], message: problem}]
    }

    let releases = [release_node(raw) for raw in intent.field(config, "releases").require(List[intent.Object]) ?? []]
    let releases_more = intent.field(config, "releases_more") is true
    data = data.set(
      alias,
      {
        defaultBranchRef: {target: {oid: changes_text(config, "head") ?? ""}},
        releases: {pageInfo: {hasNextPage: releases_more}, nodes: releases},
        refs: {pageInfo: {hasNextPage: false}, nodes: claim_nodes(world, repository)},
      },
    )
  }

  var response: intent.Object = {data}
  if ! errors.is_empty() {
    response = response.set("errors", errors)
  }

  response
}

pure graphql_nodes(world: World, query: Str) -> intent.Object {
  let node_form = rx"""(p\d+): node\(id: "([^"]+)"\)"""
  var data: intent.Object = {}
  for hit in node_form.find(query) {
    let parts = node_form.captures(hit.text)
    let alias = parts[1]
    let id = parts[2]
    let fields = id.split(":")
    var nodes = []
    if let ["PR", repository, number_text] = fields {
      let number = number_text.parse_uint() ?? 0
      for raw in changes_rows(world, "timelines") {
        if changes_text(raw, "repository") == repository and (intent.field(raw, "number").require(Int) ?? 0) == number {
          let ready = changes_text(raw, "ready_at")
          if ready != null {
            nodes = [@nodes, {createdAt: ready}]
          }
        }
      }
    }

    data = data.set(alias, {timelineItems: {nodes}})
  }

  {data}
}

pure repository_date(world: World, query: Str) -> Str? {
  let alias_form = rx"""(r\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\)"""
  let configured: intent.Object = intent.field(world.changes, "repository_dates").require(intent.Object) ?? {}
  for hit in alias_form.find(query) {
    let parts = alias_form.captures(hit.text)
    let repository = f"{parts[2]}/{parts[3]}"
    if let Ok(found) = intent.field(configured, repository).require(Str) {
      return found
    }
  }

  null
}

pure graphql_route(world: World, request: Request) -> Result[Served] {
  let query = changes_text(request.body, "query") ?? ""
  return update_refs(world, request) when "updateRefs" in query
  return Ok(answer(world, 200, graphql_nodes(world, query))) when "node(id:" in query
  var served = answer(world, 200, graphql_repositories(world, query))
  let date = repository_date(world, query)
  if let found = date {
    served.response.date = found
  }

  Ok(served)
}

pure compare_route(world: World, repository: Str, spec: Str) -> Served {
  let parts = spec.split("...")
  if parts.len() == 2 {
    for raw in changes_rows(world, "compares") {
      if changes_text(raw, "repository") == repository and changes_text(raw, "base") == parts[0] and changes_text(
        raw,
        "head",
      ) == parts[1] {
        let response = intent.field(raw, "response").require(intent.Object) ?? {}
        return answer(world, 200, response)
      }
    }
  }

  refuse(world, 404, "Not Found")
}

pure route(world: World, request: Request) -> Result[Served] {
  let split = request.path.split("?")
  let query = if split.len() > 1 { split[1] } else { "" }
  let parts = [part for part in split[0].split("/") if part != ""]
  return Ok(control(world, request)?) when parts == ["_fake", "control"]
  if parts == ["_fake", "state"] {
    return Ok(
      answer(
        world,
        200,
        {
          refs: world.refs,
          commits: world.commits,
          labels: world.labels,
          marks: world.marks,
          notes: world.notes,
          log: world.log,
          changes: world.changes,
        },
      ),
    )
  }

  return Ok(refuse(world, 401, "Bad credentials")) when request.token != "Bearer test-token"
  var next = world
  next.log = [@next.log, f"{request.method} {request.path}"]
  if next.broken != null and next.broken in request.path {
    return Ok(refuse(next, 500, "injected failure"))
  }

  return Ok(graphql_route(next, request)?) when parts == ["graphql"]
  return Ok(search_route(next, query)) when parts == ["search", "issues"]
  return Ok(refuse(next, 404, "Not Found")) when parts.len() < 3 or parts[0] != "repos"
  let repository = f"{parts[1]}/{parts[2]}"
  return Ok(answer(next, 200, {node_id: f"R:{repository}"})) when parts.len() == 3
  let section = parts[3]
  let rest = parts[4..]
  if section == "compare" and rest.len() == 1 {
    return Ok(compare_route(next, repository, rest[0]))
  }

  return Ok(git_route(next, repository, rest, query, request)?) when section == "git"
  return Ok(issue_route(next, repository, rest, query, request)?) when section == "issues"
  if section == "labels" {
    if request.method == "POST" {
      let name = intent.field(request.body, "name").require(Str)?
      let key = f"{repository} {name}"
      return Ok(refuse(next, 422, "Validation Failed")) when key in next.labels
      next.labels = [@next.labels, key]
      return Ok(answer(next, 201, {name}))
    }

    return Ok(refuse(next, 404, "Not Found")) when f"{repository} {rest[0]}" not in next.labels
    return Ok(answer(next, 200, {name: rest[0]}))
  }

  Ok(refuse(next, 404, "Not Found"))
}

proc receive(fd: Int) -> Result[Request] {
  var chunks = []
  while true {
    let chunk = unix.read_fd(fd, 65536)?
    fail "the client closed the connection early" when chunk.is_empty()
    chunks = [@chunks, chunk]
    let decoded = bytes.concat(chunks).utf8()
    guard let text = decoded else {
      continue
    }

    let end = text.find("\r\n\r\n")
    continue when end == null

    let sections = text.split("\r\n\r\n")
    let lines = sections[0].split("\r\n")
    var length = 0
    var token = ""
    for line in lines[1..] {
      let lower = line.lower()
      if lower.starts_with("content-length:") {
        length = lower.split(":")[1].trim() as Int
      } else if lower.starts_with("authorization:") {
        token = line.split(": ")[1..].join(": ")
      }
    }

    let body = sections[1..].join("\r\n\r\n")
    continue when bytes.from_text(body).len() < length

    let empty: intent.Object = {}
    let start = lines[0].split(" ")
    let document: intent.Object = if body == "" { empty } else { codec.decode("json", body)?.require()? }
    return Ok(Request(method: start[0], path: start[1], token:, body: document))
  }

  fail "unreachable"
}

proc reply(fd: Int, response: Response) {
  let body = if response.status == 204 { "" } else { codec.encode("json", response.value)? }
  let size = bytes.from_text(body).len()
  let link = if response.link == null { "" } else { f"Link: {response.link}\r\n" }
  var date = ""
  if let value = response.date {
    date = f"Date: {value}\r\n"
  }

  let wire = bytes.from_text(
    f"HTTP/1.1 {response.status} Fake\r\nContent-Type: application/json\r\n{link}{date}Content-Length: {size}\r\nConnection: close\r\n\r\n{body}",
  )
  var sent = 0
  while sent < wire.len() {
    sent += unix.write_fd(fd, wire[sent..])?
  }

  unix.close_fd(fd)
}

cli main(port_file: Path) {
  let listener = linux.socket(2, 1)?
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
  linux.listen(listener)
  let port = linux.getsockname(listener)?.port
  port_file.write_atomic(f"{port}")
  var world = World(
    commits: {},
    refs: {},
    labels: [],
    marks: {},
    notes: [],
    log: [],
    competitor: null,
    broken: null,
    barrier: 0,
    next_id: 0,
    base: f"http://127.0.0.1:{port}",
    page: 0,
    changes: {},
  )
  var waiting: List[Waiting] = []
  while true {
    let accepted = linux.accept(listener)?
    let request = receive(accepted.fd)?
    let served = route(world, request)?
    world = served.world
    if world.barrier > 0 and request.method == "GET" and "/git/ref/" in request.path {
      waiting = [@waiting, Waiting(accepted.fd, served.response)]
      if waiting.len() == world.barrier {
        for held in waiting {
          reply(held.fd, held.response)
        }

        waiting = []
        world.barrier = 0
      }
    } else {
      reply(accepted.fd, served.response)
    }
  }
}
