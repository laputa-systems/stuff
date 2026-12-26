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

## Seconds past expiry the holder may still renew. In-flight edits can still race takeover.
export const renew_grace = 150

const gc_grace = 86400

## The kinds an issue search can ask for. GitHub refuses an app's user token a search that
## names neither, so a read of both sends one query per kind.
export const search_kinds = ["is:issue", "is:pull-request"]

const marker = "<!-- stuff-fleet-claim v2 -->"
const legacy_marker = "<!-- stuff-fleet-claim v1 -->"
const label = "claimed"
const namespace = "heads/claims"
const no_commit = "0000000000000000000000000000000000000000"
const delete_mutation = "mutation($input: UpdateRefsInput!) { updateRefs(input: $input) { clientMutationId } }"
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

proc renewable(claim: Claim, now: Int) -> Result[Bool, Error] {
  return Ok(false) unless claim.state == .Held
  Ok(epoch(claim.expires_at)? + renew_grace > now)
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
  var headline = f"**Claimed** by {inline(claim.claimant)} until {inline(claim.expires_at)}."
  headline = f"**Released** by {inline(claim.claimant)}." when claim.state == .Released
  var lines = [marker, headline, ""]
  if claim.branch != null {
    lines = [@lines, f"- Lane branch: {inline(claim.branch)}"]
  }

  if claim.summary != null {
    lines = [@lines, f"- Summary: {inline(claim.summary)}"]
  }

  lines = [@lines, "", "```json"]
  let payload = codec.encode("json", claim_record(claim))?
  let finished = [@lines, payload, "```", "", @protocol(claim.target), ""]
  Ok(finished.join("\n"))
}

pure protocol(target: Subject) -> List[Str] {
  let repo = target.repository
  let item = f"{target.repository}#{target.number}"
  let comments = f"repos/{repo}/issues/{target.number}/comments"
  let labels = f"repos/{repo}/issues/{target.number}/labels"
  [
    "<details><summary>Claim protocol</summary>",
    "",
    "Only the winning held record grants a lease. Recheck it before working. Serialize writes per claimant.",
    "",
    f"- **Fleet CLI** (stuff checkout, `GH_TOKEN` set): `fleet/fleet claim acquire|renew|release|show {item} --as NAME`. Get NAME once from `fleet/fleet claim name` (`harness:host:session`, never a person). Exit 3: someone else holds it; exit 5: you no longer hold it. Stop work on either.",
    f"- **Live claims:** comments starting with `{marker}` by an `OWNER`, `MEMBER` or `COLLABORATOR` or the authenticated viewer, with `state` `held` and `expires_at` (capped at 24h after the comment was last edited) plus 5 minutes still ahead. The live comment with the lowest id holds the item.",
    f"- **Acquire:** list `gh api --paginate '{comments}?per_page=100'`. If another claimant holds it, stop. Renew your own live winner. If free, post a new held record with your claimant and times: `gh api -X POST {comments} -F body=@claim.md --jq .id`. Re-list until your comment appears, wait a few seconds and list again. If a lower id is live, mark your post released as below. If you win, add the label (`gh api -X POST {labels} -f 'labels[]=claimed'`) and verify it.",
    f"- **Renew** after half the lease (default 6h, at most 24h): `gh api -X PATCH repos/{repo}/issues/comments/ID -F body=@claim.md` with new `renewed_at` and `expires_at`, keeping `acquired_at`. Renewal works until 150 seconds past `expires_at`; past `expires_at`, stop until a renewal succeeds.",
    f"- **Release:** PATCH your held comment with `state` set to `released` and `renewed_at` and `expires_at` set to now. Confirm by listing again. If no live claim remains, `gh api -X DELETE {labels}/claimed`.",
    "- **Take over** only after `expires_at` plus 5 minutes: acquire as above.",
    "",
    "</details>",
  ]
}

