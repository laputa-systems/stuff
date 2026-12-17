##! Workflow settings and trigger policies.

use finding
use workflows

type Key = {indent: Int, name: Str, value: Str}
type Located = {value: Str?, line: Int, column: Int}
type Trigger = {index: Int, indent: Int, mapping: Bool}
type Entry = {key: Int, value: Int}
type Node = {column: Int, end_column: Int, end_line: Int, entries: List[Entry], items: List[Int], kind: Str, line: Int, style: Str, text: Str}
enum Policy { Settings, Triggers }

const group = r"""${{ github.workflow }}-${{ github.head_ref || github.run_id }}"""
const group_quoted = "\"" + group + "\""
const shell = "bash -euo pipefail {0}"

pure policy(id: Str) -> Result[Policy, Error] {
  match id {
    "gha-settings" => Ok(.Settings)
    "gha-triggers" => Ok(.Triggers)
    else => fail f"unknown workflow settings rule {id}"
  }
}

pure key(line: Str) -> Key? {
  let form = rx"^( *)([A-Za-z0-9_-]+):(?:[ \t]*(.*))?$"
  let text = rx"\s+$".replace(line, with: "")
  return null unless form.matches(text)
  let groups = form.captures(text)
  let raw = rx"\s+#.*$".replace(groups[3], with: "").trim()
  var value = raw
  if raw.count_chars() >= 2 and raw.starts_with("'") and raw.ends_with("'") {
    value = raw[1..raw.count_chars() - 1].replace("''", with: "'")
  } else if raw.starts_with("\"") and raw.ends_with("\"") {
    if let Ok(decoded) = codec.decode("json", raw) { value = decoded.require(Str) ?? raw }
  }
  Key(indent: groups[1].count_chars(), name: groups[2], value:)
}

pure spaces(line: Str) -> Int {
  let found = rx"^ *".find(line)
  if found.is_empty() { 0 } else { found[0].text.count_chars() }
}

pure padding(count: Int) -> Str { [" " for _ in range(count)].join("") }

pure block_end(lines: List[Str], start: Int, indent: Int) -> Int {
  for index in range(lines.len() - start - 1) {
    let row = start + index + 1
    let text = lines[row].trim()
    return row when text != "" and ! text.starts_with("#") and spaces(lines[row]) <= indent
    if let parsed = key(lines[row]) { return row when parsed.indent <= indent }
  }
  lines.len()
}

pure locate(lines: List[Str], path: List[Str]) -> Located {
  var start = 0
  var end = lines.len()
  var indent = 0
  var line = 1
  var column = 1
  for depth, part in path {
    var found = null
    for offset in range(end - start) {
      let index = start + offset
      if let parsed = key(lines[index]) {
        if parsed.indent == indent and parsed.name == part { found = index; break }
      }
    }
    guard let index = found else { return Located(value: null, line:, column:) }
    let parsed = key(lines[index]) ?? Key(indent: 0, name: "", value: "")
    line = index + 1
    column = indent + 1
    end = block_end(lines, index, indent)
    return Located(value: parsed.value, line:, column:) when depth == path.len() - 1
    var next = null
    for child in lines[index + 1..end] {
      if let parsed_child = key(child) {
        if parsed_child.indent > indent and (next == null or parsed_child.indent < next) { next = parsed_child.indent }
      }
    }
    guard let next_indent = next else { return Located(value: null, line:, column:) }
    start = index + 1
    indent = next_indent
  }
  Located(value: null, line:, column:)
}

pure text_lines(source: Str) -> List[Str] {
  return [] when source == ""
  let normalized = source.replace("\r\n", with: "\n").replace("\r", with: "\n")
  let pieces = normalized.split("\n")
  if normalized.ends_with("\n") { pieces[..pieces.len() - 1] } else { pieces }
}

