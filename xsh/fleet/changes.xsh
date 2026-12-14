##! A read-only delta feed of external fleet activity since a cursor: pull requests and issues,
##! default-branch commits touching coordination files, releases and claims.

use claims
use github
use intent

## The version of the `--json` output.
export const schema = "stuff.fleet.changes.v1"

## The version of the stored cursor.
export const cursor_schema = "stuff.fleet.changes-cursor.v1"

## Seconds before now that a read without a cursor or --since reaches back to.
export const default_window = 86400

## The repository filter stored with a cursor; --ack refuses a different filter.
export type Scope = {repos: List[Str], owners: List[Str], tags: List[Str]}

## The last acknowledged read for one claimant.
export type Cursor = {schema: Str, claimant: Str, as_of: Str, scope: Scope}

## One repository listed by its owner, with the fields commits and releases need.
export type RepoInfo = {name: Str, default_branch: Str, pushed_at: Str?}

# One candidate pull request whose timeline may report a ready-for-review event.
type ReadyCandidate = {repository: Str, number: Int, title: Str, url: Str}

# One classified change before it is shaped for JSON.
type Event = {
  repository: Str,
  kind: Str,
  stamp: Str,
  at: Int,
  ref: Str,
  title: Str,
  url: Str,
  files: List[Str]?,
}

## The changes, counts, scope and per-repository errors of one read.
export type Report = {
  as_of: Str,
  since: Str,
  repositories: List[Str],
  counts: Map[Str, Int],
  errors: Map[Str, Str],
  changes: List[intent.Object],
}

type Classified = {events: List[Event], candidates: List[ReadyCandidate]}

type OwnerSearch = {events: List[Event], candidates: List[ReadyCandidate], error: Str?}

type Timed = {events: List[Event], errors: Map[Str, Str]}

type ClaimQueue = {tip: claims.Tip, at: Int, time: Str}

type Pushed = {name: Str, branch: Str}

type CommitRef = {repository: Str, sha: Str, message: Str, time: Str, url: Str}

type EventOrder = {at: Int, repository: Str, kind: Str, ref: Str}

pure text(raw: intent.Object, key: Str) -> Str? {
  if let Ok(found) = intent.field(raw, key).require(Str) { found } else { null }
}

pure child(raw: intent.Object, key: Str) -> intent.Object {
  let empty: intent.Object = {}
  intent.field(raw, key).require(intent.Object) ?? empty
}

pure first_line(message: Str) -> Str {
  let lines = message.split("\n")
  if lines.is_empty() { "" } else { lines[0].trim() }
}

pure sorted_unique(values: List[Str], lower: Bool) -> List[Str] {
  var seen: Map[Str, Bool] = {}
  for value in values {
    let key = if lower { value.lower() } else { value }
    seen = seen.set(key, true)
  }

  let rows: List[Str] = [item.key for item in seen]
  rows |> sort |> collect()
}

## Canonicalize a selection filter so equivalent requests compare equal.
export pure scope(repos: List[Str], owners: List[Str], tags: List[Str]) -> Scope {
  Scope(repos: sorted_unique(repos, true), owners: sorted_unique(owners, true), tags: sorted_unique(tags, false))
}

## Whether two selections name the same filter.
export pure same_scope(a: Scope, b: Scope) -> Bool {
  a.repos == b.repos and a.owners == b.owners and a.tags == b.tags
}

## Locate one claimant's cursor under the user state directory.
export pure cursor_location(claimant: Str, state_root: Str) -> Path {
  fp"{state_root}/stuff/fleet-changes/{claimant}.json"
}

## The user state directory, with the same default as claims.
export proc state_root() [env, error] -> Result[Str, Error] {
  let configured = e"XDG_STATE_HOME" ?? ""
  return Ok(configured) when configured != ""
  let home = e"HOME"?
  Ok(f"{home}/.local/state")
}

