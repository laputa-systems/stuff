##! Ownership claims on GitHub issues and pull requests, recorded in one claim comment and the
##! `claimed` label. The comment is authoritative; comment ids are server-assigned and the
##! lowest live one wins a race.

use github
use intent

## The claim record schema written inside the fenced JSON block.
export const schema = "stuff.fleet.claim.v2"

## The schema of a legacy claim commit message, read only by migrate.
export const legacy_schema = "stuff.fleet.claim.v1"

## The version of the `--json` output.
export const result_schema = "stuff.fleet.claim-result.v1"

## Lease in seconds when none is requested.
export const default_lease = 21600

## The longest lease, in seconds.
export const max_lease = 86400

## Seconds past expiry before anyone else may take a claim over, to absorb clock differences.
export const takeover_grace = 300

const gc_grace = 86400
const marker = "<!-- stuff-fleet-claim v2 -->"
const legacy_marker = "<!-- stuff-fleet-claim v1 -->"
const label = "claimed"
const namespace = "heads/claims"
const no_commit = "0000000000000000000000000000000000000000"
const delete_mutation = "mutation($input: UpdateRefsInput!) { updateRefs(input: $input) { clientMutationId } }"
const protocol_url = "https://github.com/laputa-systems/stuff/blob/main/docs/fleet.md#claiming-issues-and-pull-requests"
const session_variables = [
  {harness: "claude", name: "CLAUDE_CODE_SESSION_ID"},
  {harness: "codex", name: "CODEX_THREAD_ID"},
  {harness: "devin", name: "DEVIN_SESSION_ID"},
  {harness: "opencode", name: "OPENCODE_SESSION_ID"},
  {harness: "pi", name: "PI_SESSION_ID"},
]

## Whether a claim holds its target or gave it up.
export enum State: Str { Held = "held", Released = "released" }

## What one operation did to one target.
export enum Verdict: Str {
    Acquired = "acquired",
    Collected = "collected",
    Expired = "expired",
    Free = "free",
    Busy = "held",
    LostRace = "lost_race",
    NotHolder = "not_holder",
    GaveUp = "released",
    Renewed = "renewed",
    TakenOver = "taken_over",
    Yours = "yours",
}

## Issues and pull requests share one number sequence; GitHub decides which a number is.
export enum Kind: Str { Issue = "issue", Pull = "pull" }

## An issue or pull request as a caller names it.
export type Target = {repository: Str, number: Int}

## An issue or pull request as a claim records it.
export type Subject = {repository: Str, kind: Kind, number: Int}

## The JSON message of one claim.
export type Claim = {
  schema: Str,
  target: Subject,
  state: State,
  claimant: Str,
  branch: Str?,
  summary: Str?,
  acquired_at: Str,
  renewed_at: Str,
  expires_at: Str,
}

type Recorded = {
  schema: Str,
  claimant: Str,
  state: State,
  branch: Str?,
  summary: Str?,
  acquired_at: Str,
  renewed_at: Str,
  expires_at: Str,
}

## One claim comment and the claim it records.
export type Tip = {id: Int, claim: Claim, created_at: Str?}

## What the caller asks to record on the lane it holds. Null keeps the recorded value.
export type Lane = {branch: Str?, summary: Str?}

## The result of one operation on one target; `status` is the process exit code.
export type Outcome = {
  status: Int,
  result: Verdict,
  subject: Subject,
  claim: Claim?,
  live: Bool,
  mirror_error: Str?,
}

pure denied(text: Str) -> Str {
  "invalid claim target '" + text + "'; use OWNER/REPO#NUMBER or an issue or pull request URL"
}

pure plain_name(name: Str) -> Bool {
  name not in [".", ".."] and rx"^[A-Za-z0-9_.-]+$".matches(name)
}

## Check an `OWNER/REPO` repository name.
export pure repository_name(text: Str) -> Result[Str, Error] {
  let parts = text.split("/")
  fail f"invalid repository '{text}'; use OWNER/REPO" unless parts.len() == 2 and plain_name(parts[0]) and plain_name(
    parts[1],
  )
  Ok(text)
}

## Parse `OWNER/REPO#NUMBER` or a github.com issue or pull request URL.
export pure parse_target(text: Str) -> Result[Target, Error] {
  let short = rx"^([^/\s#]+/[^/\s#]+)#([1-9][0-9]{0,9})$"
  let url = rx"^https://github\.com/([^/\s#]+/[^/\s#]+)/(?:issues|pull)/([1-9][0-9]{0,9})/?(?:[?#]\S*)?$"
  let found = if short.matches(text) { short.captures(text) } else { url.captures(text) }
  fail denied(text) when found.is_empty()
  Ok(Target(repository_name(found[1])?, found[2] as Int))
}