pure setting_findings(repository: Str, relative: Str, source: Str) -> List[finding.Finding] {
  let lines = text_lines(source)
  let paths = [["concurrency", "group"], ["concurrency", "cancel-in-progress"], ["defaults", "run", "shell"]]
  let values = [group, "true", shell]
  let codes = ["G001", "G002", "G003"]
  var result: List[finding.Finding] = []
  for index, path in paths {
    let found = locate(lines, path)
    if found.value != values[index] {
      let expected = values[index]
      let message = f"{path.join(".")} must be '{expected}'"
      result = [@result, finding.Finding(repository:, rule: "gha-settings", file: relative, message:, severity: "error", fixable: true, kind: "violation", line: found.line, column: found.column, code: codes[index])]
    }
  }
  result
}

pure trigger(lines: List[Str]) -> Trigger? {
  let on = rx"""^(['"]?)on(['"]?)\s*:(?:[ \t]*(.*))?$"""
  for index, row in lines {
    let text = rx"\s+$".replace(row, with: "")
    continue unless on.matches(text)
    let groups = on.captures(text)
    continue unless groups[1] == groups[2]
    let rest = groups[3].trim().split("#")[0].trim()
    if rest != "" {
      if rest.starts_with("[") and rest.ends_with("]") {
        let events = [rx"""^['"]+|['"]+$""".replace(item.trim(), with: "") for item in rest[1..rest.count_chars() - 1].split(",")]
        if "push" in events and "pull_request" in events { return Trigger(index:, indent: 0, mapping: false) }
      }
      return null
    }
    let end = block_end(lines, index, 0)
    var push = null
    var pull = null
    for offset in range(end - index - 1) {
      let child = index + offset + 1
      if let parsed = key(lines[child]) {
        if parsed.indent > 0 and parsed.name == "push" { push = child }
        if parsed.indent > 0 and parsed.name == "pull_request" { pull = child }
      }
    }
    guard let push_index = push else { return null }
    return null when pull == null
    let parsed = key(lines[push_index]) ?? Key(indent: 0, name: "", value: "")
    if parsed.value in ["{}", "[]"] { return Trigger(index: push_index, indent: parsed.indent, mapping: true) }
    let push_end = block_end(lines, push_index, parsed.indent)
    for child in lines[push_index + 1..push_end] {
      if let entry = key(child) { return null when entry.indent > parsed.indent and entry.name == "branches" }
    }
    return Trigger(index: push_index, indent: parsed.indent, mapping: true)
  }
  null
}

proc default_branch(root: Path) [process, error] -> Str? {
  let response = try run.capture --text git -C $root symbolic-ref refs/remotes/origin/HEAD
  guard let result = response else { return null }
  return null unless result.status.ok
  let ref = result.stdout.trim()
  let prefix = "refs/remotes/origin/"
  return null unless ref.starts_with(prefix)
  let branch = ref[prefix.count_chars()..]
  if branch == "" or rx"\s".matches(branch) { null } else { branch }
}

pure first_key(lines: List[Str], start: Int, end: Int, indent: Int, name: Str, exact: Bool) -> Int? {
  for offset in range(end - start) {
    let index = start + offset
    if let found = key(lines[index]) {
      if found.name == name and (if exact { found.indent == indent } else { found.indent > indent }) { return index }
    }
  }
  null
}

pure child_indent(lines: List[Str], start: Int, end: Int, parent: Int) -> Int {
  var found = null
  for row in lines[start + 1..end] {
    if let parsed = key(row) {
      if parsed.indent > parent and (found == null or parsed.indent < found) { found = parsed.indent }
    }
  }
  found ?? parent + 2
}

pure insert(lines: List[Str], index: Int, values: List[Str]) -> List[Str] {
  [@lines[..index], @values, @lines[index..]]
}

pure top_block(lines: List[Str], block: List[Str]) -> List[Str] {
  if let jobs = first_key(lines, 0, lines.len(), 0, "jobs", true) { return insert(lines, jobs, [@block, ""]) }
  if ! lines.is_empty() and lines[-1].trim() != "" { [@lines, "", @block] } else { lines + block }
}

