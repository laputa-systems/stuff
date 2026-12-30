##! Workflow settings and trigger policies.

use ci_paths
use finding
use workflows

type Key = {indent: Int, name: Str, value: Str}

type Located = {value: Str?, line: Int, column: Int}

type Trigger = {index: Int, indent: Int, mapping: Bool}

type Entry = {key: Int, value: Int}

type Node = {
  column: Int,
  end_column: Int,
  end_line: Int,
  entries: List[Entry],
  items: List[Int],
  kind: Str,
  line: Int,
  style: Str,
  text: Str,
  anchor: Str?,
  tag: Str?,
  target: Int?,
}

type Inline = {defaults: Int, run_node: Int?, shell: Int?}

type Prefix = {text: Str, start: Int}

enum Policy { Settings, Triggers }

# Pushes to a branch share a group and are not cancelled while they run, so GitHub keeps one running
# and the newest waiting. A pull request's newer commit cancels the older one's run.
const group = r"""${{ github.workflow }}-${{ github.head_ref || (github.event_name == 'push' && github.ref) || github.run_id }}"""
const group_quoted = "\"" + group + "\""
const cancel = r"""${{ github.event_name == 'pull_request' }}"""
# Runs every push in full. Workflows with few pushes may keep it.
const separate_group = r"""${{ github.workflow }}-${{ github.head_ref || github.run_id }}"""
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
    for step in range(end - start) {
      let index = start + step
      if let parsed = key(lines[index]) {
        if parsed.indent == indent and parsed.name == part {
          found = index
          break
        }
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

pure member(nodes: List[Node], parent: Int, name: Str) -> Int? {
  return null unless nodes[parent].kind == "mapping"
  for entry in nodes[parent].entries {
    return entry.value when nodes[entry.key].text == name
  }

  null
}

pure resolved(nodes: List[Node], index: Int) -> Int {
  nodes[index].target ?? index
}

pure inline_nodes(nodes: List[Node]) -> Inline? {
  return null when nodes.is_empty()
  guard let defaults = member(nodes, 0, "defaults") else { return null }
  let definition = resolved(nodes, defaults)
  return null unless nodes[definition].kind == "mapping"
  let run_node = member(nodes, definition, "run")
  if nodes[definition].style != "flow" {
    guard let found = run_node else { return null }
    let value = resolved(nodes, found)
    return null unless nodes[value].kind == "mapping" and nodes[value].style == "flow"
  }

  let shell_node = if run_node != null { member(nodes, resolved(nodes, run_node), "shell") } else { null }
  Inline(defaults:, run_node:, shell: shell_node)
}

pure composed(source: Str) -> List[Node] {
  let documents = yaml.source(source) ?? []
  if documents.len() == 1 { documents[0] } else { [] }
}

pure offset(source: Str, line: Int, column: Int) -> Int {
  let lines = source.split("\n")
  var result = 0
  for index in range(line - 1) { result += lines[index].count_chars() + 1 }
  result + column - 1
}

pure references(nodes: List[Node], index: Int) -> Int {
  var count = 0
  for node in nodes {
    if node.target == index { count += 1 }
  }

  count
}

pure insertion(source: Str, nodes: List[Node], index: Int, text: Str) -> Result[Str, Error] {
  let mapping = nodes[index]
  fail "cannot safely modify a shared YAML mapping" when references(nodes, index) > 0
  let pos = offset(source, mapping.end_line, mapping.end_column) - 1
  fail "invalid inline mapping span" unless source[pos..pos + 1] == "}"
  return Ok(source[..pos] + text + source[pos..]) when mapping.entries.is_empty()
  let last = nodes[mapping.entries[-1].value]
  let end = offset(source, last.end_line, last.end_column)
  fail "cannot locate inline mapping entry" when end > pos or nodes[mapping.entries[-1].value].kind == "alias"
  Ok(source[..end] + ", " + text + source[end..])
}

pure nested_anchor_free(source: Str, nodes: List[Node], index: Int) -> Result[Unit, Error] {
  let node = nodes[index]
  let start = offset(source, node.line, node.column)
  let end = offset(source, node.end_line, node.end_column)
  for child_index, child in nodes {
    continue when child_index == index or child.anchor == null
    let position = offset(source, child.line, child.column)
    fail "cannot detach a YAML mapping with nested anchors" when position >= start and position < end
  }

  Ok(())
}

pure property_prefix(source: Str, nodes: List[Node], index: Int) -> Result[Prefix, Error] {
  let node = nodes[index]
  for parent in nodes {
    for entry in parent.entries {
      if entry.value == index {
        let key_node = nodes[entry.key]
        let start = offset(source, key_node.end_line, key_node.end_column)
        let end = offset(source, node.line, node.column)
        fail "cannot locate YAML node properties" when start > end
        let prefix = source[start..end]
        fail "cannot locate YAML mapping separator" unless prefix.starts_with(":")
        return Ok(Prefix(prefix[1..], start + 1))
      }
    }
  }

  fail "cannot locate YAML node owner"
}

pure prepare_run(source: Str, nodes: List[Node], occurrence: Int) -> Result[Str, Error] {
  let item = nodes[occurrence]
  let definition = resolved(nodes, occurrence)
  nested_anchor_free(source, nodes, definition)
  let original = nodes[definition]
  let start = offset(source, original.line, original.column)
  let end = offset(source, original.end_line, original.end_column)
  let properties = property_prefix(source, nodes, definition)?
  let prefix = properties.text
  let anchor = original.anchor ?? ""
  let marker = "&" + anchor
  let original_text = source[start..end]
  let clean = if anchor == "" { prefix.trim() } else { prefix.replace(marker, with: "").trim() }
  let anchor_position = if anchor == "" { null } else { original_text.find(marker) }
  let body = if anchor_position == null {
    original_text
  } else {
    original_text[..anchor_position] + original_text[anchor_position + marker.count_chars()..]
  }
  let copy = (if clean == "" { "" } else { clean + " " }) + body.trim()
  if item.kind == "alias" {
    let alias_start = offset(source, item.line, item.column)
    let alias_end = offset(source, item.end_line, item.end_column)
    return Ok(source[..alias_start] + copy + source[alias_end..])
  }

  return Ok(source) when references(nodes, definition) == 0
  fail "cannot locate YAML anchor" when anchor == ""
  let prefix_marker = prefix.find(marker)
  let body_marker = original_text.find(marker)
  fail "cannot locate YAML anchor" when prefix_marker == null and body_marker == null
  let marker_start = if prefix_marker != null { properties.start + prefix_marker } else { start + (body_marker ?? 0) }
  var alias = null
  for index, node in nodes {
    if node.kind == "alias" and node.target == definition {
      alias = index
      break
    }
  }

  guard let alias_index = alias else { fail "cannot locate shared YAML alias" }
  let target = nodes[alias_index]
  let alias_start = offset(source, target.line, target.column)
  let alias_end = offset(source, target.end_line, target.end_column)
  fail "cannot move YAML anchor before its declaration" when alias_start < end
  let moved = (if prefix.trim() == "" { "" } else { prefix.trim() + " " }) + original_text
  Ok(source[..marker_start] + source[marker_start + marker.count_chars()..alias_start] + moved + source[alias_end..])
}

pure inline_repair(source: Str, nodes: List[Node], found: Inline) -> Result[Str, Error] {
  let quoted = codec.encode("json", shell)?
  if let existing = found.shell {
    let value = nodes[resolved(nodes, existing)]
    return Ok(source) when value.kind == "scalar" and value.text == shell
  }

  let defaults = resolved(nodes, found.defaults)
  if nodes[found.defaults].kind == "alias" or references(nodes, defaults) > 0 {
    let prepared = prepare_run(source, nodes, found.defaults)?
    let refreshed = composed(prepared)
    guard let next = inline_nodes(refreshed) else { fail "cannot reparse detached YAML defaults" }
    return inline_repair(prepared, refreshed, next)
  }

  guard let occurrence = found.run_node else {
    return insertion(source, nodes, found.defaults, "run: {shell: " + quoted + "}")
  }
  let run_node = resolved(nodes, occurrence)
  fail "cannot safely replace non-mapping inline run" unless nodes[run_node].kind == "mapping" and nodes[run_node].style == "flow"
  if nodes[occurrence].kind == "alias" or references(nodes, run_node) > 0 {
    let prepared = prepare_run(source, nodes, occurrence)?
    let refreshed = composed(prepared)
    guard let next = inline_nodes(refreshed) else { fail "cannot reparse detached YAML mapping" }
    return inline_repair(prepared, refreshed, next)
  }

  guard let entry = found.shell else { return insertion(source, nodes, run_node, "shell: " + quoted) }
  let definition = resolved(nodes, entry)
  if nodes[entry].kind == "alias" or references(nodes, definition) > 0 {
    let prepared = prepare_run(source, nodes, entry)?
    let refreshed = composed(prepared)
    guard let next = inline_nodes(refreshed) else { fail "cannot reparse detached YAML scalar" }
    return inline_repair(prepared, refreshed, next)
  }

  let value = nodes[entry]
  return Ok(source) when value.kind == "scalar" and value.text == shell
  fail "cannot safely replace non-scalar shell" unless value.kind == "scalar"
  let start = offset(source, value.line, value.column)
  let end = offset(source, value.end_line, value.end_column)
  Ok(source[..start] + quoted + source[end..])
}

pure reusable(lines: List[Str]) -> Bool {
  locate(lines, ["on", "workflow_call"]).value != null or rx"\bworkflow_call\b".matches(locate(lines, ["on"]).value ?? "")
}

# github.workflow names the caller inside a reusable workflow, so the bare group would equal the
# caller's own group and GitHub would cancel the run as a deadlock. A literal prefix keeps them apart.
pure in_group(lines: List[Str], value: Str?, wanted: Str) -> Bool {
  return true when value == wanted
  return false when value == null or ! reusable(lines)
  value.ends_with("-" + wanted) and rx"^[A-Za-z0-9_-]+$".matches(value[..value.count_chars() - wanted.count_chars()])
}

# The group a repair writes. A reusable workflow's file name is the literal prefix.
pure group_for(lines: List[Str], relative: Str) -> Str {
  return group_quoted unless reusable(lines)
  let stem = rx"\.ya?ml$".replace(relative.split("/")[-1], with: "")
  "\"" + rx"[^A-Za-z0-9_-]".replace(stem, with: "-") + "-" + group + "\""
}

pure group_accepted(lines: List[Str], value: Str?) -> Bool {
  in_group(lines, value, group) or in_group(lines, value, separate_group)
}

pure cancel_for(lines: List[Str], value: Str?) -> Str { if in_group(lines, value, separate_group) { "true" } else { cancel } }

pure release_file(relative: Str) -> Bool {
  relative in [".github/workflows/release.yml", ".github/workflows/release.yaml"]
}

pure commit_group(nodes: List[Node]) -> Bool {
  return false when nodes.is_empty()
  guard let events = member(nodes, 0, "on") else { return false }
  return false when member(nodes, events, "workflow_run") == null
  let count = if member(nodes, events, "workflow_dispatch") == null { 1 } else { 2 }
  return false unless nodes[events].entries.len() == count
  guard let concurrency = member(nodes, 0, "concurrency") else { return false }
  guard let key_node = member(nodes, concurrency, "group") else { return false }
  nodes[key_node].text == r"""release-${{ github.event.workflow_run.head_sha || github.sha }}"""
}

pure document_map(source: Str) -> Map[Str, Any]? {
  guard let document = yaml.decode(source) else { return null }
  document.require(Map[Str, Any]) ?? null
}

pure event_names(document: Map[Str, Any]?) -> List[Str] {
  guard let mapping = document else { return [] }
  guard let events = mapping.get("on") else { return [] }
  if let Ok(event_map) = events.require(Map[Str, Any]) { return event_map.keys() }
  if let Ok(sequence) = events.require(List[Str]) { return sequence }
  if let Ok(name) = events.require(Str) { return [name] }
  []
}

pure concurrency_fields(document: Map[Str, Any]?) -> Map[Str, Any]? {
  guard let mapping = document else { return null }
  guard let concurrency = mapping.get("concurrency") else { return null }
  concurrency.require(Map[Str, Any]) ?? null
}

pure scheduled_manual(document: Map[Str, Any]?) -> Bool {
  guard let mapping = document else { return false }
  "schedule" in event_names(mapping) and "concurrency" in mapping.keys()
}

pure scheduled_group(nodes: List[Node], document: Map[Str, Any]?, relative: Str) -> Bool {
  let events = event_names(document)
  return false unless "schedule" in events and events.len() in [1, 2]
  return false when events.len() == 2 and ! ("workflow_dispatch" in events)
  guard let occurrence = member(nodes, 0, "concurrency") else { return false }
  guard let entry = member(nodes, resolved(nodes, occurrence), "group") else { return false }
  return false unless nodes[entry].kind == "scalar"
  let filename = relative.split("/")[-1]
  let stem = if filename.ends_with(".yaml") { filename[..filename.count_chars() - 5] } else if filename.ends_with(".yml") {
    filename[..filename.count_chars() - 4]
  } else { "" }
  return false when stem == "" or nodes[entry].text != stem
  guard let fields = concurrency_fields(document) else { return false }
  guard let value = fields.get("group") else { return false }
  value is Str and value == stem
}

pure setting_findings(repository: Str, relative: Str, source: Str) -> List[finding.Finding] {
  let lines = text_lines(source)
  let nodes = composed(source)
  let document = document_map(source)
  let inline = inline_nodes(nodes)
  let paths = [["concurrency", "group"], ["concurrency", "cancel-in-progress"], ["defaults", "run", "shell"]]
  let serialized = release_file(relative) and commit_group(nodes)
  let scheduled = scheduled_group(nodes, document, relative)
  let manual_concurrency = scheduled_manual(document)
  let group_value = if manual_concurrency {
    let fields = concurrency_fields(document) ?? {}
    if let Ok(value) = fields.get("group") { value.require(Str) ?? null } else { null }
  } else { locate(lines, paths[0]).value }
  let cancellation = if serialized or scheduled { "false" } else { cancel_for(lines, group_value) }
  let values = [group, cancellation, shell]
  let codes = ["G001", "G002", "G003"]
  var result: List[finding.Finding] = []
  for index, path in paths {
    let found = locate(lines, path)
    let value = if index < 2 and manual_concurrency {
      let fields = concurrency_fields(document) ?? {}
      if let Ok(entry) = fields.get(path[1]) {
        if entry is Bool { if entry { "true" } else { "false" } } else { entry.require(Str) ?? null }
      } else { null }
    } else if index == 2 and inline != null {
      let entry = inline.shell
      if entry == null { null } else { nodes[resolved(nodes, entry)].text }
    } else {
      found.value
    }
    let quoted_false = index == 1 and scheduled and value == "false" and ! scheduled_false(document)
    if quoted_false or (value != values[index] and ! (index == 0 and (serialized or scheduled or group_accepted(lines, value)))) {
      let expected = values[index]
      let message = f"{path.join(".")} must be '{expected}'"
      result = [
        @result,
        finding.Finding(
          repository:,
          rule: "gha-settings",
          file: relative,
          message:,
          severity: "error",
          fixable: index == 2 or (! release_file(relative) and ! manual_concurrency),
          kind: "violation",
          line: found.line,
          column: found.column,
          code: codes[index],
        ),
      ]
    }
  }

  result
}

pure scheduled_false(document: Map[Str, Any]?) -> Bool {
  guard let fields = concurrency_fields(document) else { return false }
  guard let value = fields.get("cancel-in-progress") else { return false }
  value is Bool and value == false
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
        let events = [
          rx"""^['"]+|['"]+$""".replace(item.trim(), with: "")
          for item in rest[1..rest.count_chars() - 1].split(",")
        ]
        if "push" in events and "pull_request" in events { return Trigger(index:, indent: 0, mapping: false) }
      }

      return null
    }

    let end = block_end(lines, index, 0)
    var push = null
    var pull = null
    for step in range(end - index - 1) {
      let child = index + step + 1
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
  for step in range(end - start) {
    let index = start + step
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

pure replace_value(lines: List[Str], row: Int, text: Str) -> List[Str] {
  let current = key(lines[row]) ?? Key(indent: 0, name: "", value: "")
  let scalar = current.value.starts_with("|") or current.value.starts_with(">")
  var end = row + 1
  for step in range(block_end(lines, row, current.indent) - row - 1) {
    let index = row + 1 + step
    let content = lines[index].trim()
    if content != "" and spaces(lines[index]) > current.indent and (scalar or ! content.starts_with("#")) {
      end = index + 1
    }
  }

  [@lines[..row], padding(current.indent) + text, @lines[end..]]
}

pure enforce_concurrency(original: List[Str], relative: Str) -> List[Str] {
  var lines = original
  let wanted_group = group_for(lines, relative)
  let existing = first_key(lines, 0, lines.len(), 0, "concurrency", true)
  guard let index = existing else {
    return top_block(lines, ["concurrency:", "  group: " + wanted_group, "  cancel-in-progress: " + cancel])
  }
  let parsed = key(lines[index]) ?? Key(indent: 0, name: "", value: "")
  if parsed.value != "" { lines[index] = "concurrency:" }
  var end = block_end(lines, index, 0)
  let found_group = first_key(lines, index + 1, end, 0, "group", false)
  if let row = found_group {
    let current = key(lines[row]) ?? Key(indent: 0, name: "", value: "")
    if ! group_accepted(lines, current.value) { lines = replace_value(lines, row, "group: " + wanted_group) }
  } else {
    lines = insert(lines, end, [padding(child_indent(lines, index, end, 0)) + "group: " + wanted_group])
  }

  end = block_end(lines, index, 0)
  let wanted = cancel_for(lines, locate(lines, ["concurrency", "group"]).value)
  let found_cancel = first_key(lines, index + 1, end, 0, "cancel-in-progress", false)
  if let row = found_cancel {
    let current = key(lines[row]) ?? Key(indent: 0, name: "", value: "")
    if current.value != wanted { lines = replace_value(lines, row, "cancel-in-progress: " + wanted) }
  } else {
    lines = insert(lines, end, [padding(child_indent(lines, index, end, 0)) + "cancel-in-progress: " + wanted])
  }

  lines
}

pure enforce_defaults(original: List[Str]) -> Result[List[Str], Error] {
  var lines = original
  let existing = first_key(lines, 0, lines.len(), 0, "defaults", true)
  guard let index = existing else { return Ok(top_block(lines, ["defaults:", "  run:", "    shell: " + shell])) }
  let parsed = key(lines[index]) ?? Key(indent: 0, name: "", value: "")
  fail "cannot safely parse inline workflow defaults" when parsed.value.starts_with("{")
  if parsed.value != "" { lines[index] = "defaults:" }
  let end = block_end(lines, index, 0)
  let first = child_indent(lines, index, end, 0)
  let existing_run = first_key(lines, index + 1, end, 0, "run", false)
  guard let run_index = existing_run else {
    return Ok(insert(lines, end, [padding(first) + "run:", padding(first + 2) + "shell: " + shell]))
  }
  let current = key(lines[run_index]) ?? Key(indent: first, name: "", value: "")
  fail "cannot safely parse inline workflow run" when current.value.starts_with("{")
  if current.value != "" { lines[run_index] = padding(current.indent) + "run:" }
  let run_end = block_end(lines, run_index, first)
  let existing_shell = first_key(lines, run_index + 1, run_end, first, "shell", false)
  if let row = existing_shell {
    let current_shell = key(lines[row]) ?? Key(indent: first + 2, name: "", value: "")
    if current_shell.value != shell { lines = replace_value(lines, row, "shell: " + shell) }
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

# A positive path filter belongs to the workflow author.
pure path_options(document: Map[Str, Any]?, event: Str) -> Map[Str, Any]? {
  return null unless event in event_names(document)
  let unfiltered: Map[Str, Any] = {}
  guard let events = ((document ?? {}).get("on") ?? null).require(Map[Str, Any]) else { return unfiltered }
  let options = (events.get(event) ?? null).require(Map[Str, Any]) ?? {}
  if "paths" in options { null } else { options }
}

pure default_push(document: Map[Str, Any]?, branch: Str, allow_ignore: Bool) -> Bool {
  guard let options = path_options(document, "push") else { return false }
  guard let branches = (options.get("branches") ?? null).require(List[Str]) else { return false }
  branches == [branch] and (options.len() == 1 or (allow_ignore and options.len() == 2 and "paths-ignore" in options))
}

proc filter_events(root: Path, repository: Str, files: List[Str], relative: Str, source: Str, branch: Str?, wanted: List[Str]) -> Result[List[Str], Error] {
  let pull = ["pull_request"]
  guard let name = branch else { return Ok(pull) }
  return Ok(pull) unless "work/**" in wanted and ci_paths.push_candidate(repository, relative, files)
  let product = document_map(source)
  return Ok(pull) unless default_push(product, name, true) and "pull_request" in event_names(product)
  let coverage = document_map((root / ci_paths.policy_workflow).read_text()?)
  Ok(if default_push(coverage, name, false) { [@pull, "push"] } else { pull })
}

pure unignored(document: Map[Str, Any]?, event: Str, wanted: List[Str]) -> List[Str] {
  guard let options = path_options(document, event) else { return [] }
  let ignored = (options.get("paths-ignore") ?? null).require(List[Str]) ?? []
  [path for path in wanted if path not in ignored]
}

# A block trigger can take the generated line, or grow one generated before. Other filters need review.
pure ignore_paths(source: Str, lines: List[Str], event: Str, wanted: List[Str]) -> List[Str] {
  guard let options = path_options(document_map(source), event) else { return lines }
  return lines when locate(lines, ["on"]).value != ""
  if "paths-ignore" in options {
    let current = (options.get("paths-ignore") ?? null).require(List[Str]) ?? []
    let index = locate(lines, ["on", event, "paths-ignore"]).line - 1
    let generated = f"paths-ignore: [{current.join(", ")}]"
    return lines unless lines[index].trim() == generated and [path for path in current if path not in wanted].is_empty()
    return [@lines[..index], lines[index].replace(generated, with: f"paths-ignore: [{wanted.join(", ")}]"), @lines[index + 1..]]
  }
  let target = locate(lines, ["on", event])
  return lines unless target.value == ""
  let end = block_end(lines, target.line - 1, target.column - 1)
  let indent = child_indent(lines, target.line - 1, end, target.column - 1)
  insert(lines, target.line, [padding(indent) + f"paths-ignore: [{wanted.join(", ")}]"])
}

pure render(lines: List[Str], source: Str, force_newline: Bool) -> Str {
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  let body = lines.join(newline)
  if force_newline or source.ends_with("\n") or source.ends_with("\r") { body + newline } else { body }
}

## Check workflow settings or push triggers.
export proc check(
  id: Str,
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  let selected = policy(id)?
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var problems = files.problems
  var rows: List[finding.Finding] = []
  let branch = if selected == .Triggers { default_branch(root) } else { null }
  for relative in files.paths {
    let read = (root / relative).read_text()
    guard let source = read else { |problem|
      problems = [
        @problems,
        finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational"),
      ]
      continue
    }
    if selected == .Settings {
      rows = rows + setting_findings(repository, relative, source)
      continue
    }

    let lines = text_lines(source)
    let wanted = ci_paths.expected(root, repository, relative)?
    let events = filter_events(root, repository, files.paths, relative, source, branch, wanted)?
    if let push = path_options(document_map(source), "push") {
      let ignored = (push.get("paths-ignore") ?? null).require(List[Str]) ?? []
      if "work/**" in ignored and ("push" not in events or ! [path for path in ignored if path not in wanted].is_empty()) {
        rows += [finding.finding(repository, id, relative, "on.push.paths-ignore skips work without matching product and fleet-policy coverage")]
      }
    }
    for event in events {
      let missing = unignored(document_map(source), event, wanted)
      continue when missing.is_empty()
      let found = locate(lines, ["on", event])
      rows += [
        finding.Finding(
          repository:,
          rule: id,
          file: relative,
          message: f"{event} changes limited to {missing.join(", ")} still run this workflow; add them to on.{event}.paths-ignore",
          severity: "error",
          fixable: ignore_paths(source, lines, event, wanted) != lines,
          kind: "violation",
          line: found.line,
          column: found.column,
          code: null,
        ),
      ]
    }
    let excess = if let options = path_options(document_map(source), "pull_request") { ci_paths.excess(repository, options, wanted)? } else { [] }
    if ! excess.is_empty() {
      rows += [
        finding.finding(
          repository,
          id,
          relative,
          f"pull requests that change only {excess.join(", ")} skip this workflow, but the policy does not allow it: a required check would stay pending, or nothing else would check the change",
        ),
      ]
    }

    if let target = trigger(lines) {
      let message = if ! target.mapping {
        "on.push shares unfiltered runs with on.pull_request; convert on to a mapping with push scoped to the default branch"
      } else if branch == null {
        "on.push has no branch filter while on.pull_request is present; limit push to the default branch"
      } else {
        f"on.push must limit branches to [{branch}] while on.pull_request is present"
      }
      rows = [
        @rows,
        finding.Finding(
          repository:,
          rule: id,
          file: relative,
          message:,
          severity: "error",
          fixable: target.mapping and branch != null,
          kind: "violation",
          line: target.index + 1,
          column: target.indent + 1,
          code: null,
        ),
      ]
    }
  }

  Ok(problems + rows)
}

## Plan workflow setting repairs without modifying files.
export proc plan(
  id: Str,
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let selected = policy(id)?
  let files = workflows.files(root, repository, id, "fork" in tags)?
  fail [f"{problem.file ?? ""}: {problem.message}" for problem in files.problems].join("; ") unless files.problems.is_empty()
  let branch = if selected == .Triggers { default_branch(root) } else { null }
  var result: Map[Str, Str] = {}
  for relative in files.paths {
    let read = (root / relative).read_text()
    guard let source = read else { |problem| fail f"cannot read {relative}: {problem.message}" }
    let lines = text_lines(source)
    let updated = if selected == .Settings {
      let manual_concurrency = scheduled_manual(document_map(source))
      let concurrency = if release_file(relative) or manual_concurrency { lines } else { enforce_concurrency(lines, relative) }
      let interim = if concurrency == lines { source } else { render(concurrency, source, false) }
      let _ = yaml.source(interim)?
      let nodes = composed(interim)
      let inline = inline_nodes(nodes)
      let rendered = if inline != null {
        inline_repair(interim, nodes, inline)?
      } else {
        enforce_defaults(text_lines(interim))? |> render(_, interim, false)
      }
      if rendered != source and ! rendered.ends_with("\n") and ! rendered.ends_with("\r") {
        rendered + (if "\r\n" in source { "\r\n" } else { "\n" })
      } else {
        rendered
      }
    } else {
      let wanted = ci_paths.expected(root, repository, relative)?
      var light = lines
      for event in filter_events(root, repository, files.paths, relative, source, branch, wanted)? {
        if ! unignored(document_map(source), event, wanted).is_empty() {
          light = ignore_paths(source, light, event, wanted)
        }
      }
      let repaired = if branch == null { light } else { scope_trigger(light, branch) }
      if repaired == lines { source } else { render(repaired, source, false) }
    }
    if updated != source { result = result.set(relative, updated) }
  }

  Ok(result)
}