## Read a claimant's cursor, or null when none has been written.
export proc read_cursor(location: Path) -> Result[Cursor?, Error] {
  if ! location.exists() {
    return Ok(null)
  }

  let decoded = codec.read("json", location)
  guard let value = decoded else { |problem|
    fail f"cursor {location} is unreadable: {problem.message}"
  }
  guard let found = value.require(Cursor) else {
    fail f"cursor {location} has an unsupported format"
  }
  fail f"cursor {location} has an unsupported format" unless found.schema == cursor_schema
  let _ = claims.epoch(found.as_of)?
  Ok(found)
}

## Atomically advance a claimant's cursor to `as_of` with its selection filter.
export proc write_cursor(location: Path, claimant: Str, as_of: Str, selected: Scope) -> Result[Unit, Error] {
  let record = Cursor(schema: cursor_schema, claimant:, as_of:, scope: selected)
  location.parent().mkdir()
  location.write_atomic(codec.encode("json", record)? + "\n")
  Ok()
}

## The start of the read window, in epoch seconds: --since, then the cursor, then 24 hours.
export proc window_start(cursor: Cursor?, since: Str?, now: Int) [time, error] -> Result[Int, Error] {
  if since != null and since != "" {
    return Ok(claims.epoch(since)?)
  }

  if cursor != null {
    return Ok(claims.epoch(cursor.as_of)?)
  }

  Ok(now - default_window)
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

proc stamp_in(stamp: Str?, since: Int, as_of: Int) [time, error] -> Result[Int?, Error] {
  return Ok(null) when stamp == null
  let at = claims.epoch(stamp)?
  if at >= since and at <= as_of { Ok(at) } else { Ok(null) }
}

pure repository_of(item: intent.Object) -> Str? {
  let source = text(item, "repository_url")
  if source != null {
    let parts = source.split("/repos/")
    if parts.len() > 1 {
      let tail = parts[-1].split("?")[0]
      let trimmed = if tail.ends_with("/") { tail[..tail.count_chars() - 1] } else { tail }
      if trimmed.split("/").len() == 2 { return trimmed }
    }
  }

  let page = text(item, "html_url") ?? ""
  let parts = page.split("/")
  if parts.len() >= 5 and parts[2] == "github.com" {
    return f"{parts[3]}/{parts[4]}"
  }

  null
}

pure pick(a: Str?, b: Str?) -> Str? {
  if a == null { b } else { a }
}

pure coordination(file_path: Str) -> Bool {
  return true when file_path in ["docs/roadmap.md", "TODO.md", "AGENTS.md", "ROADMAP.md"]
  if ! file_path.starts_with("docs/") { return false }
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
  files: List[Str]? = null,
) -> Event {
  Event(repository:, kind:, stamp:, at:, ref:, title:, url:, files:)
}

proc classify_search(items: List[intent.Object], names: List[Str], since: Int, as_of: Int) -> Result[Classified] {
  var events: List[Event] = []
  var candidates: List[ReadyCandidate] = []
  for item in items {
    guard let repository = repository_of(item) else { continue }
    continue unless repository in names

    let number = intent.field(item, "number").require(Int)?
    let title = text(item, "title") ?? ""
    let url = text(item, "html_url") ?? f"https://github.com/{repository}/issues/{number}"
    let created = text(item, "created_at")
    let closed = text(item, "closed_at")
    let updated = text(item, "updated_at")
    let ref = f"#{number}"
    let is_pull = "pull_request" in item
    var merged: Str? = null
    if is_pull {
      if let Ok(pr) = intent.field(item, "pull_request").require(intent.Object) {
        merged = text(pr, "merged_at")
      }
    }

    if let Ok(opened) = stamp_in(created, since, as_of) {
      if opened != null {
        events = [
          @events,
          event(
            repository,
            if is_pull {
              "pr_opened"
            } else {
              "issue_opened"
            },
            created ?? "",
            opened ?? 0,
            ref,
            title,
            url,
          ),
        ]
      }
    }

    if let Ok(moment) = stamp_in(merged, since, as_of) {
      if moment != null {
        events = [@events, event(repository, "pr_merged", merged ?? "", moment ?? 0, ref, title, url)]
      }
    }

    if merged == null {
      if let Ok(moment) = stamp_in(closed, since, as_of) {
        if moment != null {
          events = [
            @events,
            event(
              repository,
              if is_pull {
                "pr_closed"
              } else {
                "issue_closed"
              },
              closed ?? "",
              moment ?? 0,
              ref,
              title,
              url,
            ),
          ]
        }
      }
    }

    let draft = intent.field(item, "draft") is true
    if is_pull and ! draft and closed == null and merged == null {
      if let Ok(seen) = stamp_in(updated, since, as_of) {
        if seen != null {
          candidates = [@candidates, ReadyCandidate(repository:, number:, title:, url:)]
        }
      }
    }
  }

  Ok(Classified(events:, candidates:))
}

proc ready_events(
  connection: github.Client,
  candidates: List[ReadyCandidate],
  since: Int,
  as_of: Int,
) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  return Ok(Timed(events: [], errors: {})) when candidates.is_empty()
  let routes = [
    f"repos/{candidate.repository}/issues/{candidate.number}/timeline?per_page=100"
    for candidate in candidates
  ]
  let replies = github.fetch_pages(connection, routes)?
  for index, candidate in candidates {
    let reply = replies[index]
    if reply.problem != null {
      errors = add_error(errors, candidate.repository, f"timeline unread: {reply.problem}")
      continue
    }

    let rows = reply.value.require(List[intent.Object]) ?? []
    for row in rows {
      continue unless text(row, "event") == "ready_for_review"
      let created = text(row, "created_at")
      if let Ok(moment) = stamp_in(created, since, as_of) {
        if moment != null {
          events = [
            @events,
            event(
              candidate.repository,
              "pr_ready",
              created ?? "",
              moment ?? 0,
              f"#{candidate.number}",
              candidate.title,
              candidate.url,
            ),
          ]
        }
      }
    }
  }

  Ok(Timed(events:, errors:))
}

