##! Derive literal GitHub Actions check names from workflow jobs and matrices.
use fleet.intent
use workflows

type Object = Map[Str, Any]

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

type Cell = {value: Any, date: Bool, special: Str?, source: Int}

type Combination = {values: Map[Cell], order: List[Str]}

const reference = rx"(?u)\$\{\{\s*matrix\.([A-Za-z0-9_-]+(?:\.[A-Za-z_][A-Za-z0-9_-]*)?)\s*\}\}"
const radix_integer = rx"^[+-]?0[xob][0-9a-fA-F_]+$"
const decimal_integer = rx"^[+-]?[0-9][0-9_]*$"
const nonfinite = rx"(?i)^[+-]?\.(?:inf|nan)$"
const date = rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:$|[Tt \t])"

pure obj(raw: Any) -> Object? { if let Ok(value) = raw.require(Object) { value } else { null } }

pure field(row: Object, key: Str) -> Any { intent.field(row, key) }

pure resolved(nodes: List[Node], index: Int) -> Int { nodes[index].target ?? index }

pure entry_name(nodes: List[Node], entry: Entry) -> Str { nodes[resolved(nodes, entry.key)].text }

pure put(nodes: List[Node], items: List[Entry], entry: Entry) -> List[Entry] {
  let name = entry_name(nodes, entry)
  var found = false
  let result: List[Entry] = collect {
    for item in items {
      if entry_name(nodes, item) == name {
        yield entry
        found = true
      } else {
        yield item
      }
    }

    yield entry unless found
  }
  result
}

pure flattened(nodes: List[Node], index: Int, depth: Int) -> List[Entry] {
  return [] when depth > 100
  let node = nodes[resolved(nodes, index)]
  return [] unless node.kind == "mapping"
  var result: List[Entry] = []
  for entry in node.entries {
    let key = nodes[resolved(nodes, entry.key)]
    continue unless key.text == "<<" and key.style == "plain"
    let value = nodes[resolved(nodes, entry.value)]
    let merged = if value.kind == "sequence" { value.items } else { [entry.value] }
    var position = merged.len()
    while position > 0 {
      position -= 1
      for inner in flattened(nodes, merged[position], depth + 1) { result = put(nodes, result, inner) }
    }
  }

  for entry in node.entries {
    let key = nodes[resolved(nodes, entry.key)]
    if key.text != "<<" or key.style != "plain" { result = put(nodes, result, entry) }
  }

  result
}

pure child(nodes: List[Node], index: Int, key: Str) -> Int? {
  for entry in flattened(nodes, index, 0) {
    let k = nodes[resolved(nodes, entry.key)]
    return entry.value when k.kind == "scalar" and k.text == key
  }

  null
}

pure keys(nodes: List[Node], index: Int) -> Result[List[Str], Error] {
  let node = nodes[resolved(nodes, index)]
  fail "not a mapping" unless node.kind == "mapping"
  let result = collect {
    for entry in flattened(nodes, index, 0) {
      let key = nodes[resolved(nodes, entry.key)]
      fail "non-string key" when key.kind != "scalar" or (key.style == "plain" and ((key.tag == null and date.matches(
        key.text,
      )) or special_value(key) != null))
      yield key.text
    }
  }
  Ok(result)
}

pure convert_radix(digits: Str, base: Int) -> Str? {
  let alphabet = "0123456789abcdef"
  var output = "0"
  for char in digits.lower() {
    continue when char == "_"
    guard let value = alphabet.find(char) else { return null }
    return null when value >= base
    var carry = value
    var next = ""
    var position = output.byte_len()
    while position > 0 {
      position -= 1
      let digit = output[position..position + 1] as Int
      let sum = digit * base + carry
      next = f"{sum % 10}" + next
      carry = sum / 10
    }

    while carry > 0 {
      next = f"{carry % 10}" + next
      carry = carry / 10
    }

    output = next
  }

  while output.starts_with("0") and output.byte_len() > 1 { output = output[1..] }
  output
}

