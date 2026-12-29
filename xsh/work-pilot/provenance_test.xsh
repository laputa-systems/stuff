use fleet.work_reader
use provenance

type Ref = {repo: Str, id: Str}
type Object = Map[Str, Any]

const a = Ref(repo: "example/alpha", id: "ALP-1")
const b = Ref(repo: "example/bravo", id: "BRA-1")
const c = Ref(repo: "example/charlie", id: "CHA-1")
const first = "1111111111111111111111111111111111111111"
const second = "2222222222222222222222222222222222222222"
const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

proc reader() -> Result[Str] {
  if let Ok(file) = e"FLEET_WORK_READER_PATH" {
    return fp"{file}".read_text()
  }
  let checkout = env.get_or("FLEET_WORK_READER_CHECKOUT", f"{e"HOME"?}/usr")?
  let object = f"{work_reader.reader_commit}:tools/work/work.xsh"
  let code = run.text GIT_NO_LAZY_FETCH=1 git -C $checkout show $object
  Ok(code)
}

proc commit(root: Path, repo: Str, records: Map[Str, Str]) -> Result[provenance.Source] {
  let directory = root / repo.split("/")[1]
  let tickets = directory / "work/tickets"
  if !directory.exists() {
    run git init -q $directory
    run git -C $directory remote add origin "https://github.com/${repo}.git"
    tickets.mkdir()
  }
  for {key, value} in records { (tickets / key).write(value) }
  run git -C $directory add work
  run git -C $directory -c user.name=Fixture -c "user.email=test@example.invalid" commit -qm records
  let revision = (run.text git -C $directory rev-parse HEAD).trim()
  Ok(provenance.Source(repo:, revision:, directory:))
}

proc primary(root: Path, dependencies: List[Ref]) -> Result[provenance.Source] {
  let ticket = {kind: "ticket", version: 2, ref: a, state: "open", title: "Build alpha", scope: ["src"], depends_on: dependencies}
  commit(root, a.repo, {"ticket.json": json.encode(ticket)?})
}

proc prerequisite(root: Path, ref: Ref, revision: Str, dependencies: List[Ref]) -> Result[provenance.Source] {
  let scope = ["src"]
  let campaign = {kind: "campaign", version: 1, id: "test", objective: "Check", disposition: "active",
    required_tickets: [ref], scope, gate_ids: ["linux"]}
  let gate = {kind: "gate", version: 1, id: "linux", scope, targets: ["linux"], tool: "check"}
  let capabilities: List[Str] = []
  let acceptance = {source_revision: first, input_digest: digest, evidence_ids: ["proof"]}
  let ticket = {kind: "ticket", version: 1, ref, title: "Prerequisite", priority: "P1", campaign: "test",
    state: "closed", resolution: "accepted", scope, gate_ids: ["linux"], depends_on: dependencies, capabilities, acceptance}
  let evidence = {kind: "evidence", version: 1, id: "proof", ticket: ref, gate: "linux", input_digest: digest,
    source_revision: revision, scope, target: "linux", tool: "check", result: "pass", reference: f"sha256:{digest}"}
  commit(root, ref.repo, {
    "campaign.json": json.encode(campaign)?, "gate.json": json.encode(gate)?,
    "ticket.json": json.encode(ticket)?, "proof.json": json.encode(evidence)?,
  })
}

