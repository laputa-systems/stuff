##! A read-only delta feed of external fleet activity since a cursor: pull requests and issues,
##! default-branch commit ranges touching coordination files, releases and claims.

use claims
use github
use intent
use pulls

## The version of the `--json` output.
export const schema = "stuff.fleet.changes.v1"

## The version of the stored cursor.
export const cursor_schema = "stuff.fleet.changes-cursor.v2"

## Seconds before the read time used for a read without a cursor or --since.
export const default_window = 86400

## Seconds before now a read stops, settling GitHub's eventual consistency.
export const settling_margin = 120

const compare_file_limit = 300
const state_fields = "defaultBranchRef { target { ... on Commit { oid } } } "
  + "releases(first: 10, orderBy: {field: CREATED_AT, direction: DESC}) { pageInfo { hasNextPage } "
  + "nodes { tagName name url publishedAt } } "
  + "refs(refPrefix: \"refs/heads/claims/\", first: 100) { pageInfo { hasNextPage } "
  + "nodes { name target { ... on Commit { oid message parents(first: 1) { nodes { message } } } } } }"

## The repository filter stored with a cursor and a pending read.
export type Scope = {repos: List[Str], owners: List[Str], tags: List[Str]}

## The last acknowledged read for one claimant.
export type Cursor = {schema: Str, claimant: Str, scope: Scope, as_of: Str, heads: Map[Str, Str]}

## The most recent read, waiting for review and --ack.
export type Pending = {as_of: Str, since: Str, scope: Scope, complete: Bool, heads: Map[Str, Str]}

## The read window, its baseline heads and any note about an ignored cursor.
export type Window = {since: Int, heads: Map[Str, Str], notes: List[Str]}

## The changes, counts, errors, scope and current heads of one read.
export type Report = {
  as_of: Str,
  since: Str,
  repositories: List[Str],
  counts: Map[Str, Int],
  errors: Map[Str, Str],
  changes: List[intent.Object],
  heads: Map[Str, Str],
}

## One release reported by the repository state query.
export type ReleaseItem = {tag: Str, name: Str, url: Str, published_at: Str?}

## One claim ref and its parent claim, when the parent is a claim.
export type ClaimItem = {claim: claims.Claim, prior: claims.Claim?}

## One repository's state read from GitHub, or the problem that prevented reading it.
export type StateRead = {
  repository: Str,
  head: Str,
  releases: List[ReleaseItem],
  releases_more: Bool,
  claims: List[ClaimItem],
  error: Str?,
}

## One batched state read and GitHub's Date header as epoch seconds when reported.
export type StateBatch = {reads: List[StateRead], date: Int?}

type ReadyCandidate = {repository: Str, number: Int, title: Str, url: Str, node_id: Str}

type ClaimRef = {kind: claims.Kind, number: Int}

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

## Read a claimant's cursor, or null when none has been written.
export proc read_cursor(location: Path) [fs, time, error] -> Result[Cursor?, Error] {
  let result = codec.read("json", location)
  if let Err(problem) = result {
    return Ok(null) when problem is NotFound
    fail f"cursor {location} is unreadable: {problem.message}"
  } else if let Ok(value) = result {
    guard let found = value.require(Cursor) else {
      fail f"cursor {location} has an unsupported format"
    }

    fail f"cursor {location} has an unsupported format" unless found.schema == cursor_schema
    let _ = parse_stamp(found.as_of)?
    Ok(found)
  } else {
    Ok(null)
  }
}

## Atomically write a cursor.
export proc write_cursor(location: Path, cursor: Cursor) [fs, error] -> Result[Unit, Error] {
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
  var usable = cursor != null
  if cursor != null and ! same_scope(cursor.scope, wanted) {
    usable = false
    notes = [@notes, "cursor scope differs from this selection; using the last 24 hours"]
  }

  if cursor != null and usable {
    heads = cursor.heads
  }

  if since != null and since != "" {
    return Ok(Window(since: parse_stamp(since)?, heads:, notes:))
  }

  if cursor != null and usable {
    return Ok(Window(since: parse_stamp(cursor.as_of)?, heads:, notes:))
  }

  Ok(Window(since: as_of - default_window, heads:, notes:))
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

  Ok("query { " + clauses.join(" ") + " }")
}