pure oversized(node: Node) -> Str? {
  return null unless node.kind == "scalar" and node.style == "plain" and (node.tag == null or node.tag == "tag:yaml.org,2002:int")
  var digits = node.text.replace("_", with: "")
  let negative = digits.starts_with("-")
  if digits.starts_with("+") or negative { digits = digits[1..] }
  if radix_integer.matches(node.text) {
    let prefix = digits[1..2]
    let base = if prefix == "x" { 16 } else if prefix == "o" { 8 } else { 2 }
    guard let converted = convert_radix(digits[2..], base) else { return null }
    digits = converted
  } else {
    return null unless decimal_integer.matches(node.text)
  }

  while digits.starts_with("0") and digits.byte_len() > 1 { digits = digits[1..] }
  let value = (if negative { "-" } else { "" }) + digits
  if value.parse_int() is Err(_) { value } else { null }
}

pure special_value(node: Node) -> Str? {
  if let number = oversized(node) { return "big:" + number }
  if node.kind == "scalar" and node.style == "plain" and (node.tag == null or node.tag == "tag:yaml.org,2002:float") and nonfinite.matches(
    node.text,
  ) {
    let lower = node.text.lower()
    return if "nan" in lower { "nan" } else if lower.starts_with("-") { "-inf" } else { "inf" }
  }

  null
}

pure cell(nodes: List[Node], index: Int, value: Any) -> Cell {
  let node = nodes[resolved(nodes, index)]
  let special = special_value(node)
  {
    source: index,
    value,
    date: node.kind == "scalar" and node.style == "plain" and node.tag == null and date.matches(node.text),
    special,
  }
}

pure entries(nodes: List[Node], matrix: Object, matrix_node: Int, name: Str) -> Result[List[Combination], Error] {
  let raw = field(matrix, name)
  return Ok([]) when raw == null
  guard let items = raw.require(List[Any]) else { fail "matrix entries must be a sequence" }
  guard let source = child(nodes, matrix_node, name) else { fail "matrix entry source missing" }
  let sequence = nodes[resolved(nodes, source)]
  fail "matrix entries must be a sequence" unless sequence.kind == "sequence" and sequence.items.len() == items.len()
  let result: List[Combination] = collect {
    for index, value in items {
      guard let row = obj(value) else { fail "matrix entry must be a mapping" }
      let location = sequence.items[index]
      let order = keys(nodes, location)?
      var cells: Map[Cell] = {}
      for key in order {
        guard key in row else { fail "matrix entry key is not a string" }
        guard let element = child(nodes, location, key) else { fail "matrix entry value missing" }
        cells = cells.set(key, cell(nodes, element, field(row, key)))
      }

      yield {values: cells, order}
    }
  }
  Ok(result)
}

pure numeric(value: Any) -> Float? {
  if let Ok(flag) = value.require(Bool) { return if flag { 1.0 } else { 0.0 } }
  if let Ok(number) = value.require(Int) { return number.float() }
  if let Ok(number) = value.require(Float) { return number }
  null
}

pure integer(value: Any) -> Int? {
  if let Ok(flag) = value.require(Bool) { return if flag { 1 } else { 0 } }
  if let Ok(number) = value.require(Int) { return number }
  null
}

pure equal(left: Any, right: Any) -> Bool {
  let left_int = integer(left)
  let right_int = integer(right)
  return left_int == right_int when left_int != null and right_int != null
  if left_int != null {
    if let Ok(number) = right.require(Float) {
      guard let floor = number.floor() else { return false }
      return floor == left_int and number == left_int.float()
    }
  }

  if right_int != null {
    if let Ok(number) = left.require(Float) {
      guard let floor = number.floor() else { return false }
      return floor == right_int and number == right_int.float()
    }
  }

  let a = numeric(left)
  let b = numeric(right)
  return a == b when a != null and b != null
  if let Ok(items) = left.require(List[Any]) {
    guard let others = right.require(List[Any]) else { return false }
    return false unless items.len() == others.len()
    for index, item in items { guard equal(item, others[index]) else { return false } }
    return true
  }

  if let left_row = obj(left) {
    guard let right_row = obj(right) else { return false }
    return false unless left_row.len() == right_row.len()
    for {key, value} in left_row { return false when key not in right_row or ! equal(value, field(right_row, key)) }
    return true
  }

  left == right
}

