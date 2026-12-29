##! Find possible owner gates without emitting source text.

## A lexical hint that requires independent review.
export enum Kind { OwnerCandidate, HoldCandidate, DecisionCandidate }
type Candidate = {path: Str, line: Int, kind: Kind}
type Receipt = {revision: Str, surface: Str, complete: Bool, candidates: List[Candidate]}

pure category(text: Str) -> Kind {
  let lower = text.lower()
  if "owner" in lower or "approval" in lower or "authorize" in lower or "permission" in lower {
    .OwnerCandidate
  } else if "pause" in lower or "hold" in lower {
    .HoldCandidate
  } else {
    .DecisionCandidate
  }
}

pure candidate(text: Str) -> Bool {
  let lower = text.lower()
  "owner" in lower or "approv" in lower or "authoriz" in lower or "permission" in lower or
    "decision" in lower or "decide" in lower or "choice" in lower or "pause" in lower or
    "hold" in lower or "consent" in lower or "sign off" in lower or "sign-off" in lower
}

## Scan an already sanitized text export without emitting its contents.
export proc sanitized(file: Path, revision: Str) [fs, error] -> Result[Receipt, Error] {
  var candidates: List[Candidate] = []
  var line = 0
  for text in file.lines()? {
    line += 1
    candidates += [Candidate(path: file.display(), line: line, kind: category(text))] when candidate(text)
  }
  Ok(Receipt(revision: revision, surface: "sanitized-export", complete: false, candidates: candidates))
}

## Scan a pinned Git revision; candidate kinds are hints, not adjudications.
export proc tracked(root: Path, revision: Str) [process, error] -> Result[Receipt, Error] {
  let resolved = run.capture --text git -C $root rev-parse --verify (revision + "^{commit}")
  fail "revision unavailable" unless resolved.status.ok
  let commit = resolved.stdout.trim()
  let pattern = "owner|approv|authoriz|permission|decision|decide|choice|paused|pause|hold|consent|sign.off"
  let sensitive = "password|passwd|secret|credential|api[_-]?key|access[_-]?token|bearer|private[_ -]?key"
  let found = run.capture --text git -C $root grep -I -n -i -E -e $pattern --and --not -e $sensitive $commit -- \
    ":(exclude,glob)**/.env*" ":(exclude,glob)**/*secret*" ":(exclude,glob)**/*credential*" \
    ":(exclude,glob)**/*private*key*" ":(exclude,glob)**/*settings*" ":(exclude,glob)**/*.pem" \
    ":(exclude,glob)**/*.key" ":(exclude,glob)**/*.p12" ":(exclude,glob)**/*.pfx" \
    ":(exclude,glob)**/Cargo.lock" ":(exclude,glob)**/package-lock.json" \
    ":(exclude,glob)**/pnpm-lock.yaml" ":(exclude,glob)**/yarn.lock"
  let status = found.status.exit_code()?
  fail "git grep failed" unless status == 0 or status == 1
  var candidates: List[Candidate] = []
  for row in found.stdout.split("\n") {
    if row != "" {
      let parts = row.split(":", maxsplit: 3)
      fail "unexpected git grep output" unless parts.len() == 4
      let number = parts[2].parse_int()?
      candidates += [Candidate(path: parts[1], line: number, kind: category(parts[3]))]
    }
  }
  Ok(Receipt(revision: commit, surface: "tracked-text-excluding-sensitive-paths", complete: false, candidates: candidates))
}
