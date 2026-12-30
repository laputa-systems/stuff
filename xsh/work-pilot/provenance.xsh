##! Reproduce a read-only projection from independently verified source records.

use fleet.work_gate
use fleet.work_reader
use projection

type Object = Map[Str, Any]

## Independently selected checkout and exact commit, never read from a snapshot bundle.
export type Source = {repo: Str, revision: Str, directory: Path}

## Every export shares the same complete set of resolver inputs.
export type Binding = {repo: Str, revision: Str, catalog_sha256: Str, snapshot_sha256: Str}

## Untrusted transport. Verification replays every project before returning any rows.
export type Bundle = {reader: Str, inputs: List[Binding], snapshots: Map[Str, Str]}

## Query results only. A verified replay grants no authority to dispatch or accept work.
export type Report = {bundle: Bundle, projection: Object, dispatch_authorized: Bool}

pure digest(text: Str) -> Str {
  bytes.from_text(text).sha256().hex()
}

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let result = run.capture --text --timeout=5s GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 \
    git --no-replace-objects -C $directory -c core.fsmonitor=false @arguments
  fail "unavailable work source" unless result.status.ok
  Ok(result.stdout)
}

type Ref = {repo: Str, id: Str}
type Decision = {repo: Str, id: Str, blocked: List[Ref]}
type Catalog = {tickets: Path, decisions: Path, blockers: List[Decision], verified: List[Str], sha256: Str}

proc stage(directory: Path, source: Source) -> Result[Catalog] {
  let root = path.absolute(source.directory)?
  let top = git(root, ["rev-parse", "--show-toplevel"])?
  fail "invalid work checkout" unless top == f"{root}\n" and !fp"{root}/.git".is_symlink()
  let origin = git(root, ["config", "--local", "--get-all", "remote.origin.url"])?
  let origins = [
    f"{prefix}{source.repo}{suffix}\n"
    for prefix in ["https://github.com/", "git@github.com:"]
    for suffix in ["", ".git"]
  ]
  fail "unexpected work origin" unless origin in origins
  let revision = source.revision
  fail "invalid work revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let commit = git(root, ["rev-parse", "--verify", f"{revision}^{{commit}}"])?.trim()
  fail "work revision must identify a commit" unless commit == revision
  let tree = git(root, ["ls-tree", "-r", revision, "--", "work/tickets", "work/decisions"])?
  let tickets = fp"{directory}/tickets"
  let decisions = fp"{directory}/decisions"
  tickets.mkdir()
  decisions.mkdir()
  var records: Map[Str, Str] = {}
  var ticket_files: Map[Str] = {}
  for line in tree.lines() {
    let fields = line.split("\t")
    guard fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
      and rx"^work/(tickets|decisions)/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*[.]json$".matches(fields[1]) else { fail "unexpected work tree entry" }
    let parts = fields[1].split("/")
    let target = fp"{directory}/{parts[1]}/{parts[2]}"
    let contents = git(root, ["cat-file", "blob", fields[0].words()[2]])?
    fail "conflicting work entries" when target.exists()
    target.write(contents)
    records = records.set(fields[1], contents)
    if parts[1] == "tickets" { ticket_files = ticket_files.set(parts[2], contents) }
  }
  let blockers = [
    json.decode(item.value)?.require(Decision)?
    for item in records if item.key.starts_with("work/decisions/")
  ]
  fail "missing work records" when records.len() == blockers.len()
  if "work/tickets/project.json" not in records {
    let capabilities: List[Str] = []
    let project = {kind: "project", version: 1, repo: source.repo, revision: source.revision, capabilities}
    fp"{tickets}/project.json".write(json.encode(project)?)
  }
  let verified = work_gate.verified(root, revision, source.repo, ticket_files) ?? []
  Ok(Catalog(tickets:, decisions:, blockers:, verified:, sha256: digest(json.encode(records)?)))
}

enum ReadinessStatus: Str { Ready = "ready", Blocked = "blocked", Ineligible = "not-eligible" }
type Reason = {ref: Ref, decision_id: Str?}
type Readiness = {status: ReadinessStatus, reasons: List[Reason]}
type Row = {ref: Ref, depends_on: List[Ref], readiness: Readiness}

