##! Report banned Rust ordered collections in tracked source files.

use finding
use workspace

const rule_id = "rust-collections"
const word = rx"(?u)^\w$"
const banned = rx"(?u)\b(BTreeMap|BTreeSet)\b"
const skipped = [".git", ".work", "node_modules", "target", "third_party", "vendor"]

pure quoted_end(chars: List[Str], start: Int) -> Int {
  var at = start + 1
  while at < chars.len() {
    if chars[at] == "\\" { at += 2 } else if chars[at] == "\"" { return at + 1 } else { at += 1 }
  }

  chars.len()
}

pure raw_end(chars: List[Str], start: Int) -> Int? {
  return null when start > 0 and word.matches(chars[start - 1])
  var at = start
  if chars[at] == "b" {
    return null when at + 1 >= chars.len() or chars[at + 1] != "r"
    at += 2
  } else if chars[at] == "r" {
    at += 1
  } else {
    return null
  }

  var hashes = 0
  while at < chars.len() and chars[at] == "#" {
    hashes += 1
    at += 1
  }

  return null when at >= chars.len() or chars[at] != "\""
  at += 1
  while at < chars.len() {
    if chars[at] == "\"" {
      var count = 0
      while count < hashes and at + 1 + count < chars.len() and chars[at + 1 + count] == "#" { count += 1 }
      return at + 1 + count when count == hashes
    }

    at += 1
  }

  chars.len()
}

pure character_end(chars: List[Str], start: Int) -> Int? {
  return null when start + 1 >= chars.len()
  if chars[start + 1] == "\\" {
    var at = start + 2
    while at < chars.len() and at < start + 14 {
      return at + 1 when chars[at] == "'"
      at += 1
    }

    return null
  }

  if start + 2 < chars.len() and chars[start + 2] == "'" { start + 3 } else { null }
}

## Mask Rust comments and literals while preserving line and character positions.
export pure mask(source: Str) -> Str {
  let chars = [character for character in source]
  var at = 0
  let pieces = collect {
    while at < chars.len() {
      var end = null
      if chars[at] == "/" and at + 1 < chars.len() and chars[at + 1] == "/" {
        var cursor = at + 2
        while cursor < chars.len() and chars[cursor] != "\n" { cursor += 1 }
        end = cursor
      } else if chars[at] == "/" and at + 1 < chars.len() and chars[at + 1] == "*" {
        var cursor = at + 2
        var depth = 1
        while cursor < chars.len() and depth > 0 {
          if cursor + 1 < chars.len() and chars[cursor] == "/" and chars[cursor + 1] == "*" {
            depth += 1
            cursor += 2
          } else if cursor + 1 < chars.len() and chars[cursor] == "*" and chars[cursor + 1] == "/" {
            depth -= 1
            cursor += 2
          } else {
            cursor += 1
          }
        }

        end = cursor
      } else if chars[at] == "\"" {
        end = quoted_end(chars, at)
      } else if chars[at] in ["b", "r"] {
        end = raw_end(chars, at)
      } else if chars[at] == "'" {
        end = character_end(chars, at)
      }

      if end != null {
        while at < end and at < chars.len() {
          yield if chars[at] == "\n" { "\n" } else { " " }
          at += 1
        }
      } else {
        yield chars[at]
        at += 1
      }
    }
  }
  pieces.join("")
}

proc read_source(root: Path, directory: FsRoot, relative: Str) -> Result[Str] {
  var current = root
  for part in relative.split("/") {
    current = fp"{current}/{part}"
    fail "symbolic links are not followed" when current.is_symlink() ?? false
  }

  directory.read_text(fp"{relative}".require()?)
}

pure collection_findings(source: Str, repository: Str, relative: Str) -> Result[List[finding.Finding]] {
  return Ok([]) unless "BTreeMap" in source or "BTreeSet" in source
  let masked = mask(source)
  let rows = collect {
    for found in banned.find(masked) {
      let before = bytes.from_text(masked)[..found.start] as Str
      let lines = before.split("\n")
      let line = lines.len()
      let column = lines[line - 1].count_chars() + 1
      let category = if found.text == "BTreeMap" { "maps" } else { "sets" }
      let message = f"std::collections::{found.text} is banned: use rustc-hash 2.x for small integer-heavy {category}, rapidhash::fast for general-purpose performance, or foldhash::fast with hashbrown"
      yield finding.Finding(
        repository:,
        rule: rule_id,
        file: relative,
        message:,
        severity: "error",
        fixable: false,
        kind: "violation",
        line:,
        column:,
        code: null,
      )
    }
  }
  Ok(rows)
}

## Inspect tracked Rust files, excluding forks and Cargo workspace exclusions.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let result = run.capture --text --timeout=60s GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -C $root ls-files -z -- \
    ":(glob)**/*.rs"
  if ! result.status.ok {
    let detail = result.stderr.trim()
    return Ok([finding.finding(repository, rule_id, null, f"cannot list Rust sources: {detail}", "operational")])
  }

  let directory = fs.open_root(root)?
  defer { directory.close() }
  let excluded = workspace.workspace_excluded(root)
  let rows = collect {
    for relative in result.stdout.split("\0") {
      continue when relative == "" or workspace.excluded(excluded, relative)
      continue when ! [part for part in relative.split("/") if part.lower() in skipped].is_empty()
      let source = read_source(root, directory, relative)
      if let Ok(text) = source {
        yield @collection_findings(text, repository, relative)?
      } else if let Err(problem) = source {
        yield finding.finding(
          repository,
          rule_id,
          relative,
          f"cannot read Rust source: {problem.message}",
          "operational",
        )
      }
    }
  }
  Ok(rows)
}
