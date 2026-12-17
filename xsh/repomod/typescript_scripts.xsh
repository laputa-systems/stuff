##! Inspect and repair package script commands without reformatting JSON.

use fleet.intent

const npm_run = rx"(?u)(^|[;&|()]\s*)((?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*)npm\s+run\b"

enum Quote { Plain, Single, Double }

type Edit = {start: Int, end: Int, value: Str}

type Scan = {end: Int, edits: List[Edit]}

type Quoted = {end: Int, value: Str}

## Tokenize shell script commands using POSIX quoting and command separators.
export pure commands(source: Str) -> Result[List[List[Str]], Error] {
  let chars = [ch for ch in source]
  var quote: Quote = .Plain
  var word = ""
  var active = false
  var group = []
  var groups = []
  var index = 0
  while index < chars.len() {
    let ch = chars[index]
    index += 1
    if quote == .Single {
      if ch == "'" { quote = .Plain } else { word += ch }
      continue
    }

    if quote == .Double {
      if ch == "\"" {
        quote = .Plain
      } else if ch == "\\" {
        fail "No escaped character" when index >= chars.len()
        let next = chars[index]
        index += 1
        if next not in ["\"", "\\"] { word += "\\" }
        word += next
      } else {
        word += ch
      }

      continue
    }

    if ch == "#" {
      if active {
        group += [word]
        word = ""
        active = false
      }

      while index < chars.len() and chars[index] != "\n" { index += 1 }
      if index < chars.len() { index += 1 }
      continue
    }

    if ch in [";", "&", "|", "(", ")"] {
      if active {
        group += [word]
        word = ""
        active = false
      }

      if ! group.is_empty() {
        groups += [group]
        group = []
      }

      continue
    }

    if rx"(?u)^\s$".matches(ch) {
      if active {
        group += [word]
        word = ""
        active = false
      }
    } else if ch == "'" {
      quote = .Single
      active = true
    } else if ch == "\"" {
      quote = .Double
      active = true
    } else if ch == "\\" {
      fail "No escaped character" when index >= chars.len()
      word += chars[index]
      index += 1
      active = true
    } else {
      word += ch
      active = true
    }
  }

  fail "No closing quotation" unless quote == .Plain
  if active { group += [word] }
  if ! group.is_empty() { groups += [group] }
  Ok(groups)
}

## Recognize the authoritative tsrs typecheck invocation.
export pure typecheck(source: Str) -> Result[Bool, Error] {
  for group in commands(source)? {
    let index = if group.len() > 2 and group[0] == "pnpm" and group[1] == "exec" { 2 } else { 0 }
    return Ok(true) when group[index] == "tsrs" and "--noEmit" in group[index + 1..]
  }

  Ok(false)
}

## Expand pnpm run references from the check script without looping on cycles.
export pure expanded(scripts: intent.Object) -> Result[Str?, Error] {
  var pending = ["check"]
  var visited: Set[Str] = set.empty()
  var output = []
  while ! pending.is_empty() {
    let name = pending[-1]
    pending = pending[..pending.len() - 1]
    continue when name in visited
    guard let command = intent.field(scripts, name).require(Str) else { continue }
    visited = visited.add(name)
    output += [command]
    for group in commands(command)? {
      if group.len() >= 3 and group[0] == "pnpm" and group[1] == "run" { pending += [group[2]] }
    }
  }

  if output.is_empty() { Ok(null) } else { Ok(output.join("; ")) }
}

## Whether a check script invokes both lint and typecheck.
export pure check_command(source: Str) -> Result[Bool, Error] {
  var lint = false
  var typed = typecheck(source)?
  for group in commands(source)? {
    if group[0] == "oxlint" or (group.len() >= 3 and group[0..3] in [
      ["pnpm", "exec", "oxlint"],
      ["pnpm", "run", "lint"],
      ["npm", "run", "lint"],
    ]) or (group.len() >= 2 and group[0..2] == ["pnpm", "lint"]) {
      lint = true
    }

    if (group.len() >= 3 and group[0..3] in [["pnpm", "run", "typecheck"], ["npm", "run", "typecheck"]]) or (group.len() >= 2 and group[0..2] == [
      "pnpm",
      "typecheck",
    ]) {
      typed = true
    }
  }

  Ok(lint and typed)
}

