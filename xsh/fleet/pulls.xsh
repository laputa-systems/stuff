##! Open pull requests across the fleet and what each one needs next. Reads only: GraphQL
##! first and REST when GraphQL does not answer, then claim comments and push times. Observations
##! are cached; ages and reasons are derived when they are read.

use cache
use claims
use github
use intent

## The version of the `--json` output.
export const schema = "stuff.fleet.pulls.v1"

## Hours without a push after which a pull request is stale.
export const default_stale_hours = 24

const ttl = 300
const pull_limit = 50
const batch_size = 10
const mergeability_pause = 2000
const node_fields = "number url title isDraft mergeable mergeStateStatus createdAt baseRefName headRefName "
  + "isInMergeQueue headRepository { nameWithOwner } author { login } "
  + "commits(last: 1) { nodes { commit { oid committedDate statusCheckRollup { state "
  + "contexts(first: 1) { totalCount checkRunCountsByState { state count } statusContextCountsByState { state count } } } } } }"

## The combined result of a head commit's checks; `Unknown` means they could not be read.
export enum Ci: Str {
    Green = "green",
    Red = "red",
    Pending = "pending",
    Absent = "none",
    Unknown = "unknown",
}

## Whether the head can merge into its base; GitHub computes this after it is first asked.
export enum Mergeable: Str {
    Clean = "MERGEABLE",
    Conflicting = "CONFLICTING",
    Undetermined = "UNKNOWN",
}

## Where a push time came from: the recorded push, the head commit's date, or nowhere.
export enum PushSource: Str {
    Pushed = "push",
    Committed = "commit",
    Unrecorded = "none",
}

## Why a pull request wants attention, in the order rows are listed.
export enum Need: Str {
    Queued = "queued",
    QueueUnknown = "queue_unknown",
    Ready = "ready_to_merge",
    BaseMerge = "needs_base_merge",
    Fix = "needs_fix",
    ClaimExpired = "claim_expired",
    Unchecked = "unchecked",
    Stale = "stale",
}

const order: List[Need] = [.Ready, .BaseMerge, .Fix, .ClaimExpired, .Unchecked, .Stale, .Queued, .QueueUnknown]

## A held claim on a pull request, or on the lane whose branch is its head.
export type Holder = {claimant: Str, expires_at: Str, branch: Str?, number: Int, kind: claims.Kind}

## One open pull request as observed. `push_source` says whether `pushed_at` is the push
## GitHub recorded or only the head commit's date.
export type Pull = {
  number: Int,
  url: Str,
  title: Str,
  author: Str?,
  draft: Bool,
  base: Str,
  branch: Str,
  head_repository: Str?,
  head_sha: Str,
  ci: Ci,
  mergeable: Mergeable,
  merge_state: Str,
  queued: Bool?,
  created_at: Str,
  committed_at: Str?,
  pushed_at: Str?,
  push_source: PushSource,
  claim: Holder?,
}

# One repository's observation. `note` reports coverage that is known to be incomplete.
type Entry = {fetched_at: Int, pulls: List[Pull], note: Str?}

# `listed` says the open pull requests were read; an `error` beside it names what else was not.
# `claims_unread` says a pull request without a claim may still have one.
type Seen = {pulls: List[Pull], note: Str?, error: Str?, listed: Bool, claims_unread: Bool = false}

## Output rows, the number of each reason, and why any repository is incomplete. `observed`
## counts the repositories that have an observation.
export type Report = {rows: List[intent.Object], counts: Map[Str, Int], errors: Map[Str, Str], observed: Int}

## Read one nested object field, or an empty object when absent.
export pure child(raw: intent.Object, key: Str) -> intent.Object {
  let empty: intent.Object = {}
  intent.field(raw, key).require(intent.Object) ?? empty
}

pure first(rows: List[intent.Object]) -> intent.Object {
  let empty: intent.Object = {}
  if rows.is_empty() { empty } else { rows[0] }
}

## Read one string field, or null when absent or not a string.
export pure text(raw: intent.Object, key: Str) -> Str? {
  if let Ok(found) = intent.field(raw, key).require(Str) { found } else { null }
}

pure ci_state(state: Str?) -> Ci {
  return Absent when state == null
  return Green when state == "SUCCESS"
  return Red when state == "FAILURE" or state == "ERROR"
  return Pending when state == "PENDING" or state == "EXPECTED"
  Unknown
}