proc owner_search(
  connection: github.Client,
  owner: Str,
  kind: Str,
  names: List[Str],
  since: Int,
  as_of: Int,
) -> Result[OwnerSearch] {
  let qualifier = if kind == "org" { f"org:{owner}" } else { f"user:{owner}" }
  let query = f"{qualifier} updated:>{claims.stamp(since)?}"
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
  let classified = classify_search(items, names, since, as_of)?
  let incomplete = intent.field(document, "incomplete_results") is true
  Ok(
    OwnerSearch(
      events: classified.events,
      candidates: classified.candidates,
      error: if incomplete {
        "search results were incomplete"
      } else {
        null
      },
    ),
  )
}

pure listed_repositories(owner: Str, rows: List[intent.Object]) -> Map[Str, intent.Object] {
  var listed: Map[Str, intent.Object] = {}
  let prefix = owner.lower() + "/"
  for row in rows {
    let full = text(row, "full_name") ?? ""
    if full.lower().starts_with(prefix) {
      listed = listed.set(full, row)
    }
  }

  listed
}

type OwnerListed = {kind: Str, rows: Map[Str, intent.Object], error: Str?}

proc owner_repositories(connection: github.Client, owner: Str) -> Result[OwnerListed] {
  let empty: Map[Str, intent.Object] = {}
  let org_replies = github.fetch_pages(
    connection,
    [f"orgs/{owner}/repos?sort=pushed&direction=desc&per_page=100"],
  )?
  let org = org_replies[0]
  if org.problem == null {
    let rows = org.value.require(List[intent.Object]) ?? []
    return Ok(OwnerListed(kind: "org", rows: listed_repositories(owner, rows), error: null))
  }

  if org.status != 404 {
    return Ok(OwnerListed(kind: "org", rows: empty, error: org.problem))
  }

  let user_replies = github.fetch_pages(
    connection,
    [f"users/{owner}/repos?sort=pushed&direction=desc&per_page=100"],
  )?
  let user_reply = user_replies[0]
  if user_reply.problem == null {
    let rows = user_reply.value.require(List[intent.Object]) ?? []
    return Ok(OwnerListed(kind: "user", rows: listed_repositories(owner, rows), error: null))
  }

  let private_replies = github.fetch_pages(
    connection,
    [f"user/repos?sort=pushed&direction=desc&per_page=100&affiliation=owner"],
  )?
  let private_rows = private_replies[0]
  if private_rows.problem == null {
    let rows = private_rows.value.require(List[intent.Object]) ?? []
    return Ok(OwnerListed(kind: "user", rows: listed_repositories(owner, rows), error: null))
  }

  Ok(OwnerListed(kind: "user", rows: empty, error: user_reply.problem))
}