pure claim_ref(name: Str) -> Result[ClaimRef?] {
  let form = rx"^(issue|pull)/([1-9][0-9]{0,9})$"
  return Ok(null) unless form.matches(name)
  let parts = form.captures(name)
  let kind: claims.Kind = if parts[1] == "pull" { .Pull } else { .Issue }
  Ok(ClaimRef(kind:, number: parts[2] as Int))
}

pure decode_claim(text: Str) -> claims.Claim? {
  let decoded = codec.decode("json", text)
  if let Ok(value) = decoded {
    if let Ok(claim) = value.require(claims.Claim) { return claim }
  }

  null
}

proc parse_state(repository: Str, node: intent.Object) -> Result[StateRead] {
  let branch = pulls.child(node, "defaultBranchRef")
  let head = pulls.text(pulls.child(branch, "target"), "oid") ?? ""
  fail "GitHub did not report a default branch head" when head == ""
  var releases: List[ReleaseItem] = []
  let release_connection = pulls.child(node, "releases")
  let releases_more = intent.field(pulls.child(release_connection, "pageInfo"), "hasNextPage") is true
  let release_nodes = intent.field(release_connection, "nodes").require(List[intent.Object]) ?? []
  for row in release_nodes {
    let tag = pulls.text(row, "tagName") ?? ""
    fail "GitHub returned a release without a tag" when tag == ""
    let name = pulls.text(row, "name") ?? tag
    let url = pulls.text(row, "url") ?? f"https://github.com/{repository}/releases/tag/{tag}"
    releases = [
      @releases,
      ReleaseItem(tag:, name: if name == "" { tag } else { name }, url:, published_at: pulls.text(row, "publishedAt")),
    ]
  }

  let refs = pulls.child(node, "refs")
  fail "claim refs are partial (first 100)" when intent.field(pulls.child(refs, "pageInfo"), "hasNextPage") is true
  let ref_nodes = intent.field(refs, "nodes").require(List[intent.Object]) ?? []
  var claims_list: List[ClaimItem] = []
  for row in ref_nodes {
    let name = pulls.text(row, "name") ?? ""
    let found = claim_ref(name)?
    if let subject = found {
      let target = pulls.child(row, "target")
      let message = pulls.text(target, "message") ?? ""
      let decoded = decode_claim(message)
      if let claim = decoded {
        var current = claim
        fail f"unreadable claim at {name}" unless current.schema == claims.schema and current.target.kind == subject.kind and current.target.number == subject.number
        current.target = claims.Subject(repository, subject.kind, subject.number)
        let parent_nodes = intent.field(pulls.child(target, "parents"), "nodes").require(List[intent.Object]) ?? []
        var prior: claims.Claim? = null
        if ! parent_nodes.is_empty() {
          let parent_message = pulls.text(parent_nodes[0], "message")
          if parent_message != null {
            prior = decode_claim(parent_message)
          }
        }

        claims_list = [@claims_list, ClaimItem(claim: current, prior:)]
      } else {
        fail f"unreadable claim at {name}"
      }
    }
  }

  Ok(StateRead(repository:, head:, releases:, releases_more:, claims: claims_list, error: null))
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
          StateRead(repository: name, head: "", releases: [], releases_more: false, claims: [], error: refused),
        ]
        continue
      }

      let node_value = intent.field(data, f"r{index}")
      let node = node_value.require(intent.Object)
      if let Ok(found) = node {
        let parsed = parse_state(name, found)
        if let Ok(state) = parsed {
          reads = [@reads, state]
        } else if let Err(problem) = parsed {
          reads = [
            @reads,
            StateRead(
              repository: name,
              head: "",
              releases: [],
              releases_more: false,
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
            releases_more: false,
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

proc owner_search(
  connection: github.Client,
  owner: Str,
  names: List[Str],
  since: Int,
  as_of: Int,
) -> Result[OwnerSearch, Error] {
  let query = f"user:{owner} updated:>={claims.stamp(since)?}"
  let route = f"search/issues?q={query_escape(query)}&per_page=100&sort=updated&order=desc"
  let reply = github.fetch_search(connection, route)?
  if reply.problem != null {
    return Ok(OwnerSearch(events: [], candidates: [], error: reply.problem))
  }

  guard let document = reply.value.require(intent.Object) else {
    return Ok(OwnerSearch(events: [], candidates: [], error: "GitHub returned an invalid search response"))
  }
  guard let items = intent.field(document, "items").require(List[intent.Object]) else {
    return Ok(OwnerSearch(events: [], candidates: [], error: "GitHub returned an invalid search response"))
  }
  let total = intent.field(document, "total_count").require(Int) ?? items.len()
  var failure = null
  if intent.field(document, "incomplete_results") is true {
    failure = "GitHub search results were incomplete"
  } else if total > items.len() {
    failure = f"GitHub search returned {items.len()} of {total} results"
  }

  let classified = classify_search(items, names, since, as_of)?
  let {events: matched, candidates: pending, ..} = classified
  Ok(OwnerSearch(events: matched, candidates: pending, error: failure))
}

pure compare_url(repository: Str, before: Str, after: Str) -> Str {
  f"https://github.com/{repository}/compare/{before}...{after}"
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
    if files.len() >= compare_file_limit {
      errors = add_error(errors, job.repository, f"compare truncated: {files.len()} files returned")
      continue
    }

    var touched = []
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

pure claim_kind(claim: claims.Claim) -> Str {
  if claim.target.kind == .Pull { "pull" } else { "issue" }
}

pure claim_url(claim: claims.Claim) -> Str {
  let word = if claim.target.kind == .Pull { "pull" } else { "issues" }
  f"https://github.com/{claim.target.repository}/{word}/{claim.target.number}"
}

pure claim_title(claim: claims.Claim, phrase: Str) -> Str {
  if claim.summary != null { claim.summary ?? phrase } else { phrase }
}

proc claim_events(states: List[StateRead], since: Int, as_of: Int) -> Result[Timed] {
  var events: List[Event] = []
  for state in states {
    continue when state.error != null
    for item in state.claims {
      let claim = item.claim
      let repository = claim.target.repository
      let ref = f"#{claim.target.number}"
      let noun = claim_kind(claim)
      let url = claim_url(claim)
      if let acquired = at_window(claim.acquired_at, since, as_of)? {
        let taken = item.prior != null and item.prior.claimant != claim.claimant and item.prior.state == .Held
        let phrase = if taken {
          f"{claim.claimant} took over {noun} #{claim.target.number}"
        } else {
          f"{claim.claimant} acquired {noun} #{claim.target.number}"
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
            claim.acquired_at,
            acquired,
            ref,
            claim_title(claim, phrase),
            url,
          ),
        ]
      }

      if claim.state == .Released {
        if let released = at_window(claim.renewed_at, since, as_of)? {
          let phrase = f"{claim.claimant} released {noun} #{claim.target.number}"
          events = [
            @events,
            event(repository, "claim_released", claim.renewed_at, released, ref, claim_title(claim, phrase), url),
          ]
        }
      } else {
        if let expires = at_window(claim.expires_at, since, as_of)? {
          let phrase = f"{claim.claimant}'s claim on {noun} #{claim.target.number} expired"
          events = [
            @events,
            event(repository, "claim_expired", claim.expires_at, expires, ref, claim_title(claim, phrase), url),
          ]
        }
      }
    }
  }

  Ok(Timed(events:, errors: {}))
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

proc release_events(states: List[StateRead], since: Int, as_of: Int) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  for state in states {
    continue when state.error != null
    if state.releases_more {
      var covered = false
      if ! state.releases.is_empty() {
        let oldest = state.releases[-1]
        if oldest.published_at != null {
          let parsed = parse_stamp(oldest.published_at)
          if let Ok(at) = parsed {
            covered = at <= since
          }
        }
      }

      if ! covered {
        errors = add_error(errors, state.repository, "releases are partial (first 10)")
        continue
      }
    }

    for item in state.releases {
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
    let found = owner_search(connection, owner, members, since, as_of)?
    if let problem = found.error {
      for name in members {
        errors = add_error(errors, name, f"search unread: {problem}")
      }
    }

    events = events + found.events
    candidates = candidates + found.candidates
  }

  let ready = ready_events(connection, candidates, since, as_of)?
  events = events + ready.events
  for item in ready.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let released = release_events(states_ok, since, as_of)?
  events = events + released.events
  for item in released.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let claimed = claim_events(states_ok, since, as_of)?
  events = events + claimed.events
  for item in claimed.errors {
    errors = add_error(errors, item.key, item.value)
  }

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
    ),
  )
}
