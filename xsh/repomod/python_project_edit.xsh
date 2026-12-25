##! Update Python project metadata while retaining unrelated TOML text.

use jsonout
use ownedpolicy
use python_requirements

## Python tooling managed by the fleet.
export const tools = ["uv", "ruff", "ty"]

type Object = Map[Str, Any]

type Section = {start: Int, end: Int}

pure lines(source: Str) -> List[Str] {
  var offset = 0
  let result: List[Str] = collect {
    for hit in rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".find(source) {
      let end = source.byte_slice(0, hit.end).count_chars()
      yield source[offset..end]
      offset = end
    }

    yield source[offset..] when offset < source.count_chars()
  }
  result
}

pure section_name(line: Str) -> Str? {
  let pattern = rx"^\[([^]]+)\][ \t]*(?:#.*)?(?:\r?\n)?$"
  if pattern.matches(line) { pattern.captures(line)[1] } else { null }
}

pure section(items: List[Str], name: Str) -> Section? {
  var start = null
  for index in range(items.len()) {
    let header = section_name(items[index])
    continue when header == null
    return Section(start:, end: index) when start != null
    if header == name { start = index }
  }

  if start == null { null } else { Section(start:, end: items.len()) }
}

pure suffix(source: Str) -> Str { if source == "" or source.ends_with("\n") { "" } else { "\n" } }

pure insert_lines(items: List[Str], at: Int, added: List[Str]) -> List[Str] {
  if at > 0 and ! items[at - 1].ends_with("\n") {
    return [@items[..at - 1], items[at - 1] + "\n", @added, @items[at..]]
  }

  [@items[..at], @added, @items[at..]]
}

pure set_string(source: Str, name: Str, key: Str, value: Str) -> Str {
  let items = lines(source)
  let location = section(items, name)
  if location == null { return source + suffix(source) + f"\n[{name}]\n{key} = " + jsonout.string(value) + "\n" }
  let assignment = regex.compile(f"^([ \t]*{key}[ \t]*=[ \t]*)(.*)$") ?? rx"^$"
  for index in range(location.start + 1, location.end) {
    let original = items[index]
    let newline = if original.ends_with("\r\n") { "\r\n" } else if original.ends_with("\n") { "\n" } else { "" }
    let body = original[..original.count_chars() - newline.count_chars()]
    continue unless assignment.matches(body)
    let pieces = assignment.captures(body)
    let comments = rx"[ \t]+#.*$".find(pieces[2])
    let comment = if comments.is_empty() { "" } else { " " + comments[0].text.trim() }
    let replacement = pieces[1] + jsonout.string(value) + comment + newline
    return [@items[..index], replacement, @items[index + 1..]].join("")
  }

  insert_lines(items, location.end, [f"{key} = " + jsonout.string(value) + "\n"]).join("")
}

pure tool_lines(versions: Map[Str, Str], present: List[Str]) -> Result[List[Str], Error] {
  let result: List[Str] = collect {
    for name in tools {
      continue when name in present
      let version = versions.get(name)?
      yield f"    \"{name}=={version}\",\n"
    }
  }
  Ok(result)
}

pure dependency_name(value: Str) -> Str? {
  let pattern = rx"^([A-Za-z0-9][A-Za-z0-9._-]*)(?:\[[^]]*\])?(.*)$"
  return null unless pattern.matches(value)
  rx"[-_.]+".replace(pattern.captures(value)[1], with: "-").lower()
}

pure json_text(value: Str) -> Result[Str, Error] { codec.encode("json", value) }

pure inline_closing(line: Str) -> Int? {
  var quote = ""
  var escaped = false
  var close = null
  for index in range(line.count_chars()) {
    let character = line[index..index + 1]
    if quote == "\"" and character == "\\" and ! escaped {
      escaped = true
      continue
    }

    if quote != "" and character == quote and ! escaped {
      quote = ""
    } else if quote == "" and character in ["'", "\""] {
      quote = character
    } else if quote == "" and character == "#" {
      break
    } else if character == "]" {
      close = index
    }

    escaped = false
  }

  close
}

