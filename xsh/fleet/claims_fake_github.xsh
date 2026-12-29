##! A loopback stand-in for the GitHub REST and GraphQL routes that claims and changes use,
##! for native tests.
##!
##! Claim comments have server-assigned monotonic ids and created_at, labels live on issues and
##! pull requests, and GraphQL state reads return labeled items and their comments. Legacy claim
##! refs can be injected for migrate, and GraphQL `updateRefs` deletes a ref only while
##! `beforeOid` still matches it. Comments and matching refs are paged with `Link` headers.
##! Numbers below 500 are issues, numbers below 900 are pull requests, and higher numbers do
##! not exist. `POST _fake/control` holds comment reads until several arrive, shrinks pages,
##! moves refs, injects legacy refs, configures changes state, or breaks routes.

use intent
use test_support.fake_http as fake

type Commit = {message: Str, tree: Str, parents: List[Str], author: Any}

type Note = {
  repository: Str,
  number: Str,
  id: Int,
  body: Str,
  created_at: Str?,
  updated_at: Str?,
  association: Str,
  login: Str,
}

type World = {
  commits: Map[Str, Commit],
  refs: Map[Str, Str],
  move_refs: Map[Str, Str],
  labels: List[Str],
  marks: Map[Str, List[Str]],
  notes: List[Note],
  log: List[Str],
  broken: Str?,
  barrier: Int,
  next_id: Int,
  hide_reads: Int,
  list_lag: Bool,
  unlisted: List[Str],
  newest_hidden: Int,
  post_on_delete: Str?,
  post_on_patch: Str?,
  replace_on_patch: Str?,
  post_on_unlabel: Str?,
  ignore_label: Bool,
  drop_post_reply: Bool,
  search_limits: List[Int],
  base: Str,
  page: Int,
  changes: intent.Object,
  issues: Map[Str, intent.Object],
  statuses: Map[Str, List[Int]],
}

type Request = fake.Request

type Response = {status: Int, value: Any, link: Str?, date: Str?}

type Served = {world: World, response: Response}

type Waiting = {connection: TcpConnection, response: Response}

pure server_date(world: World) -> Str? {
  if let Ok(found) = intent.field(world.changes, "date").require(Str) { found } else { null }
}

pure answer(world: World, status: Int, value: Any) -> Served {
  Served(world:, response: Response(status:, value:, link: null, date: server_date(world)))
}

pure refuse(world: World, status: Int, message: Str) -> Served {
  answer(world, status, {message})
}

pure reference(name: Str, sha: Str) -> intent.Object {
  {ref: f"refs/{name}", object: {sha, type: "commit"}}
}