enum CheckState: Str {
  Passed = "SUCCESS", Neutral = "NEUTRAL", Skipped = "SKIPPED",
  CheckPending = "PENDING", Expected = "EXPECTED", Running = "IN_PROGRESS", CheckQueued = "QUEUED", Waiting = "WAITING",
  Action = "ACTION_REQUIRED", Cancelled = "CANCELLED", CheckError = "ERROR", Failure = "FAILURE",
  CheckStale = "STALE", Startup = "STARTUP_FAILURE", Timeout = "TIMED_OUT", Completed = "COMPLETED",
}
enum MergeState: Str {
  MergeClean = "CLEAN", Behind = "BEHIND", Blocked = "BLOCKED", Dirty = "DIRTY",
  Draft = "DRAFT", Hooks = "HAS_HOOKS", Unstable = "UNSTABLE", MergeUnknown = "UNKNOWN",
}
type StateCount = {state: CheckState, count: Int}
type Counts = {totalCount: Int, checkRunCountsByState: List[StateCount], statusContextCountsByState: List[StateCount]}

## GitHub can report SUCCESS for the summary while a rerun is still executing.
export pure observed_ci(summary: Any, partial: Bool) -> Ci {
  return Unknown when partial
  return Absent when summary == null
  guard let rollup = summary.require(intent.Object) else { return Unknown }
  guard let reported = text(rollup, "state") else { return Unknown }
  let state = ci_state(reported)
  return state unless state == Green
  guard let counts = intent.field(rollup, "contexts").require(Counts) else { return Unknown }
  var total = 0
  var pending = false
  var passed = false
  for item in counts.checkRunCountsByState + counts.statusContextCountsByState {
    return Unknown when item.count < 0 or item.count > counts.totalCount - total
    continue when item.count == 0
    total += item.count
    match item.state {
      Passed => { passed = true }
      Neutral | Skipped => {}
      CheckPending | Expected | Running | CheckQueued | Waiting => { pending = true }
      Action | Cancelled | CheckError | Failure | CheckStale | Startup | Timeout => { return Red }
      Completed => { return Unknown }
    }
  }
  return Unknown when total != counts.totalCount
  return Pending when pending
  if passed { Green } else { Unknown }
}

pure mergeability(state: Str?) -> Mergeable {
  return Clean when state == "MERGEABLE"
  return Conflicting when state == "CONFLICTING"
  Undetermined
}

pure bounded_note(more: Bool) -> Str? {
  if more { f"open pull request coverage is partial (first {pull_limit})" } else { null }
}

pure graphql_pull(node: intent.Object, partial: Bool) -> Result[Pull] {
  let commits = child(node, "commits").get("nodes")?.require(List[intent.Object])?
  let commit = child(first(commits), "commit")
  let ci = observed_ci(intent.field(commit, "statusCheckRollup"), partial)
  Ok(
    Pull(
      number: intent.field(node, "number").require()?,
      url: intent.field(node, "url").require()?,
      title: intent.field(node, "title").require()?,
      author: text(child(node, "author"), "login"),
      draft: intent.field(node, "isDraft").require()?,
      base: intent.field(node, "baseRefName").require()?,
      branch: intent.field(node, "headRefName").require()?,
      head_repository: text(child(node, "headRepository"), "nameWithOwner"),
      head_sha: text(commit, "oid") ?? "",
      ci:,
      mergeable: mergeability(text(node, "mergeable")),
      merge_state: text(node, "mergeStateStatus") ?? "UNKNOWN",
      queued: intent.field(node, "isInMergeQueue").require(Bool) ?? null,
      created_at: intent.field(node, "createdAt").require()?,
      committed_at: text(commit, "committedDate"),
      pushed_at: null,
      push_source: Unrecorded,
      claim: null,
    ),
  )
}

pure graphql_query(names: List[Str]) -> Result[Str] {
  var clauses = []
  for index, name in names {
    let parts = name.split("/")
    let owner = codec.encode("json", parts[0])?
    let repo = codec.encode("json", parts[1])?
    let pulls = f"pullRequests(states: OPEN, first: {pull_limit}, orderBy: " + "{field: CREATED_AT, direction: ASC}) "
    let fields = "{ pageInfo { hasNextPage } nodes { " + node_fields + " } }"
    clauses = [@clauses, f"r{index}: repository(owner: {owner}, name: {repo}) " + "{ " + pulls + fields + " }"]
  }

  Ok("query { " + clauses.join(" ") + " }")
}

