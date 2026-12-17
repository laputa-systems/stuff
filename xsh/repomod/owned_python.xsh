##! Plan owned CPython lock and workflow substitutions without writing files.
use fleet.intent
use jsonout
use repomod.actions_pins
use tools_lock

type Object = Map[Str, Any]

## Validated CPython and buildlib policy inputs for an owned-Python rewrite.
export type Context = {minor: Str, pin: actions_pins.Pin, approved: Object}

## Workflow text and original line numbers addressed by a rewrite.
export type Rewrite = {text: Str, install_lines: Set[Int], setup_lines: Set[Int]}

type Site = {setup: Int, install: Int, indent: Str}

type RenderedLock = {existing: Str?, content: Str}

const lock_path = ".github/tools.lock.json"
const downloads = "UV_PYTHON_DOWNLOADS"
const preference = "UV_PYTHON_PREFERENCE"

pure field(data: Object, name: Str) -> Any { intent.field(data, name) }

pure content(existing: Str?, approved: Object) -> Str? {
  let initial: Object = if existing == null {
    {schema: 1, tools: {}}
  } else {
    let parsed = codec.decode("json", existing) ?? { |_| return null }
    parsed.require(Object) ?? { |_| return null }
  }
  return null unless field(initial, "schema") is Int and field(initial, "schema") is 1
  guard let tools = field(initial, "tools").require(Object) else { return null }
  let updated = initial.set("tools", tools.set("cpython", approved))
  let encoded = jsonout.sorted_value(updated, 0) ?? { |_| return null }
  encoded + "\n"
}

proc render_lock(root: Path, approved: Object) [fs, error] -> RenderedLock? {
  let path = root / lock_path
  return null when path.is_symlink() ?? false
  let exists = path.exists() ?? false
  return null when exists and ! (path.is_file() ?? false)
  let existing: Str? = if exists { if let Ok(value) = path.read_text() { value } else { return null } } else { null }
  guard let result = content(existing, approved) else { return null }
  RenderedLock(existing:, content: result)
}

## Resolve approved policy and refuse ambiguous or unsafe lock files.
export proc context(root: Path) [fs, env, error] -> Result[Context?, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = catalog.parent() / "policy"
  guard let approved = tools_lock.read_policy(policy / "tools-lock.toml") else { return Ok(null) }
  guard let cpython = field(approved, "cpython").require(Object) else { return Ok(null) }
  guard let version = field(cpython, "version").require(Str) else { return Ok(null) }
  let parts = version.split(".")
  return Ok(null) when parts.len() < 2 or ! rx"^[0-9]+$".matches(parts[0]) or ! rx"^[0-9]+$".matches(parts[1])
  guard let source = (policy / "actions.toml").read_text() else { return Ok(null) }
  guard let pins = actions_pins.parse(source) else { return Ok(null) }
  guard let pin = pins.get("laputa-systems/buildlib") else { return Ok(null) }
  return Ok(null) when render_lock(root, cpython) == null
  Ok(Context(minor: parts[..2].join("."), pin:, approved: cpython))
}

## Revalidate the lock and distinguish refusal from a valid unchanged plan.
export proc lock_plan_checked(root: Path, context: Context) [fs, error] -> Result[Map[Str, Str]?, Error] {
  guard let rendered = render_lock(root, context.approved) else { return Ok(null) }
  let result: Map[Str, Str] = {}
  return Ok(result) when rendered.existing == rendered.content
  Ok(result.set(lock_path, rendered.content))
}

## Return the lockfile change if the validated on-disk content differs.
export proc lock_plan(root: Path, context: Context) [fs, error] -> Result[Map[Str, Str], Error] {
  Ok(lock_plan_checked(root, context)? ?? {})
}

pure line_parts(text: Str) -> List[Str] {
  let chars = [item for item in text]
  var current = ""
  var index = 0
  let result: List[Str] = collect {
    while index < chars.len() {
      let character = chars[index]
      current += character
      if character == "\r" {
        if index + 1 < chars.len() and chars[index + 1] == "\n" {
          index += 1
          current += "\n"
        }

        yield current
        current = ""
      } else if character == "\n" {
        yield current
        current = ""
      }

      index += 1
    }

    yield current when current != ""
  }
  result
}

pure body(line: Str) -> Str { rx"[\r\n]+$".replace(line, with: "") }

pure eol(line: Str) -> Str {
  if line.ends_with("\r\n") { "\r\n" } else if line.ends_with("\r") { "\r" } else { "\n" }
}

pure indent(line: Str) -> Str {
  let matched = rx"^ *".find(line)
  if matched.is_empty() { "" } else { matched[0].text }
}

pure minor_version(value: Str) -> Str? {
  let pieces = value.split(".")
  return null when pieces.len() < 2 or pieces.len() > 3
  return null when ! [part for part in pieces if ! rx"^[0-9]+$".matches(part)].is_empty()
  pieces[..2].join(".")
}

pure step_end(lines: List[Str], start: Int, width: Int) -> Int {
  var index = start
  while index < lines.len() {
    let line = body(lines[index])
    if line.trim() == "" {
      index += 1
      continue
    }

    return index when indent(line).byte_len() <= width
    index += 1
  }

  index
}

pure setup_match(line: Str) -> List[Str] { rx"^( *)- +uses: +astral-sh/setup-uv@".captures(line) }

