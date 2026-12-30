##! Reconstruct typed ticket closures from reviewed Stuff main push gates.
use github
use work_reader

const repository = "laputa-systems/stuff"
const campaign = "typed-work-tracking"
const target = "linux-aarch64"
## Files whose change makes a receipt stale: everything the registered gates run.
export const scope = [
  ".github/workflows/ci.yml", "fleet/xsh", "fleet/xsht", "fleet/xsh-runtime.toml",
  "xsh/ci/work_replay.xsh", "xsh/fleet/work_reader.xsh", "xsh/fleet/work_gate.xsh",
  "xsh/fleet/work_packet.xsh", "xsh/work-pilot", "fleet/fleet",
  "xsh/fleet/cli.xsh", "xsh/fleet/claims.xsh", "xsh/fleet/github.xsh", "xsh/fleet/intent.xsh",
]
type Ref = {repo: Str, id: Str}
type Object = Map[Str, Any]
type Gate = {id: Str, tool: Str, step: Str, number: Int, dependencies: List[Ref]}
enum JobStatus: Str { Completed = "completed", Pending = "queued" }
enum Outcome: Str { Pass = "success", Skip = "skipped", Fail = "failure", Aborted = "cancelled" }
enum Event: Str { Push = "push", Pull = "pull_request" }
## Closed set of typed work record kinds.
export enum WorkKind: Str { Project = "project", CampaignRecord = "campaign", GateRecord = "gate", Ticket = "ticket", Evidence = "evidence" }
## How a closed ticket ended.
export enum Resolution: Str { Accepted = "accepted", Cancelled = "cancelled", Done = "done" }
## Ticket lifecycle states.
export enum State: Str { Open = "open", Closed = "closed" }
enum Disposition: Str { Active = "active", Paused = "paused", Retired = "retired" }
type WorkRecord = {kind: WorkKind, resolution: Resolution?}
type Completion = {revision: Str}
type DoneTicket = {version: Int, ref: Ref, scope: List[Str], completion: Completion}
type Requirements = {gate_ids: List[Str]?, decision_ids: List[Str]?, scope: List[Str]?}
type OpenTicket = {
  kind: WorkKind, version: Int, ref: Ref, campaign: Str, state: State, scope: List[Str],
  depends_on: List[Ref], gate_ids: List[Str], capabilities: List[Str], resolution: Resolution?, acceptance: Any?,
}
type Campaign = {id: Str, disposition: Disposition, required_tickets: List[Ref], gate_ids: List[Str]}
type Pointer = {id: Str, reference: Str, source_revision: Str}
type Inputs = {scope: List[Str], input_digest: Str}
type Repository = {full_name: Str}
type Attempt = {
  id: Int, run_attempt: Int, workflow_id: Int, path: Str, event: Event, head_branch: Str,
  head_sha: Str, status: JobStatus, conclusion: Outcome, repository: Repository, head_repository: Repository,
}
type Step = {number: Int, name: Str, status: JobStatus, conclusion: Outcome}
type Job = {
  id: Int, run_id: Int, run_attempt: Int, head_sha: Str, name: Str, status: JobStatus,
  conclusion: Outcome, labels: List[Str], steps: List[Step],
}

## Immutable coordinates under the registered public repository.
export type Run = {id: Int, attempt: Int, job: Int}

pure registration(id: Str) -> Result[Gate] {
  if id == "STUF-287" {
    return Ok(Gate(id: "typed-local", tool: "fleet/xsh xsh/ci/work_replay.xsh", step: "Revalidate the committed work projection", number: 10, dependencies: []))
  }
  fail "unregistered work gate" unless id == "STUF-288"
  Ok(Gate(id: "typed-closure", tool: "fleet/xsht test xsh/work-pilot/provenance_test.xsh",
    step: "Verify dependency snapshot provenance", number: 9, dependencies: [Ref(repo: repository, id: "STUF-287")]))
}

## Tell whether a ticket can only finish through its registered gate.
export pure registered(id: Str) -> Bool { registration(id) is Ok(_) }

pure definition(gate: Gate) -> Object {
  {kind: "gate", version: 1, id: gate.id, scope, targets: [target], tool: gate.tool}
}

## Before dispatch, require the same gate, scope and dependencies as the receipt verifier.
export proc checked_gate(revision: Str, id: Str) -> Result[Object, Error] {
  let gate = registration(id)?
  let ticket = record(p".", revision, id)?.require(OpenTicket)?
  fail "unregistered ticket scope or dependencies" unless ticket.scope == scope and ticket.gate_ids == [gate.id]
    and ticket.depends_on == gate.dependencies and ticket.state == .Open
  let expected = definition(gate)
  fail "unregistered verification gate" unless record(p".", revision, gate.id)? == expected
  Ok(expected)
}