pure graphql_repository(raw: intent.Object, failure: Str?) -> Seen {
  let none: List[Pull] = []
  let connection = child(raw, "pullRequests")
  guard let nodes = intent.field(connection, "nodes").require(List[intent.Object]) else {
    return Seen(pulls: none, note: null, error: failure ?? github.inaccessible, listed: false)
  }
  var pulls: List[Pull] = []
  for node in nodes {
    guard let pull = graphql_pull(node, failure != null) else {
      return Seen(pulls: none, note: null, error: failure ?? "GitHub returned invalid pull request data", listed: false)
    }
    pulls = [@pulls, pull]
  }

  let more = intent.field(child(connection, "pageInfo"), "hasNextPage") is true
  Seen(pulls:, note: bounded_note(more), error: failure, listed: true)
}

type Answered = {seen: Map[Str, Seen], unanswered: List[Str]}

proc graphql(connection: github.Client, names: List[Str]) -> Result[Answered] {
  var batches = []
  var start = 0
  while start < names.len() {
    let end = if start + batch_size < names.len() { start + batch_size } else { names.len() }
    batches = [@batches, names[start..end]]
    start = end
  }

  let calls = [github.Call(path: "graphql", query: graphql_query(batch)?) for batch in batches]
  let answers = github.exchange(connection, calls)?
  var seen: Map[Str, Seen] = {}
  var unanswered = []
  for position, batch in batches {
    let answer = answers[position]
    let empty: intent.Object = {}
    let response = answer.value.require(intent.Object) ?? empty
    let data = child(response, "data")
    if answer.error != null or data.is_empty() {
      unanswered = unanswered + batch
      continue
    }

    let no_errors: List[intent.Object] = []
    let reported = intent.field(response, "errors").require(List[intent.Object]) ?? no_errors
    let aliases = [f"r{index}" for index in range(batch.len())]
    for index, name in batch {
      let failure = github.root_errors(reported, f"r{index}", aliases)
      seen = seen.set(name, graphql_repository(child(data, f"r{index}"), failure))
    }
  }

  Ok({seen, unanswered})
}

proc rest_pull(connection: github.Client, name: Str, item: intent.Object, detail: github.Reply) -> Result[Pull] {
  let empty: intent.Object = {}
  let document = detail.value.require(intent.Object) ?? empty
  let head = child(item, "head")
  let sha = intent.field(head, "sha").require(Str)?
  let rolled = github.rest_rollup(connection, name, sha)
  let ci: Ci = if let Ok(state) = rolled { ci_state(state) } else { .Unknown }
  let merged = intent.field(document, "mergeable")
  let mergeable = if merged is true { Clean } else if merged is false { Conflicting } else { Undetermined }
  let state = text(document, "mergeable_state") ?? ""
  let merge_state = if state == "" { "UNKNOWN" } else { state.upper() }
  Ok(
    Pull(
      number: intent.field(item, "number").require()?,
      url: intent.field(item, "html_url").require()?,
      title: intent.field(item, "title").require()?,
      author: text(child(item, "user"), "login"),
      draft: intent.field(item, "draft").require()?,
      base: intent.field(child(item, "base"), "ref").require()?,
      branch: intent.field(head, "ref").require()?,
      head_repository: text(child(head, "repo"), "full_name"),
      head_sha: sha,
      ci:,
      mergeable:,
      merge_state:,
      queued: null,
      created_at: intent.field(item, "created_at").require()?,
      committed_at: null,
      pushed_at: null,
      push_source: Unrecorded,
      claim: null,
    ),
  )
}

