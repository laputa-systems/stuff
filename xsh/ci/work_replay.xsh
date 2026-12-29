##! Require a deterministic work report and refuse tampering without emitting a packet.
use fleet.claims
use fleet.work_gate
use fleet.work_packet

type Ref = {repo: Str, id: Str}
type Ticket = {ref: Ref, depends_on: List[Ref]}
type Packet = {ticket: Ticket}
type Projection = {packets: List[Packet]}
type Report = {projection: Projection}
type TicketState = {state: work_gate.State}

proc local_cutover(report: Str) {
  let subject = claims.Subject(repository: "laputa-systems/stuff", number: 725, kind: .Issue)
  let name = "fixture:host:session"
  let now = 1800000000
  let start = claims.stamp(now)?
  let lease = claims.Claim(schema: claims.schema, target: subject, claimant: name, state: .Held,
    branch: "fixture", summary: null, acquired_at: start, renewed_at: start, expires_at: claims.stamp(now + 60)?)
  let outcome = claims.Outcome(status: 0, result: .Yours, subject:, claim: lease, live: true, mirror_error: null)
  let held = work_packet.reservation(outcome, name, now)?
  fail "leaked claimant" when name in json.encode(held)?
  fail "expired claim" when work_packet.reservation(outcome, name, now + 60) is Ok(_)
  fail "foreign claim" when work_packet.reservation(outcome, "fixture:other:session", now) is Ok(_)
  let revision = (run.text git --no-replace-objects rev-parse HEAD).trim()
  let packets = json.decode(report)?.require(Report)?.projection.packets
  let ids = [item.ticket.ref.id for item in packets]
  for id in ["STUF-287", "STUF-288"] {
    let file = fp"work/tickets/{id}.json"
    let packet = work_packet.select(report, id, revision, held)
    if !file.exists() {
      fail "packet emitted without a typed record" when packet is Ok(_)
      continue
    }
    let record = json.read(file)?.require(TicketState)?
    let available = id in ids
    fail "unbound local packet" unless packet is Ok(_) == available
    if id == "STUF-287" and record.state == .Open {
      fail "cutover must leave the first ticket runnable" unless packet is Ok(_)
      fail "premature dependent packet" unless [other for other in ids if other in ["STUF-288", "STUF-289", "STUF-290", "STUF-291"]].is_empty()
    }
    fail "packet accepted with stale revision" when work_packet.select(report, id, "0000000000000000000000000000000000000000", held) is Ok(_)
  }
  Ok()
}

cli main() {
  tempdir root {
    let file = root / "work.json"
    let report = run.text sh fleet/fleet work
    local_cutover(report)
    file.write(report)
    let replay = run.text sh fleet/fleet work --verify $file
    fail "work replay changed" unless replay == report
    file.write(report + "\n")
    let invalid = run.capture --text sh fleet/fleet work --verify $file
    fail "changed work report was accepted" when invalid.status.ok or !invalid.stdout.is_empty()
    let unsafe = run.capture --text sh fleet/fleet work --verify $file --packet STUF-287 --as fixture:host:session
    fail "tampered work packet was emitted" when unsafe.status.ok or !unsafe.stdout.is_empty()
  }
}
