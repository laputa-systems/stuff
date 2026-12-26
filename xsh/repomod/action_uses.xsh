##! Discover and rewrite action invocations while preserving YAML source.
use action_lock
use actions_pins

type Entry = {key: Int, value: Int}

type Position = {line: Int, column: Int}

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

type Invocation = {mapping: Int, lockable: Bool}

type Located = {item: Use, mapping: Int, key: Int, node: Int, nodes: List[Node]}

type Edit = {start: Int, end: Int, text: Str}

## Source positions are zero-based character offsets; line and column are one-based.
export type Use = {
  value: Str,
  reference: action_lock.ActionRef?,
  local_directory: Str?,
  lockable: Bool,
  rewritable: Bool,
  line: Int,
  column: Int,
  start: Int,
  end: Int,
  quote: Str,
}

## Rewritten source and whether a workflow lock is needed.
export type Rewrite = {source: Str, lock_needed: Bool}

pure resolve(nodes: List[Node], i: Int) -> Int { nodes[i].target ?? i }

# Offsets and columns use Unicode scalar positions, not UTF-8 byte offsets.
# CRLF starts the next logical line after CR for position(), but offset()
# starts that line after LF. Keep both boundaries to preserve that distinction.
type LineStart = {offset: Int, first: Int}
type LineIndex = {starts: List[LineStart], length: Int}

pure line_index(source: Str) -> LineIndex {
  var byte = 0
  var chars = 0
  let starts: List[LineStart] = collect {
    yield LineStart(offset: 0, first: 0)
    for boundary in rx"\r\n|\r|\n".find(source) {
      chars += source.byte_slice(byte, boundary.end - byte).count_chars()
      yield LineStart(offset: chars, first: if boundary.text == "\r\n" { chars - 1 } else { chars })
      byte = boundary.end
    }
  }
  LineIndex(starts:, length: source.count_chars())
}

pure offset(index: LineIndex, line: Int, column: Int) -> Int {
  let start = if line <= 1 { 0 } else if line > index.starts.len() { index.length } else { index.starts[line - 1].offset }
  start + column - 1
}

pure position(index: LineIndex, target: Int) -> Position {
  var low = 0
  var high = index.starts.len()
  while low + 1 < high {
    let middle = (low + high) / 2
    if index.starts[middle].first <= target { low = middle } else { high = middle }
  }
  let column = target - index.starts[low].offset + 1
  Position(line: low + 1, column: if column < 1 { 1 } else { column })
}

pure fields(nodes: List[Node], index: Int, name: Str) -> List[Int] {
  let i = resolve(nodes, index)
  return [] unless nodes[i].kind == "mapping"
  [entry.value for entry in nodes[i].entries if nodes[resolve(nodes, entry.key)].kind == "scalar" and nodes[resolve(
    nodes,
    entry.key,
  )].text == name]
}

pure steps(nodes: List[Node], mapping: Int) -> List[Int] {
  var result = []
  for sequence in fields(nodes, mapping, "steps") {
    let i = resolve(nodes, sequence)
    if nodes[i].kind == "sequence" { result = result + nodes[i].items }
  }

  result
}

pure invocations(nodes: List[Node], workflow: Bool) -> List[Invocation] {
  var result: List[Invocation] = []
  return result when nodes.is_empty()
  if workflow {
    for jobs in fields(nodes, 0, "jobs") {
      let i = resolve(nodes, jobs)
      continue unless nodes[i].kind == "mapping"
      for entry in nodes[i].entries {
        result = [@result, Invocation(entry.value, false)]
        for step in steps(nodes, entry.value) { result = [@result, Invocation(step, true)] }
      }
    }
  } else {
    for runs in fields(nodes, 0, "runs") {
      for step in steps(nodes, runs) { result = [@result, Invocation(step, false)] }
    }
  }

  result
}

pure local(value: Str) -> Str? {
  return null unless value.starts_with("./") or value.starts_with(r"$/")
  return null when r"${{" in value
  let path = value[2..]
  for part in path.split("/") { return null when part in ["", ".", ".."] }
  path
}

pure start_offset(source: Str, lines: LineIndex, nodes: List[Node], index: Int) -> Int {
  let node = nodes[index]
  let start = offset(lines, node.line, node.column)
  return start when node.anchor == null and node.tag == null
  for parent in nodes {
    for entry in parent.entries {
      if entry.value == index {
        let key = nodes[entry.key]
        let before = offset(lines, key.end_line, key.end_column)
        let prefix = source[before..start]
        var i = if prefix.starts_with(":") { 1 } else { 0 }
        while i < prefix.count_chars() {
          let c = prefix[i..i + 1]
          if c in [" ", "\t", "\r", "\n"] {
            i += 1
            continue
          }

          if c == "#" {
            while i < prefix.count_chars() and prefix[i..i + 1] not in ["\r", "\n"] { i += 1 }
            continue
          }

          return before + i
        }
      }
    }
  }

  start
}

