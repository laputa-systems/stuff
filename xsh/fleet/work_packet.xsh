##! Bind a verified local work projection to an existing GitHub reservation.
use claims
use github
use work_gate
use work_reader

type Object = Map[Str, Any]
type Ref = {repo: Str, id: Str}
type Input = {repo: Str, revision: Str, catalog_sha256: Str, snapshot_sha256: Str}
type Ticket = {ref: Ref, campaign: Str?, gate_ids: List[Str], depends_on: List[Ref]}
type Notes = {campaign: Str?, problem: Str?, recommendation: Str?, done_when: List[Str]?, resolution: work_gate.Resolution?, completion: Any?}
type Packet = {revision: Str, ticket: Object, inputs: List[Input], reader: Str}
type View = {packets: List[Packet]}
type Report = {projection: View}
type Commit = {sha: Str}
type Head = {object: Commit}
type Campaign = {id: Str, objective: Str, required_tickets: List[Ref]}
const repository = "laputa-systems/stuff"
const campaign = "typed-work-tracking"
const issue = 725

## A reservation is advisory and may expire during execution. Never export the claimant.
export proc reservation(outcome: claims.Outcome, claimant: Str, now: Int, number = issue) -> Result[Object, Error] {
  let subject = claims.Subject(repository:, kind: .Issue, number:)
  guard let lease = outcome.claim else { fail "missing work reservation" }
  fail "work reservation is not held" unless outcome.result == .Yours and outcome.status == 0 and outcome.live
    and outcome.subject == subject and lease.target == subject and lease.state == .Held
    and lease.claimant == claimant and !claimant.is_empty() and claims.epoch(lease.expires_at)? > now
  Ok({subject, branch: lease.branch, expires_at: lease.expires_at})
}

proc record(revision: Str, id: Str) -> Result[Object, Error] {
  fail "unsafe work record path" unless rx"^[a-zA-Z0-9_-]+$".matches(id)
  let key = f"{revision}:work/tickets/{id}.json"
  let raw = run.text GIT_NO_LAZY_FETCH=1 git --no-replace-objects cat-file blob $key
  json.decode(raw)?.require()
}

# Report the proof that let a prerequisite count as finished: a completion commit or a registered receipt.
proc finished(revision: Str, id: Str) -> Result[Object, Error] {
  let notes = record(revision, id)?.require(Notes)?
  return record(revision, f"{id}-receipt") when notes.resolution != .Done
  Ok({ticket: id, completion: notes.completion})
}

## The issue that reserves every ticket of the tracking campaign, or null when the ticket has its own issue.
export proc campaign_issue(id: Str) -> Result[Int?, Error] {
  if record("HEAD", id)?.require(Notes)?.campaign == campaign { Ok(issue) } else { Ok(null) }
}

## Select exclusively from the resolver's replayed, independently verified packets.
export proc select(report: Str, id: Str, revision: Str, held: Object) -> Result[Object, Error] {
  fail "invalid work revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let view = json.decode(report)?.require(Report)?.projection
  let ref = Ref(repo: repository, id:)
  let eligible = [row for row in view.packets if row.ticket.require(Ticket)?.ref == ref]
  fail "work is unavailable, unverified or blocked" unless eligible.len() == 1
  let packet = eligible[0]
  let ticket = packet.ticket.require(Ticket)?
  fail "work packet requires one current local input" unless packet.inputs.len() == 1
    and packet.inputs[0].repo == repository and packet.inputs[0].revision == revision
    and packet.revision == revision and packet.reader == work_reader.reader_commit
    and [dep for dep in ticket.depends_on if dep.repo != repository].is_empty()
  let objective: Str? = if let owner = ticket.campaign {
    let project = record(revision, owner)?.require(Campaign)?
    fail "ticket is outside the reserved campaign" unless project.id == owner and (owner != campaign or ref in project.required_tickets)
    project.objective
  } else {
    null
  }
  # Only registered gates have a known check. A ticket without gates is judged by its own done_when list.
  let checks = if work_gate.registered(id) or !ticket.gate_ids.is_empty() { [work_gate.checked_gate(revision, id)?] } else { [] }
  let {problem, recommendation, done_when, ..} = record(revision, id)?.require(Notes)?
  let proof = [finished(revision, dep.id)? for dep in ticket.depends_on]
  Ok({
    schema: "stuff.work-packet.v1", ticket: packet.ticket, objective,
    problem, recommendation, done_when: done_when ?? [],
    checks, proof, reservation: held, inputs: packet.inputs, reader: packet.reader,
  })
}

proc clean_revision() -> Result[Str, Error] {
  let dirty = run.text GIT_OPTIONAL_LOCKS=0 git --no-replace-objects -c core.fsmonitor=false status --porcelain --untracked-files=normal
  fail "dirty execution checkout" unless dirty.is_empty()
  Ok((run.text git --no-replace-objects rev-parse --verify HEAD).trim())
}

## Called only after a byte-identical replay. The claim grants no release or owner authority.
export proc current(report: Str, id: Str, claimant: Str, number: Int) -> Result[Object, Error] {
  let connection = github.client()
  fail "expected the public GitHub API" unless connection.base == github.public_api
  let revision = clean_revision()?
  let outcome = claims.show(connection, claims.Target(repository:, number:), claimant, time.now() / 1000)?
  let endpoint = f"repos/{repository}/git/ref/heads/main"
  let head = github.get(connection, [endpoint])?.get(endpoint)?.require(Head)?
  fail "refresh the checkout and work projection" unless head.object.sha == revision
  let held = reservation(outcome, claimant, time.now() / 1000, number)?
  let packet = select(report, id, revision, held)?
  fail "execution checkout changed" unless clean_revision()? == revision
  Ok(packet)
}
