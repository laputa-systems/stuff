##! A read-only delta feed of external fleet activity since a cursor: pull requests and issues,
##! default-branch commit ranges touching coordination files, releases and claims.

use claims
use github
use intent
use pulls

## The version of the `--json` output.
export const schema = "stuff.fleet.changes.v1"

## The version of the stored cursor.
export const cursor_schema = "stuff.fleet.changes-cursor.v3"

## Seconds before the read time used for a read without a cursor or --since.
export const default_window = 86400

## Seconds before now a read stops, settling GitHub's eventual consistency.
export const settling_margin = 120

const compare_file_limit = 300
const page_limit = 100
const release_order = "orderBy: {field: CREATED_AT, direction: DESC}"
const release_fields = "pageInfo { hasNextPage endCursor } nodes { tagName name url publishedAt }"
const claim_label = "labels: [\"claimed\"], first: 100"
const claim_fields = "pageInfo { hasNextPage endCursor } nodes { number comments(first: 100) { pageInfo { hasNextPage } "
  + "nodes { databaseId body createdAt updatedAt authorAssociation author { login } } } }"
const state_fields = "defaultBranchRef { target { ... on Commit { oid } } } "
  + "releases(first: 10, " + release_order + ") { " + release_fields + " } "
  + "issues(" + claim_label + ") { " + claim_fields + " } "
  + "pullRequests(" + claim_label + ") { " + claim_fields + " }"

## The repository filter stored with a cursor and a pending read.
export type Scope = {repos: List[Str], owners: List[Str], tags: List[Str]}

## One claim comment known at a read, kept as the next read's baseline.
export type ClaimMark = {
  comment: Int,
  claimant: Str,
  expires_at: Str,
  created_at: Str,
  summary: Str?,
}

type CursorV2 = {schema: Str, claimant: Str, scope: Scope, as_of: Str, heads: Map[Str, Str]}

## The last acknowledged read for one claimant.
export type Cursor = {
  schema: Str,
  claimant: Str,
  scope: Scope,
  as_of: Str,
  heads: Map[Str, Str],
  claims: Map[Str, List[ClaimMark]],
}

## The most recent read, waiting for review and --ack.
export type Pending = {
  as_of: Str,
  since: Str,
  scope: Scope,
  complete: Bool,
  heads: Map[Str, Str],
  claims: Map[Str, List[ClaimMark]],
}

## The read window, its baseline heads and claims, and any note about an ignored cursor.
export type Window = {since: Int, heads: Map[Str, Str], claims: Map[Str, List[ClaimMark]], notes: List[Str]}

## The changes, counts, errors, scope and current heads of one read.
export type Report = {
  as_of: Str,
  since: Str,
  repositories: List[Str],
  counts: Map[Str, Int],
  errors: Map[Str, Str],
  changes: List[intent.Object],
  heads: Map[Str, Str],
  claims: Map[Str, List[ClaimMark]],
}

## One release reported by the repository state query.
export type ReleaseItem = {tag: Str, name: Str, url: Str, published_at: Str?}

## One claim comment found on a labeled issue or pull request.
export type ClaimItem = claims.Tip

## One repository's state read from GitHub, or the problem that prevented reading it.
## `releases` holds the newest ones; the older ones follow `releases_after`.
export type StateRead = {
  repository: Str,
  head: Str,
  releases: List[ReleaseItem],
  releases_after: Str?,
  claims: List[ClaimItem],
  error: Str?,
}

## One batched state read and GitHub's Date header as epoch seconds when reported.
export type StateBatch = {reads: List[StateRead], date: Int?}

type ReadyCandidate = {repository: Str, number: Int, title: Str, url: Str, node_id: Str}

type Event = {
  repository: Str,
  kind: Str,
  stamp: Str,
  at: Int,
  ref: Str,
  title: Str,
  url: Str,
  count: Int?,
  coordination_files: List[Str]?,
}

type Classified = {events: List[Event], candidates: List[ReadyCandidate]}

type OwnerSearch = {events: List[Event], candidates: List[ReadyCandidate], error: Str?}

type Timed = {events: List[Event], errors: Map[Str, Str]}

type CompareJob = {repository: Str, before: Str, after: Str}

type EventOrder = {at: Int, repository: Str, kind: Str, ref: Str}

## Checksum-free canonical form of a selection filter.
export pure scope(repos: List[Str], owners: List[Str], tags: List[Str]) -> Scope {
  Scope(repos: sorted_unique(repos, true), owners: sorted_unique(owners, true), tags: sorted_unique(tags, false))
}

## Whether two selections name the same filter.
export pure same_scope(a: Scope, b: Scope) -> Bool {
  a.repos == b.repos and a.owners == b.owners and a.tags == b.tags
}

pure sorted_unique(values: List[Str], lower: Bool) -> List[Str] {
  var seen: Map[Str, Bool] = {}
  for value in values {
    let key = if lower { value.lower() } else { value }
    seen = seen.set(key, true)
  }

  [item.key for item in seen] |> sort |> collect()
}

## Locate one claimant's acknowledged cursor under the user state directory.
export pure cursor_file(claimant: Str, root: Str) -> Path {
  fp"{root}/stuff/fleet-changes/{claimant}.json"
}

## Locate one claimant's pending read beside its cursor.
export pure pending_file(claimant: Str, root: Str) -> Path {
  fp"{root}/stuff/fleet-changes/{claimant}.pending.json"
}

