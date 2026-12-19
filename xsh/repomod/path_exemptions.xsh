##! Path-scoped exemptions for rules whose findings name repository files.
##!
##! A policy holds `[[exempt]]` entries (`repository`, `reason`, optional `paths`) and
##! `[[fleet_exempt]]` entries (`reason`, `paths`), the format of
##! `fleet/policy/platforms.toml`.

use casefold
use finding
use fleet.intent

## One exemption entry: its repository (null for a fleet-wide entry), reason and path globs.
export type Exemption = {repository: Str?, reason: Str, paths: List[Str]}

pure strings(doc: intent.Object, key: Str, label: Str, policy_path: Str) -> Result[List[Str]] {
  guard let value = intent.field(doc, key).require(List[Str]) else {
    fail f"{policy_path}: {label} must be a list of strings"
  }
  Ok(value)
}

pure exemption(entry: intent.Object, label: Str, fleet: Bool, policy_path: Str) -> Result[Exemption] {
  let allowed = if fleet { ["reason", "paths"] } else { ["repository", "reason", "paths"] }
  let unknown = [key for key in entry.keys() if key not in allowed] |> sort |> collect()
  fail f"{policy_path}: {label} has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  let reason = intent.field(entry, "reason").require(Str) ?? ""
  fail f"{policy_path}: {label} needs a non-empty reason" when reason.trim() == ""
  let name = if fleet { null } else { intent.field(entry, "repository").require(Str) ?? "" }
  if name != null {
    let parts = name.split("/")
    fail f"{policy_path}: {label}.repository must be an OWNER/REPO catalog key" when parts.len() != 2 or "" in parts
  }

  var paths = []
  if "paths" in entry {
    paths = strings(entry, "paths", f"{label}.paths", policy_path)?
    fail f"{policy_path}: {label}.paths must name at least one glob" when paths.is_empty()
    for pattern in paths {
      fail f"{policy_path}: {label}.paths entry '{pattern}' must be a relative path glob" when pattern == "" or pattern.starts_with(
        "/",
      )
    }
  } else if fleet {
    fail f"{policy_path}: {label}.paths must name at least one glob"
  }

  Ok({repository: name, reason: reason.trim(), paths})
}

pure tables(doc: intent.Object, key: Str, policy_path: Str) -> Result[List[intent.Object]] {
  return Ok([]) when key not in doc
  guard let raw = intent.field(doc, key).require(List[Any]) else {
    fail f"{policy_path}: [[{key}]] must be an array of tables"
  }
  let rows = collect {
    for item in raw {
      guard let value = item.require(intent.Object) else {
        fail f"{policy_path}: [[{key}]] must be an array of tables"
      }
      yield value
    }
  }
  Ok(rows)
}

## Read the `[[exempt]]` and `[[fleet_exempt]]` entries of a decoded policy document.
export pure from_document(doc: intent.Object, policy_path: Str) -> Result[List[Exemption], Error] {
  let loaded = collect {
    for key in ["exempt", "fleet_exempt"] {
      let entries = tables(doc, key, policy_path)?
      for index, entry in entries { yield exemption(entry, f"{key}[{index}]", key == "fleet_exempt", policy_path)? }
    }
  }
  Ok(loaded)
}

## Parse a policy file that holds only `version = 1` and exemptions.
export pure parse(source: Str, policy_path: Str) -> Result[List[Exemption], Error] {
  let doc = (codec.decode("toml", source) ?? { fail f"{policy_path}: {.message}" }).require(intent.Object)?
  fail f"{policy_path}: version must be 1" unless intent.field(doc, "version") is 1
  let unknown = [key for key in doc.keys() if key not in ["version", "exempt", "fleet_exempt"]] |> sort |> collect()
  fail f"{policy_path}: unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  from_document(doc, policy_path)
}

## Read `policy/NAME` beside the catalog. A missing file holds no exemptions.
export proc read(name: Str, policy_path: Str) [fs, env, error] -> Result[Str, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy" / name
  return Ok("version = 1\n") unless file.exists() ?? false
  file.read_text() ?? { fail f"{policy_path}: {.message}" }
}

pure glob_regex(pattern: Str) -> Str {
  let chars = [c for c in pattern]
  var expression = "(?s)^"
  var index = 0
  while index < chars.len() {
    let c = chars[index]
    if c == "*" {
      if index + 1 < chars.len() and chars[index + 1] == "*" {
        if index + 2 < chars.len() and chars[index + 2] == "/" {
          expression += "(?:.*/)?"
          index += 2
        } else {
          expression += ".*"
          index += 1
        }
      } else {
        expression += "[^/]*"
      }
    } else if c == "?" {
      expression += "[^/]"
    } else if c == "[" {
      var end = index + 1
      while end < chars.len() and chars[end] != "]" { end += 1 }
      if end == chars.len() {
        expression += "\\["
      } else {
        var group = chars[index + 1..end].join("")
        if group.starts_with("!") { group = "^" + group[1..] }
        expression += "[" + group + "]"
        index = end
      }
    } else {
      if c in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { expression += "\\" }
      expression += c
    }

    index += 1
  }

  expression + "$"
}

## Whether any glob covers the repository-relative path: `*` stays within one component and `**` spans any number.
export pure covers(patterns: List[Str], path: Str) -> Result[Bool, Error] {
  for pattern in patterns {
    return Ok(true) when regex.compile(glob_regex(pattern))?.matches(path)
  }

  Ok(false)
}


## Drop the violations an exemption covers and account for each entry: an info finding counts what
## it covered, and a warning reports a repository entry that covered nothing. Operational findings
## are never exempted.
export pure apply(
  exemptions: List[Exemption],
  rule: Str,
  policy_path: Str,
  repository: Str,
  findings: List[finding.Finding],
) -> Result[List[finding.Finding], Error] {
  let selected = [
    item
    for item in exemptions
    if item.repository == null or casefold.fold(item.repository) == casefold.fold(repository)
  ]
  var counts = [0 for _ in selected]
  let rows = collect {
    for item in findings {
      var chosen = -1
      if item.kind == "violation" and item.file != null {
        for index, exclusion in selected {
          if (exclusion.repository != null and exclusion.paths.is_empty()) or covers(exclusion.paths, item.file) {
            chosen = index
            break
          }
        }
      }

      if chosen < 0 {
        yield item
      } else {
        counts = [if index == chosen { counts[index] + 1 } else { counts[index] } for index in range(counts.len())]
      }
    }

    for index, exclusion in selected {
      let count = counts[index]
      let scope = if exclusion.repository == null {
        "under fleet-wide paths"
      } else if exclusion.paths.is_empty() {
        "in the whole repository"
      } else {
        f"under {exclusion.paths.join(", ")}"
      }
      if count > 0 {
        let noun = if count == 1 { "finding" } else { "findings" }
        let message = f"{count} {noun} exempted {scope}: {exclusion.reason}"
        yield finding.Finding(
          repository:,
          rule:,
          file: policy_path,
          message:,
          severity: "info",
          fixable: false,
          kind: "violation",
          line: null,
          column: null,
          code: null,
        )
      } else if exclusion.repository != null {
        let message = f"stale exemption {scope}: it exempts no finding; remove it ({exclusion.reason})"
        yield finding.Finding(
          repository:,
          rule:,
          file: policy_path,
          message:,
          severity: "warning",
          fixable: false,
          kind: "violation",
          line: null,
          column: null,
          code: null,
        )
      }
    }
  }
  Ok(rows)
}