## Parse a lease such as `90m` or `6h` into seconds, up to the maximum lease.
export pure parse_lease(text: Str) -> Result[Int, Error] {
  let form = rx"^([1-9][0-9]{0,6})([smh])$"
  fail f"invalid lease '{text}'; use a duration such as 90m or 6h" unless form.matches(text)
  let parts = form.captures(text)
  let unit = if parts[2] == "h" { 3600 } else if parts[2] == "m" { 60 } else { 1 }
  let seconds = parts[1] as Int * unit
  fail f"lease '{text}' exceeds the 24h maximum" when seconds > max_lease
  Ok(seconds)
}

## Check an opaque `<harness>:<host>:<session>` claimant.
export pure claimant_name(text: Str) -> Result[Str, Error] {
  let form = rx"^[A-Za-z0-9._-]{1,64}:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9._-]{1,128}$"
  fail f"invalid claimant '{text}'; use <harness>:<host>:<session> from letters, digits, '.', '_' and '-'" unless form.matches(
    text,
  )
  Ok(text)
}

## Check a lane branch or summary: one line, short enough to show in a comment.
export pure lane_text(text: Str, name: Str) -> Result[Str, Error] {
  let one_line = ! ("\n" in text or "\r" in text)
  fail f"{name} must be one line of at most 200 characters" unless one_line and text.count_chars() <= 200
  Ok(text)
}

proc random_hex() -> Result[Str] {
  Ok(hash.sha256(random.bytes(32)?).hex()[..16])
}

# A random identifier kept on this machine, so claims from one host can be told apart without
# publishing anything derived from its name.
proc host_id(state: Path) -> Result[Str] {
  let file = fp"{state}/stuff/claim-host-id"
  if file.exists() {
    let stored = file.read_text()?.trim()
    return Ok(stored) when rx"^[0-9a-f]{16}$".matches(stored)
  }

  file.parent().mkdir()
  file.write_atomic(f"{random_hex()?}\n")
  Ok(file.read_text()?.trim())
}

## The user state directory shared by claims and fleet changes.
export proc state_root() [env, error] -> Result[Str, Error] {
  let configured = e"XDG_STATE_HOME" ?? ""
  return Ok(configured) when configured != ""
  let home = e"HOME"?
  Ok(f"{home}/.local/state")
}

## Make a claimant name that no other caller has. Its session part is random, not the harness
## session, which subagents and child processes inherit.
export proc new_claimant() [fs, env, error] -> Result[Str, Error] {
  let found = [variable.harness for variable in session_variables if (env.get(variable.name) ?? "") != ""]
  let harness = if found.len() == 1 { found[0] } else { "agent" }
  claimant_name(f"{harness}:{host_id(fp"{state_root()?}")?}:{random_hex()?}")
}

## Format epoch seconds as the RFC 3339 UTC form claims store.
export proc stamp(seconds: Int) [time, error] -> Result[Str, Error] {
  time.format(seconds * 1000000000, "%Y-%m-%dT%H:%M:%SZ", utc: true)
}

## Read an RFC 3339 UTC time as epoch seconds.
export proc epoch(text: Str) [time, error] -> Result[Int, Error] {
  let form = rx"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:Z|\+00:00)$"
  fail f"'{text}' is not an RFC 3339 UTC time" unless form.matches(text)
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
  Ok(nanoseconds / 1000000000)
}

## A claim is live, so only its holder may change it, while it is held and until the takeover
## grace after its expiry has passed.
export proc is_live(claim: Claim, now: Int) [time, error] -> Result[Bool, Error] {
  return Ok(false) when claim.state == .Released
  Ok(epoch(claim.expires_at)? + takeover_grace > now)
}

pure subject_key(subject: Subject) -> Str {
  let kind = if subject.kind == .Pull { "pull" } else { "issue" }
  f"{subject.repository}#{kind}/{subject.number}"
}

pure inline(text: Str) -> Str {
  "`" + text.replace("`", with: "'") + "`"
}

pure kept(requested: Str?, recorded: Str?) -> Str? {
  if requested == null { recorded } else { requested }
}

