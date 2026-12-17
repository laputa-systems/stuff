##! Workflow runner policy checks and repair plans.

use finding
use workflows

type Match = {start: Int, end: Int, text: Str, replacement: Str}

type Line = {body: Str, ending: Str}

enum Family { Macos, Ubuntu }

pure family_for(id: Str) -> Result[Family, Error] {
  match id {
    "gha-macos" => Ok(.Macos)
    "gha-ubuntu" => Ok(.Ubuntu)
    else => fail f"unknown runner rule {id}"
  }
}

pure source_lines(source: Str) -> List[Line] {
  var rows: List[Line] = []
  var start = 0
  var index = 0
  let length = source.count_chars()
  while index < length {
    let character = source[index..index + 1]
    if character in ["\r", "\n", "\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1e}", "\u{85}", "\u{2028}", "\u{2029}"] {
      let end = if character == "\r" and index + 1 < length and source[index + 1..index + 2] == "\n" {
        index + 2
      } else {
        index + 1
      }
      rows = [@rows, Line(body: source[start..index], ending: source[index..end])]
      start = end
      index = end
    } else {
      index += 1
    }
  }

  if start < length { rows = [@rows, Line(body: source[start..], ending: "")] }
  rows
}

pure is_boundary(character: Str) -> Bool {
  ! rx"^[\w.-]$".matches(character)
}

pure char_offset(text: Str, byte_offset: Int) -> Int {
  var bytes = 0
  var count = 0
  for character in text {
    break when bytes >= byte_offset
    bytes += character.byte_len()
    count += 1
  }

  count
}

pure runner_line(code: Str, pattern: Regex) -> Bool {
  return true when rx"(^|[\s{,])(runs-on|os|macos|ubuntu|runner)\s*:".matches(code)
  let item = rx"^\s*-\s+(.*?)\s*$"
  return false unless item.matches(code)
  let value = rx"""^['"]+|['"]+$""".replace(item.captures(code)[1].trim(), with: "")
  let found = pattern.find(value)
  found.len() == 1 and found[0].start == 0 and found[0].end == value.byte_len()
}

pure indent(line: Str) -> Int {
  let leading = rx"^ *".find(line)
  if leading.is_empty() { 0 } else { leading[0].text.count_chars() }
}

pure amd64(lines: List[Str], index: Int) -> Bool {
  let current = lines[index]
  var start = index
  if ! current.trim().starts_with("- ") {
    var cursor = index
    while cursor > 0 {
      cursor -= 1
      if lines[cursor].trim() != "" and indent(lines[cursor]) < indent(current) {
        start = cursor
        break
      }
    }
  }

  let floor = indent(lines[start])
  var end = start + 1
  while end < lines.len() and (lines[end].trim() == "" or indent(lines[end]) > floor) { end += 1 }
  for line in lines[start..end] {
    return true when "linux/amd64" in line.split("#")[0]
  }

  false
}

pure matches(family: Family, code: Str, x86: Bool) -> List[Match] {
  let pattern = if family == .Macos {
    rx"(macos|xcode)-(latest|[0-9]+(\.[0-9]+)?)([-.][0-9A-Za-z._]+)*"
  } else {
    rx"ubuntu-(latest|[0-9]+(\.[0-9]+)?)(-arm)?"
  }
  return [] unless runner_line(code, pattern)
  var result: List[Match] = []
  for item in pattern.find(code) {
    let start = char_offset(code, item.start)
    let end = char_offset(code, item.end)
    let before = if start == 0 { "" } else { code[start - 1..start] }
    let after = if end == code.count_chars() { "" } else { code[end..end + 1] }
    continue unless (before == "" or is_boundary(before)) and (after == "" or is_boundary(after))
    let label = item.text
    var replacement = label
    if family == .Macos {
      let accepted = label.ends_with("-intel") or label in ["xcode-27", "xcode-27-xlarge"]
      if ! accepted { replacement = if label.ends_with("-xlarge") { "xcode-27-xlarge" } else { "xcode-27" } }
    } else {
      let arm = label.ends_with("-arm")
      let accepted = label in ["ubuntu-26.04", "ubuntu-26.04-arm"] and ! (arm and x86)
      if ! accepted { replacement = if arm and ! x86 { "ubuntu-26.04-arm" } else { "ubuntu-26.04" } }
    }

    if replacement != label { result = [@result, Match(start:, end:, text: label, replacement:)] }
  }

  result
}

pure scan(id: Str, family: Family, repository: Str, relative: Str, source: Str) -> List[finding.Finding] {
  let lines = [row.body for row in source_lines(source)]
  var found: List[finding.Finding] = []
  let label = if family == .Macos { "macOS" } else { "Ubuntu" }
  let guidance = if family == .Macos {
    "use xcode-27, or xcode-27-xlarge"
  } else {
    "use ubuntu-26.04-arm, or ubuntu-26.04 for an x86-only job"
  }
  for index, line in lines {
    let code = line.split("#")[0]
    for item in matches(family, code, amd64(lines, index)) {
      let message = f"{label} runner '{item.text}' is not supported; {guidance}"
      found = [
        @found,
        finding.Finding(
          repository:,
          rule: id,
          file: relative,
          message:,
          severity: "error",
          fixable: true,
          kind: "violation",
          line: index + 1,
          column: item.start + 1,
          code: null,
        ),
      ]
    }
  }

  found
}

pure repair(family: Family, source: Str) -> Str {
  let rows = source_lines(source)
  let lines = [row.body for row in rows]
  var output = []
  for index, line in lines {
    let code = line.split("#")[0]
    let changes = matches(family, code, amd64(lines, index))
    var cursor = 0
    var parts = []
    for item in changes {
      parts = [@parts, line[cursor..item.start], item.replacement]
      cursor = item.end
    }

    output = [@output, [@parts, line[cursor..], rows[index].ending].join("")]
  }

  output.join("")
}

## Check runner labels in workflow files.
export proc check(
  id: Str,
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, error] -> Result[List[finding.Finding], Error] {
  let family = family_for(id)?
  return Ok([]) when "fork" in tags
  let files = workflows.files(root, repository, id, false)?
  var problems = files.problems
  var rows: List[finding.Finding] = []
  for relative in files.paths {
    let source = (root / relative).read_text()
    if let Ok(text) = source {
      rows = rows + scan(id, family, repository, relative, text)
    } else if let Err(problem) = source {
      problems = [
        @problems,
        finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational"),
      ]
    }
  }

  Ok(problems + rows)
}

## Plan runner replacements without modifying the checkout.
export proc plan(id: Str, root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[Map[Str, Str], Error] {
  let family = family_for(id)?
  return Ok({}) when "fork" in tags
  let files = workflows.files(root, repository, id, false)?
  fail [f"{problem.file ?? ""}: {problem.message}" for problem in files.problems].join("; ") unless files.problems.is_empty()
  var result: Map[Str, Str] = {}
  for relative in files.paths {
    let read = (root / relative).read_text()
    guard let source = read else { |problem| fail f"cannot read {relative}: {problem.message}" }
    let updated = repair(family, source)
    if updated != source { result = result.set(relative, updated) }
  }

  Ok(result)
}