pure locate(source: Str, lines: LineIndex, workflow: Bool) -> Result[List[Located], Error] {
  let documents = yaml.source(source)?
  var result: List[Located] = []
  for nodes in documents {
    for invocation in invocations(nodes, workflow) {
      let mapping = resolve(nodes, invocation.mapping)
      continue unless nodes[mapping].kind == "mapping"
      for entry in nodes[mapping].entries {
        let key = resolve(nodes, entry.key)
        let index = resolve(nodes, entry.value)
        let node = nodes[index]
        continue unless nodes[key].kind == "scalar" and nodes[key].text == "uses" and node.kind == "scalar"
        let start = start_offset(source, lines, nodes, index)
        let end = offset(lines, node.end_line, node.end_column)
        let key_end = offset(lines, nodes[key].end_line, nodes[key].end_column)
        let quote = if node.style == "single" { "'" } else if node.style == "double" { "\"" } else { "" }
        let pos = position(lines, start)
        let rewritable = node.anchor == null and nodes[mapping].style != "flow" and node.style in [
          "plain",
          "single",
          "double",
        ] and key_end < start and pos.line == node.end_line
        let reference = action_lock.parse_action_ref(node.text, invocation.lockable)
        let item = Use(
          value: node.text,
          reference:,
          local_directory: local(node.text),
          lockable: invocation.lockable,
          rewritable:,
          ...pos,
          start:,
          end:,
          quote:,
        )
        result = [@result, Located(item:, mapping:, key:, node: index, nodes:)]
      }
    }
  }

  Ok(result)
}

## Discover all scalar uses, including local and dynamic values.
export pure discover(source: Str, workflow: Bool) -> Result[List[Use], Error] {
  Ok([row.item for row in locate(source, line_index(source), workflow)?])
}

pure padding(n: Int) -> Str { [" " for _ in range(n)].join("") }

pure insertion(source: Str, lines: LineIndex, row: Located, reference: action_lock.ActionRef) -> Result[Edit?, Error] {
  let nodes = row.nodes
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  for item in fields(nodes, row.mapping, "with") {
    guard fields(nodes, item, "toolchain").is_empty() else { return Ok(null) }
    let i = resolve(nodes, item)
    let node = nodes[i]
    if node.kind == "mapping" and node.anchor == null and node.style == "flow" {
      let start = start_offset(source, lines, nodes, i)
      let end = offset(lines, node.end_line, node.end_column)
      guard let opening = source[start..end].find("{") else { fail "cannot locate flow mapping" }
      let at = start + opening + 1
      let separator = if node.entries.is_empty() { "" } else { ", " }
      return Ok(Edit(start: at, end: at, text: f"toolchain: {reference.ref}{separator}"))
    }

    if node.kind == "mapping" and node.anchor == null and ! node.entries.is_empty() {
      let key = nodes[resolve(nodes, node.entries[0].key)]
      let at = resolve(nodes, node.entries[0].key) |> start_offset(source, lines, nodes, _)
      return Ok(Edit(start: at, end: at, text: f"toolchain: {reference.ref}{newline}" + padding(key.column - 1)))
    }

    fail "set an explicit dtolnay/rust-toolchain toolchain input before updating its pin"
  }

  let column = nodes[row.key].column - 1
  let rest = source[row.item.end..]
  let found = rest.find("\n")
  let at = if found == null { source.count_chars() } else { row.item.end + found + 1 }
  let prefix = if found == null { newline } else { "" }
  Ok(
    Edit(
      start: at,
      end: at,
      text: prefix + padding(column) + "with:" + newline + padding(column + 2) + f"toolchain: {reference.ref}" + newline,
    ),
  )
}

pure order(edit: Edit) -> Int { 0 - edit.start }

pure add(edits: List[Edit], edit: Edit) -> List[Edit] { [@[old for old in edits if old.start != edit.start], edit] }

## Rewrite known remote actions; unknown or unsafe scalars remain untouched.
export pure rewrite(
  source: Str,
  workflow: Bool,
  pins: Map[Str, actions_pins.Pin],
  names: Set[Str]?,
) -> Result[Rewrite, Error] {
  var edits: List[Edit] = []
  var lock_needed = false
  let lines = line_index(source)
  for row in locate(source, lines, workflow)? {
    guard let reference = row.item.reference else { continue }
    if let selected = names { continue when reference.name.lower() not in selected }
    guard let pin = pins.get(action_lock.action_name(reference)) else { continue }
    continue unless row.item.rewritable
    let lock = reference.lockable and actions_pins.lock_policy(pin) == "release-tag"
    lock_needed = lock_needed or lock
    let pinned = action_lock.pinned(reference, pin)
    continue when pinned == action_lock.spec(reference)
    if reference.name.lower() == "dtolnay/rust-toolchain" and reference.ref in ["stable", "beta", "nightly"] {
      if let edit = insertion(source, lines, row, reference)? { edits = add(edits, edit) }
    }

    let start = row.item.start
    var end = row.item.end
    var replacement = row.item.quote + pinned + row.item.quote
    let remaining = source[end..]
    let comment = rx"(?u)^[ \t]+#[ \t]*(\[pin:[^\]\r\n]*\]|v[0-9][\w.+-]*|release-[0-9a-f]{7,40})(?:[ \t\r\n]|\z)"
    if comment.matches(remaining) {
      let old = comment.captures(remaining)[1]
      let before = remaining.split(old)[0].count_chars()
      let length = before + old.count_chars()
      if lock and ! old.starts_with("[pin:") {
        let tail = remaining[length..]
        let spaces = rx"^[ \t]*".find(tail)[0].text.count_chars()
        end += length + spaces
        let after = tail[spaces..]
        if after.starts_with("#") {
          replacement += "  "
        } else if after != "" and ! after.starts_with("\n") and ! after.starts_with("\r") {
          replacement += "  # "
        }
      } else {
        let current = if old.starts_with("[pin:") { f"[pin:{pin.version}]" } else { pin.version }
        replacement += remaining[..before] + current
        end += length
      }
    }

    edits = add(edits, Edit(start:, end:, text: replacement))
  }

  var output = source
  for edit in (edits |> sort-by(order) |> collect()) { output = output[..edit.start] + edit.text + output[edit.end..] }
  Ok(Rewrite(source: output, lock_needed:))
}