pure claim_record(claim: Claim) -> Recorded {
  Recorded(
    schema: claim.schema,
    claimant: claim.claimant,
    state: claim.state,
    branch: claim.branch,
    summary: claim.summary,
    acquired_at: claim.acquired_at,
    renewed_at: claim.renewed_at,
    expires_at: claim.expires_at,
  )
}

## Build the v2 claim comment body for a claim.
export proc comment_body(claim: Claim) -> Result[Str, Error] {
  let target = f"{claim.target.repository}#{claim.target.number}"
  let headline = f"**Claimed** by {inline(claim.claimant)} until {inline(claim.expires_at)}."
  var lines = [marker, headline, ""]
  if claim.branch != null {
    lines = [@lines, f"- Lane branch: {inline(claim.branch)}"]
  }

  if claim.summary != null {
    lines = [@lines, f"- Summary: {inline(claim.summary)}"]
  }

  let command = inline(f"fleet claim acquire {target} --as NAME")
  lines = [@lines, f"- Check or claim: {command}", f"- Protocol: {protocol_url}", "", "```json"]
  let payload = codec.encode("json", claim_record(claim))?
  let finished = [@lines, payload, "```", ""]
  Ok(finished.join("\n"))
}

## Read a v2 claim from a marker comment on `subject`, or null when the body is not a claim comment.
export proc read_claim(subject: Subject, body: Str) -> Result[Claim?, Error] {
  return Ok(null) unless body.starts_with(marker)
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

  fail "the claim comment has no JSON block" when payload.is_empty()
  let value = codec.decode("json", payload.join("\n"))?
  let record = value.require(Recorded)?
  fail f"unsupported claim schema '{record.schema}'" unless record.schema == schema
  Ok(
    Claim(
      schema: record.schema,
      target: subject,
      state: record.state,
      claimant: record.claimant,
      branch: record.branch,
      summary: record.summary,
      acquired_at: record.acquired_at,
      renewed_at: record.renewed_at,
      expires_at: record.expires_at,
    ),
  )
}

proc expect(reply: github.Reply, action: Str) -> Result[Any] {
  guard reply.problem == null else {
    fail f"{reply.problem} {action}"
  }

  Ok(reply.value)
}

pure object(value: Any) -> Result[intent.Object] {
  value.require()
}

pure text_field(data: intent.Object, key: Str) -> Result[Str] {
  intent.field(data, key).require()
}

pure merge_problems(left: Str?, right: Str?) -> Str? {
  return right when left == null
  return left when right == null
  let first = left
  let second = right
  f"{first}; {second}"
}

## Ask GitHub whether a number is an issue or a pull request, refusing numbers that are neither.
export proc resolve(connection: github.Client, target: Target) [net, error] -> Result[Subject, Error] {
  let reply = github.send(connection, "GET", f"repos/{target.repository}/issues/{target.number}")?
  let found = object(expect(reply, f"reading {target.repository}#{target.number}")?)?
  let kind: Kind = if "pull_request" in found { .Pull } else { .Issue }
  Ok(Subject(repository: target.repository, kind:, number: target.number))
}

proc parse_comment_row(subject: Subject, row: intent.Object) -> Result[Tip?] {
  let body = intent.field(row, "body").require(Str) ?? ""
  let found = try { read_claim(subject, body)? }
  if let Err(problem) = found {
    fail problem.message
  }

  if let Ok(parsed) = found {
    if let claim_value = parsed {
      let id = intent.field(row, "id").require(Int)?
      let created = if let Ok(value) = intent.field(row, "created_at").require(Str) { value } else { null }
      return Ok(Tip(id:, claim: claim_value, created_at: created))
    }
  }

  Ok(null)
}

type TipOrder = {a_repository: Str, b_kind: Str, c_number: Int, d_id: Int}

pure tip_order(tip: Tip) -> TipOrder {
  {
    a_repository: tip.claim.target.repository,
    b_kind: if tip.claim.target.kind == .Pull { "pull" } else { "issue" },
    c_number: tip.claim.target.number,
    d_id: tip.id,
  }
}

proc sorted_tips(tips: List[Tip]) -> List[Tip] {
  tips |> sort-by(tip_order) |> collect()
}

