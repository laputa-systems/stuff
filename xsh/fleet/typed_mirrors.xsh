##! Validate typed ticket projections at a published Git revision.
use checkout
use intent
use work_gate
use work_reader

type Ref = {repo: Str, id: Str}
## Ticket state supplied by the pinned resolver.
export enum State: Str { Open = "open", Closed = "closed" }
## Optional ticket priority supplied by the pinned resolver.
export enum Priority: Str { P0 = "P0", P1 = "P1", P2 = "P2", P3 = "P3", P4 = "P4" }
## Fields used to project one verified ticket.
export type Ticket = {ref: Ref, title: Str, priority: Priority?, state: State, scope: List[Str], depends_on: List[Ref]}
## The commit that finished an ordinary ticket and what was checked.
export type Completion = {revision: Str, verified: Str}
## Text and closure of one record, which the resolver validates but leaves out of its projection.
export type Notes = {
  kind: work_gate.WorkKind, ref: Ref?, problem: Str?, recommendation: Str?, done_when: List[Str]?, decision_ids: List[Str]?,
  resolution: work_gate.Resolution?, completion: Completion?,
}
## One published ticket. A closure is unverified until the policy gate's own check accepts it.
export type Row = {ticket: Ticket, notes: Notes, verified: Bool}
enum Schema: Str { Compact = "work-snapshot/2" }
type Snapshot = {schema: Schema, repo: Str, revision: Str, tickets: List[Ticket]}

proc git(directory: Path, args: List[Str]) -> Result[Str] {
  let result = env ({GIT_NO_REPLACE_OBJECTS: "1"}) { checkout.git(directory, args)? }?
  fail f"cannot read typed work source: {result.stderr.trim()}" unless result.ok
  Ok(result.stdout)
}

## Load the pinned reader only when a repository contains typed work records.
export proc load(catalog: intent.Object, directory: Path, repository: Str, revision: Str) -> Result[List[Row]?, Error] {
  let tree = git(directory, ["ls-tree", "-r", revision, "--", "work/tickets"]) ?
  return Ok(null) when tree == ""
  let status = git(directory, ["status", "--porcelain", "--untracked-files=normal", "--", "work/tickets", "TODO.md"])?
  fail "dirty work source" unless status == ""
  let usr_dir = if let Ok(location) = e"FLEET_WORK_READER_CHECKOUT" { fp"{location}" } else {
    checkout.location(catalog, "joshuarli/usr")?
  }
  let usr = checkout.validated(usr_dir, "joshuarli/usr")?
  let code = git(usr, ["show", f"{work_reader.reader_commit}:tools/work/work.xsh"])?
  fail "usr work reader digest mismatch" unless bytes.from_text(code).sha256().hex() == work_reader.reader_digest
  with scratch = fs.tempdir()? {
    let root = scratch.host_path()?
    let reader = root / "work.xsh"
    reader.write(code)
    let tickets = root / "tickets"
    tickets.mkdir()
    var files: Map[Str] = {}
    for line in tree.lines() {
      let fields = line.split("\t")
      fail "unexpected work tree entry" unless fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
        and rx"^work/tickets/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*[.]json$".matches(fields[1])
      let name = fields[1].split("/")[2]
      fail "duplicate work entry" when name in files
      let contents = git(directory, ["cat-file", "blob", fields[0].words()[2]])?
      files = files.set(name, contents)
      (tickets / name).write(contents)
    }
    if "project.json" not in files {
      let capabilities: List[Str] = []
      let project = {kind: "project", version: 1, repo: repository, revision, capabilities}
      (tickets / "project.json").write(json.encode(project)?)
    }
    let launcher = if let Ok(script) = process.script_path() { script.resolve()?.parent().parent().parent() / "fleet/xsh" } else { p"fleet/xsh" }
    let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off $launcher $reader -- snapshot-v2 --source $repository $revision $tickets
    fail "usr rejected typed work source" unless result.status.ok
    let snapshot = json.decode(result.stdout)?.require(Snapshot)?
    fail "unexpected work snapshot" unless snapshot.schema == .Compact and snapshot.repo == repository and snapshot.revision == revision
    var notes: Map[Str, Notes] = {}
    for {key: name, value: contents} in files {
      let record = json.decode(contents)?.require(Notes)?
      if record.kind == .Ticket {
        guard let ref = record.ref else { fail f"{name} has no ticket ID" }
        notes = notes.set(ref.id, record)
      }
    }
    let finished = [row for row in snapshot.tickets if row.state == .Closed and notes.get(row.ref.id)?.resolution != .Cancelled]
    let verified = finished.is_empty() or work_gate.verified(directory, revision, repository, files) is Ok(_)
    var rows: List[Row] = []
    var ids = []
    for row in snapshot.tickets {
      fail "invalid typed ticket identity" unless row.ref.repo == repository and rx"^[A-Z]{3,4}-[1-9][0-9]*$".matches(row.ref.id)
      fail "duplicate typed ticket ID" when row.ref.id in ids
      ids += [row.ref.id]
      rows += [Row(ticket: row, notes: notes.get(row.ref.id)?, verified: row.state == .Open or notes.get(row.ref.id)?.resolution == .Cancelled or verified)]
    }
    let found: List[Row]? = rows
    found
  }?
}
