##! Advisory checks for owner decision references in active work items.
use finding

type Decision = {id: Str, answers: List[Any]?}

pure report(repository: Str, file: Str, message: Str, line: Int? = null) -> finding.Finding {
  finding.Finding(repository:, rule: "owner-gate", file:, message:, severity: "info", fixable: false, kind: "violation", line:, column: null, code: null)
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
    rows += [report(repository, "work/decisions", "linked decision directory is unverified")]
  } else if directory.exists() {
    for entry in fs.children(directory)? {
      if entry.kind != "file" or ! entry.name.ends_with(".json") {
        rows += [report(repository, "work/decisions", "unexpected decision entry")]
        continue
      }
      let decoded = try { json.decode(entry.path.read_text()?)?.require(Decision)? }
      if let Ok(record) = decoded {
        if record.id in ids {
          rows += [report(repository, "work/decisions", "duplicate decision record ID")]
        }
        ids = ids.add(record.id)
        if let history = record.answers {
          if ! history.is_empty() { answered = answered.add(record.id) }
        }
      } else {
        rows += [report(repository, "work/decisions", "invalid decision record; resolution unverified")]
      }
    }
  }
  for name in ["TODO.md", "AGENTS.md", "docs/roadmap.md", "docs/handoff.md"] {
    let file = root / name
    if (file.parent().is_symlink() ?? false) or (file.is_symlink() ?? false) {
      rows += [report(repository, name, "linked work document is unverified")]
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
        rows += [report(repository, name, "active owner blocker has no structured decision reference", line: number)]
      }
      if "decision:" in item and refs.is_empty() and active {
        rows += [report(repository, name, "malformed decision reference", line: number)]
      }
      for id in refs {
        if id not in ids { rows += [report(repository, name, "decision reference not found locally; external scope unverified", line: number)] }
        if id in answered { rows += [report(repository, name, "active reference has answer history; current status unverified", line: number)] }
      }
    }
  }
  Ok(rows)
}
