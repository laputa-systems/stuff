##! Replay the installed fleet reader against public Git snapshots on a coordinator checkout.
const id = "STUF-235/limits"
enum InboxStatus: Str { Answerable = "answerable-now", Action = "owner-action", Evidence = "waiting-on-evidence", Held = "standing-hold", Resolved = "resolved" }
type Row = {id: Str, repo: Str, status: InboxStatus, question: Str, fingerprint: Str}
type Coverage = {complete: Bool, loaded: Int, enrolled: Int}
type View = {coverage: Coverage, decisions: List[Row]}
type Proposal = {authority: Str, fingerprint: Str, id: Str, option: Str}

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
assert all == query(["decisions", "--all", "--json"])?
let portfolio = json.decode(all)?.require(View)?
assert !portfolio.coverage.complete and portfolio.coverage.loaded > 0
let rows = portfolio.decisions
let inbox = json.decode(query(["decisions", "--json"])?)?.require(View)?
assert inbox.decisions == [row for row in rows if row.status == .Answerable or row.status == .Action]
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
let detail = json.decode(query(["decision", "show", id, "--json"])?)?.require(View)?
assert detail.decisions.len() == 1 and detail.decisions[0].id == id
let proposal = json.decode(query(["decision", "answer", id, "26g"])?)?.require(Proposal)?
assert proposal.id == id and proposal.option == "26g" and proposal.authority == "none"
assert proposal.fingerprint == detail.decisions[0].fingerprint
refuse(["decision", "answer", id, "unknown"])
refuse(["decision", "answer", "STUF-284/repair", "allow"])
refuse(["decision", "show", "STUF-999999/missing"])
refuse(["decisions", "--repo", "example/private"])
refuse(["decisions", "--holds", "--all"])
refuse(["decisions", "--brief", "--json"])
assert all == query(["decisions", "--all", "--json"])?
print f"verified {rows.len()} records across {portfolio.coverage.loaded}/{portfolio.coverage.enrolled} enrolled sources, no authority issued"