pure enforce_concurrency(original: List[Str]) -> List[Str] {
  var lines = original
  let existing = first_key(lines, 0, lines.len(), 0, "concurrency", true)
  guard let index = existing else { return top_block(lines, ["concurrency:", "  group: " + group_quoted, "  cancel-in-progress: true"]) }
  let parsed = key(lines[index]) ?? Key(indent: 0, name: "", value: "")
  if parsed.value != "" { lines[index] = "concurrency:" }
  var end = block_end(lines, index, 0)
  let found_group = first_key(lines, index + 1, end, 0, "group", false)
  if let row = found_group {
    let current = key(lines[row]) ?? Key(indent: 0, name: "", value: "")
    if current.value != group { lines[row] = padding(current.indent) + "group: " + group_quoted }
  } else {
    lines = insert(lines, end, [padding(child_indent(lines, index, end, 0)) + "group: " + group_quoted])
  }
  end = block_end(lines, index, 0)
  let cancel = first_key(lines, index + 1, end, 0, "cancel-in-progress", false)
  if let row = cancel {
    let current = key(lines[row]) ?? Key(indent: 0, name: "", value: "")
    if current.value != "true" { lines[row] = padding(current.indent) + "cancel-in-progress: true" }
  } else {
    lines = insert(lines, end, [padding(child_indent(lines, index, end, 0)) + "cancel-in-progress: true"])
  }
  lines
}

pure expand_mapping(nodes: List[Node], index: Int, source: Str, indent: Int) -> Result[List[Str], Error] {
  let node = nodes[index]
  fail "cannot preserve inline workflow mapping" unless node.kind == "mapping" and node.line == 1 and node.end_line == 1
  var rows = []
  for entry in node.entries {
    let name = nodes[entry.key]
    let value = nodes[entry.value]
    fail "cannot preserve inline workflow mapping" unless name.kind == "scalar" and name.line == 1 and value.line == 1 and value.end_line == 1
    let label = source[name.column - 1..name.end_column - 1]
    if value.kind == "mapping" and ! value.entries.is_empty() {
      rows = [@rows, padding(indent) + label + ":"]
      rows = rows + expand_mapping(nodes, entry.value, source, indent + 2)?
    } else {
      let scalar = source[value.column - 1..value.end_column - 1]
      rows = [@rows, padding(indent) + label + ": " + scalar]
    }
  }
  Ok(rows)
}

pure expand_inline(lines: List[Str], index: Int) -> Result[List[Str], Error] {
  let row = lines[index]
  let parsed = key(row) ?? Key(indent: 0, name: "", value: "")
  return Ok(lines) unless parsed.value.starts_with("{")
  let text = row[parsed.indent..]
  fail "cannot preserve inline workflow mapping with anchors, aliases, or tags" when rx"(^|[\s\[\{,:])([&*][A-Za-z0-9_-]+|!)".matches(text)
  let documents = yaml.compose(text)?
  fail "cannot preserve inline workflow mapping" when documents.len() != 1 or documents[0].is_empty()
  let nodes: List[Node] = documents[0]
  fail "cannot preserve inline workflow mapping" unless nodes[0].entries.len() == 1
  let value = nodes[0].entries[0].value
  let node = nodes[value]
  let suffix = text[node.end_column - 1..]
  let children = expand_mapping(nodes, value, text, parsed.indent + 2)?
  let block = [padding(parsed.indent) + parsed.name + ":" + suffix, @children]
  Ok([@lines[..index], @block, @lines[index + 1..]])
}