proc comments_for(connection: github.Client, subject: Subject) -> Result[List[Tip], Error] {
  let route = f"repos/{subject.repository}/issues/{subject.number}/comments?per_page=100"
  let reply = github.fetch_pages(connection, [route])?[0]
  fail reply.problem when reply.problem != null
  let rows = reply.value.require(List[intent.Object])?
  var tips: List[Tip] = []
  for row in rows {
    let parsed = parse_comment_row(subject, row)?
    if let tip = parsed {
      tips = [@tips, tip]
    }
  }

  Ok(sorted_tips(tips))
}

proc live_tips(tips: List[Tip], now: Int) -> Result[List[Tip]] {
  var live: List[Tip] = []
  for tip in tips {
    if is_live(tip.claim, now) {
      live = [@live, tip]
    }
  }

  Ok(live)
}

proc find_tip(tips: List[Tip], id: Int) -> Tip? {
  for tip in tips {
    return tip when tip.id == id
  }

  null
}

proc post_comment(connection: github.Client, subject: Subject, claim: Claim) -> Result[Int] {
  let body: intent.Object = {body: comment_body(claim)?}
  let route = f"repos/{subject.repository}/issues/{subject.number}/comments"
  let reply = github.send(connection, "POST", route, body)?
  let found = object(expect(reply, "posting the claim comment")?)?
  Ok(intent.field(found, "id").require()?)
}

proc patch_comment(connection: github.Client, subject: Subject, id: Int, claim: Claim) -> Result[Bool] {
  let body: intent.Object = {body: comment_body(claim)?}
  let route = f"repos/{subject.repository}/issues/comments/{id}"
  let reply = github.send(connection, "PATCH", route, body)?
  return Ok(true) when reply.problem == null
  return Ok(false) when reply.status == 404
  fail reply.problem
}

proc delete_comment(connection: github.Client, subject: Subject, id: Int) -> Result[Bool] {
  let route = f"repos/{subject.repository}/issues/comments/{id}"
  let reply = github.send(connection, "DELETE", route)?
  return Ok(true) when reply.problem == null
  return Ok(false) when reply.status == 404
  fail reply.problem
}

proc ensure_label(connection: github.Client, subject: Subject) -> Result[Str?] {
  let repository = subject.repository
  let existing = github.send(connection, "GET", f"repos/{repository}/labels/{label}")?
  if existing.problem != null {
    return Ok(existing.problem) unless existing.status == 404
    let body: intent.Object = {name: label, color: "d93f0b", description: "Held by a fleet claim"}
    let made = github.send(connection, "POST", f"repos/{repository}/labels", body)?
    return Ok(made.problem) when made.problem != null and made.status != 422
  }

  let body: intent.Object = {labels: [label]}
  let added = github.send(connection, "POST", f"repos/{repository}/issues/{subject.number}/labels", body)?
  Ok(added.problem)
}

proc clear_label(connection: github.Client, subject: Subject) -> Result[Str?] {
  let route = f"repos/{subject.repository}/issues/{subject.number}/labels/{label}"
  let removed = github.send(connection, "DELETE", route)?
  return Ok(null) when removed.problem == null or removed.status == 404
  Ok(removed.problem)
}

proc refused(status: Int, result: Verdict, subject: Subject, tip: Tip?, now: Int) -> Result[Outcome] {
  guard tip != null else {
    return Ok(Outcome(status:, result:, subject:, claim: null, live: false, mirror_error: null))
  }

  let live = is_live(tip.claim, now)?
  Ok(Outcome(status:, result:, subject:, claim: tip.claim, live:, mirror_error: null))
}

proc not_holding(subject: Subject, current: Tip?, now: Int) -> Result[Outcome] {
  refused(5, .NotHolder, subject, current, now)
}

proc own_tip(tips: List[Tip], claimant: Str, now: Int) -> Result[Tip?, Error] {
  var live: Tip? = null
  var any: Tip? = null
  for tip in tips {
    if tip.claim.claimant == claimant and tip.claim.state == .Held {
      any = tip
      if live == null and is_live(tip.claim, now) {
        live = tip
      }
    }
  }

  if live != null { live } else { any }
}

proc renew_tip(
  connection: github.Client,
  subject: Subject,
  tip: Tip,
  lease: Int,
  lane: Lane,
  now: Int,
) -> Result[Claim?] {
  var claim = tip.claim
  claim.branch = kept(lane.branch, claim.branch)
  claim.summary = kept(lane.summary, claim.summary)
  claim.renewed_at = stamp(now)?
  claim.expires_at = stamp(now + lease)?
  let updated = patch_comment(connection, subject, tip.id, claim)?
  return Ok(null) unless updated
  Ok(claim)
}