pure repo_info(name: Str, row: intent.Object) -> RepoInfo {
  let branch = text(row, "default_branch") ?? "main"
  RepoInfo(name:, default_branch: if branch == "" { "main" } else { branch }, pushed_at: text(row, "pushed_at"))
}

proc commit_events(connection: github.Client, pushed: List[Pushed], since: Int, as_of: Int) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  return Ok(Timed(events: [], errors: {})) when pushed.is_empty()
  let since_stamp = claims.stamp(since)?
  let routes = [
    f"repos/{item.name}/commits?sha={query_escape(item.branch)}&since={query_escape(since_stamp)}&per_page=100"
    for item in pushed
  ]
  let replies = github.fetch_pages(connection, routes)?
  var refs: List[CommitRef] = []
  for index, item in pushed {
    let reply = replies[index]
    if reply.problem != null {
      errors = add_error(errors, item.name, f"commits unread: {reply.problem}")
      continue
    }

    let rows = reply.value.require(List[intent.Object]) ?? []
    for row in rows {
      let sha = text(row, "sha") ?? ""
      let commit = child(row, "commit")
      let message = text(commit, "message") ?? ""
      let committer = child(commit, "committer")
      let author = child(commit, "author")
      let stamp_text = pick(text(committer, "date"), text(author, "date"))
      if let Ok(moment) = stamp_in(stamp_text, since, as_of) {
        if moment != null and sha != "" {
          let url = text(row, "html_url") ?? f"https://github.com/{item.name}/commit/{sha}"
          refs = [@refs, CommitRef(repository: item.name, sha:, message:, time: stamp_text ?? "", url:)]
        }
      }
    }
  }

  return Ok(Timed(events: [], errors:)) when refs.is_empty()
  let detail_routes = [f"repos/{item.repository}/commits/{item.sha}" for item in refs]
  let details = github.fetch(connection, detail_routes)?
  for index, item in refs {
    let reply = details[index]
    if reply.problem != null {
      errors = add_error(errors, item.repository, f"commit {item.sha} unread: {reply.problem}")
      continue
    }

    guard let document = reply.value.require(intent.Object) else {
      errors = add_error(errors, item.repository, f"commit {item.sha} unread: GitHub returned invalid commit data")
      continue
    }
    let files = intent.field(document, "files").require(List[intent.Object]) ?? []
    var touched: List[Str] = []
    for file in files {
      let name = text(file, "filename") ?? ""
      if name != "" and coordination(name) and ! (name in touched) {
        touched = [@touched, name]
      }
    }

    continue when touched.is_empty()
    let ordered = touched |> sort |> collect()
    let at = claims.epoch(item.time)?
    let url = text(document, "html_url") ?? item.url
    events = [
      @events,
      event(item.repository, "commit", item.time, at, item.sha, first_line(item.message), url, ordered),
    ]
  }

  Ok(Timed(events:, errors:))
}

