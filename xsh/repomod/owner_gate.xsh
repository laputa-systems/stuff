##! Advisory checks for owner decision references in active work items.
use finding

type Decision = {id: Str, answers: List[Any]?}

pure report(repository: Str, file: Str, message: Str, line: Int? = null) -> finding.Finding {
  finding.Finding(repository:, rule: "owner-gate", file:, message:, severity: "info", fixable: false, kind: "violation", line:, column: null, code: null)
}

pure waiting(line: Str) -> Bool {
  let text = line.lower()
  (text.starts_with("- [ ]") or text.starts_with("* [ ]")) and (
    "waiting for owner approval" in text or "awaiting owner approval" in text or
    "owner approval required" in text or "blocked on owner approval" in text or
    "waiting for owner decision" in text or "awaiting owner decision" in text
  )
}

pure references(line: Str) -> List[Str] {
  var ids: List[Str] = []
  for part in line.split("decision:")[1..] {
    let match_id = rx"^([A-Za-z][A-Za-z0-9_-]*-[0-9]+/[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9_-])?)".captures(part)
    if ! match_id.is_empty() { ids += [match_id[1]] }
  }
  ids
}

## Report candidate blockers and locally unverified decision references.
export proc check(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  var rows: List[finding.Finding] = []
  var ids: List[Str] = []
  var answered: List[Str] = []
  let directory = root / "work/decisions"
  if directory.exists()? {
    for entry in fs.children(directory)? {
      continue unless entry.kind == "file" and entry.name.ends_with(".json")
      let decoded = try { json.decode(entry.path.read_text()?)?.require(Decision)? }
      if let Ok(record) = decoded {
        if record.id in ids {
          rows += [report(repository, "work/decisions", "duplicate decision record ID")]
        }
        ids += [record.id]
        if let history = record.answers {
          if ! history.is_empty() { answered += [record.id] }
        }
      } else {
        rows += [report(repository, "work/decisions", "invalid decision record; resolution unverified")]
      }
    }
  }
  for name in ["TODO.md", "AGENTS.md", "docs/roadmap.md", "docs/handoff.md"] {
    let file = root / name
    continue unless file.exists()?
    var seen: List[Str] = []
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
      let active = line.trim().starts_with("- [ ]") or line.trim().starts_with("* [ ]")
      continue unless active
      let refs = references(line)
      if waiting(line.trim()) and refs.is_empty() {
        rows += [report(repository, name, "active owner blocker has no structured decision reference", line: number)]
      }
      for id in refs {
        if id in seen { rows += [report(repository, name, "duplicate reference in active owner blockers", line: number)] }
        seen += [id]
        if id not in ids { rows += [report(repository, name, "decision reference not found locally; external scope unverified", line: number)] }
        if id in answered { rows += [report(repository, name, "active reference has answer history; current status unverified", line: number)] }
      }
    }
  }
  Ok(rows)
}