## Take a free, released or expired target, or extend this claimant's own live claim.
export proc acquire(
  connection: github.Client,
  target: Target,
  claimant: Str,
  lease: Int,
  lane: Lane,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let tips = comments_for(connection, subject)?
  let live = live_tips(tips, now)?
  if ! live.is_empty() {
    let winner = live[0]
    return refused(3, .Busy, subject, winner, now) when winner.claim.claimant != claimant
    let renewed = renew_tip(connection, subject, winner, lease, lane, now)?
    guard let claim = renewed else { fail "your claim comment disappeared while it was updated" }
    let label_error = ensure_label(connection, subject)?
    return Ok(Outcome(status: 0, result: .Renewed, subject:, claim:, live: true, mirror_error: label_error))
  }

  var takeover = false
  if ! tips.is_empty() {
    let latest = tips[-1]
    takeover = latest.claim.state == .Held and latest.claim.claimant != claimant
  }

  let at = stamp(now)?
  let claim = Claim(
    schema:,
    target: subject,
    state: .Held,
    claimant:,
    ...lane,
    acquired_at: at,
    renewed_at: at,
    expires_at: stamp(now + lease)?,
  )
  let own_id = post_comment(connection, subject, claim)?
  let after = comments_for(connection, subject)?
  let live_after = live_tips(after, now)?
  let mine = find_tip(after, own_id)
  fail "the claim comment was not readable after posting" when mine == null
  if live_after.is_empty() or live_after[0].id != own_id {
    let removed = delete_comment(connection, subject, own_id)?
    if ! live_after.is_empty() {
      let winner = live_after[0]
      if winner.claim.claimant == claimant {
        let renewed = renew_tip(connection, subject, winner, lease, lane, now)?
        guard let claim_value = renewed else {
          fail "your claim comment disappeared while it was updated"
        }
        let label_error = ensure_label(connection, subject)?
        return Ok(
          Outcome(status: 0, result: .Renewed, subject:, claim: claim_value, live: true, mirror_error: label_error),
        )
      }

      return refused(3, .Busy, subject, winner, now)
    }

    fail "the claim comment was not live after posting" unless removed
  }

  let label_error = ensure_label(connection, subject)?
  var cleanup_error = null
  for tip in after {
    if tip.id < own_id and ! is_live(tip.claim, now) {
      let deleted = try { delete_comment(connection, subject, tip.id)? }
      if let Err(problem) = deleted {
        cleanup_error = merge_problems(cleanup_error, problem.message)
      }
    }
  }

  let mirror_error = merge_problems(label_error, cleanup_error)
  let result: Verdict = if takeover { .TakenOver } else { .Acquired }
  Ok(Outcome(status: 0, result:, subject:, claim:, live: true, mirror_error:))
}

## Extend this claimant's claim. An expired claim can be renewed until someone takes it over.
export proc renew(
  connection: github.Client,
  target: Target,
  claimant: Str,
  lease: Int,
  lane: Lane,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let tips = comments_for(connection, subject)?
  let live = live_tips(tips, now)?
  let winner = if live.is_empty() { null } else { live[0] }
  let mine = own_tip(tips, claimant, now)?
  guard let own = mine else {
    return not_holding(subject, winner, now)
  }

  if is_live(own.claim, now) {
    return not_holding(subject, live[0], now) when ! live.is_empty() and live[0].id < own.id
  } else if ! live.is_empty() {
    return not_holding(subject, live[0], now)
  }

  let renewed = renew_tip(connection, subject, own, lease, lane, now)?
  guard let claim = renewed else {
    return not_holding(subject, winner, now)
  }

  Ok(Outcome(status: 0, result: .Renewed, subject:, claim:, live: true, mirror_error: null))
}

## Give up this claimant's claim. Releasing it again reports not_holder.
export proc release(
  connection: github.Client,
  target: Target,
  claimant: Str,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let tips = comments_for(connection, subject)?
  let live = live_tips(tips, now)?
  let winner = if live.is_empty() { null } else { live[0] }
  var own: List[Tip] = []
  for tip in tips {
    if tip.claim.claimant == claimant and tip.claim.state == .Held {
      own = [@own, tip]
    }
  }

  return not_holding(subject, winner, now) when own.is_empty()

  if ! live.is_empty() and live[0].claim.claimant != claimant {
    return not_holding(subject, live[0], now)
  }

  var released = own[0].claim
  released.state = .Released
  released.renewed_at = stamp(now)?
  released.expires_at = released.renewed_at
  for tip in own {
    let removed = delete_comment(connection, subject, tip.id)?
    return not_holding(subject, winner, now) unless removed
  }

  var live_remains = false
  for tip in tips {
    if ! (tip.claim.claimant == claimant) and tip.claim.state == .Held {
      if is_live(tip.claim, now) {
        live_remains = true
      }
    }
  }

  var mirror_error = null
  if ! live_remains {
    mirror_error = clear_label(connection, subject)?
  }

  Ok(Outcome(status: 0, result: .GaveUp, subject:, claim: released, live: false, mirror_error:))
}