## Authenticate the exact attempt and job pair, including the checkout and registered step.
export pure check(id: Str, key: Run, revision: Str, raw_attempt: Any, raw_job: Any) -> Result[Unit, Error] {
  let gate = registration(id)?
  let attempt = raw_attempt.require(Attempt)?
  let job = raw_job.require(Job)?
  fail "wrong work workflow or revision" unless attempt.repository.full_name == repository
    and attempt.head_repository.full_name == repository and attempt.id == key.id
    and attempt.workflow_id == 401988875 and attempt.path == scope[0]
    and attempt.event == .Push and attempt.head_branch == "main" and attempt.head_sha == revision
    and attempt.run_attempt == key.attempt and attempt.status == .Completed and attempt.conclusion == .Pass
  fail "wrong work job or target" unless job.id == key.job and job.run_id == key.id
    and job.run_attempt == key.attempt and job.head_sha == revision and job.name == "fleet-policy"
    and job.labels == ["ubuntu-26.04-arm"] and job.status == .Completed and job.conclusion == .Pass
  let checked = [step for step in job.steps if step.name == gate.step or step.number == gate.number]
  fail "missing or ambiguous work gate" unless checked.len() == 1
  let step = checked[0]
  fail "wrong or unsuccessful work gate" unless step.name == gate.step and step.number == gate.number
    and step.status == .Completed and step.conclusion == .Pass
  let checkout = [item for item in job.steps if item.number == 2]
  fail "candidate checkout failed" unless checkout.len() == 1 and checkout[0].status == .Completed
    and checkout[0].conclusion == .Pass and checkout[0].name == "Run actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
  Ok()
}

proc authenticate(id: Str, key: Run, revision: Str) {
  fail "invalid GitHub work gate" unless key.id > 0 and key.attempt > 0 and key.job > 0 and rx"^[0-9a-f]{40}$".matches(revision)
  let base = f"repos/{repository}/actions"
  let attempt = f"{base}/runs/{key.id}/attempts/{key.attempt}"
  let job = f"{base}/jobs/{key.job}"
  let client = github.client()
  fail "work receipts require github.com" unless client.base == github.public_api
  let replies = github.get(client, [attempt, job])?
  fail "unavailable GitHub work gate" unless replies.len() == 2
  check(id, key, revision, replies.get(attempt)?, replies.get(job)?)
}

proc git(root: Path, args: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text --timeout=30s GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 git --no-replace-objects -C $root @args
  fail "unavailable work receipt inputs" unless result.status.ok
  Ok(result.stdout)
}

proc digest(root: Path, revision: Str, inputs: List[Str], required = true) -> Result[Str, Error] {
  let listing = git(root, ["ls-tree", "-r", revision, "--", @inputs])?
  if required {
    for item in inputs {
      fail f"missing gate input {item}" unless f"\t{item}\n" in listing or f"\t{item}/" in listing
    }
  }
  Ok(bytes.from_text(listing).sha256().hex())
}

proc record(root: Path, revision: Str, name: Str) -> Result[Object, Error] {
  json.decode(git(root, ["cat-file", "blob", f"{revision}:work/tickets/{name}.json"])?)?.require()
}

## Proposed reader records. This carries no approval to write or dispatch.
export type Proposal = {ticket: Object, evidence: Object}

