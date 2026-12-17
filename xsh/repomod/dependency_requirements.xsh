##! Parse Python distribution requirement declarations.

use dependency_versions

## A parsed requirement with canonical package name and source details.
export type Requirement = {name: Str, display: Str, specifier: Str?, marker: Str?, url: Str?}

## Normalize a Python distribution name.
export pure normalize(name: Str) -> Str { rx"[-_.]+".replace(name, with: "-").lower() }

type MarkerToken = {kind: Str, text: Str}

type MarkerPart = {next: Int, text: Str, complex: Bool}

pure marker_tokens(source: Str) -> Result[List[MarkerToken]] {
  let pattern = rx"""^\s*(('(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*")|(===|~=|==|!=|<=|>=|<|>)|([A-Za-z_][A-Za-z0-9_.]*)|([()]))"""
  var remaining = source
  var tokens: List[MarkerToken] = []
  while remaining.trim() != "" {
    let found = pattern.find(remaining)
    fail "invalid requirement marker" when found.is_empty()
    let text = found[0].text
    let groups = pattern.captures(text)
    let token = if groups[2] != "" {
      let raw = groups[2]
      let value = raw[1..raw.count_chars() - 1]
      let quote = if "\"" in value { "'" } else { "\"" }
      MarkerToken(kind: "literal", text: quote + value + quote)
    } else if groups[3] != "" {
      MarkerToken(kind: "operator", text: groups[3])
    } else if groups[4] != "" {
      MarkerToken(kind: "word", text: groups[4])
    } else {
      MarkerToken(kind: "punctuation", text: groups[5])
    }
    tokens = [@tokens, token]
    remaining = bytes.from_text(remaining)[found[0].end..] as Str
  }

  Ok(tokens)
}

pure marker_atom(tokens: List[MarkerToken], start: Int) -> Result[MarkerPart] {
  fail "invalid requirement marker" when start >= tokens.len()
  if tokens[start].text == "(" {
    let inner = marker_or(tokens, start + 1)?
    fail "invalid requirement marker" when inner.next >= tokens.len() or tokens[inner.next].text != ")"
    let grouped = if inner.complex { "(" + inner.text + ")" } else { inner.text }
    return Ok(MarkerPart(inner.next + 1, grouped, false))
  }

  let left = tokens[start]
  let variables = [
    "python_version",
    "python_full_version",
    "os_name",
    "os.name",
    "sys_platform",
    "sys.platform",
    "platform_release",
    "platform_system",
    "platform_version",
    "platform.version",
    "platform_machine",
    "platform.machine",
    "platform_python_implementation",
    "platform.python_implementation",
    "python_implementation",
    "implementation_name",
    "implementation_version",
    "extra",
    "extras",
    "dependency_groups",
  ]
  fail "invalid requirement marker" unless left.kind == "literal" or (left.kind == "word" and left.text in variables)
  var index = start + 1
  fail "invalid requirement marker" when index >= tokens.len()
  var operator = tokens[index].text
  if operator == "not" {
    index = index + 1
    fail "invalid requirement marker" when index >= tokens.len() or tokens[index].text != "in"
    operator = "not in"
  } else {
    fail "invalid requirement marker" unless tokens[index].kind == "operator" or operator == "in"
  }

  index = index + 1
  fail "invalid requirement marker" when index >= tokens.len()
  let right = tokens[index]
  fail "invalid requirement marker" unless right.kind == "literal" or (right.kind == "word" and right.text in variables)
  var left_text = left.text
  var right_text = right.text
  for alias in [
    "os.name",
    "sys.platform",
    "platform.version",
    "platform.machine",
    "platform.python_implementation",
    "python_implementation",
  ] {
    let normalized = if alias == "python_implementation" {
      "platform_python_implementation"
    } else {
      alias.replace(".", with: "_")
    }
    if left_text == alias { left_text = normalized }
    if right_text == alias { right_text = normalized }
  }

  if left_text == "extra" and right.kind == "literal" {
    right_text = "\"" + normalize(right.text[1..right.text.count_chars() - 1]) + "\""
  }

  if right_text == "extra" and left.kind == "literal" {
    left_text = "\"" + normalize(left.text[1..left.text.count_chars() - 1]) + "\""
  }

  Ok(MarkerPart(index + 1, left_text + " " + operator + " " + right_text, false))
}

