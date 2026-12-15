##! Ownership claims on GitHub issues and pull requests, held in `refs/heads/claims/<kind>/<number>`.
##! The ref is authoritative. It moves only by fast-forward and is deleted only by compare-and-swap;
##! the label and comment mirror it.

use github
use intent

## The claim commit message format.
export const schema = "stuff.fleet.claim.v1"

## The version of the `--json` output.
export const result_schema = "stuff.fleet.claim-result.v1"

## Lease in seconds when none is requested.
export const default_lease = 21600

## The longest lease, in seconds.
export const max_lease = 86400

## Seconds past expiry before anyone else may take a claim over, to absorb clock differences.
export const takeover_grace = 300

const gc_grace = 86400
const empty_tree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

# GitHub refuses a non-fast-forward `force: false` update only under `refs/heads/`; anywhere
# else a stale writer silently replaces the ref.
const namespace = "heads/claims"
const marker = "<!-- stuff-fleet-claim v1 -->"
const label = "claimed"
const comment_pages = 20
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

## Whether a claim commit holds its target or gave it up.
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

## The JSON message of one claim commit.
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

## A claim together with the commit its ref points at.
export type Tip = {sha: Str, claim: Claim}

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

pure ref_name(subject: Subject) -> Str {
  f"{namespace}/{subject.kind}/{subject.number}"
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

proc read_commit(connection: github.Client, subject: Subject, sha: Str) -> Result[Claim] {
  let reply = github.send(connection, "GET", f"repos/{subject.repository}/git/commits/{sha}")?
  let found = object(expect(reply, f"reading claim commit {sha}")?)?
  let message = text_field(found, "message")?
  let decoded = try {
    codec.decode("json", message)?.require(Claim)?
  }
  guard let claim = decoded else {
    fail f"unreadable claim at refs/{ref_name(subject)} in {subject.repository}; remove it by hand"
  }
  let described = claim.target.kind == subject.kind and claim.target.number == subject.number
  fail f"unreadable claim at refs/{ref_name(subject)} in {subject.repository}: it does not describe this target" unless claim.schema == schema and described
  # The ref already places the claim; the recorded repository name is stale after a rename.
  var current = claim
  current.target = subject
  Ok(current)
}

## Read the current claim, or null when the target has never been claimed or was collected.
export proc read(connection: github.Client, subject: Subject) [net, error] -> Result[Tip?, Error] {
  let reply = github.send(connection, "GET", f"repos/{subject.repository}/git/ref/{ref_name(subject)}")?
  return Ok(null) when reply.status == 404
  let found = object(expect(reply, f"reading refs/{ref_name(subject)}")?)?
  let sha = text_field(object(intent.field(found, "object"))?, "sha")?
  Ok(Tip(sha:, claim: read_commit(connection, subject, sha)?))
}

proc commit(connection: github.Client, claim: Claim, parents: List[Str]) -> Result[Str] {
  let author = {name: "stuff fleet claim", email: "claims@fleet.invalid", date: claim.renewed_at}
  let body: intent.Object = {
    message: codec.encode("json", claim)?,
    tree: empty_tree,
    parents,
    author,
    committer: author,
  }
  let reply = github.send(connection, "POST", f"repos/{claim.target.repository}/git/commits", body)?
  text_field(object(expect(reply, "writing a claim commit")?)?, "sha")
}

# GitHub answers 422 both for a ref that lost a race and for a request it rejects, so the
# ref's current position decides which happened.
proc create(connection: github.Client, subject: Subject, sha: Str) -> Result[Bool] {
  let body: intent.Object = {ref: f"refs/{ref_name(subject)}", sha}
  let reply = github.send(connection, "POST", f"repos/{subject.repository}/git/refs", body)?
  return Ok(true) when reply.problem == null
  return Ok(false) when reply.status == 422 and read(connection, subject)? != null
  fail f"{reply.problem} creating refs/{ref_name(subject)}"
}

proc advance(connection: github.Client, subject: Subject, sha: Str, parent: Str) -> Result[Bool] {
  let body: intent.Object = {sha, force: false}
  let reply = github.send(connection, "PATCH", f"repos/{subject.repository}/git/refs/{ref_name(subject)}", body)?
  return Ok(true) when reply.problem == null
  if reply.status == 422 or reply.status == 409 {
    let current = read(connection, subject)?
    return Ok(false) when current == null
    return Ok(false) when current.sha != parent
  }

  fail f"{reply.problem} updating refs/{ref_name(subject)}"
}

pure inline(text: Str) -> Str {
  "`" + text.replace("`", with: "'") + "`"
}

pure comment_body(claim: Claim, live: Bool) -> Str {
  let target = f"{claim.target.repository}#{claim.target.number}"
  let holder = inline(claim.claimant)
  let headline = if claim.state == .Released {
    f"**Released** by {holder} at {inline(claim.renewed_at)}. Nobody holds this."
  } else if live {
    f"**Claimed** by {holder} until {inline(claim.expires_at)}."
  } else {
    f"**Claim expired.** {holder} held this until {inline(claim.expires_at)}. Anyone may take it over."
  }
  var lines = [marker, headline, ""]
  if claim.branch != null {
    lines = [@lines, f"- Lane branch: {inline(claim.branch)}"]
  }

  if claim.summary != null {
    lines = [@lines, f"- Summary: {inline(claim.summary)}"]
  }

  let command = inline(f"fleet claim acquire {target} --as NAME")
  let reference = inline(f"refs/{ref_name(claim.target)}")
  lines = [@lines, f"- Check or claim: {command}", f"- Authoritative record: {reference} ([protocol]({protocol_url}))"]
  lines.join("\n") + "\n"
}

type Comment = {id: Int, body: Str}

proc mirror_comment(connection: github.Client, subject: Subject) -> Result[Comment?] {
  let base = f"repos/{subject.repository}/issues/{subject.number}/comments?per_page=100"
  for page in range(comment_pages) {
    let reply = github.send(connection, "GET", f"{base}&page={page + 1}")?
    let rows = expect(reply, "listing comments")?.require(List[intent.Object])?
    for row in rows {
      let body = intent.field(row, "body").require(Str) ?? ""
      return Ok(Comment(id: intent.field(row, "id").require()?, body:)) when body.starts_with(marker)
    }

    return Ok(null) when rows.len() < 100
  }

  fail f"the claim comment was not found in the first {comment_pages} pages of comments"
}

proc add_label(connection: github.Client, subject: Subject) {
  let repository = subject.repository
  let existing = github.send(connection, "GET", f"repos/{repository}/labels/{label}")?
  if existing.status == 404 {
    let body: intent.Object = {name: label, color: "d93f0b", description: "Held by a fleet claim"}
    let made = github.send(connection, "POST", f"repos/{repository}/labels", body)?
    if made.status != 422 {
      let _ = expect(made, "creating the label")?
    }
  } else {
    let _ = expect(existing, "reading the label")?
  }

  let body: intent.Object = {labels: [label]}
  let added = github.send(connection, "POST", f"repos/{repository}/issues/{subject.number}/labels", body)?
  let _ = expect(added, "adding the label")?
  Ok()
}

proc project(connection: github.Client, claim: Claim, live: Bool) {
  let subject = claim.target
  if live {
    add_label(connection, subject)
  } else {
    let route = f"repos/{subject.repository}/issues/{subject.number}/labels/{label}"
    let removed = github.send(connection, "DELETE", route)?
    if removed.status != 404 {
      let _ = expect(removed, "removing the label")?
    }
  }

  let body: intent.Object = {body: comment_body(claim, live)}
  let existing = mirror_comment(connection, subject)?
  if existing == null {
    return when ! live
    let route = f"repos/{subject.repository}/issues/{subject.number}/comments"
    let _ = expect(github.send(connection, "POST", route, body)?, "posting the claim comment")?
  } else if existing.body != comment_body(claim, live) {
    let route = f"repos/{subject.repository}/issues/comments/{existing.id}"
    let _ = expect(github.send(connection, "PATCH", route, body)?, "updating the claim comment")?
  }

  Ok()
}

proc converge(connection: github.Client, subject: Subject, now: Int) {
  var seen = read(connection, subject)?
  for _ in range(3) {
    let written = seen
    return when written == null

    project(connection, written.claim, is_live(written.claim, now)?)
    let latest = read(connection, subject)?
    return when latest == null or latest.sha == written.sha
    seen = latest
  }

  fail "the claim kept changing while its mirror was written"
}

proc mirrored(connection: github.Client, subject: Subject, now: Int) -> Result[Str?] {
  let written = try {
    converge(connection, subject, now)?
  }
  if let Err(problem) = written {
    return Ok(problem.message)
  }

  Ok(null)
}

proc settled(connection: github.Client, result: Verdict, claim: Claim, now: Int) -> Result[Outcome] {
  let live = is_live(claim, now)?
  let mirror_error = mirrored(connection, claim.target, now)?
  Ok(Outcome(status: 0, result:, subject: claim.target, claim:, live:, mirror_error:))
}

proc refused(status: Int, result: Verdict, subject: Subject, tip: Tip?, now: Int) -> Result[Outcome] {
  guard tip != null else {
    return Ok(Outcome(status:, result:, subject:, claim: null, live: false, mirror_error: null))
  }

  let live = is_live(tip.claim, now)?
  Ok(Outcome(status:, result:, subject:, claim: tip.claim, live:, mirror_error: null))
}

pure kept(requested: Str?, recorded: Str?) -> Str? {
  if requested == null { recorded } else { requested }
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
  let current = read(connection, subject)?
  let at = stamp(now)?
  var claim = Claim(
    schema:,
    target: subject,
    state: .Held,
    claimant:,
    ...lane,
    acquired_at: at,
    renewed_at: at,
    expires_at: stamp(now + lease)?,
  )
  if current == null {
    let sha = commit(connection, claim, [])?
    return settled(connection, .Acquired, claim, now) when create(connection, subject, sha)
    return refused(4, .LostRace, subject, read(connection, subject)?, now)
  }

  let holder = current.claim
  let live = is_live(holder, now)?
  return refused(3, .Busy, subject, current, now) when live and holder.claimant != claimant

  var result: Verdict = if holder.state == .Held and holder.claimant != claimant { .TakenOver } else { .Acquired }
  if holder.state == .Held and holder.claimant == claimant {
    claim.branch = kept(lane.branch, holder.branch)
    claim.summary = kept(lane.summary, holder.summary)
    if live {
      claim.acquired_at = holder.acquired_at
      result = .Renewed
    }
  }

  let sha = commit(connection, claim, [current.sha])?
  return settled(connection, result, claim, now) when advance(connection, subject, sha, current.sha)
  refused(4, .LostRace, subject, read(connection, subject)?, now)
}

proc not_holding(subject: Subject, current: Tip?, now: Int) -> Result[Outcome] {
  if current != null {
    return refused(3, .Busy, subject, current, now) when is_live(current.claim, now)
  }

  refused(5, .NotHolder, subject, current, now)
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
  let current = read(connection, subject)?
  return not_holding(subject, current, now) when current == null

  var claim = current.claim
  return not_holding(subject, current, now) when claim.claimant != claimant or claim.state == .Released

  claim.branch = kept(lane.branch, claim.branch)
  claim.summary = kept(lane.summary, claim.summary)
  claim.renewed_at = stamp(now)?
  claim.expires_at = stamp(now + lease)?
  let sha = commit(connection, claim, [current.sha])?
  return settled(connection, .Renewed, claim, now) when advance(connection, subject, sha, current.sha)
  refused(4, .LostRace, subject, read(connection, subject)?, now)
}

## Give up this claimant's claim. Releasing it again succeeds and repairs the mirror.
export proc release(
  connection: github.Client,
  target: Target,
  claimant: Str,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let current = read(connection, subject)?
  return not_holding(subject, current, now) when current == null

  var claim = current.claim
  return not_holding(subject, current, now) when claim.claimant != claimant
  return settled(connection, .GaveUp, claim, now) when claim.state == .Released

  claim.state = .Released
  claim.renewed_at = stamp(now)?
  claim.expires_at = claim.renewed_at
  let sha = commit(connection, claim, [current.sha])?
  return settled(connection, .GaveUp, claim, now) when advance(connection, subject, sha, current.sha)
  refused(4, .LostRace, subject, read(connection, subject)?, now)
}

## Report who holds a target. Status 3 means a live claimant other than `claimant` holds it.
export proc show(
  connection: github.Client,
  target: Target,
  claimant: Str?,
  now: Int,
) [net, time, error] -> Result[Outcome, Error] {
  let subject = resolve(connection, target)?
  let current = read(connection, subject)?
  return refused(0, .Free, subject, null, now) when current == null

  let claim = current.claim
  return refused(0, .GaveUp, subject, current, now) when claim.state == .Released
  return refused(0, .Expired, subject, current, now) when ! is_live(claim, now)
  return refused(0, .Yours, subject, current, now) when claim.claimant == (claimant ?? "")
  refused(3, .Busy, subject, current, now)
}

## The claims found in several repositories, and why any repository could not be read.
export type Listing = {tips: List[Tip], errors: Map[Str, Str]}

type Found = {subject: Subject, sha: Str}

pure claim_ref(repository: Str, row: intent.Object) -> Result[Found?] {
  let form = rx"^refs/heads/claims/(issue|pull)/([1-9][0-9]{0,9})$"
  let name = text_field(row, "ref")?
  return Ok(null) when ! form.matches(name)
  let parts = form.captures(name)
  let kind: Kind = if parts[1] == "pull" { .Pull } else { .Issue }
  let sha = text_field(object(intent.field(row, "object"))?, "sha")?
  Ok(Found(subject: Subject(repository:, kind:, number: parts[2] as Int), sha:))
}

## List every claim ref in the repositories, including released and expired ones.
export proc list(connection: github.Client, repositories: List[Str]) [net, error] -> Result[Listing, Error] {
  let routes = [f"repos/{name}/git/matching-refs/{namespace}/?per_page=100" for name in repositories]
  let replies = github.fetch_pages(connection, routes)?
  var tips: List[Tip] = []
  var errors: Map[Str, Str] = {}
  for index, repository in repositories {
    let reply = replies[index]
    continue when reply.status == 409

    if reply.problem != null {
      errors = errors.set(repository, reply.problem)
      continue
    }

    for row in reply.value.require(List[intent.Object])? {
      let found = claim_ref(repository, row)?
      continue when found == null

      let claim = try {
        read_commit(connection, found.subject, found.sha)?
      }
      if let Ok(value) = claim {
        tips = [@tips, Tip(found.sha, value)]
      } else if let Err(problem) = claim {
        errors = errors.set(f"{repository}#{found.subject.number}", problem.message)
      }
    }
  }

  Ok(Listing(tips:, errors:))
}

# REST cannot delete a ref conditionally, so this is the one GraphQL write: it deletes the ref
# only while it still points at `parent`. False means the claim moved or is already gone.
proc drop_ref(connection: github.Client, subject: Subject, parent: Str) -> Result[Bool] {
  let found = github.send(connection, "GET", f"repos/{subject.repository}")?
  let repository = text_field(object(expect(found, f"reading {subject.repository}")?)?, "node_id")?
  let update = {name: f"refs/{ref_name(subject)}", beforeOid: parent, afterOid: no_commit, force: false}
  let input: intent.Object = {repositoryId: repository, refUpdates: [update]}
  let refusal = github.mutate(connection, delete_mutation, {input})?
  return Ok(true) when refusal == null

  let current = read(connection, subject)?
  return Ok(false) when current == null
  return Ok(false) when current.sha != parent

  fail f"{refusal} deleting refs/{ref_name(subject)}"
}

# The mirror is written first: if that fails the ref stays, and the next pass tries again.
proc collect(connection: github.Client, tip: Tip, now: Int) -> Result[Outcome] {
  let subject = tip.claim.target
  let mirror_error = mirrored(connection, subject, now)?
  fail f"kept refs/{ref_name(subject)}: its mirror was not updated: {mirror_error}" when mirror_error != null
  return refused(4, .LostRace, subject, read(connection, subject)?, now) when ! drop_ref(connection, subject, tip.sha)
  Ok(Outcome(status: 0, result: .Collected, subject:, claim: tip.claim, live: false, mirror_error: null))
}

## What a collection pass did, and the claims it could not finish.
export type Sweep = {outcomes: List[Outcome], errors: Map[Str, Str]}

proc sweep_one(connection: github.Client, tip: Tip, now: Int) -> Result[Outcome?] {
  let claim = tip.claim
  return Ok(collect(connection, tip, now)?) when claim.state == .Released or epoch(claim.expires_at)? + gc_grace <= now
  return Ok(null) when is_live(claim, now)

  let mirror_error = mirrored(connection, claim.target, now)?
  Ok(Outcome(status: 0, result: .Expired, subject: claim.target, claim:, live: false, mirror_error:))
}

## Delete released and long-expired claims, and mark newer expired claims as expired on
## their issues. Live claims are left alone and not reported. One claim failing does not
## stop the others.
export proc gc(connection: github.Client, tips: List[Tip], now: Int) [net, time, error] -> Result[Sweep, Error] {
  var outcomes: List[Outcome] = []
  var errors: Map[Str, Str] = {}
  for tip in tips {
    let swept = try {
      sweep_one(connection, tip, now)?
    }
    if let Ok(outcome) = swept {
      if outcome != null {
        outcomes = [@outcomes, outcome]
      }
    } else if let Err(problem) = swept {
      errors = errors.set(f"{tip.claim.target.repository}#{tip.claim.target.number}", problem.message)
    }
  }

  Ok(Sweep(outcomes:, errors:))
}
