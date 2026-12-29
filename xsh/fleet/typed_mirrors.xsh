##! Validate typed ticket projections at a published Git revision.
use checkout
use intent
use work_reader

type Ref = {repo: Str, id: Str}
## Ticket state supplied by the pinned resolver.
export enum State: Str { Open = "open", Closed = "closed" }
## Optional ticket priority supplied by the pinned resolver.
export enum Priority: Str { P0 = "P0", P1 = "P1", P2 = "P2", P3 = "P3", P4 = "P4" }
## Fields used to project one verified ticket.
export type Ticket = {ref: Ref, title: Str, priority: Priority?, state: State}
enum Schema: Str { Compact = "work-snapshot/2" }
type Snapshot = {schema: Schema, repo: Str, revision: Str, tickets: List[Ticket]}

proc git(directory: Path, args: List[Str]) -> Result[Str] {
  let result = env ({GIT_NO_REPLACE_OBJECTS: "1"}) { checkout.git(directory, args)? }?
  fail f"cannot read typed work source: {result.stderr.trim()}" unless result.ok
  Ok(result.stdout)
}

## Load the pinned reader only when a repository contains typed work records.
export proc load(catalog: intent.Object, directory: Path, repository: Str, revision: Str) -> Result[List[Ticket]?, Error] {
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
    var names: List[Str] = []
    for line in tree.lines() {
      let fields = line.split("\t")
      fail "unexpected work tree entry" unless fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
        and rx"^work/tickets/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*[.]json$".matches(fields[1])
      let name = fields[1].split("/")[2]
      fail "duplicate work entry" when name in names
      names += [name]
      (tickets / name).write(git(directory, ["cat-file", "blob", fields[0].words()[2]])?)
    }
    if "project.json" not in names {
      let capabilities: List[Str] = []
      let project = {kind: "project", version: 1, repo: repository, revision, capabilities}
      (tickets / "project.json").write(json.encode(project)?)
    }
    let launcher = if let Ok(script) = process.script_path() { script.resolve()?.parent().parent().parent() / "fleet/xsh" } else { p"fleet/xsh" }
    let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off $launcher $reader -- snapshot-v2 --source $repository $revision $tickets
    fail "usr rejected typed work source" unless result.status.ok
    let snapshot = json.decode(result.stdout)?.require(Snapshot)?
    fail "unexpected work snapshot" unless snapshot.schema == .Compact and snapshot.repo == repository and snapshot.revision == revision
    var rows: List[Ticket] = []
    var ids: List[Str] = []
    for row in snapshot.tickets {
      fail "invalid typed ticket identity" unless row.ref.repo == repository and rx"^[A-Z]{3,4}-[1-9][0-9]*$".matches(row.ref.id)
      fail "duplicate typed ticket ID" when row.ref.id in ids
      ids += [row.ref.id]
      rows += [row]
    }
    let found: List[Ticket]? = rows
    found
  }?
}