## Read an RFC 3339 time with any offset as epoch seconds.
export proc parse_stamp(text: Str) [time, error] -> Result[Int, Error] {
  let form = rx"^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?([Zz]|[+-]\d{2}:\d{2})$"
  fail f"'{text}' is not an RFC 3339 time" unless form.matches(text)
  let parts = form.captures(text)
  let nanoseconds = time.from_calendar(
    parts[1] as Int,
    parts[2] as Int,
    parts[3] as Int,
    hour: parts[4] as Int,
    minute: parts[5] as Int,
    second: parts[6] as Int,
    utc: true,
  )?
  let zone = parts[7]
  return Ok(nanoseconds / 1000000000) when zone == "Z" or zone == "z"
  let sign = if zone.starts_with("-") { -1 } else { 1 }
  let hours = zone[1..3] as Int
  let minutes = zone[4..6] as Int
  fail f"'{text}' has an invalid RFC 3339 offset" when hours > 23 or minutes > 59
  Ok(nanoseconds / 1000000000 - sign * (hours * 3600 + minutes * 60))
}

## Read a claimant's cursor, or null when none has been written. Another claimant's cursor is refused,
## so an interrupted run cannot resume under a borrowed identity.
export proc read_cursor(location: Path, claimant: Str) [fs, time, error] -> Result[Cursor?, Error] {
  let found = stored_cursor(location)?
  if found != null {
    fail f"cursor {location} belongs to a different claimant" unless found.claimant == claimant
  }
  Ok(found)
}

proc stored_cursor(location: Path) [fs, time, error] -> Result[Cursor?, Error] {
  let result = codec.read("json", location)
  if let Err(problem) = result {
    return Ok(null) when problem is NotFound
    fail f"cursor {location} is unreadable: {problem.message}"
  } else if let Ok(value) = result {
    if let Ok(found) = value.require(Cursor) {
      if found.schema == cursor_schema {
        let _ = parse_stamp(found.as_of)?
        return Ok(found)
      }
    }

    if let Ok(previous) = value.require(CursorV2) {
      if previous.schema == "stuff.fleet.changes-cursor.v2" {
        let _ = parse_stamp(previous.as_of)?
        return Ok(
          Cursor(
            schema: cursor_schema,
            claimant: previous.claimant,
            scope: previous.scope,
            as_of: previous.as_of,
            heads: previous.heads,
            claims: {},
          ),
        )
      }
    }

    fail f"cursor {location} has an unsupported format"
  } else {
    Ok(null)
  }
}

## A delayed acknowledgement must not rewind a newer durable observation.
export proc write_cursor(location: Path, cursor: Cursor) [fs, time, error] -> Result[Unit, Error] {
  let at = parse_stamp(cursor.as_of)?
  if let previous = read_cursor(location, cursor.claimant)? {
    let before = parse_stamp(previous.as_of)?
    fail "acknowledgement predates the cursor" when at < before
    return when previous == cursor
  }
  location.parent().mkdir()
  location.write_atomic(codec.encode("json", cursor)? + "\n")
  Ok()
}

## Read the pending record for a claimant, or null when there is none.
export proc read_pending(location: Path) [fs, time, error] -> Result[Pending?, Error] {
  let result = codec.read("json", location)
  if let Err(problem) = result {
    return Ok(null) when problem is NotFound
    fail f"pending read {location} is unreadable: {problem.message}"
  } else if let Ok(value) = result {
    guard let found = value.require(Pending) else {
      fail f"pending read {location} has an unsupported format"
    }

    let _ = parse_stamp(found.as_of)?
    let _ = parse_stamp(found.since)?
    Ok(found)
  } else {
    Ok(null)
  }
}

## Atomically write the pending record for a read.
export proc write_pending(location: Path, pending: Pending) [fs, error] -> Result[Unit, Error] {
  location.parent().mkdir()
  location.write_atomic(codec.encode("json", pending)? + "\n")
  Ok()
}

## Resolve the read window, baseline heads and cursor notes for a selection.
export proc read_window(
  cursor: Cursor?,
  wanted: Scope,
  since: Str?,
  as_of: Int,
) [time, error] -> Result[Window, Error] {
  var notes = []
  var heads: Map[Str, Str] = {}
  var baseline: Map[Str, List[ClaimMark]] = {}
  var usable = cursor != null
  if cursor != null and ! same_scope(cursor.scope, wanted) {
    usable = false
    notes = [@notes, "cursor scope differs from this selection; using the last 24 hours"]
  }

  if cursor != null and usable {
    heads = cursor.heads
    baseline = cursor.claims
  }

  if since != null and since != "" {
    return Ok(Window(since: parse_stamp(since)?, heads:, claims: baseline, notes:))
  }

  if cursor != null and usable {
    return Ok(Window(since: parse_stamp(cursor.as_of)?, heads:, claims: baseline, notes:))
  }

  Ok(Window(since: as_of - default_window, heads:, claims: baseline, notes:))
}

proc at_window(stamp: Str?, since: Int, as_of: Int) -> Result[Int?, Error] {
  return Ok(null) when stamp == null
  let at = parse_stamp(stamp)?
  Ok(if at > since and at <= as_of { at } else { null })
}

pure query_escape(value: Str) -> Str {
  var out = value.replace("%", with: "%25")
  out = out.replace(" ", with: "+")
  out = out.replace(">", with: "%3E")
  out = out.replace("<", with: "%3C")
  out = out.replace("=", with: "%3D")
  out
}

pure add_error(errors: Map[Str, Str], repository: Str, message: Str) -> Map[Str, Str] {
  let prior = errors.get(repository) ?? ""
  if prior == "" {
    errors.set(repository, message)
  } else if message in prior {
    errors
  } else {
    errors.set(repository, prior + "; " + message)
  }
}