proc rest(connection: github.Client, names: List[Str]) -> Result[Map[Str, Seen]] {
  let routes = [f"repos/{name}/pulls?state=open&sort=created&direction=asc&per_page=100" for name in names]
  let lists = github.fetch_pages(connection, routes)?
  var seen: Map[Str, Seen] = {}
  for position, name in names {
    let none: List[Pull] = []
    let listing = lists[position]
    if listing.problem != null {
      seen = seen.set(name, Seen(pulls: none, note: null, error: listing.problem, listed: false))
      continue
    }

    let items = listing.value.require(List[intent.Object]) ?? []
    let shown = if items.len() > pull_limit { items[..pull_limit] } else { items }
    let numbers = [intent.field(item, "number").require(Int) ?? 0 for item in shown]
    let details = github.fetch(connection, [f"repos/{name}/pulls/{number}" for number in numbers])?
    var pulls: List[Pull] = []
    var failure = null
    var listed = true
    for index, item in shown {
      guard let pull = rest_pull(connection, name, item, details[index]) else {
        failure = "GitHub returned invalid pull request data"
        listed = false
        break
      }
      pulls = [@pulls, pull]
      if details[index].problem != null {
        failure = details[index].problem
      }
    }

    seen = seen.set(name, Seen(pulls:, note: bounded_note(items.len() > pull_limit), error: failure, listed:))
  }

  Ok(seen)
}

pure ref_query(branch: Str) -> Str {
  branch.replace("%", with: "%25").replace("&", with: "%26").replace("#", with: "%23").replace("+", with: "%2B")
}

# GitHub no longer reports when a commit was pushed, so the branch's latest recorded activity
# stands in. Without it (a deleted fork, or a route the session may not read) the head
# commit's date is kept and labelled as such.
proc pushed(connection: github.Client, name: Str, pulls: List[Pull]) -> Result[List[Pull]] {
  let routes = [
    f"repos/{pull.head_repository ?? name}/activity?ref=refs/heads/{ref_query(pull.branch)}&per_page=1"
    for pull in pulls
  ]
  let replies = github.fetch(connection, routes)?
  var dated: List[Pull] = []
  for index, pull in pulls {
    var found = pull
    let none: List[intent.Object] = []
    let latest = first(replies[index].value.require(List[intent.Object]) ?? none)
    if text(latest, "after") == pull.head_sha and text(latest, "timestamp") != null {
      found.pushed_at = text(latest, "timestamp")
      found.push_source = Pushed
    } else {
      var committed = pull.committed_at
      if committed == null {
        let commit = github.fetch(connection, [f"repos/{name}/commits/{pull.head_sha}"])?[0]
        let empty: intent.Object = {}
        let document = commit.value.require(intent.Object) ?? empty
        committed = text(child(child(document, "commit"), "committer"), "date")
      }

      found.pushed_at = committed
      found.push_source = if committed == null { .Unrecorded } else { .Committed }
    }

    dated = [@dated, found]
  }

  Ok(dated)
}

# A claim on the pull request wins; otherwise a lane claim on an issue that names its head
# branch. Released claims hold nothing, and a live claim beats an expired one.
proc holder(tips: List[claims.Tip], name: Str, pull: Pull, now: Int) -> Result[Holder?] {
  let held = [tip.claim for tip in tips if tip.claim.target.repository == name and tip.claim.state == .Held]
  let direct = [claim for claim in held if claim.target.kind == .Pull and claim.target.number == pull.number]
  let own_branch = (pull.head_repository ?? "").lower() == name.lower()
  let lanes = [claim for claim in held if own_branch and claim.branch == pull.branch]
  let candidates = if direct.is_empty() { lanes } else { direct }
  return Ok(null) when candidates.is_empty()

  var chosen = candidates[0]
  for claim in candidates {
    if claims.is_live(claim, now) {
      chosen = claim
      break
    }
  }

  Ok(
    Holder(
      claimant: chosen.claimant,
      expires_at: chosen.expires_at,
      branch: chosen.branch,
      number: chosen.target.number,
      kind: chosen.target.kind,
    ),
  )
}

pure unsettled(seen: Seen) -> Bool {
  ! [pull for pull in seen.pulls if pull.mergeable == Undetermined].is_empty()
}