proc release_events(connection: github.Client, names: List[Str], since: Int, as_of: Int) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  return Ok(Timed(events: [], errors: {})) when names.is_empty()
  let routes = [f"repos/{name}/releases?per_page=100" for name in names]
  let replies = github.fetch_pages(connection, routes)?
  for index, name in names {
    let reply = replies[index]
    if reply.problem != null {
      errors = add_error(errors, name, f"releases unread: {reply.problem}")
      continue
    }

    let rows = reply.value.require(List[intent.Object]) ?? []
    for row in rows {
      continue when intent.field(row, "draft") is true
      let published = pick(text(row, "published_at"), text(row, "created_at"))
      if let Ok(moment) = stamp_in(published, since, as_of) {
        if moment != null {
          let tag = text(row, "tag_name") ?? ""
          let title = text(row, "name") ?? tag
          let url = text(row, "html_url") ?? f"https://github.com/{name}/releases/tag/{tag}"
          events = [
            @events,
            event(name, "release", published ?? "", moment ?? 0, tag, if title == "" { tag } else { title }, url),
          ]
        }
      }
    }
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

proc claim_events(
  connection: github.Client,
  tips: List[claims.Tip],
  names: List[Str],
  since: Int,
  as_of: Int,
) -> Result[Timed] {
  var events: List[Event] = []
  var errors: Map[Str, Str] = {}
  var acquired: List[ClaimQueue] = []
  for tip in tips {
    let claim = tip.claim
    let repository = claim.target.repository
    continue unless repository in names
    let ref = f"#{claim.target.number}"
    let noun = claim_kind(claim)
    let url = claim_url(claim)
    let acquired_time = claims.epoch(claim.acquired_at)?
    let acquired_in = acquired_time >= since and acquired_time <= as_of
    if acquired_in {
      acquired = [@acquired, ClaimQueue(tip:, at: acquired_time, time: claim.acquired_at)]
    }

    if claim.state == .Released {
      let released_time = claims.epoch(claim.renewed_at)?
      if released_time >= since and released_time <= as_of {
        let phrase = f"{claim.claimant} released {noun} #{claim.target.number}"
        events = [
          @events,
          event(repository, "claim_released", claim.renewed_at, released_time, ref, claim_title(claim, phrase), url),
        ]
      }
    } else {
      let expires = claims.epoch(claim.expires_at)?
      if expires >= since and expires <= as_of {
        let phrase = f"{claim.claimant}'s claim on {noun} #{claim.target.number} expired"
        events = [
          @events,
          event(repository, "claim_expired", claim.expires_at, expires, ref, claim_title(claim, phrase), url),
        ]
      }
    }
  }

  return Ok(Timed(events:, errors:)) when acquired.is_empty()
  let tip_routes = [f"repos/{item.tip.claim.target.repository}/git/commits/{item.tip.sha}" for item in acquired]
  let tip_replies = github.fetch(connection, tip_routes)?
  var parents: List[Str] = []
  for index, item in acquired {
    let claim = item.tip.claim
    let repository = claim.target.repository
    var parent: Str? = null
    let reply = tip_replies[index]
    if reply.problem != null {
      errors = add_error(errors, repository, f"claim history unread: {reply.problem}")
    } else if let Ok(document) = reply.value.require(intent.Object) {
      let rows = intent.field(document, "parents").require(List[intent.Object]) ?? []
      if ! rows.is_empty() {
        parent = text(rows[0], "sha")
      }
    }

    parents = [@parents, parent ?? ""]
  }

  var parent_routes = []
  for index, item in acquired {
    let repository = item.tip.claim.target.repository
    let parent = parents[index]
    if parent != "" {
      parent_routes = [@parent_routes, f"repos/{repository}/git/commits/{parent}"]
    }
  }

  let parent_replies = github.fetch(connection, parent_routes)?
  var next_parent = 0
  for index, item in acquired {
    let claim = item.tip.claim
    let repository = claim.target.repository
    let noun = claim_kind(claim)
    let ref = f"#{claim.target.number}"
    let url = claim_url(claim)
    var taken = false
    let parent = parents[index]
    if parent != "" {
      let reply = parent_replies[next_parent]
      next_parent += 1
      if reply.problem != null {
        errors = add_error(errors, repository, f"claim history unread: {reply.problem}")
      } else if let Ok(document) = reply.value.require(intent.Object) {
        let message = text(document, "message") ?? ""
        if let Ok(prior) = codec.decode("json", message)?.require(claims.Claim) {
          if prior.claimant != claim.claimant and prior.state == .Held {
            taken = true
          }
        }
      }
    }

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
        item.time,
        item.at,
        ref,
        claim_title(claim, phrase),
        url,
      ),
    ]
  }

  Ok(Timed(events:, errors:))
}