## Report who holds a target. Status 3 means a live claimant other than `claimant` holds it.
export proc show(
  connection: github.Client,
  target: Target,
  claimant: Str?,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let tips = comments_for(connection, subject)?
  let live = live_tips(tips, now)?
  if ! live.is_empty() {
    let winner = live[0]
    return refused(0, .Yours, subject, winner, now) when winner.claim.claimant == (claimant ?? "")
    return refused(3, .Busy, subject, winner, now)
  }

  return refused(0, .Free, subject, null, now) when tips.is_empty()
  let latest = tips[-1]
  return refused(0, .GaveUp, subject, latest, now) when latest.claim.state == .Released
  refused(0, .Expired, subject, latest, now)
}

## The claims found in several repositories, and why any repository could not be read.
export type Listing = {tips: List[Tip], errors: Map[Str, Str]}

proc search_route(repository: Str) -> Str {
  f"search/issues?q=repo:{repository}+label:{label}&per_page=100"
}

## List every claim comment in the repositories, including expired ones on labeled items.
export proc list(connection: github.Client, repositories: List[Str]) [net, error] -> Result[Listing, Error] {
  var errors: Map[Str, Str] = {}
  var tips: List[Tip] = []
  return Ok(Listing(tips:, errors:)) when repositories.is_empty()
  let routes = [search_route(repository) for repository in repositories]
  let replies = github.fetch_pages(connection, routes, "items")?
  var subjects: List[Subject] = []
  for index, repository in repositories {
    let reply = replies[index]
    if reply.problem != null {
      errors = errors.set(repository, reply.problem)
      continue
    }

    let document = reply.value.require(intent.Object)?
    let items = intent.field(document, "items").require(List[intent.Object])?
    if intent.field(document, "incomplete_results") is true {
      errors = errors.set(repository, "GitHub search results were incomplete")
    }

    for item in items {
      let number = intent.field(item, "number").require(Int)?
      let kind: Kind = if "pull_request" in item { .Pull } else { .Issue }
      subjects = [@subjects, Subject(repository:, kind:, number:)]
    }
  }

  let comment_routes = [
    f"repos/{subject.repository}/issues/{subject.number}/comments?per_page=100"
    for subject in subjects
  ]
  let comment_replies = github.fetch_pages(connection, comment_routes)?
  for index, subject in subjects {
    let reply = comment_replies[index]
    let key = f"{subject.repository}#{subject.number}"
    if reply.problem != null {
      errors = errors.set(key, reply.problem)
      continue
    }

    let rows = reply.value.require(List[intent.Object])?
    for row in rows {
      let parsed = try { parse_comment_row(subject, row)? }
      if let Ok(found) = parsed {
        if let tip = found {
          tips = [@tips, tip]
        }
      } else if let Err(problem) = parsed {
        errors = errors.set(key, problem.message)
      }
    }
  }

  Ok(Listing(tips: sorted_tips(tips), errors:))
}

proc sweep_comment(connection: github.Client, tip: Tip, now: Int) -> Result[intent.Object] {
  let claim = tip.claim
  let subject = claim.target
  let stale = claim.state == .Released or epoch(claim.expires_at)? + gc_grace <= now
  if stale {
    let removed = delete_comment(connection, subject, tip.id)?
    let _ = removed
    let outcome = Outcome(status: 0, result: .Collected, subject:, claim:, live: false, mirror_error: null)
    Ok({outcome, live: false, present: false})
  } else if ! is_live(claim, now) {
    let outcome = Outcome(status: 0, result: .Expired, subject:, claim:, live: false, mirror_error: null)
    Ok({outcome, live: false, present: true})
  } else {
    Ok({outcome: null, live: true, present: true})
  }
}

## What a collection pass did, and the claims it could not finish.
export type Sweep = {outcomes: List[Outcome], errors: Map[Str, Str]}