pure cell_equal(left: Cell, right: Cell) -> Bool {
  if left.special != null or right.special != null {
    if let left_special = left.special {
      if left_special.starts_with("big:") {
        if let right_special = right.special { return left_special == right_special }
        if let Ok(number) = right.value.require(Float) {
          return (number.format_number("f", precision: 0) ?? "") == left_special[4..]
        }

        return false
      }

      return left_special != "nan" and left_special == right.special
    }

    return cell_equal(right, left)
  }

  left.date == right.date and equal(left.value, right.value)
}

pure python_float(number: Float) -> Str {
  let original = f"{number}"
  return original.lower() when original in ["inf", "-inf", "NaN"]
  let negative = original.starts_with("-")
  let unsigned = if negative { original[1..] } else { original }
  let parts = unsigned.split(".")
  let whole = parts[0]
  let fraction = if parts.len() > 1 { parts[1] } else { "" }
  var exponent = whole.byte_len() - 1
  var digits = whole + fraction
  if whole == "0" and fraction != "" {
    var zeroes = 0
    for character in fraction {
      guard character == "0" else { break }
      zeroes += 1
    }

    exponent = 0 - zeroes - 1
    digits = fraction[zeroes..]
  }

  if digits != "" and (exponent >= 16 or exponent < -4) {
    while digits.ends_with("0") and digits.byte_len() > 1 { digits = digits[0..digits.byte_len() - 1] }
    let mantissa = digits[0..1] + (if digits.byte_len() > 1 { "." + digits[1..] } else { "" })
    let sign = if exponent < 0 { "-" } else { "+" }
    let magnitude = if exponent < 0 { 0 - exponent } else { exponent }
    let amount = if magnitude < 10 { f"0{magnitude}" } else { f"{magnitude}" }
    return (if negative { "-" } else { "" }) + mantissa + "e" + sign + amount
  }

  if "." not in original { original + ".0" } else { original }
}

pure combinations(nodes: List[Node], job: Object, job_node: Int) -> Result[List[Combination]?, Error] {
  let strategy = field(job, "strategy")
  return Ok([]) when strategy == null
  guard let policy = obj(strategy) else { fail "strategy must be a mapping" }
  let raw = field(policy, "matrix")
  return Ok([]) when raw == null
  return Ok(null) when raw is Str and r"${{" in raw
  guard let matrix = obj(raw) else { fail "matrix must be a mapping" }
  guard let strategy_node = child(nodes, job_node, "strategy") else { fail "strategy source missing" }
  guard let matrix_node = child(nodes, strategy_node, "matrix") else { fail "matrix source missing" }
  let order = keys(nodes, matrix_node)?
  let axes = [key for key in order if key not in ["include", "exclude"]]
  var combos: List[Combination] = []
  if ! axes.is_empty() { combos = [{values: {}, order: []}] }
  for axis in axes {
    guard axis in matrix else { fail "matrix axis key is not a string" }
    let items = field(matrix, axis)
    return Ok(null) when items is Str and r"${{" in items
    guard let values = items.require(List[Any]) else { fail "matrix axis must be a sequence" }
    guard let axis_node = child(nodes, matrix_node, axis) else { fail "matrix axis source missing" }
    let node = nodes[resolved(nodes, axis_node)]
    fail "matrix axis must be a sequence" unless node.kind == "sequence" and node.items.len() == values.len()
    let next: List[Combination] = collect {
      for combo in combos {
        for index, value in values {
          yield {values: combo.values.set(axis, cell(nodes, node.items[index], value)), order: [@combo.order, axis]}
        }
      }
    }
    combos = next
  }

  for excluded in entries(nodes, matrix, matrix_node, "exclude")? {
    let keep: List[Combination] = collect {
      for combo in combos {
        var matches = true
        for key in excluded.order {
          if key not in combo.values or ! cell_equal(combo.values[key], excluded.values[key]) { matches = false }
        }

        yield combo unless matches
      }
    }
    combos = keep
  }

  var appended: List[Combination] = []
  for included in entries(nodes, matrix, matrix_node, "include")? {
    var matches = false
    var result: List[Combination] = []
    for combo in combos {
      var agrees = ! axes.is_empty()
      for key in included.order {
        if key in axes and ! cell_equal(combo.values[key], included.values[key]) { agrees = false }
      }

      if agrees {
        matches = true
        var values = combo.values
        var names = combo.order
        for key in included.order {
          if key not in values { names += [key] }
          values = values.set(key, included.values[key])
        }

        result += [{values, order: names}]
      } else {
        result += [combo]
      }
    }

    combos = result
    if ! matches { appended += [included] }
  }

  Ok([@combos, @appended])
}

