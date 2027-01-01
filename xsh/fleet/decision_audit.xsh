##! Find possible owner gates without emitting source text.

const pattern = "owner|approv|authoriz|permission|decision|decide|choice|pause|hold|consent|sign.?off|await|pending|block|defer|confirm|review|joshua|go[ -]ahead|green light|manual intervention|provision|needs you|requires action|to[ -]?do|fixme|handoff|milestone|acceptance criteria"

## Route engineering review without changing the decision or its authority.
export enum Review: Str {
  Reference = "reference-conformance",
  Compatibility = "preserve-contract",
  Optional = "decline-optional-cost",
  Independent = "independent-review",
}

## Each classification covers only the reviewed version of a question.
export type Classification = {repo: Str, fingerprint: Str, review: Review}

## No inferred classes from keywords, recommendation text or an earlier revision.
export pure route(classes: Map[Str, Classification], repo: Str, id: Str, fingerprint: Str) -> Review? {
  guard let item = classes.get(id) else { return null }
  if item.repo == repo and item.fingerprint == fingerprint { item.review } else { null }
}

## A lexical hint that requires independent review.
export enum Kind: Str { OwnerCandidate = "owner-candidate", HoldCandidate = "hold-candidate", DecisionCandidate = "decision-candidate", WorkCandidate = "work-candidate" }
type Candidate = {path: Str, line: Int, kind: Kind}
type Receipt = {revision: Str, surface: Str, complete: Bool, candidates: List[Candidate]}

pure category(text: Str) -> Kind {
  let lower = text.lower()
  if "owner" in lower or "approv" in lower or "authoriz" in lower or "permission" in lower or "joshua" in lower {
    .OwnerCandidate
  } else if "pause" in lower or "hold" in lower or "block" in lower or "defer" in lower {
    .HoldCandidate
  } else if rx"to[ -]?do|fixme|handoff|milestone|acceptance criteria".matches(lower) {
    .WorkCandidate
  } else {
    .DecisionCandidate
  }
}

## Scan an already sanitized text export without emitting its contents.
export proc sanitized(file: Path, revision: Str) [fs, error] -> Result[Receipt, Error] {
  let matcher = regex.compile(pattern)?
  var line = 0
  let candidates: List[Candidate] = collect {
    for text in file.lines()? {
      line += 1
      yield Candidate(file.display(), line, category(text)) when matcher.matches(text.lower())
    }
  }
  Ok(Receipt(revision:, surface: "sanitized-export", complete: false, candidates:))
}

proc scan_paths(root: Path, commit: Str, paths: List[Str], output: Path) -> Result[List[Candidate], Error] {
  let sensitive = "password|passwd|secret|credential|api[_-]?key|access[_-]?token|bearer|private[_ -]?key"
  let literals = [f":(literal){name}" for name in paths]
  let found = run.capture --bytes GIT_NO_LAZY_FETCH=1 git --no-replace-objects -C $root grep -z -I -n -i -E -e $pattern --and --not -e $sensitive $commit -- \
    @literals \
    ":(exclude,glob)**/.env*" ":(exclude,glob)**/*secret*" ":(exclude,glob)**/*credential*" \
    ":(exclude,glob)**/*private*key*" ":(exclude,glob)**/*settings*" ":(exclude,glob)**/*.pem" \
    ":(exclude,glob)**/*.key" ":(exclude,glob)**/*.p12" ":(exclude,glob)**/*.pfx" \
    ":(exclude,glob)**/Cargo.lock" ":(exclude,glob)**/package-lock.json" \
    ":(exclude,glob)**/pnpm-lock.yaml" ":(exclude,glob)**/yarn.lock" > $output
  let status = found.status.exit_code()?
  fail "git grep failed" unless status == 0 or status == 1
  let candidates: List[Candidate] = collect {
    for row in output.read_bytes()?.decode_lossy().split("\n") {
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
export proc tracked(root: Path, revision: Str) [fs, process, error] -> Result[Receipt, Error] {
  let resolved = run.capture --text GIT_NO_LAZY_FETCH=1 git --no-replace-objects -C $root rev-parse --verify --end-of-options (revision + "^{commit}")
  fail "revision unavailable" unless resolved.status.ok
  let commit = resolved.stdout.trim()
  with scratch = fs.tempdir()? {
    let output = scratch.host_path()? / "matches"
    run GIT_NO_LAZY_FETCH=1 git --no-replace-objects -C $root ls-tree -r -z --name-only $commit > $output
    let listing = output.read_text()?
    fail "tracked filename contains a newline" when "\n" in listing
    let names = listing.split("\0")
    let large = names.len() > 16385
    let inputs = if large {
      run GIT_NO_LAZY_FETCH=1 git --no-replace-objects -C $root ls-tree -z --name-only $commit > $output
      output.read_text()?.split("\0")
    } else { names }
    let paths = [name for name in inputs if name != ""]
    let width = if large { 1 } else { 256 }
    var offset = 0
    let candidates: List[Candidate] = collect {
      while offset < paths.len() {
        let end = if offset + width < paths.len() { offset + width } else { paths.len() }
        yield @scan_paths(root, commit, paths[offset..end], output)?
        offset = end
      }
    }
    return Ok(Receipt(revision: commit, surface: "tracked-text-excluding-sensitive-paths", complete: false, candidates:))
  }
}

## Encode one receipt without exceeding the runtime JSON event limit on large trees.
export pure encode(receipt: Receipt, repo: Str? = null) -> Result[Str, Error] {
  let header: Map[Str, Any] = {revision: receipt.revision, surface: receipt.surface, complete: receipt.complete}
  let fields = if let name = repo { header.set("repo", name).set("status", "scanned") } else { header }
  let prefix = json.encode(fields)?
  let rows = receipt.candidates
  let chunks: List[Str] = collect {
    var start = 0
    while start < rows.len() {
      let end = if start + 16384 < rows.len() { start + 16384 } else { rows.len() }
      let encoded = json.encode(rows[start..end])?
      yield encoded[1..encoded.count_chars() - 1]
      start = end
    }
  }
  Ok(prefix[..prefix.count_chars() - 1] + ",\"candidates\":[" + chunks.join(",") + "]}")
}
