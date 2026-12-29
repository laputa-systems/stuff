##! Inspect legacy references and validate changed work trees with usr.
use finding
use fleet.work_reader

type Decision = {id: Str, answers: List[Any]?}
type Ref = {repo: Str, id: Str}
type Blocker = {id: Str, blocked: List[Ref]}
type Reason = {code: Str, decision_id: Str?}
type Readiness = {reasons: List[Reason]}
type Ticket = {ref: Ref, readiness: Readiness}
type Snapshot = {tickets: List[Ticket]}
enum RecordKind { Decisions, Tickets }
enum WorkKind: Str { Project = "project", Campaign = "campaign", Gate = "gate", TicketRecord = "ticket", Evidence = "evidence" }
enum Resolution: Str { Accepted = "accepted", Cancelled = "cancelled" }
type WorkRecord = {kind: WorkKind, resolution: Resolution?}

enum GateIssue: Str { LinkedDecisions = "linked-decisions", UnexpectedEntry = "unexpected-entry", Duplicate = "duplicate", Invalid = "invalid", LinkedDocument = "linked-document", MissingReference = "missing-reference", MalformedReference = "malformed-reference", MissingDecision = "missing-decision", AnswerHistory = "answer-history" }

pure report(repository: Str, file: Str, issue: GateIssue, message: Str, line: Int? = null) -> finding.Finding {
  finding.Finding(repository:, rule: "owner-gate", file:, message:, severity: "info", fixable: false, kind: "violation", line:, column: null, code: f"{issue}")
}

pure waiting(line: Str) -> Bool {
  let text = line.lower()
  text.starts_with("- **blocked by:** owner:") or (
    "waiting for owner approval" in text or "awaiting owner approval" in text or
    "owner approval required" in text or "blocked on owner approval" in text or
    "waiting for owner decision" in text or "awaiting owner decision" in text
  )
}

pure references(line: Str) -> List[Str] {
  collect {
    for part in line.split("decision:")[1..] {
      let match_id = rx"^([A-Z]{3,4}-[1-9][0-9]*/[a-z0-9](?:[a-z0-9._-]*[a-z0-9_-])?)".captures(part)
      yield match_id[1] unless match_id.is_empty()
    }
  }
}

## Report candidate blockers and locally unverified decision references.
export proc check(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  var rows: List[finding.Finding] = []
  var ids: Set[Str] = set.empty()
  var answered: Set[Str] = set.empty()
  let directory = root / "work/decisions"
  if ((root / "work").is_symlink() ?? false) or (directory.is_symlink() ?? false) {
    rows += [report(repository, "work/decisions", .LinkedDecisions, "linked decision directory is unverified")]
  } else if directory.exists() {
    for entry in fs.children(directory)? {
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
        if let history = record.answers {
          if ! history.is_empty() { answered = answered.add(record.id) }
        }
      } else {
        rows += [report(repository, f"work/decisions/{entry.name}", .Invalid, "invalid decision record; resolution unverified")]
      }
    }
  }
  for name in ["TODO.md", "AGENTS.md", "docs/roadmap.md", "docs/handoff.md"] {
    let file = root / name
    if (file.parent().is_symlink() ?? false) or (file.is_symlink() ?? false) {
      rows += [report(repository, name, .LinkedDocument, "linked work document is unverified")]
      continue
    }
    continue unless file.exists()
    continue unless file.is_file()
    var number = 0
    var historical_level = 0
    for line in file.read_text()?.split("\n") {
      number += 1
      let heading = rx"^(#{1,6})\s+(.+)$".captures(line.trim())
      if ! heading.is_empty() {
        let level = heading[1].count_chars()
        if historical_level > 0 and level <= historical_level { historical_level = 0 }
        let title = heading[2].lower()
        if rx"\b(history|historical|archive|archived|completed|resolved)\b".matches(title) {
          historical_level = level
        }
      }
      continue when historical_level > 0
      let item = line.trim()
      continue when item.starts_with("- [x]") or item.starts_with("* [x]")
      let active = item.starts_with("- [ ]") or item.starts_with("* [ ]") or item.starts_with("- **Blocked by:**")
      let refs = references(line)
      if active and waiting(item) and refs.is_empty() {
        rows += [report(repository, name, .MissingReference, "active owner blocker has no structured decision reference", line: number)]
      }
      if "decision:" in item and refs.is_empty() and active {
        rows += [report(repository, name, .MalformedReference, "malformed decision reference", line: number)]
      }
      for id in refs {
        if id not in ids { rows += [report(repository, name, .MissingDecision, "decision reference not found locally; external scope unverified", line: number)] }
        if id in answered { rows += [report(repository, name, .AnswerHistory, "active reference has answer history; current status unverified", line: number)] }
      }
    }
  }
  Ok(rows)
}

proc enforceable(root: Path, rows: List[finding.Finding]) -> Result[List[finding.Finding], Error] {
  collect {
    for row in rows {
      let name = row.file ?? ""
      if name.starts_with("work/decisions") {
        yield row
      } else if name == "TODO.md" {
        if let number = row.line {
          let lines = (root / name).read_text()?.split("\n")
          yield row when lines[number - 1].trim().starts_with("- **Blocked by:** owner:")
        }
      }
    }
  }
}

proc key(root: Path, row: finding.Finding) -> Result[Str, Error] {
  let name = row.file ?? ""
  let detail = if let number = row.line { (root / name).read_text()?.split("\n")[number - 1].trim() } else { "" }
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
  fail "linked work directory" when (root / "work").is_symlink() ?? false
  fail "linked decision directory" when directory.is_symlink() ?? false
  var files: Map[Str] = {}
  return Ok(files) unless directory.exists()
  for entry in fs.children(directory)? {
    fail "unexpected decision entry" unless entry.kind == "file" and entry.name.ends_with(".json")
    files = files.set(entry.name, entry.path.read_text()?)
  }
  Ok(files)
}

## Validate a changed decision tree with the pinned usr reader.
export proc validate_changes(previous: Path, current: Path, repository: Str, revision: Str) {
  let before = record_files(previous, .Decisions)?
  let after = record_files(current, .Decisions)?
  let old_tickets = record_files(previous, .Tickets)?
  let tickets = record_files(current, .Tickets)?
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
  for {key: name, value: data} in tickets {
    let record = json.decode(data)?.require(WorkRecord)?
    if record.kind == .Evidence or record.resolution == .Accepted {
      fail "unregistered evidence or acceptance" unless name == (if record.kind == .Evidence { "replay.json" } else { "STUF-292.json" })
      work_reader.verify_replay(repository, tickets)
    }
  }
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
