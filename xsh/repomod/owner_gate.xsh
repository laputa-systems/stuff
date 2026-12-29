##! Inspect legacy references and validate changed work trees with usr.
use finding
use fleet.work_gate
use fleet.work_reader
use git_reads

type Decision = {id: Str, answers: List[Any]?, blocked: List[Ref]?}
type Ref = {repo: Str, id: Str}
type WorkIdentity = {ref: Ref?}
type Blocker = {id: Str, blocked: List[Ref]}
type Reason = {code: Str, decision_id: Str?}
type Readiness = {reasons: List[Reason]}
type Ticket = {ref: Ref, readiness: Readiness}
type Snapshot = {tickets: List[Ticket]}
enum RecordKind { Decisions, Tickets }

enum GateIssue: Str { LinkedDecisions = "linked-decisions", UnexpectedEntry = "unexpected-entry", Duplicate = "duplicate", Invalid = "invalid", LinkedDocument = "linked-document", MissingReference = "missing-reference", MalformedReference = "malformed-reference", MissingDecision = "missing-decision", AnswerHistory = "answer-history", Unscannable = "unscannable" }

pure issue_code(issue: GateIssue) -> Str { f"{issue}" }

pure report(repository: Str, file: Str, issue: GateIssue, message: Str, line: Int? = null) -> finding.Finding {
  finding.Finding(repository:, rule: "owner-gate", file:, message:, severity: "info", fixable: false, kind: "violation", line:, column: null, code: f"{issue}")
}

pure waiting(line: Str) -> Bool {
  let text = line.lower()
  if "was waiting for owner" in text or "previously awaiting owner" in text or
    "no longer awaiting owner" in text or "no longer waiting for owner" in text { return false }
  text.starts_with("- **blocked by:** owner:") or (
    "waiting for owner approval" in text or "awaiting owner approval" in text or
    "owner approval required" in text or "blocked on owner approval" in text or
    "waiting for owner decision" in text or "awaiting owner decision" in text or
    "pending owner approval" in text or "pending owner decision" in text or
    "blocked on owner decision" in text or "requires owner approval" in text or
    "requires owner decision" in text or "owner decision required" in text or
    "blocked by owner" in text or "awaiting owner sign-off" in text or
    "pending owner sign-off" in text or "owner sign-off required" in text or
    "until the owner approves" in text
  )
}

pure references(line: Str) -> List[Str] {
  collect {
    for part in line.split("decision:")[1..] {
      let match_id = rx"^([A-Z]{3,4}-[1-9][0-9]*/[a-z0-9](?:[a-z0-9._-]*[a-z0-9_-])?)(?:$|[\s,;`)\]]|\.(?:$|[\s,;`)\]]))".captures(part)
      yield match_id[1] unless match_id.is_empty()
    }
  }
}

proc surface_names(root: Path) -> Result[List[Str], Error] {
  return git_reads.listed(root) when (root / ".git").exists()
  Ok([(entry.path.relative_to(root)?).display() for entry in fs.walk(root, hidden: true)? if entry.kind == "file"])
}

