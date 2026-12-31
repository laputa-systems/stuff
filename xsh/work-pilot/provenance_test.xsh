use fleet.work_gate
use fleet.work_packet
use fleet.work_reader
use provenance

type Ref = {repo: Str, id: Str}
type Object = Map[Str, Any]
type Tested = {source_revision: Str, scope: List[Str]}

const a = Ref(repo: "example/alpha", id: "ALP-1")
const b = Ref(repo: "example/bravo", id: "BRA-1")
const c = Ref(repo: "example/charlie", id: "CHA-1")
const first = "1111111111111111111111111111111111111111"
const second = "2222222222222222222222222222222222222222"
const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const reviewed = Ref(repo: "laputa-systems/stuff", id: "STUF-292")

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
  let directory = fp"{root}/{repo.split("/")[1]}"
  let tickets = fp"{directory}/work/tickets"
  if !directory.exists() {
    run git init -q $directory
    run git -C $directory remote add origin "https://github.com/${repo}.git"
    tickets.mkdir()
  }
  for {key, value} in records { fp"{tickets}/{key}".write(value) }
  run git -C $directory add work
  run git -C $directory -c user.name=Fixture -c "user.email=test@example.invalid" commit -qm "test: record fixture"
  let revision = (run.text git -C $directory rev-parse HEAD).trim()
  Ok(provenance.Source(repo:, revision:, directory:))
}

