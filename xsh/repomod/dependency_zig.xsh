##! Extract Zig dependency inventory from tracked ZON manifests.

use dependency_model as model

type State = {source: Str, index: Int, line: Int}

type Node = {kind: Str, text: Str, flag: Bool, fields: List[Any], line: Int}

type Field = {name: Str, value: Node}

type Step = {state: State, node: Node}

type Token = {state: State, value: Str}

type Ref = {name: Str, kind: Str, ecosystem: Str, first_party: Bool, qualifiers: Map[Str, Str]}

## Identify a Zig package manifest.
export pure matches(path: Str) -> Bool { path.split("/")[-1] == "build.zig.zon" }

pure node(kind: Str, line: Int, text = "", flag = false, fields: List[Any] = []) -> Node {
  Node(kind:, text:, flag:, fields:, line:)
}

pure ch(state: State) -> Str { state.source[state.index..state.index + 1] }

pure has(state: State, text: Str) -> Bool {
  let end = state.index + text.count_chars()
  end <= state.source.count_chars() and state.source[state.index..end] == text
}

pure advance(input: State) -> State {
  var state = input
  if state.index < state.source.count_chars() {
    if ch(state) == "\n" { state.line += 1 }
    state.index += 1
  }

  state
}

pure skip(input: State) -> Result[State, Error] {
  var state = input
  while state.index < state.source.count_chars() {
    if rx"(?u)^\s$".matches(ch(state)) {
      state = advance(state)
      continue
    }

    if has(state, "//") {
      while state.index < state.source.count_chars() and ch(state) != "\n" { state.index += 1 }
      continue
    }

    if has(state, "/*") {
      let comment_line = state.line
      state.index += 2
      while state.index < state.source.count_chars() and ! has(state, "*/") { state = advance(state) }
      fail f"unterminated block comment at line {comment_line}" when state.index >= state.source.count_chars()
      state.index += 2
      continue
    }

    break
  }

  Ok(state)
}

pure hex_value(value: Str) -> Result[Int, Error] {
  let digits = "0123456789abcdef"
  var input = value.trim()
  fail "invalid hex escape" unless rx"^[+-]?(?:0[xX]_?)?[0-9a-fA-F](?:_?[0-9a-fA-F])*$".matches(input)
  var sign = 1
  if input.starts_with("-") {
    sign = -1
    input = input[1..]
  } else if input.starts_with("+") {
    input = input[1..]
  }

  if input.lower().starts_with("0x") {
    input = input[2..]
    if input.starts_with("_") { input = input[1..] }
  }

  var n = 0
  for item in input.lower() {
    continue when item == "_"
    guard let index = digits.find(item) else { fail "invalid hex escape" }
    if n <= 1114111 { n = n * 16 + index }
  }

  Ok(n * sign)
}

pure unicode(value: Int) -> Result[Str, Error] {
  fail "chr() arg not in range(0x110000)" when value < 0 or value > 1114111
  fail "invalid unicode escape" when value >= 55296 and value <= 57343
  let octets = if value < 128 {
    [value]
  } else if value < 2048 {
    [192 + value / 64, 128 + value % 64]
  } else if value < 65536 {
    [224 + value / 4096, 128 + value / 64 % 64, 128 + value % 64]
  } else {
    [240 + value / 262144, 128 + value / 4096 % 64, 128 + value / 64 % 64, 128 + value % 64]
  }
  bytes.from_ints(octets)?.utf8()
}

pure python_repr(value: Str) -> Str {
  let quote = if "'" in value and ! ("\"" in value) { "\"" } else { "'" }
  var output = ""
  for character in value {
    if character == "\\" {
      output += "\\\\"
    } else if character == quote {
      output += "\\" + character
    } else if character == "\n" {
      output += "\\n"
    } else if character == "\r" {
      output += "\\r"
    } else if character == "\t" {
      output += "\\t"
    } else {
      output += character
    }
  }

  quote + output + quote
}