pure render(item: Cell) -> Result[Str, Error] {
  fail "date is not a scalar" when item.date
  if let special = item.special { return Ok(if special.starts_with("big:") { special[4..] } else { special }) }
  let value = item.value
  return Ok("") when value == null
  if let Ok(flag) = value.require(Bool) { return Ok(if flag { "true" } else { "false" }) }
  if let Ok(number) = value.require(Int) { return Ok(f"{number}") }
  if let Ok(number) = value.require(Float) { return Ok(python_float(number)) }
  guard let result = value.require(Str) else { fail "matrix value is not scalar" }
  fail "dynamic matrix value" when r"${{" in result
  Ok(result)
}

pure expand(template: Str, combo: Combination, nodes: List[Node]) -> Result[Str?, Error] {
  var output = ""
  var previous = 0
  for hit in reference.find(template) {
    let groups = reference.captures(hit.text)
    let parts = groups[1].split(".")
    let key = parts[0]
    guard key in combo.values else { fail "unknown matrix reference" }
    var item = combo.values[key]
    if let [_, member] = parts {
      guard let fields = obj(item.value) else { fail "matrix member needs an object" }
      guard let index = child(nodes, item.source, member) else { fail "unknown matrix member" }
      item = cell(nodes, index, fields.get(member)?)
    }
    output += template.byte_slice(previous, length: hit.start - previous) + render(item)?
    previous = hit.end
  }

  output += template.byte_slice(previous)
  let literal = rx"\$\{\{\s*(?:github|inputs)\.[A-Za-z_][A-Za-z0-9_-]*\s*\}\}".replace(output, with: "")
  fail "dynamic name" when r"${{" in literal
  return Ok(null) when literal != output
  Ok(output)
}

type Edit = {start: Int, end: Int, replacement: Str}

pure offset(source: Str, line: Int, column: Int) -> Int {
  var position = 0
  var current = 1
  while current < line and position < source.count_chars() {
    let character = source[position..position + 1]
    position += 1
    if character == "\r" {
      if position < source.count_chars() and source[position..position + 1] == "\n" { position += 1 }
      current += 1
    } else if character == "\n" {
      current += 1
    }
  }

  position + column - 1
}

pure reverse(edit: Edit) -> Int { 0 - edit.start }

