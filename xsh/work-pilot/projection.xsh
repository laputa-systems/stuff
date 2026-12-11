##! Read-only projection of resolved work snapshots from a local fixture manifest.

type Object = Map[Str, Any]

type Project = {repo: Str, revision: Str, file: Str}

type Reference = {repo: Str, id: Str}

type Report = {body: Object, exit_code: Int}

type Ticket = {id: Str, status: Str, row: Object}

const snapshot_schema = "work-snapshot/1"
const projection_schema = "work-projection-pilot/1"
const repo_key = rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"
const ticket_id = rx"^[A-Za-z][A-Za-z0-9_-]*-[0-9]+$"
const basename = rx"^[A-Za-z0-9_-][A-Za-z0-9_.-]*\.json$"

pure record(raw: Any, fields: List[Str], optional: List[Str] = []) -> Result[Object] {
  let row = raw.require(Object)?
  fail "invalid object fields" when ! [key for key in row.keys() if ! (key in fields or key in optional)].is_empty()
  fail "missing object fields" when ! [key for key in fields if ! (key in row)].is_empty()
  Ok(row)
}

pure text(value: Any) -> Result[Str] {
  let string = value.require(Str)?
  fail "expected nonempty text" when string.trim() == ""
  Ok(string)
}

pure repository(value: Any) -> Result[Str] {
  let repo = text(value)?
  fail "invalid repository key" unless repo_key.matches(repo)
  fail "invalid repository key" when ! [part for part in repo.split("/") if part in [".", ".."]].is_empty()
  Ok(repo)
}

pure reference(value: Any) -> Result[Reference] {
  let row = record(value, ["repo", "id"])?
  let repo = repository(row.get("repo")?)?
  let id = text(row.get("id")?)?
  fail "invalid ticket ID" unless ticket_id.matches(id)
  Ok({repo, id})
}

pure project(value: Any) -> Result[Project] {
  let row = record(value, ["repo", "revision", "file"])?
  let repo = repository(row.get("repo")?)?
  let revision = text(row.get("revision")?)?
  let file = text(row.get("file")?)?
  fail "expected a sibling JSON fixture filename" unless basename.matches(file)
  Ok({repo, revision, file})
}

pure ticket(value: Any, repo: Str) -> Result[Ticket] {
  let row = record(
    value,
    ["ref", "campaign", "title", "priority", "state", "scope", "gate_ids", "depends_on", "readiness"],
  )?
  let ref = reference(row.get("ref")?)?
  fail "ticket belongs to another repository" unless ref.repo == repo
  for key in ["campaign", "title", "priority", "state"] {
    let _ = text(row.get(key)?)?
  }

  for key in ["scope", "gate_ids"] {
    let entries = row.get(key)?.require(List[Any])?
    for entry in entries {
      let _ = text(entry)?
    }
  }

  for dependency in row.get("depends_on")?.require(List[Any])? {
    let _ = reference(dependency)?
  }

  let readiness = record(row.get("readiness")?, ["status", "reasons"])?
  let status = readiness.get("status")?.require(Str)?
  fail "unknown readiness status" unless status in ["ready", "blocked", "not-eligible"]
  for raw_reason in readiness.get("reasons")?.require(List[Any])? {
    let reason = record(raw_reason, ["code"], ["ref"])?
    let _ = text(reason.get("code")?)?
    let affected = reason.get("ref") ?? null
    if affected != null {
      let _ = reference(affected)?
    }
  }

  Ok({id: ref.id, status, row})
}

pure collect_tickets(value: Any, repo: Str) -> Result[Map[Str, Ticket]] {
  var tickets: Map[Str, Ticket] = {}
  for raw in value.require(List[Any])? {
    guard let entry = ticket(raw, repo) else { fail "corrupt_snapshot" }
    fail "duplicate_ticket" when entry.id in tickets
    tickets = tickets.set(entry.id, entry)
  }

  Ok(tickets)
}