pure repository_of(item: intent.Object) -> Str? {
  let source = pulls.text(item, "repository_url")
  if source != null {
    let parts = source.split("/repos/")
    if parts.len() > 1 {
      let tail = parts[-1].split("?")[0]
      let trimmed = if tail.ends_with("/") { tail[..tail.count_chars() - 1] } else { tail }
      return trimmed when trimmed.split("/").len() == 2
    }
  }

  let page = pulls.text(item, "html_url") ?? ""
  let parts = page.split("/")
  return f"{parts[3]}/{parts[4]}" when parts.len() >= 5 and parts[2] == "github.com"
  null
}

pure coordination(file_path: Str) -> Bool {
  return true when file_path in ["docs/roadmap.md", "TODO.md", "AGENTS.md", "ROADMAP.md"]
  return true when file_path.starts_with("work/tickets/") or file_path.starts_with("work/decisions/")
  return false unless file_path.starts_with("docs/")
  let parts = file_path.split("/")
  let name = parts[-1]
  name.starts_with("roadmap") and name.ends_with(".md")
}

pure event(
  repository: Str,
  kind: Str,
  stamp: Str,
  at: Int,
  ref: Str,
  title: Str,
  url: Str,
  count: Int? = null,
  coordination_files: List[Str]? = null,
) -> Event {
  Event(repository:, kind:, stamp:, at:, ref:, title:, url:, count:, coordination_files:)
}

pure state_query(names: List[Str]) -> Result[Str] {
  var clauses = []
  for index, name in names {
    let parts = name.split("/")
    let owner = codec.encode("json", parts[0])?
    let repository = codec.encode("json", parts[1])?
    clauses = [
      @clauses,
      f"r{index}: repository(owner: {owner}, name: {repository}) " + "{" + state_fields + "}",
    ]
  }

  Ok("query { viewer { login } " + clauses.join(" ") + " }")
}

## The stable baseline key for a claim subject.
export pure subject_key(subject: claims.Subject) -> Str {
  let kind = if subject.kind == .Pull { "pull" } else { "issue" }
  f"{subject.repository}#{kind}/{subject.number}"
}

## Parse a baseline key written by `subject_key`.
export pure parse_subject_key(key: Str) -> Result[claims.Subject, Error] {
  let form = rx"^(.+)#(issue|pull)/([1-9][0-9]{0,9})$"
  fail f"invalid claim baseline key '{key}'" unless form.matches(key)
  let parts = form.captures(key)
  let kind: claims.Kind = if parts[2] == "pull" { .Pull } else { .Issue }
  Ok(claims.Subject(repository: parts[1], kind:, number: parts[3] as Int))
}

proc item_comments(
  connection: github.Client,
  subject: claims.Subject,
  comments: intent.Object,
  viewer: Str,
) -> Result[List[claims.Tip]] {
  if intent.field(pulls.child(comments, "pageInfo"), "hasNextPage") is true {
    return claims.comments_for(connection, subject, viewer)
  }

  let nodes = intent.field(comments, "nodes").require(List[intent.Object]) ?? []
  var items: List[claims.Tip] = []
  for comment in nodes {
    let association = pulls.text(comment, "authorAssociation") ?? ""
    let login = pulls.text(pulls.child(comment, "author"), "login") ?? ""
    continue unless claims.trusted(association, login, viewer)
    let body = pulls.text(comment, "body") ?? ""
    let parsed = claims.read_claim(subject, body, pulls.text(comment, "updatedAt"))
    guard let found = parsed else { return claims.comments_for(connection, subject, viewer) }
    if let claim = found {
      let number = intent.field(comment, "databaseId").require(Int)
      guard let id = number else { return claims.comments_for(connection, subject, viewer) }
      let created = pulls.text(comment, "createdAt")
      items = [@items, claims.Tip(claim:, id:, created_at: created)]
    }
  }

  Ok(items)
}

# Where the page after this one starts, or null on the last page.
pure page_end(found: intent.Object) -> Result[Str?] {
  let page = pulls.child(found, "pageInfo")
  return Ok(null) unless intent.field(page, "hasNextPage") is true
  let after = pulls.text(page, "endCursor")
  fail "GitHub did not say where the next page starts" when after == null
  Ok(after)
}

# One more page of a list in a repository's state.
proc next_page(
  connection: github.Client,
  repository: Str,
  list: Str,
  arguments: Str,
  fields: Str,
  after: Str,
) -> Result[intent.Object] {
  let parts = repository.split("/")
  let owner = codec.encode("json", parts[0])?
  let name = codec.encode("json", parts[1])?
  let start = codec.encode("json", after)?
  let selection = f"{list}({arguments}, after: {start}) " + "{ " + fields + " }"
  let query = "query { " + f"r0: repository(owner: {owner}, name: {name}) " + "{ " + selection + " } }"
  let answer = github.exchange(connection, [github.Call(path: "graphql", query:)])?[0]
  if let problem = answer.error {
    fail problem
  }

  let response = answer.value.require(intent.Object)?
  let reported = intent.field(response, "errors").require(List[intent.Object]) ?? []
  fail pulls.text(reported[0], "message") ?? github.inaccessible when ! reported.is_empty()
  let found = pulls.child(pulls.child(pulls.child(response, "data"), "r0"), list)
  let nodes = intent.field(found, "nodes").require(List[intent.Object]) ?? []
  fail "GitHub returned an empty page" when nodes.is_empty()
  Ok(found)
}