## Rebuild the two reader records. Only verified() authenticates an existing claim.
export proc reconstruct(root: Path, revision: Str, id: Str, key: Run, files: Map[Str]) -> Result[Proposal, Error] {
  let gate = registration(id)?
  fail "invalid gate revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let workflow = git(root, ["cat-file", "blob", f"{revision}:{scope[0]}"])?
  # The checkout, shell and fleet-policy steps precede the independent changes job.
  let policy = workflow.split("\n  changes:")[0]
  fail "unreviewed checkout or gate commands" unless bytes.from_text(policy).sha256().hex() == "f74d4740ff79a2a1aae2da1b7243d03cb4d6804221d7767fb19487f9fca9d3d7"
  let input_digest = digest(root, revision, scope)?
  let ticket = record(root, revision, id)?
  let ref = Ref(repo: repository, id:)
  let open_record = ticket.require(OpenTicket)?
  fail "gate did not test this open ticket" unless open_record.kind == .Ticket and open_record.version == 1
    and open_record.ref == ref and open_record.state == .Open and open_record.resolution == null and open_record.acceptance == null
    and open_record.campaign == campaign and open_record.scope == scope and open_record.depends_on == gate.dependencies
    and open_record.gate_ids == [gate.id] and open_record.capabilities.is_empty()
  let expected = definition(gate)
  fail "unregistered tool, scope or target" unless record(root, revision, gate.id)? == expected
  let project = record(root, revision, campaign)?.require(Campaign)?
  fail "inactive work campaign" unless project.id == campaign and project.disposition == .Active and ref in project.required_tickets and gate.id in project.gate_ids
  let dependencies = [name for dep in gate.dependencies for name in [dep.id, f"{dep.id}-receipt"]]
  for name in [campaign, gate.id, @dependencies] {
    fail "changed acceptance inputs" unless record(root, revision, name)? == json.decode(files.get(f"{name}.json")?)?.require(Object)?
  }
  let proof = f"{gate.id}-attempt-{key.attempt}"
  let acceptance = {source_revision: revision, input_digest, evidence_ids: [proof]}
  let evidence: Object = {
    kind: "evidence", version: 1, id: proof, ticket: ref, gate: gate.id,
    source_revision: revision, input_digest, scope, target, tool: gate.tool, result: "pass",
    reference: f"https://github.com/{repository}/actions/runs/{key.id}/job/{key.job}#step:{gate.number}:1",
  }
  Ok(Proposal(ticket: ticket.set("state", "closed").set("resolution", "accepted").set("acceptance", acceptance), evidence:))
}

proc receipt(root: Path, id: Str, files: Map[Str]) -> Result[Proposal, Error] {
  let gate = registration(id)?
  let evidence = json.decode(files.get(f"{id}-receipt.json")?)?.require(Pointer)?
  let {source_revision: revision, reference, ..} = evidence
  let pattern = rx"^https://github[.]com/laputa-systems/stuff/actions/runs/([0-9]+)/job/([0-9]+)#step:[0-9]+:1$"
  fail "invalid work gate reference" unless pattern.matches(reference)
  let parts = pattern.captures(reference)
  let proof = evidence.id.split(f"{gate.id}-attempt-")
  fail "invalid work gate attempt" unless proof.len() == 2
  let key = Run(id: parts[1] as Int, attempt: proof[1] as Int, job: parts[2] as Int)
  authenticate(id, key, revision)
  if git(root, ["cat-file", "-e", f"{revision}^{{commit}}"]) is Ok(_) {
    return reconstruct(root, revision, id, key, files)
  }
  with scratch = fs.tempdir()? {
    let bare = scratch.host_path()?
    let _ = git(bare, ["init", "--bare", "-q"])?
    let _ = git(bare, ["fetch", "--depth=1", "--no-tags", f"https://github.com/{repository}.git", revision])?
    return reconstruct(bare, revision, id, key, files)
  }
}

## Match candidate records against a separately reconstructed proposal and open predecessor.
export pure matches(proposal: Proposal, id: Str, files: Map[Str], fresh: Bool, prior: Map[Str]?) -> Result[Unit, Error] {
  let name = f"{id}.json"
  let proof = f"{id}-receipt.json"
  let ticket = json.decode(files.get(name)?)?.require(Object)?
  fail "forged work acceptance" unless ticket == proposal.ticket and json.decode(files.get(proof)?)?.require(Object)? == proposal.evidence
  if let before = prior {
    if (before.get(name) ?? "") != files.get(name)? or (before.get(proof) ?? "") != files.get(proof)? {
      let previous = json.decode(before.get(name)?)?.require(Object)?
      fail "stale acceptance or changed ticket" unless fresh and previous.require(OpenTicket)?.state == .Open
        and previous.remove("resolution").remove("acceptance") == ticket.set("state", "open").remove("resolution").remove("acceptance")
    }
  }
  Ok()
}

# Require a commit in this history that changed the ticket's scope. The usr intake writer applies the same rule;
# a hand-edited record has not been through it.
proc completed(root: Path, revision: Str, ticket: DoneTicket) {
  let commit = ticket.completion.revision
  fail f"{ticket.ref.id} has no completion commit" unless rx"^[0-9a-f]{40}$".matches(commit)
  fail f"{ticket.ref.id} completion is not in this history" unless git(root, ["merge-base", "--is-ancestor", commit, revision]) is Ok(_)
  let changed = git(root, ["--literal-pathspecs", "show", "--format=", "--name-only", "--no-renames", "--diff-merges=first-parent", commit, "--", @ticket.scope])?
  fail f"{ticket.ref.id} completion does not change its scope" when [name for name in changed.lines() if name != "" and !name.starts_with("work/tickets/")].is_empty()
  Ok()
}