## Identify a forbidden executable and whether its npm run invocation is repairable.
export pure forbidden(source: Str) -> Result[List[List[Str]], Error] {
  let result = collect {
    for group in commands(source)? {
      var index = 0
      while index < group.len() and (group[index] in ["!", "if", "then", "else", "elif", "do", "while", "until"] or rx"^[A-Za-z_][A-Za-z0-9_]*=".matches(
        group[index],
      )) { index += 1 }

      continue when index >= group.len()
      if group[index] == "env" {
        index += 1
        while index < group.len() and group[index].starts_with("-") { index += 1 }
        while index < group.len() and rx"^[A-Za-z_][A-Za-z0-9_]*=".matches(group[index]) { index += 1 }
      }

      continue when index >= group.len()
      let name = group[index]
      continue unless name in ["npm", "npx", "bun", "bunx", "deno", "vp"]
      let fixable = name == "npm" and index + 1 < group.len() and group[index + 1] == "run" and npm_run.matches(source)
      yield [name, if fixable { "yes" } else { "no" }]
    }
  }
  Ok(result)
}

pure space(chars: List[Str], start: Int) -> Int {
  var index = start
  while index < chars.len() and rx"(?u)^\s$".matches(chars[index]) { index += 1 }
  index
}

pure quoted(chars: List[Str], start: Int) -> Quoted? {
  return null unless start < chars.len() and chars[start] == "\""
  var index = start + 1
  var escaped = false
  while index < chars.len() {
    let ch = chars[index]
    if escaped {
      escaped = false
    } else if ch == "\\" {
      escaped = true
    } else if ch == "\"" {
      guard let raw = codec.decode("json", chars[start..index + 1].join("")) else { return null }
      guard let value = raw.require(Str) else { return null }
      return {end: index + 1, value}
    }

    index += 1
  }

  null
}

pure scan(chars: List[Str], start: Int, path: List[Str]) -> Result[Scan] {
  var index = space(chars, start)
  return Ok({end: index, edits: []}) when index >= chars.len()
  if chars[index] == "\"" {
    guard let value = quoted(chars, index) else { return Ok({end: index, edits: []}) }
    if path.len() == 2 and path[0] == "scripts" {
      let replaced = npm_run.replace(value.value, with: r"${1}${2}pnpm run")
      if replaced != value.value {
        return Ok({end: value.end, edits: [{start: index, end: value.end, value: codec.encode("json", replaced)?}]})
      }
    }

    return Ok({end: value.end, edits: []})
  }

  if chars[index] == "{" {
    index = space(chars, index + 1)
    var edits = []
    while index < chars.len() and chars[index] != "}" {
      guard let key = quoted(chars, index) else { return Ok({end: chars.len(), edits}) }
      index = space(chars, key.end)
      return Ok({end: chars.len(), edits}) unless index < chars.len() and chars[index] == ":"
      let result = scan(chars, index + 1, [@path, key.value])?
      edits += result.edits
      index = space(chars, result.end)
      if index < chars.len() and chars[index] == "," { index = space(chars, index + 1) } else { break }
    }

    return Ok({end: if index < chars.len() { index + 1 } else { index }, edits})
  }

  if chars[index] == "[" {
    index = space(chars, index + 1)
    var edits = []
    while index < chars.len() and chars[index] != "]" {
      let result = scan(chars, index, path)?
      edits += result.edits
      index = space(chars, result.end)
      if index < chars.len() and chars[index] == "," { index = space(chars, index + 1) } else { break }
    }

    return Ok({end: if index < chars.len() { index + 1 } else { index }, edits})
  }

  while index < chars.len() and chars[index] not in [",", "]", "}"] { index += 1 }
  Ok({end: index, edits: []})
}

## Replace npm run only in package script values and retain all other bytes.
export pure repair(source: Str) -> Result[Str, Error] {
  let chars = [ch for ch in source]
  let result = scan(chars, 0, [])?
  var output = source
  for offset in range(result.edits.len()) {
    let edit = result.edits[result.edits.len() - offset - 1]
    let current = [ch for ch in output]
    output = current[..edit.start].join("") + edit.value + current[edit.end..].join("")
  }

  Ok(output)
}