pure marker_and(tokens: List[MarkerToken], start: Int) -> Result[MarkerPart] {
  var current = marker_atom(tokens, start)?
  while current.next < tokens.len() and tokens[current.next].text == "and" {
    let next = marker_atom(tokens, current.next + 1)?
    current = MarkerPart(next.next, current.text + " and " + next.text, true)
  }

  Ok(current)
}

pure marker_or(tokens: List[MarkerToken], start: Int) -> Result[MarkerPart] {
  var current = marker_and(tokens, start)?
  while current.next < tokens.len() and tokens[current.next].text == "or" {
    let next = marker_and(tokens, current.next + 1)?
    current = MarkerPart(next.next, current.text + " or " + next.text, true)
  }

  Ok(current)
}

pure outer_group(text: Str) -> Bool {
  return false when ! text.starts_with("(") or ! text.ends_with(")")
  let characters = [char for char in text]
  var quote = ""
  var depth = 0
  for index, char in characters {
    guard quote == "" else {
      if char == quote { quote = "" }
      continue
    }
    if char in ["'", "\""] {
      quote = char
      continue
    }

    if char == "(" { depth = depth + 1 }
    if char == ")" {
      depth = depth - 1
      return false when depth == 0 and index < characters.len() - 1
    }
  }

  depth == 0
}

## Validate and normalize an environment marker.
export pure marker(source: Str) -> Result[Str, Error] {
  let tokens = marker_tokens(source)?
  fail "requirement marker is too complex" when tokens.len() > 256
  let parsed = marker_or(tokens, 0)?
  fail "invalid requirement marker" unless parsed.next == tokens.len()
  var rendered = parsed.text
  while outer_group(rendered) { rendered = rendered[1..rendered.count_chars() - 1] }
  Ok(rendered)
}

## Parse a requirement declaration, retaining normalized version constraints.
export pure parse(source: Str) -> Result[Requirement, Error] {
  let text = source.trim()
  let pattern = rx"^([A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?)(?:\s*\[[A-Za-z0-9._,\-\s]*\])?\s*(.*)$"
  let captures = pattern.captures(text)
  fail "invalid requirement" when captures.is_empty()
  let display = captures[1]
  let extras_match = rx"^[A-Za-z0-9][A-Za-z0-9._-]*\s*\[([^]]*)\]".captures(text)
  if ! extras_match.is_empty() and extras_match[1].trim() != "" {
    for extra in extras_match[1].split(",") {
      fail "invalid requirement extras" unless rx"^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$".matches(extra.trim())
    }
  }

  let name = normalize(display)
  let remainder = captures[2].trim()
  var body = ""
  var marker_text = ""
  if remainder.starts_with("@") {
    let direct = rx"^@\s*(\S+)(?:\s+;\s*(.*))?$".captures(remainder)
    fail "invalid requirement URL" when direct.is_empty()
    body = "@" + direct[1]
    marker_text = direct[2]
    fail "invalid requirement marker" when rx"\s;\s*$".matches(remainder)
  } else {
    let parts = rx"^([^;]*)(?:;(.*))?$".captures(remainder)
    fail "invalid requirement" when parts.is_empty()
    body = parts[1].trim()
    marker_text = parts[2].trim()
    fail "invalid requirement marker" when ";" in remainder and marker_text == ""
  }

  var url = null
  var specifier = null
  if body.starts_with("@") {
    let target = body[1..].trim()
    fail "invalid requirement URL" when target == "" or " " in target
    url = target
  } else {
    let stripped = if body.starts_with("(") and body.ends_with(")") {
      body[1..body.count_chars() - 1].trim()
    } else {
      body
    }
    if stripped != "" {
      var specs = []
      let pieces = stripped.split(",")
      for position, part in pieces {
        let item = part.trim()
        continue when item == "" and position == pieces.len() - 1
        let expression = rx"^(===|~=|==|!=|<=|>=|<|>)\s*([^\s,]+)$"
        let match_value = expression.captures(item)
        fail "invalid requirement specifier" when match_value.is_empty()
        fail "invalid requirement specifier" unless dependency_versions.valid_specifier(match_value[1], match_value[2])
        let normalized = match_value[1] + match_value[2]
        if normalized not in specs { specs = [@specs, normalized] }
      }

      specs = specs |> sort |> collect()
      specifier = specs.join(",")
    }
  }

  let condition = if marker_text == "" { null } else { marker(marker_text)? }
  Ok(Requirement(name:, display:, specifier:, marker: condition, url:))
}
