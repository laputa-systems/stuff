##! Find possible owner gates without emitting source text.

## A lexical hint that requires independent review.
export enum Kind { OwnerCandidate, HoldCandidate, DecisionCandidate }
type Candidate = {path: Str, line: Int, kind: Kind}
type Receipt = {revision: Str, surface: Str, complete: Bool, candidates: List[Candidate]}

pure category(text: Str) -> Kind {
  let lower = text.lower()
  if "owner" in lower or "approv" in lower or "authoriz" in lower or "permission" in lower or "joshua" in lower {
    .OwnerCandidate
  } else if "pause" in lower or "hold" in lower or "block" in lower or "defer" in lower {
    .HoldCandidate
  } else {
    .DecisionCandidate
  }
}

pure candidate(text: Str) -> Bool {
  let lower = text.lower()
  "owner" in lower or "approv" in lower or "authoriz" in lower or "permission" in lower or
    "decision" in lower or "decide" in lower or "choice" in lower or "pause" in lower or
    "hold" in lower or "consent" in lower or "sign off" in lower or "sign-off" in lower or
    "signoff" in lower or "sign_off" in lower or "await" in lower or "pending" in lower or "block" in lower or
    "defer" in lower or "confirm" in lower or "review" in lower or "joshua" in lower or
    "go-ahead" in lower or "go ahead" in lower or "green light" in lower
}

## Scan an already sanitized text export without emitting its contents.
export proc sanitized(file: Path, revision: Str) [fs, error] -> Result[Receipt, Error] {
  var line = 0
  let candidates: List[Candidate] = collect {
    for text in file.lines()? {
      line += 1
      yield Candidate(file.display(), line, category(text)) when candidate(text)
    }
  }
  Ok(Receipt(revision:, surface: "sanitized-export", complete: false, candidates:))
}

proc scan_paths(root: Path, commit: Str, paths: List[Str]) -> Result[List[Candidate], Error] {
  let pattern = "owner|approv|authoriz|permission|decision|decide|choice|pause|hold|consent|sign.?off|await|pending|block|defer|confirm|review|joshua|go[ -]ahead|green light"
  let sensitive = "password|passwd|secret|credential|api[_-]?key|access[_-]?token|bearer|private[_ -]?key"
  let literals = [f":(literal){name}" for name in paths]
  let result = try run.capture --text git -C $root grep -z -I -n -i -E -e $pattern --and --not -e $sensitive $commit -- \
    @literals \
    ":(exclude,glob)**/.env*" ":(exclude,glob)**/*secret*" ":(exclude,glob)**/*credential*" \
    ":(exclude,glob)**/*private*key*" ":(exclude,glob)**/*settings*" ":(exclude,glob)**/*.pem" \
    ":(exclude,glob)**/*.key" ":(exclude,glob)**/*.p12" ":(exclude,glob)**/*.pfx" \
    ":(exclude,glob)**/Cargo.lock" ":(exclude,glob)**/package-lock.json" \
    ":(exclude,glob)**/pnpm-lock.yaml" ":(exclude,glob)**/yarn.lock"
  guard let found = result else {
    fail "cannot scan a tracked file" when paths.len() <= 1
    let middle = paths.len() / 2
    return Ok(scan_paths(root, commit, paths[0..middle])? + scan_paths(root, commit, paths[middle..])?)
  }
  let status = found.status.exit_code()?
  fail "git grep failed" unless status == 0 or status == 1
  let candidates: List[Candidate] = collect {
    for row in found.stdout.split("\n") {
      if row != "" {
        let parts = row.split("\0", maxsplit: 2)
        fail "unexpected git grep output" unless parts.len() == 3
        let prefix = commit + ":"
        fail "unexpected git grep revision" unless parts[0].starts_with(prefix)
        let name = parts[0][prefix.count_chars()..]
        let number = parts[1] as Int
        yield Candidate(name, number, category(parts[2]))
      }
    }
  }
  Ok(candidates)
}

## Scan a pinned Git revision; candidate kinds are hints, not adjudications.
export proc tracked(root: Path, revision: Str) [process, error] -> Result[Receipt, Error] {
  let resolved = run.capture --text git -C $root rev-parse --verify --end-of-options (revision + "^{commit}")
  fail "revision unavailable" unless resolved.status.ok
  let commit = resolved.stdout.trim()
  let listing = run.capture --text git -C $root ls-tree -r -z --name-only $commit
  fail "cannot enumerate tracked files" unless listing.status.ok
  let paths = [name for name in listing.stdout.split("\0") if name != ""]
  var offset = 0
  let candidates: List[Candidate] = collect {
    while offset < paths.len() {
      let end = if offset + 256 < paths.len() { offset + 256 } else { paths.len() }
      let batch = paths[offset..end]
      for name in batch {
        fail "tracked filename contains a newline" when "\n" in name
      }
      yield @scan_paths(root, commit, batch)?
      offset = end
    }
  }
  Ok(Receipt(revision: commit, surface: "tracked-text-excluding-sensitive-paths", complete: false, candidates:))
}