pure sites(lines: List[Str], minor: Str) -> List[Site] {
  var found: List[Site] = []
  for index, raw in lines {
    let matched = body(raw) |> setup_match(_)
    continue when matched.is_empty()
    let spaces = matched[1]
    let end = step_end(lines, index + 1, spaces.byte_len())
    let with_python = [
      line
      for line in lines[index + 1..end]
      if body(line).trim() != "" and rx"^[ \t]*python-version[ \t]*:".matches(body(line))
    ]
    continue when ! with_python.is_empty() or end >= lines.len()
    let following = body(lines[end])
    continue unless indent(following).byte_len() == spaces.byte_len()
    let install = rx"^( *)- +run: +uv +python +install +([0-9]+(?:\.[0-9]+){1,2})[ \t]*(?:#.*)?$".captures(following)
    continue when install.is_empty() or minor_version(install[2]) != minor
    let end_run = step_end(lines, end + 1, spaces.byte_len())
    continue unless [line for line in lines[end + 1..end_run] if body(line).trim() != ""].is_empty()
    found += [Site(setup: index, install: end, indent: spaces)]
  }

  found
}

pure setup_resolved(lines: List[Str], removed: Set[Int]) -> Set[Int] {
  var remaining: Set[Int] = set.empty()
  for index, raw in lines {
    if rx"\buv\s+python\s+install\b".matches(body(raw)) and index + 1 not in removed {
      remaining = remaining.add(index + 1)
    }
  }

  var result: Set[Int] = set.empty()
  for index, raw in lines {
    let matched = body(raw) |> setup_match(_)
    continue when matched.is_empty()
    let end = step_end(lines, index + 1, matched[1].byte_len())
    continue when ! [line for line in lines[index + 1..end] if body(line).trim() != "" and rx"^[ \t]*python-version[ \t]*:".matches(
      body(line),
    )].is_empty()
    continue when ! [number for number in remaining if number > index + 1].is_empty()
    result = result.add(index + 1)
  }

  result
}

pure merge_existing(lines: List[Str], index: Int) -> List[Str]? {
  let current = body(lines[index]).split(":")
  let after = current[1..].join(":").trim()
  return null when after != "" and ! after.starts_with("#")
  var indentation = null
  var present: Set[Str] = set.empty()
  var last = index
  var cursor = index + 1
  while cursor < lines.len() {
    let line = body(lines[cursor])
    if line.trim() == "" {
      cursor += 1
      continue
    }

    let spaces = indent(line)
    break when spaces == ""
    if indentation == null { indentation = spaces }
    let stripped = line[spaces.count_chars()..]
    let matched = rx"^([A-Za-z_][A-Za-z0-9_]*)[ \t]*:".captures(stripped)
    if ! matched.is_empty() { present = present.add(matched[1]) }
    last = cursor
    cursor += 1
  }

  let end = eol(lines[last])
  let spaces = indentation ?? "  "
  let inserted: List[Str] = collect {
    yield f"{spaces}{downloads}: never{end}" when downloads not in present
    yield f"{spaces}{preference}: only-system{end}" when preference not in present
  }
  [@lines[..last + 1], @inserted, @lines[last + 1..]]
}

pure insert_env(lines: List[Str]) -> List[Str]? {
  var anchor = -1
  for index, line in lines {
    if rx"^(?:defaults|jobs)[ \t]*:".matches(body(line)) {
      anchor = index
      break
    }
  }

  return null when anchor < 0
  let end = eol(lines[anchor])
  let block = ["env:" + end, f"  {downloads}: never{end}", f"  {preference}: only-system{end}"]
  if anchor > 0 and body(lines[anchor - 1]).trim() == "" {
    anchor -= 1
    return [@lines[..anchor], end, @block, @lines[anchor..]]
  }

  [@lines[..anchor], end, @block, end, @lines[anchor..]]
}

pure merge_env(text: Str) -> Str? {
  let lines = line_parts(text)
  for index, line in lines {
    if rx"^env[ \t]*:".matches(body(line)) {
      guard let merged = merge_existing(lines, index) else { return null }
      return merged.join("")
    }
  }

  guard let inserted = insert_env(lines) else { return null }
  inserted.join("")
}

## Rewrite recognized setup-uv/install pairs, retaining original source line numbers.
export pure rewrite_workflow(text: Str, context: Context) -> Rewrite? {
  let lines = line_parts(text)
  let matched = sites(lines, context.minor)
  return null when matched.is_empty()
  let removed = set.from([site.install + 1 for site in matched])
  let output: List[Str] = collect {
    for index, line in lines {
      continue when index + 1 in removed
      let found = [site for site in matched if site.setup == index]
      if ! found.is_empty() {
        let spaces = found[0].indent
        let end = eol(line)
        let action = actions_pins.action_ref("laputa-systems/buildlib/setup", context.pin, true)
        yield @[
          f"{spaces}- uses: {action}{end}",
          f"{spaces}  with:{end}",
          f"{spaces}    tools: cpython{end}",
          f"{spaces}    lock: {lock_path}{end}",
        ]
      }

      yield line
    }
  }
  guard let rewritten = merge_env(output.join("")) else { return null }
  Rewrite(text: rewritten, install_lines: removed, setup_lines: setup_resolved(lines, removed))
}