proc claim_connection(
  connection: github.Client,
  state: intent.Object,
  repository: Str,
  kind: claims.Kind,
  viewer: Str,
) -> Result[List[ClaimItem]] {
  let list = if kind == .Issue { "issues" } else { "pullRequests" }
  var page = pulls.child(state, list)
  var nodes = intent.field(page, "nodes").require(List[intent.Object]) ?? []
  for turn in range(page_limit) {
    guard let after = page_end(page)? else { break }
    fail f"claims are partial (first {page_limit} pages)" when turn == page_limit - 1
    page = next_page(connection, repository, list, claim_label, claim_fields, after)?
    nodes = nodes + (intent.field(page, "nodes").require(List[intent.Object]) ?? [])
  }

  var found: List[ClaimItem] = []
  var seen: Set[Int] = set.empty()
  for row in nodes {
    let number = intent.field(row, "number").require(Int)?
    continue when number in seen
    seen = seen.add(number)
    let subject = claims.Subject(repository:, kind:, number:)
    let tips = item_comments(connection, subject, pulls.child(row, "comments"), viewer)?
    found = found + tips
  }

  Ok(found)
}

type ReleasePage = {items: List[ReleaseItem], after: Str?}

pure release_page(repository: Str, found: intent.Object) -> Result[ReleasePage] {
  var items: List[ReleaseItem] = []
  for row in intent.field(found, "nodes").require(List[intent.Object]) ?? [] {
    let tag = pulls.text(row, "tagName") ?? ""
    fail "GitHub returned a release without a tag" when tag == ""
    let name = pulls.text(row, "name") ?? tag
    let url = pulls.text(row, "url") ?? f"https://github.com/{repository}/releases/tag/{tag}"
    items = [
      @items,
      ReleaseItem(tag:, name: if name == "" { tag } else { name }, url:, published_at: pulls.text(row, "publishedAt")),
    ]
  }

  Ok(ReleasePage(items:, after: page_end(found)?))
}

proc parse_state(connection: github.Client, repository: Str, node: intent.Object, viewer: Str) -> Result[StateRead] {
  let branch = pulls.child(node, "defaultBranchRef")
  let head = pulls.text(pulls.child(branch, "target"), "oid") ?? ""
  fail "GitHub did not report a default branch head" when head == ""
  let {items: releases, after: releases_after, ..} = release_page(repository, pulls.child(node, "releases"))?
  let issues = claim_connection(connection, node, repository, .Issue, viewer)?
  let pull_requests = claim_connection(connection, node, repository, .Pull, viewer)?
  Ok(StateRead(repository:, head:, releases:, releases_after:, claims: issues + pull_requests, error: null))
}

pure earliest(left: Int?, right: Int?) -> Int? {
  if let first = left {
    if let second = right {
      return if first < second { first } else { second }
    }

    return first
  }

  right
}

## Read batched repository state, returning GitHub's Date header when it reports one.
export proc repository_states(connection: github.Client, names: List[Str]) -> Result[StateBatch, Error] {
  var batches = []
  for indexes in github.batch_indices(names.len()) {
    batches = [@batches, [names[index] for index in indexes]]
  }

  let calls = [github.Call(path: "graphql", query: state_query(batch)?) for batch in batches]
  let answers = github.exchange(connection, calls)?
  var reads: List[StateRead] = []
  var date = null
  for position, batch in batches {
    let answer = answers[position]
    date = earliest(date, answer.date)
    var response: intent.Object = {}
    if let Ok(found) = answer.value.require(intent.Object) {
      response = found
    }

    let data = pulls.child(response, "data")
    let viewer = pulls.text(pulls.child(data, "viewer"), "login") ?? ""
    let reported = intent.field(response, "errors").require(List[intent.Object]) ?? []
    let aliases = [f"r{index}" for index in range(batch.len())]
    var failure = answer.error
    if failure == null and data.is_empty() {
      let messages = [pulls.text(row, "message") ?? "unknown error" for row in reported]
      failure = if messages.is_empty() { "GitHub GraphQL returned no data" } else { messages.join("; ") }
    }

    for index, name in batch {
      let refused = if failure != null { failure } else { github.root_errors(reported, f"r{index}", aliases) }
      if refused != null {
        reads = [
          @reads,
          StateRead(repository: name, head: "", releases: [], releases_after: null, claims: [], error: refused),
        ]
        continue
      }

      let node_value = intent.field(data, f"r{index}")
      let node = node_value.require(intent.Object)
      if let Ok(found) = node {
        let parsed = parse_state(connection, name, found, viewer)
        if let Ok(state) = parsed {
          reads = [@reads, state]
        } else if let Err(problem) = parsed {
          reads = [
            @reads,
            StateRead(
              repository: name,
              head: "",
              releases: [],
              releases_after: null,
              claims: [],
              error: problem.message,
            ),
          ]
        }
      } else {
        reads = [
          @reads,
          StateRead(
            repository: name,
            head: "",
            releases: [],
            releases_after: null,
            claims: [],
            error: github.inaccessible,
          ),
        ]
      }
    }
  }

  Ok(StateBatch(reads:, date:))
}