# Select one ticket's packet the way `fleet work` does, from inside the source checkout.
proc packet_for(directory: Path, source: provenance.Source, id: Str, held: Object) -> Result[Object, Error] {
  let report = json.encode(provenance.replay(reader()?, [source])?)?
  cd (directory) { work_packet.select(report, id, source.revision, held)? }?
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

test stale_export_cannot_follow_a_changed_dependency [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let alpha = primary(root, [b])?
  let bravo = prerequisite(root, b, first, [])?
  let changed = prerequisite(root, b, second, [])?
  fp"{bravo.directory}/work/tickets/proof.json".write("dirty checkout")
  let ready = provenance.replay(code, [alpha, bravo])?
  assert !ready.dispatch_authorized
  let rows = ready.projection.get("ready")?.require(List[Object])?
  assert rows.len() == 1 and rows[0].get("ref")?.require(Ref)? == a
  assert ready.projection.get("packets")?.require(List[Object])?.is_empty()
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
  let free = Ref(repo: a.repo, id: "ALP-2")
  let ticket = {kind: "ticket", version: 2, ref: free, state: "open", title: "Independent", scope: ["docs"]}
  let both = commit(root, a.repo, {"free.json": json.encode(ticket)?})?
  let combined = provenance.replay(code, [both, bravo])?
  assert combined.projection.get("ready")?.require(List[Object])?.len() == 2
  let packets = combined.projection.get("packets")?.require(List[Object])?
  assert packets.len() == 1
  assert packets[0].get("ticket")?.require(Object)?.get("ref")?.require(Ref)? == free
  assert packets[0].get("inputs")?.require(List[provenance.Binding])? == combined.bundle.inputs
}

test local_query_blocks_only_unavailable_external_dependencies [fs, process, env, net, error, io] { |ctx|
  let code = reader()?
  let alpha = primary(ctx.temp_root, [b])?
  assert provenance.replay(code, [alpha]) is Err(_)
  let report = provenance.replay(code, [alpha], local_only: true)?
  assert report.projection.get("ready")?.require(List[Object])?.is_empty()
  assert report.projection.get("packets")?.require(List[Object])?.is_empty()
  let blocked = report.projection.get("blocked")?.require(List[Object])?
  assert blocked.len() == 1 and blocked[0].get("ref")?.require(Ref)? == a
  let reasons = blocked[0].get("readiness")?.require(Object)?.get("reasons")?.require(List[Object])?
  assert reasons[0].get("code")? is "dependency-unavailable"
  assert reasons[0].get("ref")?.require(Ref)? == b
  let missing = primary(ctx.temp_root, [b, Ref(repo: a.repo, id: "ALP-9")])?
  assert provenance.replay(code, [missing], local_only: true) is Err(_)
}

test transitive_inputs_and_invalid_closures [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let alpha = primary(root, [b])?
  let bravo = prerequisite(root, b, first, [c])?
  let charlie = prerequisite(root, c, first, [])?
  let ready = provenance.replay(code, [alpha, bravo, charlie])?
  assert ready.bundle.inputs.len() == 3
  assert ready.projection.get("ready")?.require(List[Object])?.len() == 1
  assert ready.projection.get("packets")?.require(List[Object])?.is_empty()
  let changed = prerequisite(root, c, second, [])?
  assert provenance.replay(code, [alpha, bravo, changed], ready.bundle) is Err(_)
  let stale = provenance.replay(code, [alpha, bravo, changed])?
  assert stale.projection.get("ready")?.require(List[Object])?.is_empty()
  assert stale.projection.get("packets")?.require(List[Object])?.is_empty()
  assert provenance.replay(code, [alpha, bravo]) is Err(_)
  assert provenance.replay(code, [alpha, bravo, prerequisite(root, c, first, [a])?]) is Err(_)
  assert provenance.replay(code, [alpha, bravo, changed, charlie]) is Err(_)
  let absent = provenance.Source(repo: c.repo, revision: first, directory: charlie.directory)
  assert provenance.replay(code, [alpha, bravo, absent]) is Err(_)
  let missing = provenance.Source(repo: c.repo, revision: charlie.revision, directory: fp"{root}/absent")
  assert provenance.replay(code, [alpha, bravo, missing]) is Err(_)
  assert provenance.replay(code + " ", [alpha]) is Err(_)
  let independent = primary(root, [])?
  let local = provenance.replay(code, [independent])?
  assert local.bundle.inputs.len() == 1
  let packets = local.projection.get("packets")?.require(List[Object])?
  assert packets.len() == 1
  assert packets[0].get("inputs")?.require(List[provenance.Binding])? == local.bundle.inputs
  let link = fp"{root}/link"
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

test owner_scope_and_exact_decision_bytes_are_bound [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let id = "ALP-1/hold"
  let initial = primary(root, [])?
  let decisions = fp"{initial.directory}/work/decisions"
  decisions.mkdir()
  let decision = fp"{decisions}/hold.json"
  let hold: Object = {
    version: 1, id, repo: a.repo, question: "Pause this work", kind: "hold", options: [],
    reason: "Owner hold", risk: "Breaking consumers", recommendation: null,
    blocked: [a], evidence: [], prerequisites: [], answers: [], fulfillment: [],
  }
  let wire = json.encode(hold)?
  decision.write(wire)
  let omitted = commit(root, a.repo, {})?
  assert provenance.replay(code, [omitted]) is Err(_)
  let ticket = {kind: "ticket", version: 2, ref: a, state: "open", title: "Wait", scope: ["src"], decision_ids: [id]}
  let linked = commit(root, a.repo, {"ticket.json": json.encode(ticket)?})?
  let prior = provenance.replay(code, [linked])?
  assert prior.projection.get("packets")?.require(List[Object])?.is_empty()
  let rows = prior.projection.get("blocked")?.require(List[Object])?
  let readiness = rows[0].get("readiness")?.require(Object)?
  let reason = readiness.get("reasons")?.require(List[Object])?[0]
  assert reason.get("code")? is "owner-hold"
  assert reason.get("decision_id")?.require(Str)? == id
  assert rx"^[0-9a-f]{64}$".matches(reason.get("fingerprint")?.require()?)
  let snapshot = json.decode(prior.bundle.snapshots.get(a.repo)?)?.require(Object)?
  assert snapshot.get("schema")? is "work-snapshot/3"
  assert rows == snapshot.get("tickets")?.require(List[Object])?
  decision.write(wire + "\n")
  let edited = commit(root, a.repo, {})?
  let fresh = provenance.replay(code, [edited])?
  assert prior.bundle.inputs[0].catalog_sha256 != fresh.bundle.inputs[0].catalog_sha256
  assert provenance.replay(code, [edited], prior.bundle) is Err(_)
  assert provenance.replay(code, [linked], prior.bundle)? == prior
  decision.write(json.encode(hold.set("blocked", [b]))?)
  let out_of_scope = commit(root, a.repo, {})?
  let refused = provenance.replay(code, [out_of_scope])?
  let blocked = refused.projection.get("blocked")?.require(List[Object])?
  let status = blocked[0].get("readiness")?.require(Object)?
  assert status.get("reasons")?.require(List[Object])?[0].get("code")? is "owner-decision-scope"
  assert refused.projection.get("packets")?.require(List[Object])?.is_empty()
  decision.write("{}")
  assert provenance.replay(code, [commit(root, a.repo, {})?]) is Err(_)
}

# Add the exact source files covered by a public receipt. CI checkouts are shallow, so fetch when absent.
proc tested_inputs(root: Path, source: provenance.Source, receipt: Str) -> Result[provenance.Source, Error] {
  let proof = json.decode(receipt)?.require(Tested)?
  let {source_revision: revision, scope, ..} = proof
  let directory = source.directory
  let origin = fs.gitroot()?
  let object = f"{revision}^{{commit}}"
  let local = run.status git -C $origin cat-file -e $object
  let remote = if local.ok { origin.display() } else { f"https://github.com/{source.repo}.git" }
  run git -C $directory fetch -q --depth=1 --no-tags $remote $revision
  run git -C $directory checkout -q FETCH_HEAD -- @scope
  commit(root, source.repo, {})
}

test independently_verified_prerequisite_closure [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let code = reader()?
  let alpha = primary(root, [reviewed])?
  var files: Map[Str] = {}
  for name in ["inbox.json", "inbox-linux-arm64.json", "STUF-292.json", "replay.json"] {
    files = files.set(name, fp"{fs.gitroot()?}/work/tickets/{name}".read_text()?)
  }
  assert work_reader.verified_tickets(reviewed.repo, files)? == [reviewed.id]
  for name in files.keys() {
    assert work_reader.verified_tickets(reviewed.repo, files.set(name, files.get(name)? + " ")) is Err(_)
  }
  assert work_reader.verified_tickets("example/other", files) is Err(_)
  let absent = commit(root, reviewed.repo, files)?
  assert provenance.replay(code, [alpha, absent])?.projection.get("packets")?.require(List[Object])?.is_empty()
  let bravo = tested_inputs(root, absent, files.get("replay.json")?)?
  let ready = provenance.replay(code, [alpha, bravo])?
  let packets = ready.projection.get("packets")?.require(List[Object])?
  assert packets.len() == 1
  assert packets[0].get("ticket")?.require(Object)?.get("ref")?.require(Ref)? == a
  assert packets[0].get("inputs")?.require(List[provenance.Binding])? == ready.bundle.inputs
  let input = fp"{bravo.directory}/fleet/xsh-runtime.toml"
  let original = input.read_text()?
  input.write(original + "\n")
  run git -C ${bravo.directory} add fleet/xsh-runtime.toml
  let drifted = commit(root, reviewed.repo, {})?
  assert provenance.replay(code, [alpha, drifted])?.projection.get("packets")?.require(List[Object])?.is_empty()
  assert provenance.replay(code, [alpha, drifted], ready.bundle) is Err(_)
  input.write(original)
  run git -C ${bravo.directory} add fleet/xsh-runtime.toml
  let forged = commit(root, reviewed.repo, {"replay.json": files.get("replay.json")? + " "})?
  let untrusted = provenance.replay(code, [alpha, forged])?
  assert untrusted.projection.get("ready")?.require(List[Object])?.len() == 1
  assert untrusted.projection.get("packets")?.require(List[Object])?.is_empty()
  let ticket = json.decode(files.get("STUF-292.json")?)?.require(Object)?
  let stale = ticket.set("state", "open").remove("resolution").remove("acceptance")
  let changed = commit(root, reviewed.repo, {"STUF-292.json": json.encode(stale)?, "replay.json": files.get("replay.json")?})?
  assert provenance.replay(code, [alpha, changed], ready.bundle) is Err(_)
  let fresh = provenance.replay(code, [alpha, changed])?
  let fresh_packets = fresh.projection.get("packets")?.require(List[Object])?
  assert [packet for packet in fresh_packets if packet.get("ticket")?.require(Object)?.get("ref")?.require(Ref)? == a].is_empty()
  let blocked = fresh.projection.get("blocked")?.require(List[Object])?
  let rows = [row for row in blocked if row.get("ref")?.require(Ref)? == a]
  assert rows.len() == 1
  let readiness = rows[0].get("readiness")?.require(Object)?
  assert readiness.get("reasons")?.require(List[Object])?[0].get("code")? is "dependency-unaccepted"
}

# The command line imports every fleet command; its `work` command runs only modules the walk reaches elsewhere.
test receipt_scope_covers_every_module_the_gates_run [fs, error] {
  let root = fs.gitroot()?
  var pending = ["xsh/ci/work_replay.xsh", "xsh/work-pilot/provenance_test.xsh", "xsh/work-pilot/replay_cli.xsh", "xsh/fleet/work_packet.xsh"]
  var seen: Set[Str] = set.empty()
  while !pending.is_empty() {
    let name = pending[0]
    pending = pending[1..]
    continue when name in seen
    seen = seen.add(name)
    assert name in work_gate.scope or fp"{name}".parent().display() in work_gate.scope, f"{name} is outside the receipt scope"
    for line in (root / name).lines()? {
      let parts = rx"^use ([a-z0-9_.]+)".captures(line)
      continue when parts.is_empty() or parts[1].starts_with("stdlib.")
      let module = parts[1].replace(".", with: "/")
      let sibling = fp"{fp"{name}".parent()}/{module}.xsh".display()
      pending += [if (root / sibling).exists() { sibling } else { f"xsh/{module}.xsh" }]
    }
  }
  assert "xsh/fleet/intent.xsh" in seen
}

test registered_gate_requires_an_exact_successful_push {
  let repo = {full_name: reviewed.repo}
  let key = work_gate.Run(id: 52616856231, attempt: 1, job: 162821001551)
  let attempt = {
    id: key.id, run_attempt: 1, workflow_id: 401988875, path: ".github/workflows/ci.yml",
    event: "push", head_branch: "main", head_sha: first, status: "completed", conclusion: "success",
    repository: repo, head_repository: repo,
  }
  let checkout = {number: 2, name: "Run actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1", status: "completed", conclusion: "success"}
  let step = {...checkout, number: 10, name: "Revalidate the committed work projection"}
  let job = {
    id: key.job, run_id: key.id, run_attempt: 1, head_sha: first, name: "fleet-policy",
    status: "completed", conclusion: "success", labels: ["ubuntu-26.04-arm"], steps: [checkout, step],
  }
  let id = "STUF-287"
  assert work_gate.check(id, key, first, attempt, job) is Ok(_)
  assert work_gate.check("STUF-288", key, first, attempt, job) is Err(_)
  let closure = {...step, number: 9, name: "Verify dependency snapshot provenance"}
  assert work_gate.check("STUF-288", key, first, attempt, {...job, steps: [checkout, closure]}) is Ok(_)
  assert work_gate.check("STUF-289", key, first, attempt, job) is Err(_)
  assert work_gate.check(id, key, second, attempt, job) is Err(_)
  assert work_gate.check(id, key, first, {...attempt, event: "pull_request"}, job) is Err(_)
  assert work_gate.check(id, key, first, {...attempt, head_repository: {full_name: "example/stuff"}}, job) is Err(_)
  assert work_gate.check(id, key, first, {...attempt, workflow_id: 1}, job) is Err(_)
  assert work_gate.check(id, key, first, {...attempt, conclusion: "cancelled"}, job) is Err(_)
  assert work_gate.check(id, key, first, attempt, {...job, run_attempt: 2}) is Err(_)
  assert work_gate.check(id, key, first, attempt, {...job, labels: ["ubuntu-26.04"]}) is Err(_)
  assert work_gate.check(id, key, first, attempt, {...job, steps: [step]}) is Err(_)
  assert work_gate.check(id, key, first, attempt, {...job, steps: [checkout, step, step]}) is Err(_)
  assert work_gate.check(id, key, first, attempt, {...job, steps: [checkout, {...step, conclusion: "skipped"}]}) is Err(_)
}

test reconstruct_open_ticket_and_reject_untrusted_closures [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let directory = root / "stuff"
  let ref = Ref(repo: reviewed.repo, id: "STUF-287")
  let scope = work_gate.scope
  let gate = {kind: "gate", version: 1, id: "typed-local", scope, targets: ["linux-aarch64"], tool: "fleet/xsh xsh/ci/work_replay.xsh"}
  let campaign = {kind: "campaign", version: 1, id: "typed-work-tracking", objective: "Check", disposition: "active",
    required_tickets: [ref], scope, gate_ids: [gate.id]}
  let ticket: Object = {
    kind: "ticket", version: 1, ref, title: "Check", priority: "P0", campaign: campaign.id,
    state: "open", scope, gate_ids: [gate.id], depends_on: [], capabilities: [], resolution: null, acceptance: null,
  }
  let files: Map[Str] = {
    "typed-local.json": json.encode(gate)?, "typed-work-tracking.json": json.encode(campaign)?,
    "STUF-287.json": json.encode(ticket)?,
  }
  let initial = commit(root, ref.repo, files)?
  # The accepted push at 63bcda0a used checkout step 2 and replay step 10.
  let policy = (fs.gitroot()? / "xsh/work-pilot/fixtures/accepted-ci.txt").read_text()?
  for item in scope {
    let file = directory / item
    file.parent().mkdir()
    file.write(if item == scope[0] { policy } else { "# fixture\n" })
  }
  run git -C $directory add .
  let source = commit(root, ref.repo, {})?
  let key = work_gate.Run(id: 123, attempt: 1, job: 456)
  assert work_gate.reconstruct(directory, initial.revision, ref.id, key, files) is Err(_)
  let result = work_gate.reconstruct(directory, source.revision, ref.id, key, files)?
  let tree = run.text git -C $directory ls-tree -r ${source.revision} -- @scope
  assert result.evidence.get("input_digest")? == bytes.from_text(tree).sha256().hex()
  assert result.evidence.get("reference")? is "https://github.com/laputa-systems/stuff/actions/runs/123/job/456#step:10:1"
  assert result.ticket.get("resolution")? is "accepted"
  let resolver = root / "work.xsh"
  let code = reader()?
  assert bytes.from_text(code).sha256().hex() == work_reader.reader_digest
  resolver.write(code)
  let folder = directory / "work/tickets"
  let args = ["show", ref.id, "--source", ref.repo, source.revision, folder.display()]
  let opened = run.text fleet/xsh $resolver "--" @args
  assert json.decode(opened)?.require(Object)?.get("accepted")? is false
  let record = folder / "STUF-287.json"
  let evidence = folder / "STUF-287-receipt.json"
  record.write(json.encode(result.ticket)?)
  evidence.write(json.encode(result.evidence)?)
  let closed = run.text fleet/xsh $resolver "--" @args
  assert json.decode(closed)?.require(Object)?.get("accepted")? is true
  evidence.remove()
  let missing = run.text fleet/xsh $resolver "--" @args
  assert json.decode(missing)?.require(Object)?.get("accepted")? is false
  record.write(files.get("STUF-287.json")?)
  assert (run.text fleet/xsh $resolver "--" @args) == opened
  let forged = files.set("STUF-287.json", json.encode(result.ticket)?)
  let candidate = forged.set("STUF-287-receipt.json", json.encode(result.evidence)?)
  work_gate.matches(result, ref.id, candidate, true, files)
  work_gate.matches(result, ref.id, candidate, false, candidate)
  assert work_gate.matches(result, ref.id, candidate, false, files) is Err(_)
  let renamed = files.set("STUF-287.json", json.encode(ticket.set("title", "Different work"))?)
  assert work_gate.matches(result, ref.id, candidate, true, renamed) is Err(_)
  let foreign = json.encode(result.evidence.set("source_revision", second))?
  assert work_gate.matches(result, ref.id, candidate.set("STUF-287-receipt.json", foreign), true, files) is Err(_)
  assert work_gate.verified(directory, source.revision, ref.repo, forged) is Err(_)
  let receipt = json.encode(result.evidence.set("reference", "https://example.org/"))?
  assert work_gate.verified(directory, source.revision, ref.repo, forged.set("STUF-287-receipt.json", receipt)) is Err(_)
  let changed = files.set("typed-local.json", json.encode({...gate, tool: "true"})?)
  assert work_gate.reconstruct(directory, source.revision, ref.id, key, changed) is Err(_)
  (directory / scope[0]).write(policy.replace("sh fleet/xsh xsh/ci/work_replay.xsh", with: "true"))
  run git -C $directory add .
  let tampered = commit(root, ref.repo, {})?
  assert work_gate.reconstruct(directory, tampered.revision, ref.id, key, files) is Err(_)
  (directory / scope[0]).write(policy)
  run git -C $directory add .
  let cancelled = ticket.set("state", "closed").set("resolution", "cancelled")
  let stale = commit(root, ref.repo, {"STUF-287.json": json.encode(cancelled)?})?
  assert work_gate.reconstruct(directory, stale.revision, ref.id, key, files) is Err(_)
}

test done_tickets_need_a_commit_that_changed_their_scope [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let directory = root / "alpha"
  let opened: Object = {kind: "ticket", version: 2, ref: a, state: "open", title: "Build alpha", scope: ["src"]}
  let unrelated = commit(root, a.repo, {"ticket.json": json.encode(opened)?})?
  (directory / "src").mkdir()
  (directory / "src/main").write("fixed")
  run git -C $directory add src
  let fixed = commit(root, a.repo, {})?
  let completion: Object = {revision: fixed.revision, verified: "Read it"}
  let finish = opened.set("state", "closed").set("resolution", "done").set("completion", completion)
  let prior: Map[Str] = {"ticket.json": json.encode(opened)?}
  let done: Map[Str] = {"ticket.json": json.encode(finish)?}
  assert work_gate.verified(directory, fixed.revision, a.repo, done, prior)? == [a.id]
  assert work_gate.verified(directory, fixed.revision, a.repo, done)? == [a.id]
  assert work_gate.verified(directory, unrelated.revision, a.repo, done, prior) is Err(_)
  run git -C $directory mv src/main src/moved
  (directory / "src/moved").write("fixed again")
  run git -C $directory add src
  let rename = commit(root, a.repo, {})?
  let blobless = root / "blobless.git"
  run git -C $directory config uploadpack.allowFilter true
  run git clone -q --bare --filter=blob:none f"file://{directory}" $blobless
  let after: Map[Str] = {"ticket.json": json.encode(finish.set("completion", completion.set("revision", rename.revision)))?}
  assert work_gate.verified(blobless, rename.revision, a.repo, after)? == [a.id]
  for revision in [unrelated.revision, first] {
    let wrong = finish.set("completion", completion.set("revision", revision))
    assert work_gate.verified(directory, fixed.revision, a.repo, {"ticket.json": json.encode(wrong)?}, prior) is Err(_)
  }
  for {key, value} in [{key: "gate_ids", value: "linux"}, {key: "decision_ids", value: "ALP-1/choice"}] {
    let held: Map[Str] = {"ticket.json": json.encode(opened.set(key, [value]))?}
    let kept: Map[Str] = {"ticket.json": json.encode(finish.set(key, [value]))?}
    assert work_gate.verified(directory, fixed.revision, a.repo, done, held) is Err(_)
    assert work_gate.verified(directory, fixed.revision, a.repo, kept, prior) is Err(_)
  }
  let moved: Map[Str] = {"ticket.json": json.encode(opened.set("scope", ["other"]))?}
  assert work_gate.verified(directory, fixed.revision, a.repo, done, moved) is Err(_)
  let registered = finish.set("ref", Ref(repo: reviewed.repo, id: "STUF-287"))
  assert work_gate.verified(directory, fixed.revision, reviewed.repo, {"ticket.json": json.encode(registered)?}) is Err(_)
}

test an_ordinary_ticket_gets_a_packet_once_its_prerequisite_is_done [fs, process, env, net, error, io] { |ctx|
  let root = ctx.temp_root
  let repo = reviewed.repo
  let directory = root / "stuff"
  let before = Ref(repo:, id: "STUF-901")
  let after = Ref(repo:, id: "STUF-902")
  let opened: Object = {kind: "ticket", version: 2, ref: before, state: "open", title: "First", scope: ["src"]}
  let next = {kind: "ticket", version: 2, ref: after, state: "open", title: "Second", scope: ["src"], depends_on: [before],
    problem: "It breaks", recommendation: "Fix it", done_when: ["It works"]}
  let waiting = commit(root, repo, {"STUF-901.json": json.encode(opened)?, "STUF-902.json": json.encode(next)?})?
  let held: Object = {branch: "fixture"}
  assert packet_for(directory, waiting, after.id, held) is Err(_)
  assert packet_for(directory, waiting, before.id, held) is Ok(_)
  (directory / "src").mkdir()
  (directory / "src/main").write("fixed")
  run git -C $directory add src
  let fixed = commit(root, repo, {})?
  let completion: Object = {revision: fixed.revision, verified: "Read it"}
  let finish = opened.set("state", "closed").set("resolution", "done").set("completion", completion)
  let done = commit(root, repo, {"STUF-901.json": json.encode(finish)?})?
  assert packet_for(directory, done, before.id, held) is Err(_)
  let result = packet_for(directory, done, after.id, held)?
  assert result.get("problem")? is "It breaks" and result.get("done_when")?.require(List[Str])? == ["It works"]
  assert result.get("checks")?.require(List[Object])?.is_empty() and result.get("objective")? is null
  let proof = result.get("proof")?.require(List[Object])?
  assert proof.len() == 1 and proof[0].get("completion")?.require(Object)?.get("revision")? == fixed.revision
  let forged = finish.set("completion", completion.set("revision", waiting.revision))
  let unproven = commit(root, repo, {"STUF-901.json": json.encode(forged)?})?
  assert packet_for(directory, unproven, after.id, held) is Err(_)
}