pure order_key(item: Event) -> EventOrder {
  EventOrder(at: 0 - item.at, repository: item.repository, kind: item.kind, ref: item.ref)
}

pure wire(item: Event) -> intent.Object {
  let base: intent.Object = {
    repository: item.repository,
    kind: item.kind,
    time: item.stamp,
    ref: item.ref,
    title: item.title,
    url: item.url,
  }
  if item.files != null {
    base.set("files", item.files)
  } else {
    base
  }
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

## Read every change in `names` since `since` (epoch seconds), as of `as_of`.
export proc report(
  connection: github.Client,
  names: List[Str],
  since: Int,
  as_of: Int,
) [net, time, error] -> Result[Report, Error] {
  let as_of_stamp = claims.stamp(as_of)?
  let since_stamp = claims.stamp(since)?
  let ordered_names = names |> sort |> collect()
  var errors: Map[Str, Str] = {}
  var events: List[Event] = []
  var candidates: List[ReadyCandidate] = []
  var meta: Map[Str, RepoInfo] = {}

  for item in owner_groups(ordered_names) {
    let owner = item.key
    let members = item.value
    let listed = owner_repositories(connection, owner)?
    if listed.error != null {
      for name in members {
        errors = add_error(errors, name, f"repositories unread: {listed.error}")
      }

      continue
    }

    var present = []
    for name in members {
      if name in listed.rows {
        meta = meta.set(name, repo_info(name, listed.rows.get(name)?))
        present = [@present, name]
      } else {
        errors = add_error(errors, name, f"repository not listed for owner {owner}")
      }
    }

    continue when present.is_empty()
    let found = owner_search(connection, owner, listed.kind, present, since, as_of)?
    if found.error != null {
      for name in present {
        errors = add_error(errors, name, f"search unread: {found.error}")
      }
    }

    events = events + found.events
    candidates = candidates + found.candidates
  }

  if ! candidates.is_empty() {
    let ready = ready_events(connection, candidates, since, as_of)?
    events = events + ready.events
    for item in ready.errors {
      errors = add_error(errors, item.key, item.value)
    }
  }

  var pushed: List[Pushed] = []
  for name in ordered_names {
    if name in meta {
      let info = meta.get(name)?
      if info.pushed_at != null {
        let pushed_at = claims.epoch(info.pushed_at ?? "")?
        if pushed_at > since {
          pushed = [@pushed, Pushed(name:, branch: info.default_branch)]
        }
      }
    }
  }

  let commits = commit_events(connection, pushed, since, as_of)?
  events = events + commits.events
  for item in commits.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let releases = release_events(connection, ordered_names, since, as_of)?
  events = events + releases.events
  for item in releases.errors {
    errors = add_error(errors, item.key, item.value)
  }

  let listing = claims.list(connection, ordered_names)?
  for item in listing.errors {
    let key = item.key.split("#")[0]
    errors = add_error(errors, key, f"claims unread: {item.value}")
  }

  let claimed = claim_events(connection, listing.tips, ordered_names, since, as_of)?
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
    ),
  )
}