proc classify_search(items: List[intent.Object], names: List[Str], since: Int, as_of: Int) -> Result[Classified] {
  var events: List[Event] = []
  var candidates: List[ReadyCandidate] = []
  for item in items {
    guard let repository = repository_of(item) else { continue }
    continue unless repository in names
    let number = intent.field(item, "number").require(Int)?
    let title = pulls.text(item, "title") ?? ""
    let url = pulls.text(item, "html_url") ?? f"https://github.com/{repository}/issues/{number}"
    let created = pulls.text(item, "created_at")
    let closed = pulls.text(item, "closed_at")
    let ref = f"#{number}"
    let is_pull = "pull_request" in item
    var merged = null
    if is_pull {
      if let Ok(pr) = intent.field(item, "pull_request").require(intent.Object) {
        merged = pulls.text(pr, "merged_at")
      }
    }

    if let opened = at_window(created, since, as_of)? {
      events = [
        @events,
        event(repository, if is_pull { "pr_opened" } else { "issue_opened" }, created ?? "", opened, ref, title, url),
      ]
    }

    if is_pull {
      if let merged_at = at_window(merged, since, as_of)? {
        events = [@events, event(repository, "pr_merged", merged ?? "", merged_at, ref, title, url)]
      }

      if merged == null {
        if let closed_at = at_window(closed, since, as_of)? {
          events = [@events, event(repository, "pr_closed", closed ?? "", closed_at, ref, title, url)]
        }
      }

      let node_id = pulls.text(item, "node_id") ?? ""
      candidates = [@candidates, ReadyCandidate(repository:, number:, title:, url:, node_id:)]
    } else {
      if let closed_at = at_window(closed, since, as_of)? {
        events = [@events, event(repository, "issue_closed", closed ?? "", closed_at, ref, title, url)]
      }
    }
  }

  Ok(Classified(events:, candidates:))
}

proc ready_query(batch: List[ReadyCandidate]) -> Result[Str] {
  var clauses = []
  for index, candidate in batch {
    let id = codec.encode("json", candidate.node_id)?
    clauses = [
      @clauses,
      f"p{index}: node(id: {id}) "
        + "{ ... on PullRequest { timelineItems(itemTypes: [READY_FOR_REVIEW_EVENT], last: 100) "
        + "{ nodes { ... on ReadyForReviewEvent { createdAt } } } } }",
    ]
  }

  Ok("query { " + clauses.join(" ") + " }")
}

proc ready_events(
  connection: github.Client,
  candidates: List[ReadyCandidate],
  since: Int,
  as_of: Int,
) -> Result[Timed, Error] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  return Ok(Timed([], {})) when candidates.is_empty()
  var batches: List[List[ReadyCandidate]] = []
  for indexes in github.batch_indices(candidates.len()) {
    batches = [@batches, [candidates[index] for index in indexes]]
  }

  let calls = [github.Call(path: "graphql", query: ready_query(batch)?) for batch in batches]
  let answers = github.exchange(connection, calls)?
  for position, batch in batches {
    let answer = answers[position]
    var response: intent.Object = {}
    if let Ok(found) = answer.value.require(intent.Object) {
      response = found
    }

    let data = pulls.child(response, "data")
    let reported = intent.field(response, "errors").require(List[intent.Object]) ?? []
    let aliases = [f"p{index}" for index in range(batch.len())]
    var failure = answer.error
    if failure == null and data.is_empty() {
      let messages = [pulls.text(row, "message") ?? "unknown error" for row in reported]
      failure = if messages.is_empty() { "GitHub GraphQL returned no data" } else { messages.join("; ") }
    }

    for index, candidate in batch {
      let refused = if failure != null { failure } else { github.root_errors(reported, f"p{index}", aliases) }
      if refused != null {
        errors = add_error(errors, candidate.repository, f"ready timeline unread: {refused}")
        continue
      }

      let value = intent.field(data, f"p{index}")
      if let Ok(node) = value.require(intent.Object) {
        let nodes = intent.field(pulls.child(node, "timelineItems"), "nodes").require(List[intent.Object]) ?? []
        for row in nodes {
          let created = pulls.text(row, "createdAt")
          if let moment = at_window(created, since, as_of)? {
            events = [
              @events,
              event(
                candidate.repository,
                "pr_ready",
                created ?? "",
                moment,
                f"#{candidate.number}",
                candidate.title,
                candidate.url,
              ),
            ]
          }
        }
      } else {
        errors = add_error(errors, candidate.repository, "ready timeline unread: pull request not found")
      }
    }
  }

  Ok(Timed(events:, errors:))
}

type Search = {items: List[intent.Object], error: Str?}

# Every issue or pull request updated since a time. GitHub returns the first 1000 results of a
# search, so the next search ends at the oldest update that the one before it returned. An item
# updated in the meantime moves to the front of the list, so the front is then read again.
proc search_updated(connection: github.Client, filter: Str, since: Int) -> Result[Search] {
  var from = claims.stamp(since)?
  var end = null
  var newest = null
  var moved = false
  var found: Map[Str, intent.Object] = {}
  loop {
    let updated = if let oldest = end { f"{from}..{oldest}" } else { f">={from}" }
    let search = query_escape(f"{filter} updated:{updated}")
    let route = f"search/issues?q={search}&per_page=100&sort=updated&order=desc"
    let reply = github.fetch_search(connection, route, respect_limits: true)?
    if let problem = reply.problem {
      return Ok(Search(found.values(), problem))
    }

    guard let document = reply.value.require(intent.Object) else {
      return Ok(Search(found.values(), "GitHub returned an invalid search response"))
    }
    guard let items = intent.field(document, "items").require(List[intent.Object]) else {
      return Ok(Search(found.values(), "GitHub returned an invalid search response"))
    }
    let known = found.len()
    var urls: Set[Str] = set.empty()
    for item in items {
      let url = pulls.text(item, "html_url") ?? ""
      urls = urls.add(url)
      if url not in found {
        found = found.set(url, item)
      }
    }

    if intent.field(document, "incomplete_results") is true {
      return Ok(Search(found.values(), "GitHub search results were incomplete"))
    }

    if newest == null and ! items.is_empty() {
      newest = pulls.text(items[0], "updated_at")
    }

    moved = moved or urls.len() < items.len()
    let total = intent.field(document, "total_count").require(Int) ?? items.len()
    if items.len() >= total {
      let front = newest
      return Ok(Search(found.values(), null)) when ! moved or front == null
      from = front ?? from
      end = null
      newest = null
      moved = false
      continue
    }

    let oldest = if items.is_empty() { null } else { pulls.text(items[-1], "updated_at") }
    if oldest == null or found.len() == known {
      return Ok(Search(found.values(), f"GitHub search returned {urls.len()} of {total} results"))
    }

    end = oldest
    moved = true
  }
}