pure complete(rows: List[Object], blockers: List[Decision], local_only: Bool) -> Result[Unit] {
  let tickets = [row.require(Row)? for row in rows]
  let declared = set.from([f"{ticket.ref.repo.lower()}:{ticket.ref.id}" for ticket in tickets])
  for ticket in tickets {
    for decision in blockers {
      continue unless ticket.ref in decision.blocked
      fail "missing owner dependency" unless decision.repo == ticket.ref.repo and decision.id in [
        reason.decision_id for reason in ticket.readiness.reasons
      ]
    }
    for dependency in ticket.depends_on {
      continue when f"{dependency.repo.lower()}:{dependency.id}" in declared
      # In a single-source replay only an unavailable dependency can name a foreign ref.
      fail "incomplete work dependency set" unless local_only and dependency.repo.lower() != ticket.ref.repo.lower() and
        ticket.readiness.status == .Blocked and dependency in [reason.ref for reason in ticket.readiness.reasons]
    }
  }
  Ok()
}

pure verified_closure(ticket: Row, rows: List[Row], catalogs: Map[Str, Catalog]) -> Result[Bool] {
  var pending = ticket.depends_on
  var seen: List[Ref] = [ticket.ref]
  var index = 0
  while index < pending.len() {
    let dependency = pending[index]
    index += 1
    continue when dependency in seen
    seen += [dependency]
    let catalog = catalogs.get(dependency.repo.lower())?
    return Ok(false) when dependency.id not in catalog.verified
    let matches = [row for row in rows if row.ref == dependency]
    fail "ambiguous work dependency" unless matches.len() == 1
    pending += matches[0].depends_on
  }
  Ok(true)
}

## Resolve all projects together. When replaying a prior export, require identical bytes and inputs.
## Git binds catalog bytes; every prerequisite also requires independent acceptance verification.
export proc replay(
  reader_code: Str,
  verified: List[Source],
  prior: Bundle? = null,
  local_only: Bool = false,
) [fs, process, env, net, error] -> Result[Report, Error] {
  fail "expected one local source" when local_only and verified.len() != 1
  fail "usr work reader digest mismatch" unless digest(reader_code) == work_reader.reader_digest
  fail "empty work source set" when verified.is_empty()
  with scratch = fs.tempdir()? {
    let root = scratch.host_path()?
    let reader = fp"{root}/work.xsh"
    reader.write(reader_code)
    let sources = verified |> sort-by .repo
    var catalogs: Map[Str, Catalog] = {}
    for source in sources {
      let key = source.repo.lower()
      fail "conflicting work sources" when key in catalogs
      let directory = fp"{root}/source-{catalogs.len()}"
      catalogs = catalogs.set(key, stage(directory, source)?)
    }

    var projects: List[Object] = []
    var inputs: List[Binding] = []
    var snapshots: Map[Str, Str] = {}
    for source in sources {
      let {repo, revision, ..} = source
      let primary = catalogs.get(repo.lower())?
      let dependencies = [item.value.tickets.display() for item in catalogs if item.key != repo.lower()]
      let options = if primary.blockers.is_empty() { [] } else { ["--decisions", primary.decisions.display()] }
      let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off fleet/xsh $reader "--" \
        snapshot-v2 --source $repo $revision ${primary.tickets} @dependencies @options
      fail "work resolution failed" unless result.status.ok
      let file = f"snapshot-{projects.len()}.json"
      fp"{root}/{file}".write(result.stdout)
      projects += [{repo, revision, file}]
      snapshots = snapshots.set(repo, result.stdout)
      inputs += [Binding(repo:, revision:, catalog_sha256: primary.sha256, snapshot_sha256: digest(result.stdout))]
    }

    let bundle = Bundle(reader: work_reader.reader_commit, inputs:, snapshots:)
    if let previous = prior {
      fail "work export does not match verified replay" unless bundle == previous
    }
    let manifest = fp"{root}/manifest.json"
    manifest.write(json.encode({projects})?)
    let report = projection.project_manifest(manifest, with_decisions: true)?
    fail "invalid work snapshot" unless report.exit_code == 0
    let ready = report.body.get("ready")?.require(List[Object])?
    let blocked = report.body.get("blocked")?.require(List[Object])?
    complete(ready + blocked, [decision for catalog in catalogs.values() for decision in catalog.blockers], local_only)
    let packets = report.body.get("packets")?.require(List[Object])?
    let rows = [row.require(Row)? for row in ready + blocked]
    let bound = [
      packet.set("inputs", inputs).set("reader", bundle.reader)
      for packet in packets
      if verified_closure(packet.get("ticket")?.require()?, rows, catalogs)?
    ]
    return Ok(Report(bundle:, projection: report.body.set("packets", bound), dispatch_authorized: false))
  }
}