test stale_export_cannot_follow_a_changed_dependency [fs, process, env, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let alpha = primary(root, [b])?
  let bravo = prerequisite(root, b, first, [])?
  let changed = prerequisite(root, b, second, [])?
  (bravo.directory / "work/tickets/proof.json").write("dirty checkout")
  let ready = provenance.replay(code, [alpha, bravo])?
  assert !ready.dispatch_authorized
  let packets = ready.projection.get("packets")?.require(List[Object])?
  assert packets.len() == 1
  assert packets[0].get("inputs")?.require(List[provenance.Binding])? == ready.bundle.inputs
  assert ready.bundle.inputs.len() == 2
  assert ready.bundle.inputs[0].revision == alpha.revision
  assert ready.bundle.inputs[1].revision == bravo.revision
  assert provenance.replay(code, [bravo, alpha], ready.bundle)? == ready
  assert provenance.replay(code, [alpha, changed], ready.bundle) is Err(_)
  let fresh = provenance.replay(code, [alpha, changed])?
  assert fresh.projection.get("packets")?.require(List[Object])?.is_empty()
  let blocked = fresh.projection.get("blocked")?.require(List[Object])?
  assert blocked[0].get("ref")?.require(Ref)? == a
  let status = blocked[0].get("readiness")?.require(Object)?
  assert status.get("status")? is "blocked"
  assert status.get("reasons")?.require(List[Object])?[0].get("code")? is "dependency-unaccepted"
  let stale = blocked[1].get("readiness")?.require(Object)?
  assert stale.get("reasons")?.require(List[Object])?[0].get("code")? is "evidence-stale"
  let old = ready.bundle.snapshots.get(a.repo)?
  let mixed = provenance.Bundle(fresh.bundle.reader, fresh.bundle.inputs, fresh.bundle.snapshots.set(a.repo, old))
  assert provenance.replay(code, [alpha, changed], mixed) is Err(_)
  let altered = provenance.Bundle(ready.bundle.reader, ready.bundle.inputs, ready.bundle.snapshots.set(a.repo, old + " "))
  assert provenance.replay(code, [alpha, bravo], altered) is Err(_)
}

test transitive_inputs_and_invalid_closures [fs, process, env, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let alpha = primary(root, [b])?
  let bravo = prerequisite(root, b, first, [c])?
  let charlie = prerequisite(root, c, first, [])?
  let ready = provenance.replay(code, [alpha, bravo, charlie])?
  assert ready.bundle.inputs.len() == 3
  assert ready.projection.get("packets")?.require(List[Object])?.len() == 1
  let changed = prerequisite(root, c, second, [])?
  assert provenance.replay(code, [alpha, bravo, changed], ready.bundle) is Err(_)
  assert provenance.replay(code, [alpha, bravo, changed])?.projection.get("packets")?.require(List[Object])?.is_empty()
  assert provenance.replay(code, [alpha, bravo]) is Err(_)
  assert provenance.replay(code, [alpha, bravo, prerequisite(root, c, first, [a])?]) is Err(_)
  assert provenance.replay(code, [alpha, bravo, changed, charlie]) is Err(_)
  let absent = provenance.Source(repo: c.repo, revision: first, directory: charlie.directory)
  assert provenance.replay(code, [alpha, bravo, absent]) is Err(_)
  let missing = provenance.Source(repo: c.repo, revision: charlie.revision, directory: root / "absent")
  assert provenance.replay(code, [alpha, bravo, missing]) is Err(_)
  assert provenance.replay(code + " ", [alpha]) is Err(_)
  let independent = primary(root, [])?
  let local = provenance.replay(code, [independent])?
  assert local.bundle.inputs.len() == 1
  assert local.projection.get("packets")?.require(List[Object])?.len() == 1
  let link = root / "link"
  link.symlink(to: independent.directory)
  let linked = provenance.Source(repo: a.repo, revision: independent.revision, directory: link)
  assert provenance.replay(code, [linked]) is Err(_)
  let held = {kind: "ticket", version: 2, ref: a, state: "open", title: "Wait", scope: ["src"], decision_ids: ["ALP-1/hold"]}
  let waiting = commit(root, a.repo, {"ticket.json": json.encode(held)?})?
  let stopped = provenance.replay(code, [waiting])?
  assert stopped.projection.get("packets")?.require(List[Object])?.is_empty()
  let rows = stopped.projection.get("blocked")?.require(List[Object])?
  let status = rows[0].get("readiness")?.require(Object)?
  assert status.get("reasons")?.require(List[Object])?[0].get("code")? is "owner-decision"
  let unexpected = commit(root, a.repo, {"extra.txt": "not a record"})?
  assert provenance.replay(code, [unexpected]) is Err(_)
  run git -C ${alpha.directory} remote set-url origin https://github.com/example/other.git
  assert provenance.replay(code, [independent]) is Err(_)
}