proc owner_search(
  connection: github.Client,
  owner: Str,
  kind: Str,
  names: List[Str],
  since: Int,
  as_of: Int,
) -> Result[OwnerSearch, Error] {
  let {items, error, ..} = search_updated(connection, f"user:{owner} {kind}", since)?
  let {events, candidates, ..} = classify_search(items, names, since, as_of)?
  Ok(OwnerSearch(events:, candidates:, error:))
}

pure compare_url(repository: Str, before: Str, after: Str) -> Str {
  f"https://github.com/{repository}/compare/{before}...{after}"
}

proc tree(connection: github.Client, repository: Str, spec: Str) -> Result[Map[Str, Str]] {
  let reply = github.fetch(connection, [f"repos/{repository}/git/trees/{spec}"], 10485760)?[0]
  if let problem = reply.problem {
    fail problem
  }

  let document = reply.value.require(intent.Object)?
  fail "GitHub returned a truncated tree" when intent.field(document, "truncated") is true
  var entries: Map[Str, Str] = {}
  for row in intent.field(document, "tree").require(List[intent.Object])? {
    let object = f"{pulls.text(row, "type") ?? ""} {pulls.text(row, "sha") ?? ""}"
    entries = entries.set(pulls.text(row, "path") ?? "", object)
  }

  Ok(entries)
}

proc coordination_objects(connection: github.Client, repository: Str, commit: Str) -> Result[Map[Str, Str]] {
  var files = tree(connection, repository, commit)?
  for name in ["docs", "work"] {
    let object = files.get(name) ?? ""
    if object.starts_with("tree ") {
      for entry in tree(connection, repository, f"{object["tree ".count_chars()..]}?recursive=1")? {
        files = files.set(f"{name}/{entry.key}", entry.value)
      }
    }
  }

  Ok(files)
}

# The coordination files that differ between two commits, from their trees: a comparison names no
# more than the first 300 files.
proc changed_coordination(connection: github.Client, job: CompareJob) -> Result[List[Str]] {
  let before = coordination_objects(connection, job.repository, job.before)?
  let after = coordination_objects(connection, job.repository, job.after)?
  let names = before.keys() + [name for name in after.keys() if name not in before]
  Ok([name for name in names if coordination(name) and before.get(name) != after.get(name)] |> sort |> collect())
}

proc compare_events(
  connection: github.Client,
  jobs: List[CompareJob],
  as_of: Str,
  as_of_epoch: Int,
) -> Result[Timed, Error] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  return Ok(Timed([], {})) when jobs.is_empty()
  let routes = [f"repos/{job.repository}/compare/{job.before}...{job.after}" for job in jobs]
  let replies = github.fetch(connection, routes, 10485760)?
  for index, job in jobs {
    let reply = replies[index]
    if reply.problem != null {
      errors = add_error(errors, job.repository, f"compare unread: {reply.problem}")
      continue
    }

    guard let document = reply.value.require(intent.Object) else {
      errors = add_error(errors, job.repository, "compare unread: GitHub returned invalid compare data")
      continue
    }
    let status = pulls.text(document, "status") ?? ""
    if status == "" {
      errors = add_error(errors, job.repository, "compare unread: GitHub returned invalid compare data")
      continue
    }

    let ref = f"{job.before}..{job.after}"
    let url = pulls.text(document, "html_url") ?? compare_url(job.repository, job.before, job.after)
    if status != "ahead" {
      events = [
        @events,
        event(job.repository, "default_branch_rewritten", as_of, as_of_epoch, ref, "default branch rewritten", url),
      ]
      continue
    }

    let commits = intent.field(document, "commits").require(List[intent.Object]) ?? []
    let total = intent.field(document, "total_commits").require(Int) ?? commits.len()
    let files = intent.field(document, "files").require(List[intent.Object]) ?? []
    var touched = []
    if files.len() >= compare_file_limit {
      let read = changed_coordination(connection, job)
      guard let names = read else { |problem|
        errors = add_error(errors, job.repository, f"compare truncated and trees unread: {problem.message}")
        continue
      }
      touched = names
    } else {
      for file in files {
        let name = pulls.text(file, "filename") ?? ""
        let previous = pulls.text(file, "previous_filename")
        if name != "" and coordination(name) and ! (name in touched) {
          touched = [@touched, name]
        }

        if previous != null and coordination(previous) and ! (previous in touched) {
          touched = [@touched, previous]
        }
      }
    }

    continue when touched.is_empty()
    let ordered = touched |> sort |> collect()
    var stamp_value = as_of
    if total <= commits.len() and ! commits.is_empty() {
      let last = commits[-1]
      let committed = pulls.text(pulls.child(pulls.child(last, "commit"), "committer"), "date")
      if committed != null {
        stamp_value = committed ?? as_of
      }
    }

    let at = parse_stamp(stamp_value)?
    let title = f"{total} commits touching {ordered.join(", ")}"
    events = [
      @events,
      event(job.repository, "commits", stamp_value, at, ref, title, url, total, ordered),
    ]
  }

  Ok(Timed(events:, errors:))
}