pure enforce_defaults(original: List[Str]) -> Result[List[Str], Error] {
  var lines = original
  let existing = first_key(lines, 0, lines.len(), 0, "defaults", true)
  guard let index = existing else { return Ok(top_block(lines, ["defaults:", "  run:", "    shell: " + shell])) }
  lines = expand_inline(lines, index)?
  let parsed = key(lines[index]) ?? Key(indent: 0, name: "", value: "")
  if parsed.value != "" { lines[index] = "defaults:" }
  let end = block_end(lines, index, 0)
  let first = child_indent(lines, index, end, 0)
  let existing_run = first_key(lines, index + 1, end, 0, "run", false)
  guard let run_index = existing_run else { return Ok(insert(lines, end, [padding(first) + "run:", padding(first + 2) + "shell: " + shell])) }
  lines = expand_inline(lines, run_index)?
  let current = key(lines[run_index]) ?? Key(indent: first, name: "", value: "")
  if current.value != "" { lines[run_index] = padding(current.indent) + "run:" }
  let run_end = block_end(lines, run_index, first)
  let existing_shell = first_key(lines, run_index + 1, run_end, first, "shell", false)
  if let row = existing_shell {
    let current_shell = key(lines[row]) ?? Key(indent: first + 2, name: "", value: "")
    if current_shell.value != shell { lines[row] = padding(current_shell.indent) + "shell: " + shell }
  } else {
    lines = insert(lines, run_end, [padding(child_indent(lines, run_index, run_end, first)) + "shell: " + shell])
  }
  Ok(lines)
}

pure scope_trigger(lines: List[Str], branch: Str) -> List[Str] {
  guard let target = trigger(lines) else { return lines }
  return lines unless target.mapping
  let end = block_end(lines, target.index, target.indent)
  let child = child_indent(lines, target.index, end, target.indent)
  var updated = lines
  updated[target.index] = padding(target.indent) + "push:"
  insert(updated, target.index + 1, [padding(child) + f"branches: [{branch}]"])
}

pure render(lines: List[Str], source: Str, force_newline: Bool) -> Str {
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  let body = lines.join(newline)
  if force_newline or source.ends_with("\n") or source.ends_with("\r") { body + newline } else { body }
}

## Check workflow settings or push triggers.
export proc check(id: Str, root: Path, repository: Str, tags: List[Str]) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let selected = policy(id)?
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var problems = files.problems
  var rows: List[finding.Finding] = []
  let branch = if selected == .Triggers { default_branch(root) } else { null }
  for relative in files.paths {
    let read = (root / relative).read_text()
    guard let source = read else { |problem|
      problems = [@problems, finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational")]
      continue
    }
    if selected == .Settings {
      rows = rows + setting_findings(repository, relative, source)
    } else if let target = trigger(text_lines(source)) {
      let message = if ! target.mapping {
        "on.push shares unfiltered runs with on.pull_request; convert on to a mapping with push scoped to the default branch"
      } else if branch == null {
        "on.push has no branch filter while on.pull_request is present; limit push to the default branch"
      } else {
        f"on.push must limit branches to [{branch}] while on.pull_request is present"
      }
      rows = [@rows, finding.Finding(repository:, rule: id, file: relative, message:, severity: "error", fixable: target.mapping and branch != null, kind: "violation", line: target.index + 1, column: target.indent + 1, code: null)]
    }
  }
  Ok(problems + rows)
}

## Plan workflow setting repairs without modifying files.
export proc plan(id: Str, root: Path, repository: Str, tags: List[Str]) [fs, process, error] -> Result[Map[Str, Str], Error] {
  let selected = policy(id)?
  let files = workflows.files(root, repository, id, "fork" in tags)?
  fail [f"{problem.file ?? ""}: {problem.message}" for problem in files.problems].join("; ") unless files.problems.is_empty()
  let branch = if selected == .Triggers { default_branch(root) } else { null }
  return Ok({}) when selected == .Triggers and branch == null
  var result: Map[Str, Str] = {}
  for relative in files.paths {
    let read = (root / relative).read_text()
    guard let source = read else { |problem| fail f"cannot read {relative}: {problem.message}" }
    let lines = text_lines(source)
    let updated = if selected == .Settings {
      let repaired = enforce_defaults(enforce_concurrency(lines))?
      let rendered = render(repaired, source, false)
      if rendered != source and ! rendered.ends_with("\n") and ! rendered.ends_with("\r") {
        rendered + (if "\r\n" in source { "\r\n" } else { "\n" })
      } else { rendered }
    } else {
      let repaired = scope_trigger(lines, branch ?? "")
      if repaired == lines { source } else { render(repaired, source, false) }
    }
    if updated != source { result = result.set(relative, updated) }
  }
  Ok(result)
}