## Delete long-expired claim comments, mark newer expired claims as expired, and remove the
## label where nothing is live. Live claims are left alone and not reported.
export proc gc(connection: github.Client, tips: List[Tip], now: Int) [net, time, error] -> Result[Sweep, Error] {
  var outcomes: List[Outcome] = []
  var errors: Map[Str, Str] = {}
  var groups: Map[Str, List[Tip]] = {}
  var order = []
  for tip in tips {
    let key = subject_key(tip.claim.target)
    if ! (key in groups) {
      order = [@order, key]
    }

    groups = groups.set(key, [@groups.get(key) ?? [], tip])
  }

  for key in order {
    let members = groups.get(key)?
    let subject = members[0].claim.target
    var live = false
    var failed = false
    for tip in members {
      let swept = try { sweep_comment(connection, tip, now)? }
      if let Ok(item) = swept {
        if intent.field(item, "live") is true {
          live = true
        }

        if let Ok(outcome) = intent.field(item, "outcome").require(Outcome) {
          outcomes = [@outcomes, outcome]
        }
      } else if let Err(problem) = swept {
        failed = true
        let display = f"{subject.repository}#{subject.number}"
        errors = errors.set(display, problem.message)
      }
    }

    if ! live and ! failed {
      let label_error = clear_label(connection, subject)?
      if label_error != null {
        let display = f"{subject.repository}#{subject.number}"
        errors = errors.set(display, label_error)
      }
    }
  }

  Ok(Sweep(outcomes:, errors:))
}

## One legacy claim ref read for migration.
export type MigrationItem = {subject: Subject, sha: Str, claim: Claim}

## The legacy claim refs found and why any could not be read.
export type MigrationPlan = {items: List[MigrationItem], errors: Map[Str, Str]}

## One legacy claim ref's migration result.
export type MigrationOutcome = {
  subject: Subject,
  sha: Str,
  claim: Claim,
  live: Bool,
  migrated: Bool,
  deleted: Bool,
  error: Str?,
}

## What a migration pass did, and the refs it could not finish.
export type MigrationResult = {outcomes: List[MigrationOutcome], errors: Map[Str, Str]}

pure legacy_ref_name(subject: Subject) -> Str {
  f"refs/{namespace}/{subject.kind}/{subject.number}"
}

type LegacyRef = {subject: Subject, sha: Str}

proc legacy_ref(repository: Str, row: intent.Object) -> Result[LegacyRef?] {
  let form = rx"^refs/heads/claims/(issue|pull)/([1-9][0-9]{0,9})$"
  let name = text_field(row, "ref")?
  return Ok(null) unless form.matches(name)
  let parts = form.captures(name)
  let kind: Kind = if parts[1] == "pull" { .Pull } else { .Issue }
  let sha = text_field(object(intent.field(row, "object"))?, "sha")?
  Ok(LegacyRef(subject: Subject(repository:, kind:, number: parts[2] as Int), sha:))
}

proc legacy_claim(connection: github.Client, subject: Subject, sha: Str) -> Result[Claim] {
  let reply = github.send(connection, "GET", f"repos/{subject.repository}/git/commits/{sha}")?
  let found = object(expect(reply, f"reading claim commit {sha}")?)?
  let message = text_field(found, "message")?
  let decoded = try { codec.decode("json", message)?.require(Claim)? }
  guard let claim = decoded else {
    fail f"unreadable claim at {legacy_ref_name(subject)} in {subject.repository}; remove it by hand"
  }

  let described = claim.target.kind == subject.kind and claim.target.number == subject.number
  fail f"unreadable claim at {legacy_ref_name(subject)} in {subject.repository}: it does not describe this target" unless claim.schema == legacy_schema and described
  var current = claim
  current.target = subject
  Ok(current)
}

## List legacy `refs/heads/claims/*` refs and read each claim commit without writing.
export proc plan_migration(
  connection: github.Client,
  repositories: List[Str],
) [net, error] -> Result[MigrationPlan, Error] {
  var errors: Map[Str, Str] = {}
  var items: List[MigrationItem] = []
  return Ok(MigrationPlan(items:, errors:)) when repositories.is_empty()
  let routes = [f"repos/{name}/git/matching-refs/{namespace}/?per_page=100" for name in repositories]
  let replies = github.fetch_pages(connection, routes)?
  for index, repository in repositories {
    let reply = replies[index]
    continue when reply.status == 409
    if reply.problem != null {
      errors = errors.set(repository, reply.problem)
      continue
    }

    let rows = reply.value.require(List[intent.Object])?
    for row in rows {
      let found = legacy_ref(repository, row)?
      guard let reference = found else { continue }
      let key = f"{repository}#{reference.subject.number}"
      let read = try { legacy_claim(connection, reference.subject, reference.sha)? }
      if let Ok(claim) = read {
        items = [@items, MigrationItem(...reference, claim:)]
      } else if let Err(problem) = read {
        errors = errors.set(key, problem.message)
      }
    }
  }

  Ok(MigrationPlan(items:, errors:))
}