proc observe(connection: github.Client, names: List[Str], now: Int) -> Result[Map[Str, Seen]] {
  let answer = graphql(connection, names)?
  var seen = answer.seen
  # GitHub computes mergeability after it is first asked for, so ask once more.
  let pending = [item.key for item in seen if unsettled(item.value)]
  if ! pending.is_empty() {
    time.sleep(time.millis(mergeability_pause))
    let again = graphql(connection, pending)?
    for item in again.seen {
      if item.value.listed {
        seen = seen.set(item.key, item.value)
      }
    }
  }

  if ! answer.unanswered.is_empty() {
    for item in rest(connection, answer.unanswered)? {
      seen = seen.set(item.key, item.value)
    }
  }

  let open = [item.key for item in seen if ! item.value.pulls.is_empty()]
  return Ok(seen) when open.is_empty()

  let listing = claims.list(connection, open)?
  for name in open {
    var found = seen.get(name)?
    var pulls: List[Pull] = []
    var problems = []
    if let Ok(prior) = found.error.require(Str) {
      problems = [prior]
    }

    for pull in pushed(connection, name, found.pulls)? {
      var claimed = pull
      let matched = try {
        holder(listing.tips, name, pull, now)?
      }
      if let Ok(value) = matched {
        claimed.claim = value
      } else if let Err(problem) = matched {
        found.claims_unread = true
        problems = [@problems, f"claims unread: {problem.message}"]
      }

      pulls = [@pulls, claimed]
    }

    let refused = [item.value for item in listing.errors if item.key == name or item.key.starts_with(name + "#")]
    if ! refused.is_empty() {
      found.claims_unread = true
      problems = [@problems, f"claims unread: {refused.join("; ")}"]
    }

    found.pulls = pulls
    problems = problems + unread(found)
    if ! problems.is_empty() {
      found.error = problems.join("; ")
    }

    seen = seen.set(name, found)
  }

  Ok(seen)
}

pure hashes(pulls: List[Pull]) -> Str {
  [f"#{pull.number}" for pull in pulls].join(", ")
}

# A value that could not be read hides the reasons that depend on it, so it is reported.
pure unread(seen: Seen) -> List[Str] {
  var problems = []
  # A GraphQL error already says why the checks are unknown.
  let checks = [pull for pull in seen.pulls if pull.ci == Unknown]
  if seen.error == null and ! checks.is_empty() {
    problems = [@problems, f"checks unread: {hashes(checks)}"]
  }

  let undetermined = [pull for pull in seen.pulls if pull.mergeable == Undetermined]
  if ! undetermined.is_empty() {
    problems = [@problems, f"mergeability not computed yet: {hashes(undetermined)}"]
  }

  let undated = [pull for pull in seen.pulls if pull.push_source == Unrecorded]
  if ! undated.is_empty() {
    problems = [@problems, f"push time unread: {hashes(undated)}"]
  }

  problems
}

pure holds(need: Need, pull: Pull, expired: Bool, idle: Int?, stale_after: Int) -> Bool {
  let open = ! pull.draft and pull.mergeable == Clean
  let merge = pull.merge_state.require(MergeState) ?? .MergeUnknown
  match need {
    Queued => pull.queued == true
    QueueUnknown => pull.queued == null
    Ready => pull.queued == false and open and merge == .MergeClean and pull.ci == Green
    BaseMerge => pull.queued == false and pull.mergeable == Conflicting
    Fix => pull.queued == false and pull.ci == Red
    ClaimExpired => expired
    Unchecked => pull.queued == false and open and pull.ci == Absent
    Stale => (idle ?? 0) >= stale_after
  }
}

proc since(stamp: Str?, now: Int) -> Result[Int?] {
  return Ok(null) when stamp == null
  let seconds = now - claims.epoch(stamp)?
  Ok(if seconds > 0 { seconds } else { 0 })
}

proc row(
  name: Str,
  pull: Pull,
  claims_unread: Bool,
  observed: Int,
  stale_after: Int,
  now: Int,
) -> Result[intent.Object] {
  var claim: Any = null
  var expired = false
  let held = pull.claim
  if held != null {
    expired = claims.epoch(held.expires_at)? + claims.takeover_grace <= now
    claim = {
      claimant: held.claimant,
      live: ! expired,
      expires_at: held.expires_at,
      branch: held.branch,
      number: held.number,
      kind: f"{held.kind}",
    }
  }

  let idle = since(pull.pushed_at, now)?
  Ok({
    repository: name,
    number: pull.number,
    url: pull.url,
    title: pull.title,
    author: pull.author,
    draft: pull.draft,
    base: pull.base,
    branch: pull.branch,
    head_sha: pull.head_sha,
    ci: f"{pull.ci}",
    mergeable: f"{pull.mergeable}",
    merge_state: pull.merge_state,
    queued: pull.queued,
    created_at: pull.created_at,
    age_seconds: since(pull.created_at, now)?,
    pushed_at: pull.pushed_at,
    push_source: f"{pull.push_source}",
    since_push_seconds: idle,
    claim: claim,
    claim_unread: claims_unread and held == null,
    needs: [f"{need}" for need in order if holds(need, pull, expired, idle, stale_after)],
    observed_age_seconds: observed,
  })
}