proc read_snapshot(file: Path, expected: Project) -> Result[Map[Str, Ticket]] {
  let stat = fs.stat(file, follow_symlinks: false)
  if let Err(problem) = stat {
    fail "missing_snapshot" when problem is NotFound
    fail "unreadable_snapshot"
  }

  fail "unreadable_snapshot" unless stat?.kind == "file"
  guard let wire = file.read_text() else { fail "unreadable_snapshot" }
  guard let raw = codec.decode("json", wire) else { fail "corrupt_snapshot" }
  guard let envelope = raw.require(Object) else { fail "corrupt_snapshot" }
  let raw_schema = envelope.get("schema") ?? null
  guard let schema = raw_schema.require(Str) else { fail "corrupt_snapshot" }
  fail "unknown_snapshot_schema" unless schema == snapshot_schema
  let parsed = try {
    let row = record(raw, ["schema", "repo", "revision", "tickets"])?
    let repo = repository(row.get("repo")?)?
    let revision = text(row.get("revision")?)?
    let tickets = row.get("tickets")?.require(List[Any])?
    {repo, revision, tickets}
  }
  guard let snapshot = parsed else { fail "corrupt_snapshot" }
  fail "mismatched_snapshot_repo" unless snapshot.repo == expected.repo
  fail "stale_snapshot" unless snapshot.revision == expected.revision
  collect_tickets(snapshot.tickets, snapshot.repo)
}

pure response(
  projects: List[Object],
  ready: List[Object],
  blocked: List[Object],
  packets: List[Object],
  errors: List[Object],
) -> Object {
  let complete = errors.is_empty()
  {
    schema: projection_schema,
    status: if complete { "complete" } else { "incomplete" },
    projects,
    errors,
    ready,
    blocked,
    packets: if complete { packets } else { [] },
  }
}

proc read_manifest(file: Path) -> Result[List[Project]] {
  fail "expected a regular manifest file" unless fs.stat(file, follow_symlinks: false)?.kind == "file"
  let row = record(codec.read("json", file)?, ["projects"])?
  let projects = row.get("projects")?.require(List[Any])?
  fail "empty manifest" when projects.is_empty()
  Ok([project(value)? for value in projects])
}

## Read the explicitly listed local snapshots and project their reader-supplied decisions.
export proc project_manifest(manifest: Path) [fs, error] -> Result[Report, Error] {
  guard let declarations = read_manifest(manifest) else {
    return Ok({body: response([], [], [], [], [{code: "invalid_manifest"}]), exit_code: 2})
  }

  var by_repo: Map[Str, List[Project]] = {}
  for declaration in declarations {
    let existing = by_repo.get(declaration.repo) ?? []
    by_repo = by_repo.set(declaration.repo, existing + [declaration])
  }

  var projects: List[Object] = []
  var ready: List[Object] = []
  var blocked: List[Object] = []
  var packets: List[Object] = []
  var errors: List[Object] = []
  let directory = manifest.parent()
  for repo in by_repo.keys() |> sort {
    let entries = by_repo.get(repo)?
    if entries.len() != 1 {
      errors = errors + [{repo, code: "duplicate_project"}]
      continue
    }

    let entry = entries[0]
    let snapshot = read_snapshot(fp"{directory}/{entry.file}", entry)
    if let Err(problem) = snapshot {
      errors = errors + [{repo, code: problem.message}]
      continue
    }

    projects = projects + [{repo, revision: entry.revision}]
    let tickets = snapshot?
    for id in tickets.keys() |> sort {
      let item = tickets.get(id)?
      if item.status == "ready" {
        ready = ready + [item.row]
        packets = packets + [{revision: entry.revision, ticket: item.row}]
      } else {
        blocked = blocked + [item.row]
      }
    }
  }

  Ok({
    body: response(projects, ready, blocked, packets, errors),
    exit_code: if errors.is_empty() { 0 } else { 1 },
  })
}