pure replace_dev_group(source: Str, document: Object, versions: Map[Str, Str]) -> Result[Str, Error] {
  let raw = document.get("dependency-groups") ?? null
  if raw == null {
    let entries = tool_lines(versions, [])?.join("")
    return Ok(source + suffix(source) + "\n[dependency-groups]\ndev = [\n" + entries + "]\n")
  }

  guard let groups = raw.require(Object) else { fail "dependency-groups must be a TOML table to refresh Python tools" }
  let dev = groups.get("dev") ?? null
  if dev != null {
    guard let entries = dev.require(List[Any]) else {
      fail "dependency-groups.dev must be an array of string requirements to refresh Python tools"
    }
    fail "dependency-groups.dev must be an array of string requirements to refresh Python tools" unless [entry for entry in entries if ! (entry is Str)].is_empty()
  }

  let items = lines(source)
  guard let loc = section(items, "dependency-groups") else {
    fail "dependency-groups uses an unsupported TOML representation"
  }
  var found_index = null
  for index in range(loc.start + 1, loc.end) {
    if rx"^[ \t]*dev[ \t]*=[ \t]*\[".matches(items[index]) {
      found_index = index
      break
    }
  }

  if found_index == null {
    let added = ["dev = [\n", @tool_lines(versions, [])?, "]\n"]
    return Ok(insert_lines(items, loc.end, added).join(""))
  }

  let index = found_index
  let first = items[index]
  if ! rx"^[ \t]*dev[ \t]*=[ \t]*\[[ \t]*(?:#.*)?(?:\r?\n)?$".matches(first) {
    let prefix = rx"^[ \t]*dev[ \t]*=[ \t]*".find(first)
    let close = inline_closing(first)
    if prefix.is_empty() or close == null or ! (dev is List[Any]) {
      fail "dependency-groups.dev must be an array of string requirements to refresh Python tools"
    }

    let tail = first[close + 1..]
    fail "dependency-groups.dev must be an array of string requirements to refresh Python tools" unless rx"^[ \t]*(?:#.*)?(?:\r?\n)?$".matches(
      tail,
    )
    let entries = dev.require(List[Any]) ?? []
    var present = []
    var rewritten = []
    for raw_entry in entries {
      let value = raw_entry.require(Str) ?? ""
      let name = dependency_name(value)
      if name == null or name not in versions {
        rewritten += [value]
        continue
      }

      continue when name in present
      present += [name]
      let version = versions.get(name)?
      rewritten += [f"{name}=={version}"]
    }

    for name in tools {
      continue when name in present
      let version = versions.get(name)?
      rewritten += [f"{name}=={version}"]
    }

    var encoded = [json_text(value)? for value in rewritten]
    let replacement = prefix[0].text + "[" + encoded.join(", ") + "]" + tail
    return Ok([@items[..index], replacement, @items[index + 1..]].join(""))
  }

  var closing = null
  for candidate in range(index + 1, loc.end) {
    if rx"^[ \t]*\]".matches(items[candidate]) {
      closing = candidate
      break
    }
  }

  guard let end = closing else { fail "dependency-groups.dev array is unterminated" }
  var present = []
  var rewritten = []
  let entry_pattern = rx"^([ \t]*)(['\x22])([^'\x22]*)(['\x22])([ \t]*,?[ \t]*(?:#.*)?(?:\r?\n)?)$"
  for line in items[index + 1..end] {
    guard entry_pattern.matches(line) else {
      rewritten += [line]
      continue
    }
    let parts = entry_pattern.captures(line)
    if parts[2] != parts[4] or parts[3] == "" {
      rewritten += [line]
      continue
    }

    let name = dependency_name(parts[3])
    if name == null or name not in versions {
      rewritten += [line]
      continue
    }

    let comment = rx"#.*".find(parts[5])
    if name in present {
      if ! comment.is_empty() { rewritten += [parts[1] + comment[0].text + "\n"] }
      continue
    }

    present += [name]
    let ending = if comment.is_empty() { "," } else { ", " + comment[0].text }
    let version = versions.get(name)?
    rewritten += [parts[1] + parts[2] + f"{name}=={version}" + parts[2] + ending + "\n"]
  }

  rewritten += tool_lines(versions, present)?
  Ok([@items[..index + 1], @rewritten, @items[end..]].join(""))
}

## Update the Python floor, tool settings and development pins in a pyproject.
export pure update(source: Str, versions: Map[Str, Str], requirement: Str) -> Result[Str, Error] {
  let decoded = codec.decode("toml", source) ?? { fail f"pyproject.toml is invalid TOML: {.message}" }
  guard let document = decoded.require(Object) else { fail "pyproject.toml is invalid TOML: expected a table" }
  var updated = set_string(source, "project", "requires-python", requirement)
  updated = set_string(updated, "tool.ruff", "target-version", python_requirements.ruff_target())
  updated = set_string(updated, "tool.ty.environment", "python-version", python_requirements.floor)
  replace_dev_group(updated, document, versions)
}

## Produce a pyproject for an unpackaged repository.
export pure skeleton(repository: Str, versions: Map[Str, Str]) -> Result[Str, Error] {
  let name = repository.split("/")[-1]
  if ! rx"^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$".matches(name) {
    let shown = ownedpolicy.repr(name)
    fail f"repository name {shown} is not a valid Python project name"
  }

  let entries = tool_lines(versions, [])?.join("")
  Ok(
    "[project]\nname = " + jsonout.string(name) + "\nversion = \"0.0.0\"\nrequires-python = \">=" + python_requirements.floor + "\"\ndependencies = []\n\n[tool.uv]\npackage = false\n\n[dependency-groups]\ndev = [\n" + entries + "]\n\n[tool.ruff]\ntarget-version = \"" + python_requirements.ruff_target() + "\"\n\n[tool.ty.environment]\npython-version = \"" + python_requirements.floor + "\"\n",
  )
}