type Rank = {need: Int, repository: Str, number: Int}

pure rank(item: intent.Object) -> Rank {
  let found = intent.field(item, "needs").require(List[Str]) ?? []
  var position = order.len()
  if ! found.is_empty() {
    for index, need in order {
      if f"{need}" == found[0] {
        position = index
      }
    }
  }

  Rank(
    need: position,
    repository: intent.field(item, "repository").require(Str) ?? "",
    number: intent.field(item, "number").require(Int) ?? 0,
  )
}

## Report the open pull requests of `names`. `cached` reads GitHub for observations older
## than five minutes, `refresh` for all of them, and `offline` never does. A repository whose
## pull requests cannot be listed keeps its last observation; one read in part shows what was
## read. Both are listed in `errors`.
export proc report(
  names: List[Str],
  freshness: Str,
  stale_hours: Int,
) [fs, net, process, env, time, error] -> Result[Report, Error] {
  let location = cache.forge_file(github.api_base(), "fleet-prs-v1.json")
  let cached = cache.read(location)
  let now = time.now() / 1000
  var entries: Map[Str, Entry] = {}
  var errors: Map[Str, Str] = {}
  var needed = []
  var claims_unread: Set[Str] = set.empty()
  for name in names {
    let stored = intent.field(cached.entries, name)
    var fetched = -1
    if let Ok(entry) = stored.require(Entry) {
      entries = entries.set(name, entry)
      fetched = entry.fetched_at
    }

    let fresh = fetched >= 0 and fetched <= now and now - fetched < ttl
    if freshness == "offline" {
      if fetched < 0 {
        errors = errors.set(name, cached.problem ?? "no cached pull request observation")
      }
    } else if freshness == "refresh" or ! fresh {
      needed = [@needed, name]
    }
  }

  if ! needed.is_empty() {
    var saved = cached.entries
    var changed = false
    for item in observe(github.client(), needed, now)? {
      let found = item.value
      let entry = Entry(now, found.pulls, found.note)
      # Only a complete read is cached. A partial one is still newer than the cache; a failed
      # listing is not.
      if let Ok(message) = found.error.require(Str) {
        let kept = if ! found.listed and item.key in entries { "; showing the cached observation" } else { "" }
        errors = errors.set(item.key, message + kept)
        if found.listed or (! (item.key in entries) and ! found.pulls.is_empty()) {
          entries = entries.set(item.key, entry)
          claims_unread = claims_unread.add(item.key) when found.claims_unread
        }
      } else {
        entries = entries.set(item.key, entry)
        saved = saved.set(item.key, entry)
        changed = true
      }
    }

    if changed {
      let written = try { cache.update(location, cached.entries, saved)? }
      if let Err(problem) = written {
        errors = errors.set("cache", problem.message)
      }
    }
  }

  var rows: List[intent.Object] = []
  for item in entries {
    let entry = item.value
    if let Ok(note) = entry.note.require(Str) {
      if ! (item.key in errors) {
        errors = errors.set(item.key, note)
      }
    }

    let observed = if now > entry.fetched_at { now - entry.fetched_at } else { 0 }
    for pull in entry.pulls {
      rows = [@rows, row(item.key, pull, item.key in claims_unread, observed, stale_hours * 3600, now)?]
    }
  }

  let sorted = rows |> sort-by(rank) |> collect()
  var counts: Map[Str, Int] = {open: sorted.len()}
  for item in sorted {
    for code in intent.field(item, "needs").require(List[Str])? {
      counts = counts.set(code, (counts.get(code) ?? 0) + 1)
    }
  }

  Ok(Report(rows: sorted, counts:, errors:, observed: entries.len()))
}
