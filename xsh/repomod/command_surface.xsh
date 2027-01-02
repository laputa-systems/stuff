##! Extract shell command surfaces and retain original source locations.

## A source file and its selected surface kind.
export type SurfaceFile = {path: Str, kind: Str, text: Str}

## Byte range occupied by a source file in an assembled scan.
export type Span = {path: Str, kind: Str, start: Int, end: Int}

## The original one-based line corresponding to an assembled byte offset.
export type Mark = {offset: Int, line: Int}

## UTF-8 scan input and its source locations.
export type Assembly = {data: Bytes, spans: List[Span], marks: List[Mark]}

## One extracted fragment and its original one-based line.
export type Fragment = {text: Str, line: Int}

type Pair = {key: Int, value: Int}

## YAML source node with scalar tags and alias targets.
export type Node = {
  column: Int,
  end_column: Int,
  end_line: Int,
  entries: List[Pair],
  items: List[Int],
  kind: Str,
  line: Int,
  style: Str,
  text: Str,
  anchor: Str?,
  tag: Str?,
  target: Int?,
}

type Entry = {key: Int, value: Int, inherited: Bool}

type Logical = {text: Str, line: Int}

const ignored = ["fixtures", "testdata", "vendor", "third_party", "node_modules"]
const make_prefix = rx"^[@+\-]+"
const make_variable = rx"\$(?:\((?:MAKE|MAKEFLAGS)\)|\{(?:MAKE|MAKEFLAGS)\}|MAKE\b)"
const make_expansion = rx"\$\([^()\n]*\)|\$\{[^{}\n]*\}"
const shell_shebang = rx"(?u)^#![^\n]*\b(?:ba|da|a)?sh\b"

pure kind(path: Str) -> Str? {
  if path.starts_with(".github/workflows/") {
    let name = path[18..]
    if ! ("/" in name) and (name.ends_with(".yml") or name.ends_with(".yaml")) { return "workflow" }
  }

  let name = path.split("/")[-1]
  if name in ["Makefile", "makefile", "GNUmakefile"] or name.ends_with(".mk") { return "makefile" }
  for base in ["Dockerfile", "Containerfile"] {
    if name == base or name.starts_with(base + ".") or name.ends_with("." + base) { return "dockerfile" }
  }

  return "shell" when name.ends_with(".sh") or name.ends_with(".bash")
  null
}

pure extensionless(path: Str) -> Bool {
  let name = path.split("/")[-1]
  name != "" and ! ("." in name)
}

## Identify a path that could contain a supported command surface.
export pure candidate_path(path: Str) -> Bool {
  let parts = path.split("/")
  if ! [part for part in parts[..parts.len() - 1] if part in ignored].is_empty() { return false }
  kind(path) != null or extensionless(path)
}

## Classify source text when its path or shebang identifies a command surface.
export pure surface_file(path: Str, text: Str) -> SurfaceFile? {
  return null unless candidate_path(path)
  if let name = kind(path) { return {path, kind: name, text} }
  if extensionless(path) and shell_shebang.matches(text.split("\n")[0]) { return {path, kind: "shell", text} }
  null
}

pure lines(source: Str) -> List[Str] {
  let chars = [ch for ch in source]
  var start = 0
  var index = 0
  let result = collect {
    while index < chars.len() {
      if chars[index] in ["\r", "\n", "\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1e}", "\u{85}", "\u{2028}", "\u{2029}"] {
        yield chars[start..index].join("")
        if chars[index] == "\r" and index + 1 < chars.len() and chars[index + 1] == "\n" { index += 1 }
        start = index + 1
      }

      index += 1
    }

    yield chars[start..].join("") when start < chars.len()
  }
  result
}

pure recipes(source: Str) -> List[Fragment] {
  let input = lines(source)
  var index = 0
  let result = collect {
    while index < input.len() {
      let line = input[index]
      index += 1
      if ! line.starts_with("\t") {
        # Make joins these lines to the assignment or rule, tab or not.
        var joined = line
        while joined.ends_with("\\") and index < input.len() {
          joined = input[index]
          index += 1
        }
        continue
      }

      let start = index
      var command = line[1..]
      while rx"(?u)\s+$".replace(command, with: "").ends_with("\\") and index < input.len() {
        let trimmed = rx"(?u)\s+$".replace(command, with: "")
        command = trimmed[..trimmed.count_chars() - 1] + " " + input[index].trim()
        index += 1
      }

      command = make_prefix.replace(command, with: "").trim()
      command = make_variable.replace(command, with: "make")
      command = make_expansion.replace(command, with: r"$$MAKEVAR")
      yield {text: command, line: start} when command != ""
    }
  }
  result
}

pure logical_lines(source: Str) -> List[Logical] {
  var pending = ""
  var first = 0
  let result = collect {
    for index, line in lines(source) {
      if line.ends_with("\\") {
        if pending == "" { first = index + 1 }
        pending += line[..line.count_chars() - 1] + " "
      } else {
        yield {text: pending + line, line: if first == 0 { index + 1 } else { first }}
        pending = ""
        first = 0
      }
    }

    yield {text: pending, line: first} when pending != ""
  }
  result
}

pure docker(source: Str) -> List[Fragment] {
  let marker = rx"(?u)(?i)^\s*RUN(?:\s|$)"
  let flag = rx"^--\S+"
  let result = collect {
    for item in logical_lines(source) {
      let found = marker.find(item.text)
      continue when found.is_empty()
      var rest = item.text[found[0].text.count_chars()..].trim()
      continue when rest == "" or rest.starts_with("[")
      while true {
        let flags = flag.find(rest)
        break when flags.is_empty()
        rest = rx"(?u)^\s+".replace(rest[flags[0].text.count_chars()..], with: "")
      }

      yield {text: rest, line: item.line} when rest != ""
    }
  }
  result
}