pure claim_noun(subject: claims.Subject) -> Str {
  if subject.kind == .Pull { "pull" } else { "issue" }
}

pure claim_url(subject: claims.Subject) -> Str {
  let word = if subject.kind == .Pull { "pull" } else { "issues" }
  f"https://github.com/{subject.repository}/{word}/{subject.number}"
}

pure claim_phrase(summary: Str?, phrase: Str) -> Str {
  if summary == null { phrase } else { summary ?? phrase }
}

proc claim_taken_before(
  claim: claims.Claim,
  id: Int,
  created: Str,
  known: List[ClaimMark],
  current: List[ClaimItem],
) -> Result[Bool] {
  let moment = parse_stamp(created)?
  for mark in known {
    if mark.comment != id and mark.claimant != claim.claimant {
      let parsed = try { parse_stamp(mark.expires_at)? }
      if let Ok(expires) = parsed {
        return Ok(true) when expires + claims.takeover_grace <= moment
      }
    }
  }

  for item in current {
    if item.id != id and item.claim.claimant != claim.claimant {
      let parsed = try { parse_stamp(item.claim.expires_at)? }
      if let Ok(expires) = parsed {
        return Ok(true) when expires + claims.takeover_grace <= moment
      }
    }
  }

  Ok(false)
}

proc claim_events(states: List[StateRead], known: Map[Str, List[ClaimMark]], since: Int, as_of: Int) -> Result[Timed] {
  var events: List[Event] = []
  let as_of_stamp = claims.stamp(as_of)?
  var ok_repos: Set[Str] = set.empty()
  var current_by_subject: Map[Str, List[ClaimItem]] = {}
  for state in states {
    continue when state.error != null
    ok_repos = ok_repos.add(state.repository)
    for item in state.claims {
      continue when item.claim.state == .Released
      let key = subject_key(item.claim.target)
      current_by_subject = current_by_subject.set(key, [@current_by_subject.get(key) ?? [], item])
    }
  }

  for entry in current_by_subject {
    let {key, value: items, ..} = entry
    for item in items {
      let claim = item.claim
      let target = claim.target
      let repository = target.repository
      let ref = f"#{target.number}"
      let noun = claim_noun(target)
      let url = claim_url(target)
      let created = item.created_at ?? claim.acquired_at
      let taken = claim_taken_before(claim, item.id, created, known.get(key) ?? [], items)?
      if let acquired = at_window(created, since, as_of)? {
        let phrase = if taken {
          f"{claim.claimant} took over {noun} #{target.number}"
        } else {
          f"{claim.claimant} acquired {noun} #{target.number}"
        }
        events = [
          @events,
          event(
            repository,
            if taken {
              "claim_taken_over"
            } else {
              "claim_acquired"
            },
            created,
            acquired,
            ref,
            claim_phrase(claim.summary, phrase),
            url,
          ),
        ]
      }

      if let expires = at_window(claim.expires_at, since, as_of)? {
        let phrase = f"{claim.claimant}'s claim on {noun} #{target.number} expired"
        events = [
          @events,
          event(repository, "claim_expired", claim.expires_at, expires, ref, claim_phrase(claim.summary, phrase), url),
        ]
      }
    }
  }

  for entry in known {
    let subject = parse_subject_key(entry.key)?
    continue unless subject.repository in ok_repos
    let current = current_by_subject.get(entry.key) ?? []
    let repository = subject.repository
    let ref = f"#{subject.number}"
    let noun = claim_noun(subject)
    let url = claim_url(subject)
    for mark in entry.value {
      var present = false
      for item in current {
        if item.id == mark.comment {
          present = true
        }
      }

      continue when present
      let parsed = try { parse_stamp(mark.expires_at)? }
      var expired_stamp = null
      if let Ok(expires_at) = parsed {
        if expires_at + claims.takeover_grace > as_of {
          expired_stamp = mark.expires_at
        }
      }

      if expired_stamp != null {
        if let released = at_window(as_of_stamp, since, as_of)? {
          let phrase = f"{mark.claimant} released {noun} #{subject.number}"
          events = [
            @events,
            event(repository, "claim_released", as_of_stamp, released, ref, claim_phrase(mark.summary, phrase), url),
          ]
        }
      } else if let expires = at_window(mark.expires_at, since, as_of)? {
        let phrase = f"{mark.claimant}'s claim on {noun} #{subject.number} expired"
        events = [
          @events,
          event(repository, "claim_expired", mark.expires_at, expires, ref, claim_phrase(mark.summary, phrase), url),
        ]
      }
    }
  }

  Ok(Timed(events:, errors: {}))
}

## The claim comment baseline a read records for the next read.
export proc claim_baseline(states: List[StateRead]) -> Result[Map[Str, List[ClaimMark]], Error] {
  var marks: Map[Str, List[ClaimMark]] = {}
  for state in states {
    continue when state.error != null
    for item in state.claims {
      continue when item.claim.state == .Released

      let key = subject_key(item.claim.target)
      let mark = ClaimMark(
        comment: item.id,
        claimant: item.claim.claimant,
        expires_at: item.claim.expires_at,
        created_at: item.created_at ?? item.claim.acquired_at,
        summary: item.claim.summary,
      )
      marks = marks.set(key, [@marks.get(key) ?? [], mark])
    }
  }

  Ok(marks)
}