pure string(input: State) -> Result[Token, Error] {
  var state = input
  fail f"expected a string at line {state.line}" unless state.index < state.source.count_chars() and ch(state) == "\""
  state = advance(state)
  var result = ""
  while state.index < state.source.count_chars() {
    let current = ch(state)
    state = advance(state)
    return Ok(Token(state:, value: result)) when current == "\""
    if current != "\\" {
      result += current
      continue
    }

    break when state.index >= state.source.count_chars()
    let escape = ch(state)
    state = advance(state)
    if escape == "n" {
      result += "\n"
    } else if escape == "t" {
      result += "\t"
    } else if escape == "r" {
      result += "\r"
    } else if escape in ["\\", "\""] {
      result += escape
    } else if escape == "x" {
      fail f"invalid hex escape at line {state.line}" when state.index + 2 > state.source.count_chars()
      let digits = state.source[state.index..state.index + 2]
      let n = hex_value(digits) ?? { |_| fail f"invalid literal for int() with base 16: {python_repr(digits)}" }
      result += unicode(n)?
      state.index += 2
    } else if escape == "u" {
      var end = state.index
      while end < state.source.count_chars() and state.source[end..end + 1] != "}" { end += 1 }
      fail f"invalid unicode escape at line {state.line}" when end == state.source.count_chars()
      let digits = state.source[state.index + 1..end]
      let n = hex_value(digits) ?? { |_| fail f"invalid literal for int() with base 16: {python_repr(digits)}" }
      result += unicode(n)?
      state.index = end + 1
    } else {
      result += escape
    }
  }

  fail f"unterminated string at line {state.line}"
}

pure identifier(input: State) -> Result[Token, Error] {
  var state = input
  if state.index < state.source.count_chars() and ch(state) == "@" {
    state = advance(state)
    return string(state)
  }

  let start = state.index
  while state.index < state.source.count_chars() and rx"(?u)^\w$".matches(ch(state)) { state.index += 1 }
  fail f"expected an identifier at line {state.line}" when start == state.index
  Ok(Token(state:, value: state.source[start..state.index]))
}

pure opaque(input: State) -> Result[Token, Error] {
  var state = input
  var depth = 0
  let start = state.index
  while state.index < state.source.count_chars() {
    state = skip(state)?
    break when state.index >= state.source.count_chars()
    let current = ch(state)
    if current == "\"" {
      state = string(state)?.state
      continue
    }

    if current in ["{", "[", "("] {
      depth += 1
    } else if current in ["}", "]", ")"] {
      break when depth == 0
      depth -= 1
    } else if current == "," and depth == 0 {
      break
    }

    state = advance(state)
  }

  Ok(Token(state:, value: state.source[start..state.index]))
}

pure digit(value: Str) -> Bool {
  rx"(?u)^\d$".matches(value) or rx"^[0-9]$".matches(value.nfkc())
}

pure expr(input: State) -> Result[Step, Error] {
  var state = skip(input)?
  let line = state.line
  fail f"unexpected end of input at line {line}" when state.index >= state.source.count_chars()
  return structure(state) when has(state, ".{")
  let current = ch(state)
  if current == "." {
    state = advance(state)
    let token = identifier(state)?
    return Ok(Step(state: token.state, node: node("text", line, text: token.value)))
  }

  if current == "\"" {
    let token = string(state)?
    return Ok(Step(state: token.state, node: node("text", line, text: token.value)))
  }

  if digit(current) or current == "-" {
    let start = state.index
    while state.index < state.source.count_chars() {
      let character = ch(state)
      if rx"(?u)^[\w.]$".matches(character) or (character == "-" and state.index == start) {
        state.index += 1
      } else {
        break
      }
    }

    return Ok(Step(state:, node: node("text", line, text: state.source[start..state.index])))
  }

  if current == "[" {
    let token = opaque(state)?
    return Ok(Step(state: token.state, node: node("text", line, text: token.value)))
  }

  let token = identifier(state)?
  if token.value == "true" { return Ok(Step(state: token.state, node: node("bool", line, flag: true))) }
  if token.value == "false" { return Ok(Step(state: token.state, node: node("bool", line))) }
  return Ok(Step(state: token.state, node: node("null", line))) when token.value == "null"
  fail f"unsupported expression: {token.value} at line {token.state.line}"
}