pure scalar_key(node: Node) -> Str {
  guard node.kind == "scalar" else { return f"{node.kind}:{node.line}:{node.column}" }
  return "s:" + node.text when node.style != "plain"
  if let Ok(value) = yaml.decode(node.text) {
    return "s:" + value when value is Str
    if let Ok(wire) = codec.encode("json", value) { return "v:" + wire }
  }

  "s:" + node.text
}

pure duplicates(nodes: List[Node]) -> Bool {
  for node in nodes {
    continue unless node.kind == "mapping"
    var seen: Set[Str] = set.empty()
    for pair in node.entries {
      let identity = scalar_key(nodes[pair.key])
      return true when identity in seen
      seen = seen.add(identity)
    }
  }

  false
}

pure mapping(nodes: List[Node], index: Int, stack: Set[Int]) -> Result[List[Entry]] {
  fail "recursive YAML merge" when index in stack
  let next_stack = stack.add(index)
  let node = nodes[index]
  var result = []
  var names: Set[Str] = set.empty()
  var merges = []
  for pair in node.entries {
    let key = nodes[pair.key]
    if key.kind == "scalar" and key.style == "plain" and key.text == "<<" {
      merges += [pair.value]
    } else {
      names = names.add(scalar_key(key))
      result += [{key: pair.key, value: pair.value, inherited: false}]
    }
  }

  for merged in merges {
    let value = nodes[merged]
    let sources = if value.kind == "sequence" { value.items } else { [merged] }
    for source in sources {
      continue unless nodes[source].kind == "mapping"
      for pair in mapping(nodes, source, next_stack)? {
        let identity = scalar_key(nodes[pair.key])
        continue when identity in names
        names = names.add(identity)
        result += [{key: pair.key, value: pair.value, inherited: true}]
      }
    }
  }

  Ok(result)
}

## Workflow strings exclude explicitly tagged values returned as tagged scalars.
export pure string_scalar(value: Node) -> Bool {
  return false unless value.kind == "scalar" and value.tag == null
  return true when value.style != "plain"
  return false when rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:$|[Tt \t])".matches(value.text)
  if let Ok(decoded) = yaml.decode(value.text) { return decoded is Str }
  true
}

pure walk(nodes: List[Node], index: Int, stack: Set[Int]) -> Result[List[Fragment]] {
  fail "recursive YAML alias" when index in stack
  let next_stack = stack.add(index)
  let node = nodes[index]
  let result = collect {
    if node.kind == "sequence" {
      for child in node.items { yield @walk(nodes, child, next_stack)? }
    } else if node.kind == "mapping" {
      for pair in mapping(nodes, index, set.empty())? {
        let key = nodes[pair.key]
        let value = nodes[pair.value]
        if key.text == "run" and string_scalar(key) and string_scalar(value) {
          let line = if pair.inherited {
            1
          } else if value.style in ["literal", "folded"] {
            key.line + 1
          } else if value.line > key.line {
            value.line
          } else {
            key.line
          }
          yield {text: value.text, line}
        } else {
          yield @walk(nodes, pair.value, next_stack)?
        }
      }
    }
  }
  Ok(result)
}

## Resolve each YAML alias while retaining the definition's tag, style and position.
export pure workflow_nodes(source: Str) -> List[Node] {
  guard let documents = yaml.source(source) else { return [] }
  return [] unless documents.len() == 1
  let raw = documents[0]
  let nodes = [raw[raw[index].target ?? index] for index in range(raw.len())]
  if duplicates(nodes) { [] } else { nodes }
}

pure workflow(source: Str) -> Result[List[Fragment]] {
  let nodes = workflow_nodes(source)
  return Ok([]) when nodes.is_empty()
  let stack: Set[Int] = set.empty()
  walk(nodes, 0, stack)
}

## Extract fragments with their one-based source lines.
export pure located(kind: Str, path: Str, text: Str) -> Result[List[Fragment], Error] {
  let _ = path
  return Ok(if text.trim() == "" { [] } else { [{text, line: 1}] }) when kind == "shell"
  return workflow(text) when kind == "workflow"
  return Ok(recipes(text)) when kind == "makefile"
  return Ok(docker(text)) when kind == "dockerfile"
  Ok([])
}

## Extract command texts from a selected surface.
export pure fragments(kind: Str, path: Str, text: Str) -> Result[List[Str], Error] {
  Ok([item.text for item in located(kind, path, text)?])
}

pure path_key(file: SurfaceFile) -> Str { file.path }

## Assemble sorted UTF-8 surfaces, with byte spans and fragment line marks.
export pure assemble(files: List[SurfaceFile]) -> Result[Assembly, Error] {
  var chunks = []
  var spans: List[Span] = []
  var marks: List[Mark] = []
  var offset = 0
  for file in (files |> sort-by(path_key) |> collect()) {
    let pieces = located(file.kind, file.path, file.text)?
    let text = [item.text for item in pieces].join("\n")
    continue when rx"^[\x09-\x0d\x20]*$".matches(text)
    var body = text
    if ! body.ends_with("\n") { body += "\n" }
    body += "\n"
    var cursor = offset
    for item in pieces {
      marks += [{offset: cursor, line: item.line}]
      cursor += bytes.from_text(item.text).len() + 1
    }

    let encoded = bytes.from_text(body)
    spans += [{path: file.path, kind: file.kind, start: offset, end: offset + encoded.len()}]
    chunks += [encoded]
    offset += encoded.len()
  }

  Ok({data: bytes.concat(chunks), spans, marks})
}