pure order_key(item: Event) -> EventOrder {
  EventOrder(at: 0 - item.at, repository: item.repository, kind: item.kind, ref: item.ref)
}

pure wire(item: Event) -> intent.Object {
  var base: intent.Object = {
    repository: item.repository,
    kind: item.kind,
    time: item.stamp,
    ref: item.ref,
    title: item.title,
    url: item.url,
  }
  if item.count != null {
    base = base.set("count", item.count)
  }

  if item.coordination_files != null {
    base = base.set("coordination_files", item.coordination_files)
  }

  base
}

pure owner_groups(names: List[Str]) -> Map[Str, List[Str]] {
  var groups: Map[Str, List[Str]] = {}
  for name in names {
    let owner = name.split("/")[0]
    let prior = groups.get(owner) ?? []
    groups = groups.set(owner, [@prior, name])
  }

  groups
}

proc reaches(releases: List[ReleaseItem], since: Int) -> Result[Bool] {
  return Ok(false) when releases.is_empty()
  guard let published = releases[-1].published_at else { return Ok(false) }
  Ok(parse_stamp(published)? <= since)
}

# The releases of a repository, newest first, back to one that was published before the window.
proc releases_since(connection: github.Client, state: StateRead, since: Int) -> Result[List[ReleaseItem]] {
  var releases = state.releases
  var after = state.releases_after
  for _ in range(page_limit) {
    guard let cursor = after else { return Ok(releases) }
    return Ok(releases) when reaches(releases, since)
    let more = next_page(
      connection,
      state.repository,
      "releases",
      "first: 100, " + release_order,
      release_fields,
      cursor,
    )?
    let page = release_page(state.repository, more)?
    releases = releases + page.items
    after = page.after
  }

  fail f"more than {page_limit} pages"
}

proc release_events(
  connection: github.Client,
  states: List[StateRead],
  since: Int,
  as_of: Int,
) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  for state in states {
    continue when state.error != null
    let read = releases_since(connection, state, since)
    guard let releases = read else { |problem|
      errors = add_error(errors, state.repository, f"releases are partial: {problem.message}")
      continue
    }

    for item in releases {
      let published = item.published_at
      let moment = at_window(published, since, as_of)
      if let Err(problem) = moment {
        errors = add_error(errors, state.repository, f"release time unread: {problem.message}")
        continue
      }

      if let Ok(found) = moment {
        if let at = found {
          events = [@events, event(state.repository, "release", published ?? "", at, item.tag, item.name, item.url)]
        }
      }
    }
  }

  Ok(Timed(events:, errors:))
}

## Read every change in `names` since `since` (epoch seconds), as of `as_of`.
export proc report(
  connection: github.Client,
  names: List[Str],
  states: List[StateRead],
  since: Int,
  as_of: Int,
  known_heads: Map[Str, Str],
  known_claims: Map[Str, List[ClaimMark]],
) [net, time, error] -> Result[Report, Error] {
  let as_of_stamp = claims.stamp(as_of)?
  let since_stamp = claims.stamp(since)?
  let ordered_names = names |> sort |> collect()
  var errors: Map[Str, Str] = {}
  var events: List[Event] = []
  var candidates: List[ReadyCandidate] = []
  var jobs: List[CompareJob] = []
  var heads: Map[Str, Str] = {}

  var states_ok = []
  for state in states {
    if let problem = state.error {
      errors = add_error(errors, state.repository, problem)
      continue
    }

    states_ok = [@states_ok, state]
    heads = heads.set(state.repository, state.head)
    if state.repository in known_heads {
      let before = known_heads.get(state.repository) ?? ""
      if before != state.head {
        jobs = [@jobs, CompareJob(repository: state.repository, before:, after: state.head)]
      }
    }
  }

  let compared = compare_events(connection, jobs, as_of_stamp, as_of)?
  events = events + compared.events
  for item in compared.errors {
    errors = add_error(errors, item.key, item.value)
  }

  for item in owner_groups(ordered_names) {
    let {key: owner, value: members, ..} = item
    for kind in claims.search_kinds {
      let found = owner_search(connection, owner, kind, members, since, as_of)?
      if let problem = found.error {
        for name in members {
          errors = add_error(errors, name, f"search unread: {problem}")
        }
      }

      events = events + found.events
      candidates = candidates + found.candidates
    }
  }

  let ready = ready_events(connection, candidates, since, as_of)?
  events = events + ready.events
  for item in ready.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let released = release_events(connection, states_ok, since, as_of)?
  events = events + released.events
  for item in released.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let claimed = claim_events(states_ok, known_claims, since, as_of)?
  events = events + claimed.events
  for item in claimed.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let claims_baseline = claim_baseline(states_ok)?

  let sorted = events |> sort-by(order_key) |> collect()
  var counts: Map[Str, Int] = {}
  var rows: List[intent.Object] = []
  for item in sorted {
    counts = counts.set(item.kind, (counts.get(item.kind) ?? 0) + 1)
    rows = [@rows, wire(item)]
  }

  Ok(
    Report(
      as_of: as_of_stamp,
      since: since_stamp,
      repositories: ordered_names,
      counts:,
      errors:,
      changes: rows,
      heads:,
      claims: claims_baseline,
    ),
  )
}