pure struct_ahead(input: State) -> Bool {
  guard let start = skip(input) else { return false }
  return false unless start.index < start.source.count_chars() and ch(start) == "."
  let next = advance(start)
  guard let token = identifier(next) else { return false }
  guard let after = skip(token.state) else { return false }
  after.index < after.source.count_chars() and ch(after) == "="
}

pure structure(input: State) -> Result[Step, Error] {
  let line = input.line
  var state = input
  state.index += 2
  state = skip(state)?
  if state.index < state.source.count_chars() and ch(state) == "}" {
    return Ok(Step(state: advance(state), node: node("object", line)))
  }

  if struct_ahead(state) {
    var result = node("object", line)
    var names = []
    while true {
      state = skip(state)?
      fail f"unterminated struct at line {state.line}" when state.index >= state.source.count_chars()
      return Ok(Step(state: advance(state), node: result)) when ch(state) == "}"
      fail f"expected a field name at line {state.line}" unless ch(state) == "."
      let key = identifier(advance(state))?
      state = skip(key.state)?
      fail f"expected '=' at line {state.line}" unless state.index < state.source.count_chars() and ch(state) == "="
      let parsed = expr(advance(state))?
      let field = Field(key.value, parsed.node)
      if key.value in names {
        for index in range(names.len()) {
          if names[index] == key.value {
            result.fields[index] = field
            break
          }
        }
      } else {
        names += [key.value]
        result.fields += [field]
      }

      state = skip(parsed.state)?
      if state.index < state.source.count_chars() and ch(state) == "," { state = advance(state) }
    }
  }

  while true {
    state = skip(state)?
    fail f"unterminated list at line {state.line}" when state.index >= state.source.count_chars()
    return Ok(Step(state: advance(state), node: node("list", line))) when ch(state) == "}"
    let value = expr(state)?
    state = skip(value.state)?
    if state.index < state.source.count_chars() and ch(state) == "," { state = advance(state) }
  }
}

pure parse(source: Str) -> Result[Node, Error] {
  let initial = State(source:, index: 0, line: 1)
  let result = expr(skip(initial)?)?
  let end = skip(result.state)?
  fail f"trailing input at line {end.line}" when end.index != source.count_chars()
  Ok(result.node)
}

pure get(object: Node, name: Str) -> Node? {
  for raw in object.fields {
    if let Ok(entry) = raw.require(Field) { return entry.value when entry.name == name }
  }

  null
}

pure text_field(object: Node, name: Str) -> Str? {
  guard let item = get(object, name) else { return null }
  if item.kind == "text" { item.text } else { null }
}

pure bool_field(object: Node, name: Str) -> Bool {
  guard let item = get(object, name) else { return false }
  item.kind == "bool" and item.flag
}

pure dirname(value: Str) -> Str {
  let parts = value.split("/")
  if parts.len() == 1 {
    "."
  } else {
    let parent = parts[..parts.len() - 1].join("/")
    if parent == "" { "/" } else { parent }
  }
}

pure normalize_path(base: Str, value: Str) -> Str {
  let joined = if value.starts_with("/") { value } else { base + "/" + value }
  let absolute = joined.starts_with("/")
  let double = joined.starts_with("//") and ! joined.starts_with("///")
  var parts = []
  for part in joined.split("/") {
    continue when part in ["", "."]
    if part == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..parts.len() - 1]
    } else if part == ".." and ! absolute {
      parts += [part]
    } else if part != ".." {
      parts += [part]
    }
  }

  let prefix = if double { "//" } else if absolute { "/" } else { "" }
  let result = prefix + parts.join("/")
  if result == "" { "." } else { result }
}