pure update_refs(world: World, request: Request) -> Result[Served] {
  let input = intent.object_at(intent.object_at(request.body, "variables")?, "input")?
  let repository = intent.field(input, "repositoryId").require(Str)?[2..]
  let update = intent.field(input, "refUpdates").require(List[intent.Object])?[0]
  let key = f"{repository} {intent.field(update, "name").require(Str)?[5..]}"
  var next = world
  if key in next.move_refs {
    next.refs = next.refs.set(key, next.move_refs.get(key)?)
    next.move_refs = next.move_refs.remove(key)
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

pure git_route(world: World, repository: Str, parts: List[Str], query: Str) -> Result[Served] {
  let kind = parts[0]
  if kind == "trees" and parts.len() > 1 {
    let trees: intent.Object = intent.field(world.changes, "trees").require(intent.Object) ?? {}
    guard let entries = intent.field(trees, parts[1]).require(List[intent.Object]) else {
      return Ok(refuse(world, 404, "Not Found"))
    }
    let truncated = parts[1] in (intent.field(world.changes, "truncated_trees").require(List[Str]) ?? [])
    return Ok(answer(world, 200, {sha: parts[1], tree: entries, truncated}))
  }

  if kind == "ref" and parts.len() > 1 {
    let ref = parts[1..].join("/")
    guard let sha = world.refs.get(f"{repository} {ref}") else {
      return Ok(refuse(world, 404, "Not Found"))
    }
    return Ok(answer(world, 200, {ref: f"refs/{ref}", object: {sha}}))
  }

  if kind == "commits" and parts.len() > 1 {
    return Ok(refuse(world, 404, "Not Found")) when parts[1] not in world.commits
    let found = world.commits.get(parts[1])?
    return Ok(answer(world, 200, {sha: parts[1], message: found.message}))
  }

  return Ok(matching(world, repository, parts, query)?) when kind == "matching-refs"
  Ok(refuse(world, 404, "Not Found"))
}

pure body_claim_time(body: Str, key = "acquired_at") -> Str {
  let lines = body.split("\n")
  var inside = false
  var payload = []
  for line in lines {
    let trimmed = line.trim()
    if ! inside and trimmed == "```json" {
      inside = true
      continue
    }

    break when inside and trimmed == "```"

    if inside {
      payload = [@payload, line]
    }
  }

  return "" when payload.is_empty()
  let empty: intent.Object = {}
  let document = if let Ok(value) = codec.decode("json", payload.join("\n")) {
    value.require(intent.Object) ?? empty
  } else {
    empty
  }
  intent.field(document, key).require(Str) ?? ""
}

pure comment_page(query: Str) -> Result[intent.Object] {
  var page = 1
  var size = 30
  for pair in query.split("&") {
    let fields = pair.split("=")
    if fields.len() > 1 {
      if fields[0] == "per_page" {
        page = page
        size = fields[1] as Int
      } else if fields[0] == "page" {
        page = fields[1] as Int
      }
    }
  }

  Ok({page, size})
}

# GitHub's last-edit time for a comment: the claim's own `renewed_at`, as from a client whose
# clock is right, unless the request sets `updated_at` to model a client clock that is off.
pure edited_time(request: intent.Object, body: Str) -> Str {
  intent.field(request, "updated_at").require(Str) ?? body_claim_time(body, key: "renewed_at")
}

pure rest_note(note: Note) -> intent.Object {
  {
    id: note.id,
    body: note.body,
    created_at: note.created_at,
    updated_at: note.updated_at,
    author_association: note.association,
    user: {login: note.login},
  }
}

pure add_note(world: World, repository: Str, number: Str, request: intent.Object) -> Result[World] {
  let body = intent.field(request, "body").require(Str)?
  let note = Note(
    repository:,
    number:,
    id: world.next_id + 1,
    body:,
    created_at: body_claim_time(body),
    updated_at: edited_time(request, body),
    association: intent.field(request, "author_association").require(Str) ?? "MEMBER",
    login: intent.field(request, "login").require(Str) ?? "fleet-bot",
  )
  var next = world
  next.next_id = note.id
  next.notes = [@next.notes, note]
  Ok(next)
}

# GitHub attaches an existing repository label in its own case, whatever case a request names.
pure label_case(world: World, repository: Str, name: Str) -> Str {
  let prefix = repository + " "
  for key in world.labels {
    let label = key[prefix.count_chars()..]
    return label when key.starts_with(prefix) and label.lower() == name.lower()
  }

  name
}

pure issue_card(world: World, key: Str, card: intent.Object) -> intent.Object {
  let labels = [{name} for name in world.marks.get(key) ?? []]
  card.set("labels", labels)
}

pure mirror_issues(world: World, repository: Str, query: Str, request: Request) -> Result[Served] {
  if request.method == "POST" {
    let previous = [
      intent.field(row.value, "number").require(Int)?
      for row in world.issues
      if row.key.starts_with(repository + "#")
    ]
    var number = 1
    for existing in previous {
      number = existing + 1 when number <= existing
    }

    let key = f"{repository}#{number}"
    let issue: intent.Object = {
      number,
      state: "open",
      author_association: "NONE",
      user: {login: "fleet-bot"},
      title: intent.field(request.body, "title").require(Str)?,
      body: intent.field(request.body, "body").require(Str)?,
    }
    var next = world
    next.marks[key] = [
      label_case(world, repository, name)
      for name in intent.field(request.body, "labels").require(List[Str])?
    ]
    next.issues[key] = issue
    next.unlisted = [@next.unlisted, key] when world.list_lag
    return Ok(answer(next, 201, issue_card(next, key, issue)))
  }

  let rows = [
    issue_card(world, entry.key, entry.value)
    for entry in world.issues
    if entry.key.starts_with(repository + "#")
      and entry.key not in world.unlisted
      and query_value(query, "labels").lower() in [name.lower() for name in world.marks.get(entry.key) ?? []]
  ]
  let size = if world.page > 0 { world.page } else { 100 }
  let page = query_value(query, "page").parse_uint() ?? 1
  let start = (page - 1) * size
  var served = answer(world, 200, rows[start..start + size])
  if start + size < rows.len() {
    served.response.link = f"<{world.base}/repos/{repository}/issues?state=all&labels=todo&per_page=100&page={page + 1}>; rel=\"next\""
  }

  Ok(served)
}

pure issue_route(world: World, repository: Str, parts: List[Str], query: Str, request: Request) -> Result[Served] {
  return mirror_issues(world, repository, query, request) when parts.is_empty()
  if parts[0] == "comments" {
    let id = parts[1] as Int
    if request.method == "DELETE" {
      let existing = [note for note in world.notes if note.id == id]
      return Ok(refuse(world, 404, "Not Found")) when existing.is_empty()
      var next = world
      next.notes = [note for note in world.notes if note.id != id]
      if let body = next.post_on_delete {
        next.post_on_delete = null
        next = add_note(next, repository, existing[0].number, {body})?
      }

      return Ok(answer(next, 204, {}))
    }

    let body = intent.field(request.body, "body").require(Str)?
    let existing = [note for note in world.notes if note.id == id]
    return Ok(refuse(world, 404, "Not Found")) when existing.is_empty()
    var updated = existing[0]
    updated.body = body
    updated.updated_at = edited_time(request.body, body)
    var next = world
    if let posted = next.post_on_patch {
      next.post_on_patch = null
      next = add_note(next, repository, existing[0].number, {body: posted})?
    }

    let accepted = rest_note(updated)
    if let replacement = next.replace_on_patch {
      next.replace_on_patch = null
      updated.body = replacement
      updated.updated_at = edited_time({}, replacement)
    }

    next.notes = [if note.id == id { updated } else { note } for note in next.notes]
    return Ok(answer(next, 200, accepted))
  }

  let number = parts[0]
  let target = f"{repository}#{number}"
  if parts.len() == 1 {
    if let Ok(current) = world.issues.get(target) {
      var next = world
      var issue = current
      if request.method == "PATCH" {
        for field in request.body {
          issue = issue.set(field.key, field.value)
        }

        next.issues[target] = issue
      }

      return Ok(answer(next, 200, issue_card(next, target, issue)))
    }

    let value = number as Int
    return Ok(refuse(world, 404, "Not Found")) when value >= 900
    let issue: intent.Object = {number: value}
    return Ok(answer(world, 200, if value >= 500 { issue.set("pull_request", {url: target}) } else { issue }))
  }

  var marks = world.marks.get(target) ?? []
  var next = world
  if parts[1] == "labels" {
    return Ok(answer(next, 200, [{name} for name in marks])) when request.method == "GET"
    if request.method == "DELETE" {
      return Ok(refuse(world, 404, "Label does not exist")) when parts[2] not in marks
      next.marks[target] = [name for name in marks if name != parts[2]]
      if let body = next.post_on_unlabel {
        next.post_on_unlabel = null
        next = add_note(next, repository, number, {body})?
      }

      return Ok(answer(next, 200, []))
    }

    return Ok(answer(next, 200, [])) when next.ignore_label
    for requested in intent.field(request.body, "labels").require(List[Str])? {
      let name = label_case(world, repository, requested)
      marks = [@marks, name] when name not in marks
    }

    next.marks[target] = marks
    return Ok(answer(next, 200, []))
  }

  if request.method == "POST" {
    next = add_note(world, repository, number, request.body)?
    next.newest_hidden = next.hide_reads
    return Ok(answer(next, 201, rest_note(next.notes[-1])))
  }

  var posted = [note for note in world.notes if note.repository == repository and note.number == number]
  if world.newest_hidden > 0 and ! posted.is_empty() and posted[-1].id == world.next_id {
    posted = posted[..-1]
    next.newest_hidden -= 1
  }

  let paging = comment_page(query)?
  let page = intent.field(paging, "page").require(Int)?
  let size = intent.field(paging, "size").require(Int)?
  let shown = if world.page > 0 and world.page < size { world.page } else { size }
  let start = (page - 1) * shown
  let end = if start + shown < posted.len() { start + shown } else { posted.len() }
  let rows = if start >= posted.len() {
    []
  } else {
    [rest_note(note) for note in posted[start..end]]
  }
  var served = answer(next, 200, rows)
  if end < posted.len() {
    let following = f"{world.base}/repos/{repository}/issues/{number}/comments"
    served.response.link = f"<{following}?per_page={size}&page={page + 1}>; rel=\"next\""
  }

  Ok(served)
}

pure control(world: World, request: Request) -> Result[Served] {
  var next = world
  if "issues" in request.body {
    let seeds = intent.field(request.body, "issues").require(Map[Str, intent.Object])?
    for issue in seeds {
      next.issues[issue.key] = issue.value
      next.marks[issue.key] = intent.field(issue.value, "labels").require(List[Str])?
    }
  }

  if "statuses" in request.body {
    next.statuses = intent.field(request.body, "statuses").require()?
  }

  if "barrier" in request.body {
    next.barrier = intent.field(request.body, "barrier").require(Int)?
  }

  if "list_lag" in request.body {
    next.list_lag = intent.field(request.body, "list_lag").require(Bool)?
  }

  if "hide_reads" in request.body {
    next.hide_reads = intent.field(request.body, "hide_reads").require(Int)?
  }

  if "post_on_delete" in request.body {
    next.post_on_delete = intent.field(request.body, "post_on_delete").require(Str)?
  }

  if "post_on_patch" in request.body {
    next.post_on_patch = intent.field(request.body, "post_on_patch").require(Str)?
  }

  if "replace_on_patch" in request.body {
    next.replace_on_patch = intent.field(request.body, "replace_on_patch").require(Str)?
  }

  if "post_on_unlabel" in request.body {
    next.post_on_unlabel = intent.field(request.body, "post_on_unlabel").require(Str)?
  }

  if "ignore_label" in request.body {
    next.ignore_label = intent.field(request.body, "ignore_label").require(Bool)?
  }

  if "drop_post_reply" in request.body {
    next.drop_post_reply = intent.field(request.body, "drop_post_reply").require(Bool)?
  }

  if "search_limits" in request.body {
    next.search_limits = intent.field(request.body, "search_limits").require(List[Int])?
  }

  if "page" in request.body {
    next.page = intent.field(request.body, "page").require(Int)?
  }

  if "broken" in request.body {
    if let Ok(found) = intent.field(request.body, "broken").require(Str) {
      next.broken = found
    } else {
      next.broken = null
    }
  }

  if "changes" in request.body {
    if let Ok(found) = intent.field(request.body, "changes").require(intent.Object) {
      next.changes = found
    }
  }

  if "legacy" in request.body {
    let rows = intent.field(request.body, "legacy").require(List[intent.Object])?
    for row in rows {
      let repository = intent.field(row, "repository").require(Str)?
      let ref = intent.field(row, "ref").require(Str)?
      let sha = intent.field(row, "sha").require(Str)?
      let message = intent.field(row, "message").require(Str)?
      let author: intent.Object = {name: "fleet claim"}
      let stored_ref = if ref.starts_with("refs/") { ref[5..] } else { ref }
      next.commits = next.commits.set(sha, Commit(message:, tree: "", parents: [], author:))
      next.refs = next.refs.set(f"{repository} {stored_ref}", sha)
    }
  }

  if "move_refs" in request.body {
    let moves = intent.field(request.body, "move_refs").require(intent.Object)?
    for entry in moves {
      let sha = entry.value.require(Str)?
      next.move_refs = next.move_refs.set(entry.key, sha)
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

pure search_matches(raw: intent.Object, owner: Str, updated: Str, repo: Str) -> Bool {
  let repository = changes_text(raw, "repository") ?? ""
  if owner != "" {
    return false unless repository.starts_with(owner + "/")
  }

  if repo != "" {
    return false unless repository == repo
  }

  if updated != "" {
    let stamp_value = changes_text(raw, "updated_at") ?? changes_text(raw, "created_at") ?? ""
    let bounds = updated.split("..")
    return false when stamp_value < bounds[0]
    return false when bounds.len() == 2 and stamp_value > bounds[1]
  }

  true
}

pure updated_at(item: intent.Object) -> Str {
  changes_text(item, "updated_at") ?? ""
}

pure search_route(world: World, query: Str) -> Served {
  let terms = decode_query(query_value(query, "q")).split(" ")
  var owner = ""
  var updated = ""
  var repo = ""
  var wants_label = ""
  var kinds = []
  for term in terms {
    if term.starts_with("user:") {
      owner = term["user:".count_chars()..]
    } else if term.starts_with("updated:>=") {
      updated = term["updated:>=".count_chars()..]
    } else if term.starts_with("updated:") {
      updated = term["updated:".count_chars()..]
    } else if term.starts_with("repo:") {
      repo = term["repo:".count_chars()..]
    } else if term.starts_with("label:") {
      wants_label = term["label:".count_chars()..]
    } else if term in ["is:issue", "is:pull-request"] {
      kinds = [@kinds, term]
    }
  }

  # GitHub's answer to an app's user token when the query names no kind.
  return refuse(world, 422, "Query must include 'is:issue' or 'is:pull-request'") when kinds.is_empty()

  var all: List[intent.Object] = []
  if wants_label != "" {
    for item in world.marks {
      let fields = item.key.split("#")
      continue unless fields.len() == 2 and wants_label in item.value
      let number = fields[1].parse_uint() ?? 0
      continue when number == 0
      let repository = fields[0]
      continue when repo != "" and repository != repo
      continue when owner != "" and ! repository.starts_with(owner + "/")
      let raw: intent.Object = {
        repository,
        number,
        pull: number >= 500,
        title: f"Claimed {number}",
        created_at: "",
        updated_at: "",
      }
      all = [@all, search_item(world, raw)]
    }
  } else {
    all = [
      search_item(world, raw)
      for raw in changes_rows(world, "issues")
      if search_matches(raw, owner, updated, repo)
    ]
  }

  all = [item for item in all if (if "pull_request" in item { "is:pull-request" } else { "is:issue" }) in kinds]

  if query_value(query, "sort") == "updated" and query_value(query, "order") == "desc" {
    all = all |> sort-by(updated_at, desc: true) |> collect()
  }

  let matched = all.len()
  # GitHub returns no more than the first 1000 results of a search.
  let limit = intent.field(world.changes, "search_limit").require(Int) ?? 1000
  if matched > limit {
    all = all[..limit]
  }

  let requested = query_value(query, "per_page")
  let size = if requested == "" { 30 } else { requested.parse_uint() ?? 0 }
  let shown = if world.page > 0 and world.page < size { world.page } else { size }
  let page = if query_value(query, "page") == "" { 1 } else { query_value(query, "page").parse_uint() ?? 0 }
  let start = (page - 1) * shown
  let end = if start + shown < all.len() { start + shown } else { all.len() }
  let rows = if start >= all.len() { [] } else { all[start..end] }
  let total = intent.field(world.changes, "search_total").require(Int) ?? matched
  let incomplete_pages = intent.field(world.changes, "search_incomplete_pages").require(List[Int]) ?? []
  let incomplete = intent.field(world.changes, "search_incomplete") is true or page in incomplete_pages
  var served = answer(
    world,
    200,
    {total_count: total, incomplete_results: incomplete, items: rows},
  )
  if start + shown < all.len() {
    let q = query_value(query, "q")
    let order = if query_value(query, "sort") == "updated" { "&sort=updated&order=desc" } else { "" }
    let next = f"{world.base}/search/issues?q={q}&per_page={size}{order}&page={page + 1}"
    served.response.link = f"<{next}>; rel=\"next\""
  }

  # One issue is updated while its search is read page by page.
  if let Ok(bump) = intent.field(world.changes, "bump_after_search").require(intent.Object) {
    let issues = [
      if intent.field(raw, "number") == intent.field(bump, "number") {
        raw.set("updated_at", intent.field(bump, "updated_at"))
      } else {
        raw
      }
      for raw in changes_rows(world, "issues")
    ]
    served.world.changes = world.changes.set("issues", issues).set("bump_after_search", null)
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

pure claim_comments(world: World, repository: Str, number: Str) -> List[intent.Object] {
  [{
    databaseId: note.id,
    body: note.body,
    createdAt: note.created_at,
    updatedAt: note.updated_at,
    authorAssociation: note.association,
    author: {login: note.login},
  } for note in world.notes if note.repository == repository and note.number == number]
}

pure claim_items(world: World, repository: Str, pull: Bool) -> List[intent.Object] {
  var rows: List[intent.Object] = []
  for item in world.marks {
    let fields = item.key.split("#")
    continue unless fields.len() == 2 and fields[0] == repository and "claimed" in item.value
    let number = fields[1]
    let is_pull = (number.parse_uint() ?? 0) >= 500
    continue unless is_pull == pull
    let comments = claim_comments(world, repository, number)
    rows = [
      @rows,
      {
        number: number.parse_uint() ?? 0,
        comments: {
          pageInfo: {
            hasNextPage: comments.len() > 100,
          },
          nodes: comments[..100],
        },
      },
    ]
  }

  rows
}

pure repository_config(world: World, repository: Str) -> intent.Object? {
  for raw in changes_rows(world, "repos") {
    return raw when changes_text(raw, "full_name") == repository
  }

  null
}

# The page of a list that a query asks for: `list(first: N, after: "OFFSET")` among its arguments.
pure list_page(query: Str, list: Str, rows: List[intent.Object], more: Bool) -> intent.Object {
  let form = rx"""(\w+)\(([^()]*)\)"""
  for hit in form.find(query) {
    let parts = form.captures(hit.text)
    continue unless parts[1] == list
    let count = rx"first: (\d+)".captures(parts[2])[1].parse_uint() ?? 0
    let after = rx"""after: "(\d+)\b"""
    let start = if after.matches(parts[2]) { after.captures(parts[2])[1].parse_uint() ?? 0 } else { 0 }
    let end = start + count
    return {pageInfo: {hasNextPage: more or rows.len() > end, endCursor: f"{end}"}, nodes: rows[start..][..count]}
  }

  {pageInfo: {hasNextPage: false}, nodes: []}
}

pure graphql_repositories(world: World, query: Str) -> intent.Object {
  let alias_form = rx"""(r\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\)"""
  var data: intent.Object = {viewer: {login: "fleet-bot"}}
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
    data = data.set(
      alias,
      {
        defaultBranchRef: {target: {oid: changes_text(config, "head") ?? ""}},
        releases: list_page(query, "releases", releases, intent.field(config, "releases_more") is true),
        issues: list_page(query, "issues", claim_items(world, repository, false), false),
        pullRequests: list_page(query, "pullRequests", claim_items(world, repository, true), false),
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
          issues: world.issues,
        },
      ),
    )
  }

  return Ok(refuse(world, 401, "Bad credentials")) when request.token != "Bearer test-token"
  var next = world
  let event = f"{request.method} {request.path}"
  next.log = [@next.log, event]
  let statuses = next.statuses.get(event) ?? []
  if ! statuses.is_empty() {
    next.statuses[event] = statuses[1..]
    let status = statuses[0]
    let message = if status == 429 { "secondary rate limit" } else { "injected refusal" }
    return Ok(refuse(next, status, message))
  }

  if next.broken != null and next.broken in request.path {
    return Ok(refuse(next, 500, "injected failure"))
  }

  return Ok(graphql_route(next, request)?) when parts == ["graphql"]
  return Ok(answer(next, 200, {login: "fleet-bot"})) when parts == ["user"]
  if parts == ["search", "issues"] and ! next.search_limits.is_empty() {
    let status = next.search_limits[0]
    next.search_limits = next.search_limits[1..]
    return Ok(refuse(next, status, "rate limited"))
  }

  return Ok(search_route(next, query)) when parts == ["search", "issues"]
  return Ok(refuse(next, 404, "Not Found")) when parts.len() < 3 or parts[0] != "repos"
  let repository = f"{parts[1]}/{parts[2]}"
  if parts.len() == 3 {
    let configured = repository_config(next, repository) ?? {}
    return Ok(
      answer(
        next,
        200,
        {
          node_id: f"R:{repository}",
          default_branch: "main",
          archived: intent.field(configured, "archived").require(Bool) ?? false,
          has_issues: intent.field(configured, "has_issues").require(Bool) ?? true,
        },
      ),
    )
  }

  let section = parts[3]
  let rest = parts[4..]
  if section == "contents" and rest == ["work", "tickets"] {
    return Ok(answer(next, 200, [])) when intent.field(next.changes, "typed_source") is true
    return Ok(refuse(next, 404, "Not Found"))
  }
  if section == "contents" and rest == ["TODO.md"] {
    guard let source = intent.field(next.changes, "todo_source").require(Str) else {
      return Ok(refuse(next, 404, "Not Found"))
    }
    return Ok(answer(next, 200, {encoding: "base64", content: bytes.from_text(source).base64()}))
  }

  if section == "compare" and rest.len() == 1 {
    return Ok(compare_route(next, repository, rest[0]))
  }

  return Ok(git_route(next, repository, rest, query)?) when section == "git"
  return Ok(issue_route(next, repository, rest, query, request)?) when section == "issues"
  if section == "labels" {
    if request.method == "POST" {
      let name = intent.field(request.body, "name").require(Str)?
      let key = f"{repository} {name}"
      return Ok(refuse(next, 422, "Validation Failed")) when key in next.labels
      next.labels = [@next.labels, key]
      return Ok(answer(next, 201, {name}))
    }

    if rest.is_empty() {
      let prefix = repository + " "
      let labels = [{name: key[prefix.count_chars()..]} for key in next.labels if key.starts_with(prefix)]
      return Ok(answer(next, 200, labels))
    }

    return Ok(refuse(next, 404, "Not Found")) when f"{repository} {rest[0]}" not in next.labels
    return Ok(answer(next, 200, {name: rest[0]}))
  }

  Ok(refuse(next, 404, "Not Found"))
}

proc reply(connection: TcpConnection, response: Response) {
  let body = if response.status == 204 { "" } else { codec.encode("json", response.value)? }
  var headers: List[Str] = ["Content-Type: application/json"]
  if let link = response.link {
    headers += [f"Link: {link}"]
  }

  if let date = response.date {
    headers += [f"Date: {date}"]
  }

  let error_row = response.value.require(intent.Object) ?? {}
  let limited = response.status == 429 or intent.field(error_row, "message") is "rate limited"
  if limited {
    headers += ["Retry-After: 0"]
  }

  fake.reply(connection, fake.Response(status: response.status, body: bytes.from_text(body), headers:))
  Ok()
}

cli main(port_file: Path) {
  let listener = fake.listen(port_file)?
  let port = listener.port
  var world = World(
    commits: {},
    refs: {},
    move_refs: {},
    labels: [],
    marks: {},
    notes: [],
    log: [],
    broken: null,
    barrier: 0,
    next_id: 0,
    hide_reads: 0,
    list_lag: false,
    unlisted: [],
    newest_hidden: 0,
    post_on_delete: null,
    post_on_patch: null,
    replace_on_patch: null,
    post_on_unlabel: null,
    ignore_label: false,
    drop_post_reply: false,
    search_limits: [],
    base: f"http://127.0.0.1:{port}",
    page: 0,
    changes: {},
    issues: {},
    statuses: {},
  )
  var waiting: List[Waiting] = []
  loop {
    let connection = listener.accept()?
    let request = fake.receive(connection)?
    let served = route(world, request)?
    world = served.world
    if world.drop_post_reply and request.method == "POST" and request.path.ends_with("/comments") and served.response.status == 201 {
      world.drop_post_reply = false
      connection.close()
      continue
    }

    if world.barrier > 0 and request.method == "GET" and "/comments" in request.path {
      waiting += [Waiting(connection:, response: served.response)]
      if waiting.len() == world.barrier {
        for held in waiting {
          reply(held.connection, held.response)
        }

        waiting = []
        world.barrier = 0
      }
    } else {
      reply(connection, served.response)
    }
  }
}