# Verify each newly done ticket. Records already done in the prior tree passed this check when they closed.
proc completions(root: Path, revision: Str, repo: Str, files: Map[Str], prior: Map[Str]? = null) -> Result[List[Str], Error] {
  var pending: List[DoneTicket] = []
  var ids = []
  for {key: name, value: data} in files {
    let raw = json.decode(data)?
    continue unless raw.require(WorkRecord)?.resolution == .Done
    let ticket = raw.require(DoneTicket)?
    fail f"{ticket.ref.id} needs its registered gate" when ticket.version != 2 or (repo == repository and registered(ticket.ref.id))
    ids += [ticket.ref.id]
    let before = (prior ?? {}).get(name) ?? null
    continue when before == data
    # Check the prior record too, so closing cannot drop a requirement or move the scope in the same change.
    for item in if let text = before { [raw, json.decode(text)?] } else { [raw] } {
      let {gate_ids, decision_ids, scope: paths} = item.require(Requirements)?
      fail f"{ticket.ref.id} has a gate or owner decision that needs its own proof" unless (gate_ids ?? []).is_empty() and (decision_ids ?? []).is_empty()
      if !(paths ?? []).is_empty() { pending += [DoneTicket(version: ticket.version, ref: ticket.ref, scope: paths ?? [], completion: ticket.completion)] }
    }
    fail f"{ticket.ref.id} has no scope" when ticket.scope.is_empty()
  }
  return Ok(ids) when pending.is_empty()
  if git(root, ["rev-parse", "--is-shallow-repository"])?.trim() == "false" {
    for ticket in pending { completed(root, revision, ticket) }
    return Ok(ids)
  }
  with scratch = fs.tempdir()? {
    let bare = scratch.host_path()?
    let _ = git(bare, ["init", "--bare", "-q"])?
    let _ = git(bare, ["fetch", "--filter=blob:none", "--no-tags", f"https://github.com/{repo}.git", revision])?
    for ticket in pending { completed(bare, revision, ticket) }
  }
  Ok(ids)
}

## Require independently reconstructed receipts. Historical closures survive later source changes.
export proc verified(root: Path, revision: Str, repo: Str, files: Map[Str], prior: Map[Str]? = null) -> Result[List[Str], Error] {
  let locked = work_reader.verified_tickets(repo, files)?
  var allowed = []
  var current = []
  if !locked.is_empty() {
    allowed = ["STUF-292.json", "replay.json"]
    let tested = json.decode(files.get("replay.json")?)?.require(Inputs)?
    if digest(root, revision, tested.scope, required: false)? == tested.input_digest { current = locked }
  }
  for id in ["STUF-287", "STUF-288"] {
    let name = f"{id}.json"
    continue when name not in files
    let ticket = json.decode(files.get(name)?)?.require(Object)?
    continue unless ticket.require(WorkRecord)?.resolution == .Accepted
    fail "unregistered acceptance repository" unless repo == repository
    let proposal = receipt(root, id, files)?
    let fresh = digest(root, revision, scope, required: false)? == proposal.evidence.get("input_digest")? and
      [dep for dep in registration(id)?.dependencies if dep.id not in current].is_empty()
    matches(proposal, id, files, fresh, prior)
    allowed += [name, f"{id}-receipt.json"]
    if fresh { current += [id] }
  }
  current += completions(root, revision, repo, files, prior)?
  for {key: name, value: data} in files {
    let row = json.decode(data)?.require(WorkRecord)?
    if row.kind == .Evidence or row.resolution == .Accepted {
      fail "unregistered evidence or acceptance" unless name in allowed
    }
  }
  Ok(current)
}

## Produce the ordinary closure at the exact checkout revision.
export proc propose(id: Str, key: Run) -> Result[Proposal, Error] {
  let gate = registration(id)?
  let revision = git(p".", ["rev-parse", "HEAD"])?.trim()
  authenticate(id, key, revision)
  fail "dirty work records" unless git(p".", ["status", "--porcelain", "--", "work", @scope])?.is_empty()
  var files: Map[Str] = {}
  for entry in fs.children(p"work/tickets")? {
    files = files.set(entry.name, entry.path.read_text()?)
  }
  let current = verified(p".", revision, repository, files)?
  fail "unverified work prerequisites" unless [dep for dep in gate.dependencies if dep.id not in current].is_empty()
  reconstruct(p".", revision, id, key, files)
}