proc find_claim_marker(connection: github.Client, subject: Subject) -> Result[Int?] {
  let route = f"repos/{subject.repository}/issues/{subject.number}/comments?per_page=100"
  let reply = github.fetch_pages(connection, [route])?[0]
  fail reply.problem when reply.problem != null
  let rows = reply.value.require(List[intent.Object])?
  for row in rows {
    let body = intent.field(row, "body").require(Str) ?? ""
    if body.starts_with(marker) or body.starts_with(legacy_marker) {
      return Ok(intent.field(row, "id").require(Int)?)
    }
  }

  Ok(null)
}

proc write_migrated_comment(connection: github.Client, subject: Subject, claim: Claim) -> Result[Int] {
  let existing = find_claim_marker(connection, subject)?
  if existing != null {
    let id = existing
    let body: intent.Object = {body: comment_body(claim)?}
    let route = f"repos/{subject.repository}/issues/comments/{id}"
    let reply = github.send(connection, "PATCH", route, body)?
    let _ = expect(reply, "updating the migrated claim comment")?
    return Ok(id)
  }

  post_comment(connection, subject, claim)
}

# REST cannot delete a ref conditionally, so migration keeps this one GraphQL write: it deletes
# the ref only while it still points at `parent`.
proc delete_ref(connection: github.Client, subject: Subject, parent: Str) -> Result[Bool] {
  let found = github.send(connection, "GET", f"repos/{subject.repository}")?
  let repository = text_field(object(expect(found, f"reading {subject.repository}")?)?, "node_id")?
  let update = {name: legacy_ref_name(subject), beforeOid: parent, afterOid: no_commit, force: false}
  let input: intent.Object = {repositoryId: repository, refUpdates: [update]}
  let refusal = github.mutate(connection, delete_mutation, {input})?
  Ok(refusal == null)
}

## Write a v2 claim comment for each live held legacy claim, then delete each legacy ref with a
## compare-and-swap check. A dry run writes nothing.
export proc run_migration(
  connection: github.Client,
  plan: MigrationPlan,
  now: Int,
  dry_run: Bool,
) [net, time, error] -> Result[MigrationResult, Error] {
  var outcomes: List[MigrationOutcome] = []
  var errors = plan.errors
  for item in plan.items {
    let live = item.claim.state == .Held and is_live(item.claim, now)?
    let key = f"{item.subject.repository}#{item.subject.number}"
    if dry_run {
      outcomes = [
        @outcomes,
        MigrationOutcome(...item, live:, migrated: false, deleted: false, error: null),
      ]
      continue
    }

    var migrated = false
    var deleted = false
    var failure = null
    var claim_value = item.claim
    if live {
      claim_value.schema = schema
      let written = try { write_migrated_comment(connection, item.subject, claim_value)? }
      if let Ok(id) = written {
        let _ = id
        let label_error = try { ensure_label(connection, item.subject)? }
        if let Ok(problem) = label_error {
          if problem != null {
            failure = problem
          } else {
            migrated = true
          }
        } else if let Err(problem) = label_error {
          failure = problem.message
        }
      } else if let Err(problem) = written {
        failure = problem.message
      }
    }

    if failure == null {
      let removal = try { delete_ref(connection, item.subject, item.sha)? }
      if let Ok(gone) = removal {
        if gone {
          deleted = true
        } else {
          failure = "the claim ref moved or could not be deleted"
        }
      } else if let Err(problem) = removal {
        failure = problem.message
      }
    }

    if failure != null {
      errors = errors.set(key, failure)
    }

    outcomes = [
      @outcomes,
      MigrationOutcome(
        subject: item.subject,
        sha: item.sha,
        claim: claim_value,
        live:,
        migrated:,
        deleted:,
        error: failure,
      ),
    ]
  }

  Ok(MigrationResult(outcomes:, errors:))
}