## Report candidate blockers and locally unverified decision references.
export proc check(root: Path, repository: Str) [fs, process, error] -> Result[List[finding.Finding], Error] {
  var rows: List[finding.Finding] = []
  var ids: Set[Str] = set.empty()
  var answered: Set[Str] = set.empty()
  var blocked: Map[List[Ref]] = {}
  let scan_root = root.resolve()?
  let names = surface_names(scan_root)?
  let versioned = set.from(names)
  let git_tree = (scan_root / ".git").exists()
  let decisions_present = ![name for name in names if name == "work" or name == "work/decisions" or name.starts_with("work/decisions/")].is_empty()
  let directory = root / "work/decisions"
  if (!git_tree or decisions_present) and (((root / "work").is_symlink() ?? false) or (directory.is_symlink() ?? false)) {
    rows += [report(repository, "work/decisions", .LinkedDecisions, "linked decision directory is unverified")]
  } else if (!git_tree or decisions_present) and directory.exists() {
    for entry in fs.children(directory)? {
      continue when (scan_root / ".git").exists() and f"work/decisions/{entry.name}" not in versioned and [name for name in names if name.starts_with(f"work/decisions/{entry.name}/")].is_empty()
      if entry.kind != "file" or ! entry.name.ends_with(".json") {
        rows += [report(repository, f"work/decisions/{entry.name}", .UnexpectedEntry, "unexpected decision entry")]
        continue
      }
      let decoded = try { json.decode(entry.path.read_text()?)?.require(Decision)? }
      if let Ok(record) = decoded {
        if record.id in ids {
          rows += [report(repository, "work/decisions", .Duplicate, "duplicate decision record ID")]
        }
        ids = ids.add(record.id)
        if let refs = record.blocked { blocked = blocked.set(record.id, refs) }
        if let history = record.answers {
          if ! history.is_empty() { answered = answered.add(record.id) }
        }
      } else {
        rows += [report(repository, f"work/decisions/{entry.name}", .Invalid, "invalid decision record; resolution unverified")]
      }
    }
  }
  for name in ["TODO.md", "AGENTS.md", "docs/roadmap.md", "docs/handoff.md"] {
    continue when (scan_root / ".git").exists() and name not in versioned
    let file = root / name
    if (file.parent().is_symlink() ?? false) or (file.is_symlink() ?? false) {
      rows += [report(repository, name, .LinkedDocument, "linked work document is unverified")]
    }
  }
  for name in names {
    let markdown = name.ends_with(".md")
    let source = ![suffix for suffix in [".xsh", ".rs", ".py", ".sh", ".toml", ".yaml", ".yml", ".ini", ".conf", ".zig", ".c", ".h", ".go"] if name.ends_with(suffix)].is_empty()
    continue unless markdown or source
    let file = scan_root / name
    fail f"policy surface is not a regular file: {name}" unless file.kind()? == "file"
    let data = file.read_bytes()?
    let decoded = data.utf8()
    if data.len() > 1048576 or decoded is Err(_) {
      rows += [report(repository, name, .Unscannable, "policy surface is oversized or not UTF-8; coverage unverified")]
      continue
    }
    let text = decoded?
    var number = 0
    var historical_level = 0
    var fenced = false
    var ticket = ""
    for line in text.split("\n") {
      number += 1
      let item = line.trim()
      if markdown and (item.starts_with("```") or item.starts_with("~~~")) {
        fenced = ! fenced
        continue
      }
      continue when fenced or item.starts_with(">")
      if markdown {
        let heading = rx"^(#{1,6})\s+(.+)$".captures(item)
        if ! heading.is_empty() {
          let level = heading[1].count_chars()
          if historical_level > 0 and level <= historical_level { historical_level = 0 }
          let title = heading[2].lower()
          if rx"\b(history|historical|archive|archived|completed|resolved)\b".matches(title) { historical_level = level }
          if name == "TODO.md" and level == 3 {
            let match_ticket = rx"^([A-Z]{3,4}-[1-9][0-9]*)\b".captures(heading[2])
            ticket = if match_ticket.is_empty() { "" } else { match_ticket[1] }
          }
        }
        continue when historical_level > 0 or item.starts_with("- [x]") or item.starts_with("* [x]")
      } else {
        continue unless item.starts_with("#") or item.starts_with("//") or item.starts_with("*")
      }
      let active = waiting(item)
      continue unless active or (markdown and "decision:" in item)
      let refs = references(line)
      if active and refs.is_empty() {
        rows += [report(repository, name, .MissingReference, "active owner blocker has no structured decision reference", line: number)]
      }
      if active {
        for part in line.split("decision:")[1..] {
          continue when part.starts_with(" ")
          if references("decision:" + part).is_empty() {
            rows += [report(repository, name, .MalformedReference, "malformed decision reference", line: number)]
          }
        }
      }
      for id in refs {
        if id not in ids { rows += [report(repository, name, .MissingDecision, "decision reference not found locally; external scope unverified", line: number)] }
        if id in answered { rows += [report(repository, name, .AnswerHistory, "active reference has answer history; current status unverified", line: number)] }
        if ticket != "" and id in ids and (id not in blocked or Ref(repo: repository, id: ticket) not in (blocked.get(id) ?? [])) {
          rows += [report(repository, name, .Invalid, "decision does not block the containing ticket", line: number)]
        }
      }
    }
  }
  Ok(rows)
}

proc enforceable(root: Path, rows: List[finding.Finding]) -> Result[List[finding.Finding], Error] {
  collect {
    for row in rows {
      if let number = row.line {
        let file = root / (row.file ?? "")
        yield row when waiting(file.read_text()?.split("\n")[number - 1])
      } else {
        yield row
      }
    }
  }
}

proc key(root: Path, row: finding.Finding) -> Result[Str, Error] {
  let name = row.file ?? ""
  let detail = if let number = row.line { (root / name).read_text()?.split("\n")[number - 1].trim() } else if row.code == issue_code(.Unscannable) { (root / name).read_bytes()?.sha256().hex() } else { "" }
  Ok(f"{name}\n{row.code ?? ""}\n{detail}")
}

## Reject new structural findings and explicit owner-blocked TODO fields.
export proc regressions(previous: Path, current: Path, repository: Str) -> Result[List[finding.Finding], Error] {
  let before = enforceable(previous, check(previous, repository)?)?
  let after = enforceable(current, check(current, repository)?)?
  var counts: Map[Int] = {}
  for row in before {
    let identity = key(previous, row)?
    counts = counts.set(identity, (counts.get(identity) ?? 0) + 1)
  }
  let added = collect {
    for row in after {
      let identity = key(current, row)?
      let remaining = counts.get(identity) ?? 0
      if remaining > 0 {
        counts = counts.set(identity, remaining - 1)
      } else {
        yield row
      }
    }
  }
  Ok(added)
}