pure inside(value: Str) -> Bool { value == "." or ! (value.starts_with("../") or value.starts_with("/")) }

pure ref_purl(ref: Ref) -> Result[Str, Error] { model.purl(ref.ecosystem, ref.name, qualifiers: ref.qualifiers) }

## Extract Zig project, dependency and coverage records from supplied ZON files.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var issues = []
  var projects = []
  var project_ids = []
  var refs = []
  var ref_ids = []
  var edges = []
  for input in inputs {
    let parsed = parse(input.text)
    if let Err(problem) = parsed {
      issues += [model.issue("parse_error", model.redact_urls(f"invalid ZON: {problem.message}"), path: input.path)]
      continue
    }

    let root = parsed?
    if root.kind != "object" {
      issues += [model.issue("parse_error", "ZON root is not a struct", path: input.path)]
      continue
    }

    let directory = dirname(input.path)
    let project_id = model.project_key(directory, "generic")
    if project_id not in project_ids {
      projects += [model.Project(id: project_id, ecosystem: "generic", directory:)]
      project_ids += [project_id]
    }

    guard let dependencies = get(root, "dependencies") else { continue }
    if dependencies.kind != "object" {
      issues += [model.issue("dynamic_value", "dependencies is not a struct", path: input.path)]
      continue
    }

    for raw in dependencies.fields {
      let entry = raw.require(Field)?
      let name = model.redact_urls(entry.name)
      let spec = entry.value
      let locator = f"L{spec.line}"
      if spec.kind != "object" {
        issues += [
          model.issue(
            "dynamic_value",
            model.redact_urls(f"dependency {name} is not a struct"),
            path: input.path,
            locator:,
          ),
        ]
        continue
      }

      let url = text_field(spec, "url")
      let local = text_field(spec, "path")
      let checksum = text_field(spec, "hash")
      let lazy = bool_field(spec, "lazy")
      if url == null and local == null {
        issues += [
          model.issue(
            "dynamic_value",
            model.redact_urls(f"dependency {name} has no literal url or path"),
            path: input.path,
            locator:,
          ),
        ]
        continue
      }

      var ref = Ref(name:, kind: "path", ecosystem: "local", first_party: false, qualifiers: {})
      var constraint: Str? = null
      var resolution = if lazy { "conditional" } else { "resolved" }
      if let source = url {
        let target = model.redact_url(source, drop_query_and_fragment: true)
        ref.kind = if input.vendored { "vendored" } else { "url" }
        ref.ecosystem = "artifact"
        ref.qualifiers = {download_url: target}
        constraint = if checksum == null or checksum == "" { target } else { model.redact_urls(checksum) }
        if checksum == null { resolution = "declared_only" }
      } else if let local_path = local {
        ref.kind = if input.vendored { "vendored" } else { "path" }
        ref.first_party = inside(normalize_path(directory, local_path)) and ! input.vendored
        constraint = model.redact_urls(local_path)
      }

      let id = ref_purl(ref)? + "#"
      if id not in ref_ids {
        ref_ids += [id]
        refs += [ref]
      }

      edges += [
        model.Edge(
          from_id: project_id,
          to_id: id,
          relation: "direct",
          scope: "runtime",
          optional: lazy,
          constraint:,
          resolved_version: null,
          condition: if lazy {
            "lazy"
          } else {
            null
          },
          source_kind: ref.kind,
          resolution:,
          evidence: [
            model.Evidence(path: input.path, locator:),
          ],
        ),
      ]
    }
  }

  var components = []
  var component_ids = []
  var instances = []
  for ref in refs {
    let purl = ref_purl(ref)?
    if purl not in component_ids {
      component_ids += [purl]
      components += [model.Component(purl:, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
    }

    instances += [model.instance(purl + "#", purl, purl, null, ref.kind, first_party: ref.first_party)]
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