## Read a v2 claim from a marker comment on `subject`, or null when the body is not a claim comment.
export proc read_claim(subject: Subject, body: Str, edited_at: Str? = null) -> Result[Claim?, Error] {
  let lines = body.split("\n")
  return Ok(null) unless lines[0].trim() == marker
  var inside = false
  var payload = []
  for line in lines {
    let trimmed = line.trim()
    if ! inside and trimmed == "```json" {
      inside = true
      continue
    }

    if inside and trimmed == "```" {
      inside = false
      break
    }

    if inside {
      payload = [@payload, line]
    }
  }

  fail "the claim comment has no complete JSON block" when inside or payload.is_empty()
  let value = codec.decode("json", payload.join("\n"))?
  let record = value.require(Recorded)?
  fail f"unsupported claim schema '{record.schema}'" unless record.schema == schema
  let _ = claimant_name(record.claimant)?
  let _ = epoch(record.acquired_at)?
  let renewed = epoch(record.renewed_at)?
  let expires = epoch(record.expires_at)?
  let since = lease_start(renewed, edited_at)
  let bounded = if expires > since + max_lease { stamp(since + max_lease)? } else { record.expires_at }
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
      expires_at: bounded,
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

## Ask GitHub whether a number is an issue or a pull request, refusing numbers that are neither.
export proc resolve(connection: github.Client, target: Target) [net, error] -> Result[Subject, Error] {
  let reply = github.send(connection, "GET", f"repos/{target.repository}/issues/{target.number}")?
  let found = object(expect(reply, f"reading {target.repository}#{target.number}")?)?
  let kind: Kind = if "pull_request" in found { .Pull } else { .Issue }
  Ok(Subject(repository: target.repository, kind:, number: target.number))
}

# The time the lease cap counts from: when GitHub says the comment was last written, so a claimant
# whose clock runs ahead cannot keep a claim live past the cap (STUF-214), else `renewed_at`.
proc lease_start(renewed: Int, edited_at: Str?) -> Int {
  guard let text = edited_at else { return renewed }
  if let Ok(edited) = epoch(text) { edited } else { renewed }
}

## Whether GitHub identifies the author as a collaborator or the authenticated user.
export pure trusted(association: Str, login: Str, viewer: Str) -> Bool {
  association in ["OWNER", "MEMBER", "COLLABORATOR"] or (viewer != "" and login.lower() == viewer.lower())
}

proc viewer_login(connection: github.Client) -> Result[Str] {
  let reply = github.send(connection, "GET", "user")?
  let row = object(expect(reply, "identifying the claim viewer")?)?
  let login = text_field(row, "login")?
  fail "missing claim viewer" when login.trim() == ""
  Ok(login)
}

## Apply the claim author trust rule to a GitHub REST item.
export pure trusted_row(row: intent.Object, viewer: Str) -> Bool {
  let user_row = intent.field(row, "user").require(intent.Object) ?? {}
  trusted(
    intent.field(row, "author_association").require(Str) ?? "",
    intent.field(user_row, "login").require(Str) ?? "",
    viewer,
  )
}

proc comment_rows(connection: github.Client, subject: Subject) -> Result[List[intent.Object]] {
  let reply = github.fetch_pages(connection, [comment_route(subject)])?[0]
  fail reply.problem when reply.problem != null
  reply.value.require()
}

pure comment_route(subject: Subject) -> Str {
  f"repos/{subject.repository}/issues/{subject.number}/comments?per_page=100"
}

proc parse_rows(subject: Subject, rows: List[intent.Object], viewer: Str) -> Result[List[Tip]] {
  var tips: List[Tip] = []
  for row in rows {
    continue unless trusted_row(row, viewer)
    let body = intent.field(row, "body").require(Str) ?? ""
    let edited = if let Ok(value) = intent.field(row, "updated_at").require(Str) { value } else { null }
    let parsed = read_claim(subject, body, edited) ?? null
    if let claim = parsed {
      if let Ok(id) = intent.field(row, "id").require(Int) {
        let created = if let Ok(value) = intent.field(row, "created_at").require(Str) { value } else { null }
        tips = [@tips, Tip(id:, claim:, created_at: created)]
      }
    }
  }

  Ok(tips)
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

## Read all REST comment pages for one subject, ignoring untrusted and malformed records.
export proc comments_for(connection: github.Client, subject: Subject, viewer: Str) -> Result[List[Tip], Error] {
  Ok(sorted_tips(parse_rows(subject, comment_rows(connection, subject)?, viewer)?))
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

proc has_label(connection: github.Client, subject: Subject) -> Result[Bool] {
  let route = f"repos/{subject.repository}/issues/{subject.number}/labels?per_page=100"
  let reply = github.fetch_pages(connection, [route])?[0]
  fail reply.problem when reply.problem != null
  for row in reply.value.require(List[intent.Object])? {
    return Ok(true) when text_field(row, "name")?.lower() == label
  }

  Ok(false)
}

proc repair_label(connection: github.Client, subject: Subject) -> Result[Str?] {
  let marked = has_label(connection, subject)
  guard let present = marked else { |problem| return Ok(problem.message) }
  return Ok(null) when present
  ensure_label(connection, subject)
}

proc ensure_label(connection: github.Client, subject: Subject) -> Result[Str?] {
  let body: intent.Object = {labels: [label]}
  let added = github.send(connection, "POST", f"repos/{subject.repository}/issues/{subject.number}/labels", body)?
  return Ok(added.problem) when added.problem != null
  let marked = has_label(connection, subject)
  guard let present = marked else { |problem| return Ok(problem.message) }
  return Ok(null) when present
  Ok(f"claimed label missing after attach on {subject.repository}#{subject.number}; check repository provisioning")
}

proc clear_label(connection: github.Client, subject: Subject) -> Result[Str?] {
  let route = f"repos/{subject.repository}/issues/{subject.number}/labels/{label}"
  let removed = github.send(connection, "DELETE", route)?
  return Ok(null) when removed.problem == null or removed.status == 404
  Ok(removed.problem)
}

proc clear_if_unheld(connection: github.Client, subject: Subject, viewer: Str, now: Int) -> Result[Str?] {
  let tips = comments_for(connection, subject, viewer)
  guard let current = tips else { |problem| return Ok(problem.message) }
  let live = live_tips(current, now)?
  return Ok(null) unless live.is_empty()
  let problem = clear_label(connection, subject)?
  return Ok(problem) when problem != null
  let after = comments_for(connection, subject, viewer)
  guard let visible = after else { |failure| return Ok(failure.message) }
  return Ok(null) when live_tips(visible, now)?.is_empty()
  repair_label(connection, subject)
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

proc renew_tip(
  connection: github.Client,
  subject: Subject,
  tip: Tip,
  viewer: Str,
  lease: Int,
  lane: Lane,
  now: Int,
) -> Result[Claim?] {
  let before = live_tips(comments_for(connection, subject, viewer)?, now)?
  return Ok(null) when before.is_empty() or before[0] != tip or ! renewable(tip.claim, now)
  var claim = tip.claim
  claim.branch = kept(lane.branch, claim.branch)
  claim.summary = kept(lane.summary, claim.summary)
  claim.renewed_at = stamp(now)?
  claim.expires_at = stamp(now + lease)?
  let updated = patch_comment(connection, subject, tip.id, claim)?
  return Ok(null) unless updated
  let after = live_tips(comments_for(connection, subject, viewer)?, now)?
  return Ok(null) when after.is_empty() or after[0].id != tip.id or after[0].claim != claim
  Ok(after[0].claim)
}

proc released_record(claim: Claim, now: Int) -> Result[Claim] {
  let at = stamp(now)?
  var released = claim
  released.state = .Released
  released.renewed_at = at
  released.expires_at = at
  Ok(released)
}

proc discard_post(connection: github.Client, claim: Claim, id: Int, now: Int, viewer: Str) {
  let subject = claim.target
  let released = released_record(claim, now)?
  for pause in [0, 100, 200] {
    time.sleep(time.millis(pause))
    let updated = patch_comment(connection, subject, id, released)
    if updated is Ok(_) {
      let read = comments_for(connection, subject, viewer)
      if let Ok(tips) = read {
        if let tip = find_tip(tips, id) {
          return when tip.claim == released
        }
      }
      fail f"claim comment {id} was not readable as released on {subject.repository}#{subject.number}"
    }
  }

  fail f"could not release claim comment {id} on {subject.repository}#{subject.number}"
}

proc posted_tips(connection: github.Client, subject: Subject, viewer: Str, id: Int) -> Result[List[Tip]] {
  for pause in [0, 100, 200] {
    time.sleep(time.millis(pause))
    let read = comments_for(connection, subject, viewer)
    if let Ok(tips) = read {
      if let first = find_tip(tips, id) {
        time.sleep(100ms)
        let confirmed = comments_for(connection, subject, viewer)
        if let Ok(visible) = confirmed {
          return Ok(visible) when find_tip(visible, id) == first
        }
      }
    }
  }

  fail f"claim comment {id} was not readable after posting"
}

type Contest = {id: Int, winner: Tip}

proc post_and_check(connection: github.Client, claim: Claim, viewer: Str, now: Int) -> Result[Contest] {
  let subject = claim.target
  let id = post_comment(connection, subject, claim)?
  let read = posted_tips(connection, subject, viewer, id)
  guard let tips = read else { |problem|
    discard_post(connection, claim, id, now, viewer)
    fail problem.message
  }

  let live = live_tips(tips, now)?
  if live.is_empty() or live[0].id != id {
    discard_post(connection, claim, id, now, viewer)
    fail f"claim comment {id} was not live after posting" when live.is_empty()
  }

  if live[0].id == id and live[0].claim != claim {
    fail f"claim comment {id} changed after posting"
  }

  Ok(Contest(id:, winner: live[0]))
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
  let viewer = viewer_login(connection)?
  let tips = comments_for(connection, subject, viewer)?
  let live = live_tips(tips, now)?
  if ! live.is_empty() {
    let winner = live[0]
    return refused(3, .Busy, subject, winner, now) when winner.claim.claimant != claimant
    guard renewable(winner.claim, now) else {
      fail "your claim is past its renewal grace; acquire it again once the takeover grace ends"
    }
    let renewed = renew_tip(connection, subject, winner, viewer, lease, lane, now)?
    guard let claim = renewed else { fail "your winning claim edit could not be confirmed" }
    let label_error = repair_label(connection, subject)?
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
  let contest = post_and_check(connection, claim, viewer, now)?
  let winner = contest.winner
  if winner.id != contest.id {
    return refused(3, .Busy, subject, winner, now) when winner.claim.claimant != claimant
    guard renewable(winner.claim, now) else {
      fail "your claim is past its renewal grace; acquire it again once the takeover grace ends"
    }
    let renewed = renew_tip(connection, subject, winner, viewer, lease, lane, now)?
    guard let claim_value = renewed else { fail "your winning claim edit could not be confirmed" }
    let label_error = repair_label(connection, subject)?
    return Ok(Outcome(status: 0, result: .Renewed, subject:, claim: claim_value, live: true, mirror_error: label_error))
  }

  let mirror_error = ensure_label(connection, subject)?
  let result: Verdict = if takeover { .TakenOver } else { .Acquired }
  Ok(Outcome(status: 0, result:, subject:, claim: winner.claim, live: true, mirror_error:))
}

## Extend this claimant's winning claim while it is live.
export proc renew(
  connection: github.Client,
  target: Target,
  claimant: Str,
  lease: Int,
  lane: Lane,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let viewer = viewer_login(connection)?
  let tips = comments_for(connection, subject, viewer)?
  let live = live_tips(tips, now)?
  return not_holding(subject, null, now) when live.is_empty()
  let winner = live[0]
  return not_holding(subject, winner, now) when winner.claim.claimant != claimant or ! renewable(winner.claim, now)
  let renewed = renew_tip(connection, subject, winner, viewer, lease, lane, now)?
  guard let claim = renewed else {
    return not_holding(subject, winner, now)
  }

  let label_error = repair_label(connection, subject)?
  Ok(Outcome(status: 0, result: .Renewed, subject:, claim:, live: true, mirror_error: label_error))
}

## Give up this claimant's claim. Releasing it again reports not_holder.
export proc release(
  connection: github.Client,
  target: Target,
  claimant: Str,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let viewer = viewer_login(connection)?
  let tips = comments_for(connection, subject, viewer)?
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

  for tip in own {
    let released = released_record(tip.claim, now)?
    let updated = patch_comment(connection, subject, tip.id, released)?
    return not_holding(subject, winner, now) unless updated
  }

  let visible = comments_for(connection, subject, viewer)?
  for tip in own {
    guard let current = find_tip(visible, tip.id) else { fail f"claim comment {tip.id} missing after release" }
    fail f"release of claim comment {tip.id} was not confirmed" unless current.claim == released_record(tip.claim, now)?
  }

  let released = released_record(own[0].claim, now)?
  let mirror_error = clear_if_unheld(connection, subject, viewer, now)?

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
  let viewer = viewer_login(connection)?
  let tips = comments_for(connection, subject, viewer)?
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
export type Listing = {tips: List[Tip], errors: Map[Str, Str], subjects: List[Subject]}

## List claim comments on issues and pulls found by one paginated search per owner and kind.
export proc list(connection: github.Client, repositories: List[Str]) [net, time, error] -> Result[Listing, Error] {
  var errors: Map[Str, Str] = {}
  var tips: List[Tip] = []
  var subjects: List[Subject] = []
  var owners = []
  var wanted: Map[Str, Str] = {}
  var seen: Set[Str] = set.empty()
  for repository in repositories {
    let name = repository.lower()
    let owner = name.split("/")[0]
    owners = [@owners, owner] when owner not in owners
    wanted = wanted.set(name, repository)
  }

  var searched = []
  var routes = []
  for owner in owners {
    for kind in search_kinds {
      searched = [@searched, owner]
      routes = [@routes, f"search/issues?q=user:{owner}+label:{label}+{kind}&per_page=100"]
    }
  }

  let replies = github.fetch_pages(connection, routes, "items")?
  for index, owner in searched {
    let reply = replies[index]
    let document = reply.value.require(intent.Object) ?? {}
    let items = intent.field(document, "items").require(List[intent.Object]) ?? []
    var problem = reply.problem
    if problem == null {
      let total = intent.field(document, "total_count").require(Int)?
      if total > items.len() or intent.field(document, "incomplete_results") is true {
        problem = "GitHub search results were incomplete"
      }
    }

    if problem != null {
      for repository in repositories {
        if repository.lower().starts_with(owner + "/") {
          errors = errors.set(repository, problem)
        }
      }
    }

    for item in items {
      let url = text_field(item, "repository_url")?
      let form = rx"/repos/([^/]+/[^/]+)$"
      let parts = form.captures(url)
      fail "GitHub claim search returned an invalid repository URL" when parts.is_empty()
      let name = parts[1].lower()
      continue when name not in wanted
      let number = intent.field(item, "number").require(Int)?
      let key = f"{name}#{number}"
      continue when key in seen
      seen = seen.add(key)
      let kind: Kind = if "pull_request" in item { .Pull } else { .Issue }
      subjects = [@subjects, Subject(repository: wanted.get(name)?, kind:, number:)]
    }
  }

  let viewer = if subjects.is_empty() { "" } else { viewer_login(connection)? }
  let comment_routes = [comment_route(subject) for subject in subjects]
  let comment_replies = github.fetch_pages(connection, comment_routes)?
  for index, subject in subjects {
    let reply = comment_replies[index]
    let key = f"{subject.repository}#{subject.number}"
    if reply.problem != null {
      errors = errors.set(key, reply.problem)
      continue
    }

    let rows = reply.value.require(List[intent.Object])?
    tips = tips + parse_rows(subject, rows, viewer)?
  }

  Ok(Listing(tips: sorted_tips(tips), errors:, subjects:))
}

proc sweep_comment(connection: github.Client, tip: Tip, now: Int) -> Result[Outcome?] {
  let claim = tip.claim
  let subject = claim.target
  if claim.state == .Released or epoch(claim.expires_at)? + gc_grace <= now {
    let _ = delete_comment(connection, subject, tip.id)?
    return Ok(Outcome(status: 0, result: .Collected, subject:, claim:, live: false, mirror_error: null))
  }

  return Ok(null) when is_live(claim, now)
  Ok(Outcome(status: 0, result: .Expired, subject:, claim:, live: false, mirror_error: null))
}

## What a collection pass did, and the claims it could not finish.
export type Sweep = {outcomes: List[Outcome], errors: Map[Str, Str]}

## Delete long-expired claim comments, mark newer expired claims as expired, and remove the
## label where nothing is live. Live claims are left alone and not reported.
export proc gc(connection: github.Client, listing: Listing, now: Int) [net, time, error] -> Result[Sweep, Error] {
  var outcomes: List[Outcome] = []
  var errors: Map[Str, Str] = {}
  var groups: Map[Str, List[Tip]] = {}
  for tip in listing.tips {
    let key = subject_key(tip.claim.target)
    groups = groups.set(key, [@groups.get(key) ?? [], tip])
  }

  let viewer = if listing.subjects.is_empty() { "" } else { viewer_login(connection)? }
  for subject in listing.subjects {
    let display = f"{subject.repository}#{subject.number}"
    continue when display in listing.errors
    for tip in groups.get(subject_key(subject)) ?? [] {
      let swept = sweep_comment(connection, tip, now)
      if let Ok(item) = swept {
        if let outcome = item {
          outcomes = [@outcomes, outcome]
        }
      } else if let Err(problem) = swept {
        errors = errors.set(display, problem.message)
      }
    }

    if display not in errors {
      let label_error = clear_if_unheld(connection, subject, viewer, now)?
      if label_error != null {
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
) [net, time, error] -> Result[MigrationPlan, Error] {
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

proc write_migrated_comment(connection: github.Client, claim: Claim, now: Int) {
  let subject = claim.target
  let viewer = viewer_login(connection)?
  let rows = comment_rows(connection, subject)?
  let tips = sorted_tips(parse_rows(subject, rows, viewer)?)
  let live = live_tips(tips, now)?
  if ! live.is_empty() {
    let current = live[0]
    fail f"claim conflict with {current.claim.claimant}" unless current.claim.claimant == claim.claimant
    # A rerun after the ref was renewed past this comment's lease carries the later expiry over
    # before the ref is deleted, so the claim does not end early (STUF-213).
    if epoch(claim.expires_at)? > epoch(current.claim.expires_at)? {
      var renewed = current.claim
      renewed.renewed_at = claim.renewed_at
      renewed.expires_at = claim.expires_at
      let carried = patch_comment(connection, subject, current.id, renewed)?
      fail f"could not carry the renewed lease into claim comment {current.id}" unless carried
    }

    return
  }

  for row in rows {
    let body = intent.field(row, "body").require(Str) ?? ""
    if body.split("\n")[0].trim() == legacy_marker and trusted_row(row, viewer) {
      let id = intent.field(row, "id").require(Int)?
      continue unless patch_comment(connection, subject, id, claim)
      let after = live_tips(comments_for(connection, subject, viewer)?, now)?
      fail f"migrated claim comment {id} was not readable" when find_tip(after, id) == null
      # The v1 comment's low id outranks a v2 claim posted since the first read, whose claimant
      # believes it holds the item, so give the migrated claim up rather than take the item over.
      for tip in after {
        guard tip.claim.claimant == claim.claimant else {
          discard_post(connection, claim, id, now, viewer)
          fail f"claim conflict with {tip.claim.claimant}"
        }
      }

      return
    }
  }

  let contest = post_and_check(connection, claim, viewer, now)?
  fail f"claim conflict with {contest.winner.claim.claimant}" unless contest.winner.claim.claimant == claim.claimant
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
      let written = try { write_migrated_comment(connection, claim_value, now)? }
      if let Ok(_) = written {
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