proc record_files(root: Path, kind: RecordKind) -> Result[Map[Str], Error] {
  let name = match kind { Decisions => "decisions", Tickets => "tickets" }
  let directory = root / "work" / name
  let paths = surface_names(root.resolve()?)?
  let relevant = [path for path in paths if path == "work" or path == f"work/{name}" or path.starts_with(f"work/{name}/")]
  return Ok({}) when relevant.is_empty() and (root / ".git").exists()
  fail "linked work directory" when (root / "work").is_symlink() ?? false
  fail "linked decision directory" when directory.is_symlink() ?? false
  var files: Map[Str] = {}
  return Ok(files) unless directory.exists()
  for entry in fs.children(directory)? {
    continue when (root / ".git").exists() and f"work/{name}/{entry.name}" not in paths and [path for path in paths if path.starts_with(f"work/{name}/{entry.name}/")].is_empty()
    fail "unexpected decision entry" unless entry.kind == "file" and entry.name.ends_with(".json")
    files = files.set(entry.name, entry.path.read_text()?)
  }
  Ok(files)
}

proc todo_ids(root: Path) -> Result[Set[Str], Error] {
  let file = root / "TODO.md"
  return Ok(set.empty()) when (root / ".git").exists() and "TODO.md" not in surface_names(root.resolve()?)?
  fail "linked work queue" when file.is_symlink() ?? false
  var ids: Set[Str] = set.empty()
  return Ok(ids) unless file.exists()
  for line in file.lines()? {
    let ticket = rx"^###\s+([A-Z]{3,4}-[1-9][0-9]*)\b".captures(line.trim())
    if !ticket.is_empty() { ids = ids.add(ticket[1]) }
  }
  Ok(ids)
}

proc one_writer(previous: Path, current: Path, files: Map[Str], enrolled: Bool) {
  return Ok(()) when files.is_empty()
  let old = todo_ids(previous)?
  let next = todo_ids(current)?
  if enrolled {
    fail "file new work in work/tickets" when ![id for id in next if id not in old].is_empty()
  }
  for raw in files.values() {
    if let ref = json.decode(raw)?.require(WorkIdentity)?.ref {
      fail f"{ref.id} has two writable records" when ref.id in next
    }
  }
  Ok()
}

## Validate a changed decision tree with the pinned usr reader.
export proc validate_changes(previous: Path, current: Path, repository: Str, revision: Str) {
  let before = record_files(previous, .Decisions)?
  let after = record_files(current, .Decisions)?
  let old_tickets = record_files(previous, .Tickets)?
  let tickets = record_files(current, .Tickets)?
  one_writer(previous, current, tickets, !old_tickets.is_empty())
  return Ok(()) when before == after and old_tickets == tickets
  for {key: name, value: prior} in old_tickets {
    let old = json.decode(prior)?.require(Map[Any])?
    let current_record = json.decode(tickets.get(name)?)?.require(Map[Any])?
    for field in ["kind", "ref", "id"] {
      fail "keep stable work identities" unless (old.get(field) ?? null) == (current_record.get(field) ?? null)
    }
  }
  for {key: name, value: prior} in before {
    let old = json.decode(prior)?.require(Blocker)?
    let current_record = json.decode(after.get(name)?)?.require(Blocker)?
    fail "decision retirement requires verified authority" unless old.id == current_record.id and old.blocked == current_record.blocked
  }
  let _ = work_gate.verified(current, revision, repository, tickets, old_tickets)?
  let reader = fp"{e"FLEET_WORK_READER_PATH"?}"
  fail "work reader digest mismatch" unless bytes.from_text(reader.read_text()?).sha256().hex() == work_reader.reader_digest
  let directory = current / "work/decisions"
  if tickets.is_empty() {
    let result = run.capture --text --timeout=30s fleet/xsh $reader -- decisions $directory --source $repository $revision
    fail "pinned work reader rejected the decision tree" unless result.status.ok
    return Ok(())
  }
  let work = current / "work/tickets"
  let options = if after.is_empty() { [] } else { ["--decisions", directory.display()] }
  let result = run.capture --text --timeout=30s fleet/xsh $reader -- snapshot-v2 --source $repository $revision $work @options
  fail "pinned work reader rejected the work tree" unless result.status.ok
  let snapshot = json.decode(result.stdout)?.require(Snapshot)?
  let blockers = [json.decode(data)?.require(Blocker)? for data in after.values()]
  for ticket in snapshot.tickets {
    for decision in blockers {
      continue unless ticket.ref in decision.blocked
      fail "typed ticket omits its owner dependency" unless decision.id in [reason.decision_id for reason in ticket.readiness.reasons]
    }
    for reason in ticket.readiness.reasons {
      fail f"invalid ticket reference or evidence: {reason.code}" when reason.code in [
        "campaign-missing", "campaign-scope", "gate-missing", "gate-scope", "dependency-missing",
        "evidence-missing", "evidence-stale", "evidence-ambiguous", "evidence-not-passing",
      ]
      fail "typed ticket decision is missing or outside its blocked scope" when reason.code in ["owner-decision-missing", "owner-decision-scope"] or (after.is_empty() and reason.code == "owner-decision")
    }
  }
  Ok(())
}
