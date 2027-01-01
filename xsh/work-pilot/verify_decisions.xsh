##! Replay the installed fleet reader against public Git snapshots on a coordinator checkout.
use fleet.api
use fleet.intent
use fleet.views

const id = "STUF-235/limits"
enum InboxStatus: Str { Answerable = "answerable-now", Action = "owner-action", Evidence = "waiting-on-evidence", Held = "standing-hold", Resolved = "resolved" }
type Blocked = {repo: Str, id: Str}
type Row = {id: Str, repo: Str, status: InboxStatus, question: Str, fingerprint: Str, blocked: List[Blocked]}
type Coverage = {complete: Bool, loaded: Int, enrolled: Int, suppressed: Int}
type View = {coverage: Coverage, decisions: List[Row]}
type Proposal = {authority: Str, fingerprint: Str, id: Str, option: Str}
type Why = {code: Str, decision_id: Str?, fingerprint: Str?}
type Readiness = {status: Str, reasons: List[Why]}
type Ticket = {readiness: Readiness}
type ResolvedTickets = {schema: Str, tickets: List[Ticket]}

proc query(argv: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text fleet/fleet @argv
  fail result.stderr unless result.status.ok
  Ok(result.stdout)
}

proc refuse(argv: List[Str]) {
  let result = run.capture --text fleet/fleet @argv
  assert !result.status.ok and result.stdout == ""
}

let all = query(["decisions", "--all", "--json"])?
refuse(["decisions", "--owner", "--brief"])
refuse(["decisions", "--repo", "private/fixture", "--json"])
assert all == query(["decisions", "--all", "--json"])?
let portfolio = json.decode(all)?.require(View)?
assert !portfolio.coverage.complete and portfolio.coverage.loaded > 0
let rows = portfolio.decisions
let inbox = json.decode(query(["decisions", "--json"])?)?.require(View)?
let inventory = views.inventory(api.load_catalog(p"fleet/catalog.toml")?)?
let tiers = {item.key: intent.field(item.value, "tier").require(Int)? for item in inventory}
let actionable = [row for row in rows if row.status == .Answerable or row.status == .Action]
let expected = [row for row in actionable if (tiers.get(row.repo) ?? 4) <= 2 or ![item for item in row.blocked if (tiers.get(item.repo) ?? 4) <= 2].is_empty()]
assert inbox.decisions == expected
assert inbox.coverage.suppressed == actionable.len() - inbox.decisions.len()
assert portfolio.coverage.suppressed == 0
let hidden = [row for row in actionable if row not in expected]
if !hidden.is_empty() {
  let row = hidden[0]
  let scoped = json.decode(query(["decisions", "--repo", row.repo, "--json"])?)?.require(View)?
  assert row in scoped.decisions and scoped.coverage.suppressed == 0
  let hidden_detail = json.decode(query(["decision", "show", row.id, "--json"])?)?.require(View)?
  assert hidden_detail.decisions == [row]
}
let human = query(["decisions"])?
assert "INCOMPLETE" in human
let brief = query(["decisions", "--brief"])?
assert "INCOMPLETE" in brief and f"End of public snapshot · {inbox.decisions.len()} shown" in brief
for row in inbox.decisions {
  assert row.id in human and row.question in human
  assert row.id in brief and row.question in brief
}
let held = json.decode(query(["decisions", "--holds", "--json"])?)?.require(View)?
assert held.decisions == [row for row in rows if row.status == .Held]
let pending = json.decode(query(["decisions", "--waiting-on-evidence", "--json"])?)?.require(View)?
assert pending.decisions == [row for row in rows if row.status == .Evidence]
let local = json.decode(query(["decisions", "--repo", "laputa-systems/stuff", "--all", "--json"])?)?.require(View)?
assert local.decisions == [row for row in rows if row.repo == "laputa-systems/stuff"]
let local_inbox = json.decode(query(["decisions", "--repo", "laputa-systems/stuff", "--json"])?)?.require(View)?
assert local_inbox.decisions == [row for row in actionable if row.repo == "laputa-systems/stuff"]
let detail = json.decode(query(["decision", "show", id, "--json"])?)?.require(View)?
assert detail.decisions.len() == 1 and detail.decisions[0].id == id
let proposal = json.decode(query(["decision", "answer", id, "26g"])?)?.require(Proposal)?
assert proposal.id == id and proposal.option == "26g" and proposal.authority == "none"
assert proposal.fingerprint == detail.decisions[0].fingerprint
if let Ok(producer) = e"FLEET_WORK_READER_CHECKOUT" {
  tempdir root {
    let tickets = root / "tickets"
    tickets.mkdir()
    let repo = "laputa-systems/stuff"
    let primary = {kind: "ticket", version: 2, ref: {repo, id: "STUF-235"}, state: "open", title: "Host budget", scope: ["TODO.md"], decision_ids: [id]}
    let independent = {kind: "ticket", version: 2, ref: {repo, id: "STUF-999"}, state: "open", title: "Inert control", scope: ["docs/work-tracking.md"]}
    (tickets / "primary.json").write(json.encode(primary)?)
    (tickets / "independent.json").write(json.encode(independent)?)
    let revision = (run.text git rev-parse HEAD).trim()
    let reader = fp"{producer}/tools/work/work.xsh"
    let result = run.capture --text fleet/xsh $reader "--" snapshot-v2 --source $repo $revision $tickets --decisions work/decisions
    assert result.status.ok
    let resolution = json.decode(result.stdout)?.require(ResolvedTickets)?
    assert resolution.schema == "work-snapshot/3" and resolution.tickets.len() == 2
    let blocked = [ticket for ticket in resolution.tickets if ticket.readiness.status == "blocked"]
    assert blocked.len() == 1
    let reasons = blocked[0].readiness.reasons
    assert reasons.len() == 1 and reasons[0].code == "owner-decision"
    assert reasons[0].decision_id == id and reasons[0].fingerprint == proposal.fingerprint
    assert [ticket for ticket in resolution.tickets if ticket.readiness.status == "ready"].len() == 1
  }
}
refuse(["decision", "answer", id, "unknown"])
refuse(["decision", "answer", "STUF-284/repair", "allow"])
refuse(["decision", "answer", "STUF-285/authority", "allow"])
refuse(["decision", "show", "STUF-999999/missing"])
refuse(["decisions", "--repo", "example/private"])
refuse(["decisions", "--holds", "--all"])
refuse(["decisions", "--brief", "--json"])
assert all == query(["decisions", "--all", "--json"])?
print f"verified {rows.len()} records across {portfolio.coverage.loaded}/{portfolio.coverage.enrolled} enrolled sources, no authority issued"