pure sanitized(source: Str, nodes: List[Node]) -> Str {
  var marker = "__repomod_scalar__"
  while marker in source { marker += "_" }
  let edits: List[Edit] = collect {
    for node in nodes {
      if let special = special_value(node) {
        let start = offset(source, node.line, node.column)
        if node.tag != null {
          var cursor = start
          var searching = true
          while cursor > 0 and searching {
            while cursor > 0 and source[cursor - 1..cursor] in [" ", "\t"] { cursor -= 1 }
            let end = cursor
            while cursor > 0 and source[cursor - 1..cursor] not in [" ", "\t", "\r", "\n", "[", ",", "{"] {
              cursor -= 1
            }

            let prefix = source[cursor..end]
            if prefix.starts_with("!") {
              yield {start: cursor, end, replacement: ""}
              searching = false
            } else if ! prefix.starts_with("&") {
              searching = false
            }
          }
        }

        yield {start, end: offset(source, node.end_line, node.end_column), replacement: "\"" + marker + special + "\""}
      }
    }
  }
  var result = source
  for edit in (edits |> sort-by(reverse) |> collect()) {
    result = result[0..edit.start] + edit.replacement + result[edit.end..]
  }

  result
}

type JobNames = {names: Set[Str], dynamic: Bool}

pure document(source: Str, reserved: Str? = null) -> Result[JobNames, Error] {
  let documents = yaml.source(source)?
  fail "workflow needs one document" unless documents.len() == 1 and ! documents[0].is_empty()
  let nodes = documents[0]
  let raw = yaml.decode(sanitized(source, nodes))?
  guard let doc = obj(raw) else { fail "workflow is not a mapping" }
  guard let jobs = obj(field(doc, "jobs")) else { fail "jobs is not a mapping" }
  guard let job_nodes = child(nodes, 0, "jobs") else { fail "jobs source missing" }
  var names: Set[Str] = set.from([])
  var dynamic = false
  for id in keys(nodes, job_nodes)? {
    guard let job = obj(field(jobs, id)) else { fail "job is not a mapping" }
    guard let job_node = child(nodes, job_nodes, id) else { fail "job source missing" }
    if let check = reserved {
      if id == check or field(job, "name") == check { names = names.add(check) }
    }
    if "uses" in job {
      dynamic = true
      continue
    }
    let raw_name = field(job, "name")
    # An unnamed matrix job keeps its id and may append a parenthesized suffix.
    if let check = reserved {
      continue when "name" not in job and ! check.starts_with(f"{id} (")
    }
    if let name_node = child(nodes, job_node, "name") {
      let value = cell(nodes, name_node, raw_name)
      fail "job name is not a string" when value.date or value.special != null
    }

    let name = if raw_name == null { null } else { raw_name.require(Str)? }
    guard let combos = combinations(nodes, job, job_node)? else {
      dynamic = true
      continue
    }
    if combos.is_empty() {
      let value = if let value = name { expand(value, {values: {}, order: []}, nodes)? } else { id }
      if let check = value { names = names.add(check) } else { dynamic = true }
    } else {
      for combo in combos {
        let value = if let value = name {
          expand(value, combo, nodes)?
        } else {
          var parts = [render(combo.values[key])? for key in combo.order]
          f"{id} ({parts.join(", ")})"
        }
        if let check = value { names = names.add(check) } else { dynamic = true }
      }
    }
  }

  Ok({names, dynamic})
}

## Static job names after matrix expansion. Unresolved expressions confer no proof of uniqueness.
export pure declares_check(source: Str, name: Str) -> Result[Bool, Error] {
  Ok(name in document(source, reserved: name)?.names)
}

## Return static names only when they resolve every required context or the inventory is complete.
export proc produced_check_names(root: Path, required: List[Str] = []) [fs, error] -> Result[Set[Str]?, Error] {
  let listed = workflows.files(root, "", "", false)
  guard let files = listed else { return Ok(null) }
  return Ok(null) when ! files.problems.is_empty() or files.paths.is_empty()
  var result: Set[Str] = set.from([])
  var dynamic = false
  for relative in files.paths {
    guard let source = (root / relative).read_text() else { return Ok(null) }
    guard let jobs = document(source) else { return Ok(null) }
    dynamic = dynamic or jobs.dynamic
    for name in jobs.names { result = result.add(name) }
  }
  if dynamic {
    return Ok(null) when required.is_empty()
    for name in required { return Ok(null) unless name in result }
  }

  Ok(result)
}
