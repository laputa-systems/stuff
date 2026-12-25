##! Check hosted workflow commands against selected owned-tool releases.
use action_lock
use action_uses
use actions_pins
use finding
use fleet.intent
use jsonout
use ownedpolicy
use tools_lock
use workflow_plan
use workflows

type Object = intent.Object

type Gap = {executable: Str, tool: Str, owner: Str, step: Int, message: Str, pinned: Bool}

type Job = {path: Str, name: Str, job: Object, steps: List[Any], gaps: List[Gap]}

type Source = {path: Str, text: Str, document: Object}

type Selection = {tools: Str, filename: Str}

type Edit = {step: Int, tools: List[Str], extend: Bool}

type Analysis = {findings: List[finding.Finding], plan: Map[Str, Str]}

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

type Change = {start: Int, end: Int, priority: Int, text: Str}

const id = "owned-command-selection"
const lock_name = ".github/tools.lock.json"
const setup = "laputa-systems/buildlib/setup"
const known = [
  "gluon",
  "rg",
  "fd",
  "jaq",
  "ast-grep",
  "bun",
  "git",
  "ssh",
  "oxish",
  "cmake",
  "node",
  "cpython",
  "llvm",
  "llvm-dev",
  "ffmpeg-runtime",
  "ffmpeg-tools",
  "ffmpeg-play-sdk",
  "ffmpeg-fixtures",
  "mold",
  "zig",
  "kache",
  "kache-engine",
  "shuck",
]

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure same(left: Any, right: Any) -> Bool {
  guard let a = jsonout.sorted_value(left, 0) else { return false }
  guard let b = jsonout.sorted_value(right, 0) else { return false }
  a == b
}

pure words(value: Str) -> List[Str] {
  let trimmed = value.trim()
  if trimmed == "" { [] } else { rx"(?u)\s+".replace(trimmed, with: " ").split(" ") }
}

# POSIX shell tokenization with comments enabled, as used by shlex.split.
pure shell_words(source: Str) -> List[Str]? {
  var mode = ""
  var word = ""
  var active = false
  var index = 0
  let result: List[Str] = collect {
    while index < source.count_chars() {
      let c = source[index..index + 1]
      index += 1
      if mode == "'" {
        if c == "'" { mode = "" } else { word += c }
      } else if mode == "\"" {
        if c == "\"" {
          mode = ""
        } else if c == "\\" {
          return null when index == source.count_chars()
          let next = source[index..index + 1]
          index += 1
          if next != "\"" and next != "\\" { word += "\\" }
          word += next
        } else {
          word += c
        }
      } else if c in [" ", "\t", "\r", "\n"] {
        if active {
          yield word
          word = ""
          active = false
        }
      } else if c == "#" {
        break
      } else if c in ["'", "\""] {
        mode = c
        active = true
      } else if c == "\\" {
        return null when index == source.count_chars()
        word += source[index..index + 1]
        index += 1
        active = true
      } else {
        word += c
        active = true
      }
    }

    yield word when active
  }
  return null when mode != ""
  result
}

pure commands(script: Str) -> Set[Str] {
  return set.empty() when "<<" in script
  var invoked: Set[Str] = set.empty()
  let normalized = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(script, with: "\n")
  for line in normalized.split("\n") {
    continue when r"${{" in line
    let tokens = shell_words(line) ?? []
    for token in tokens {
      continue when token in ["env", "command"] or rx"^[A-Za-z_][A-Za-z_0-9]*=".matches(token)
      invoked = invoked.add(token)
      break
    }
  }

  invoked
}

# A JavaScript package install fetches native addons built for the runner's libc, which the
# owned musl Node cannot load.
pure installs_packages(steps: List[Any]) -> Bool {
  let install = rx"(?m)(?:^|[;&|(]\s*)(?:npm|pnpm|yarn|bun)\b[^\n;&|]*\s(?:install|i|ci|add)(?:\s|$)"
  for raw in steps {
    guard let step = raw.require(Object) else { continue }
    guard let script = field(step, "run").require(Str) else { continue }
    return true unless install.find(script).is_empty()
  }

  false
}

pure tool_name(executable: Str) -> Str {
  if executable == "clang" {
    "llvm"
  } else if executable == "ld.mold" {
    "mold"
  } else if executable in ["meson", "ninja"] {
    "gluon"
  } else if executable == "python3" {
    "cpython"
  } else if executable == "shellcheck" {
    "shuck"
  } else {
    executable
  }
}

proc locked(root: Path, filename: Str) -> Object {
  return {} when filename.starts_with("/") or "\0" in filename or ".." in filename.split("/")
  let parts = [part for part in filename.split("/") if part not in ["", "."]]
  return {} when parts.is_empty()
  var file = root
  for part in parts {
    file = file / part
    return {} when (file.kind()? ?? "symlink") == "symlink"
  }

  let text = file.read_text() ?? ""
  let data = object(codec.decode("json", text) ?? null)
  return {} unless field(data, "schema") is 1
  object(field(data, "tools"))
}

pure selection(step: Object, repository: Str) -> Selection? {
  guard let uses = field(step, "uses").require(Str) else { return null }
  return null when "if" in step or ("continue-on-error" in step and field(step, "continue-on-error") != false)
  let local = uses in ["./setup", r"$/setup"] and repository == "laputa-systems/buildlib"
  if ! local {
    guard let ref = action_lock.parse_action_ref(uses, true) else { return null }
    return null unless ref.name.lower() == setup
  }

  guard let settings = field(step, "with").require(Object) else { return null }
  guard let tools = field(settings, "tools").require(Str) else { return null }
  let name = if "lock" in settings { field(settings, "lock").require(Str) ?? "" } else { "tools.lock.json" }
  return null when "lock" in settings and ! (field(settings, "lock") is Str)
  {tools, filename: name}
}

proc installed(root: Path, step: Object, repository: Str, pins: action_lock.ActionPins, path: Str) -> Object {
  guard let selected = selection(step, repository) else { return {} }
  let uses = field(step, "uses").require(Str) ?? ""
  return {} unless uses in ["./setup", r"$/setup"] or action_lock.approves_step(pins, uses, setup, path)
  let entries = locked(root, selected.filename)
  var result: Object = {}
  for name in words(selected.tools) { if name in entries { result = result.set(name, field(entries, name)) } }
  if "kache" in result and "kache-engine" in entries {
    result = result.set("kache-engine", field(entries, "kache-engine"))
  }

  result
}

proc job_gaps(
  root: Path,
  repository: Str,
  path: Str,
  name: Str,
  job: Object,
  owners: Map[Str, Str],
  approved: Object,
  pins: action_lock.ActionPins,
) -> Job? {
  return null when "container" in job
  guard let steps = field(job, "steps").require(List[Any]) else { return null }
  var active: Object = {}
  var gaps: Map[Str, Gap] = {}
  for index, raw in steps {
    guard let step = raw.require(Object) else { continue }
    for entry in installed(root, step, repository, pins, path) { active = active.set(entry.key, entry.value) }
    guard let script = field(step, "run").require(Str) else { continue }
    for executable in commands(script) {
      guard let owner = owners.get(executable) else { continue }
      let tool = tool_name(executable)
      let pin = object(field(approved, tool))
      let first = if let Ok(existing) = gaps.get(executable) { existing.step } else { index }
      if pin.is_empty() or field(pin, "repository") != owner {
        gaps = gaps.set(
          executable,
          {
            executable,
            tool,
            owner,
            step: first,
            message: f"runs {executable} with no approved buildlib pin for {owner}",
            pinned: false,
          },
        )
      } else if ! same(field(active, tool), pin) {
        gaps = gaps.set(
          executable,
          {
            executable,
            tool,
            owner,
            step: first,
            message: f"runs {executable} before buildlib/setup selects the approved release from {owner}",
            pinned: true,
          },
        )
      }
    }
  }

  return null when gaps.is_empty()
  {path, name, job, steps, gaps: [gaps[key] for key in gaps.keys() |> sort |> collect()]}
}

pure checkout(raw: Any) -> Bool {
  guard let step = raw.require(Object) else { return false }
  guard let uses = field(step, "uses").require(Str) else { return false }
  let settings: Object = if "with" in step {
    guard let value = field(step, "with").require(Object) else { return false }
    value
  } else {
    {}
  }
  uses.lower().starts_with("actions/checkout@") and "if" not in step and "path" not in settings and "repository" not in settings
}

# Match a shell character class with Python fnmatch's range handling.
pure class_match(body: Str, character: Str) -> Bool {
  var negated = body.starts_with("!")
  let content = if negated { body[1..] } else { body }
  var matched = false
  if "-" not in content {
    matched = character in content
  } else {
    var chunks = []
    var start = 0
    var scan = 1
    while scan < content.count_chars() {
      let suffix = content[scan..]
      guard let found = suffix.find("-") else { break }
      let index = scan + found
      chunks += [content[start..index]]
      start = index + 1
      scan = index + 3
    }

    let tail = content[start..]
    if tail != "" { chunks += [tail] } else if ! chunks.is_empty() { chunks[chunks.len() - 1] += "-" }
    var index = chunks.len() - 1
    while index > 0 {
      let left = chunks[index - 1]
      let right = chunks[index]
      if left != "" and right != "" and left[-1..] > right[..1] {
        chunks[index - 1] = left[..left.count_chars() - 1] + right[1..]
        chunks = [@chunks[..index], @chunks[index + 1..]]
      }

      index -= 1
    }

    if ! negated and ! chunks.is_empty() and chunks[0].starts_with("!") {
      negated = true
      chunks[0] = chunks[0][1..]
    }

    for chunk in chunks { if character in chunk { matched = true } }
    if chunks.len() > 1 {
      for i in range(chunks.len() - 1) {
        if chunks[i] != "" and chunks[i + 1] != "" {
          let low = chunks[i][-1..]
          let high = chunks[i + 1][..1]
          if low <= character and character <= high { matched = true }
        }
      }
    }
  }

  if negated { ! matched } else { matched }
}

pure segment_match(value: Str, pattern: Str) -> Bool {
  return value == "" when pattern == ""
  let first = pattern[..1]
  if first == "*" {
    return true when segment_match(value, pattern[1..])
    return value != "" and segment_match(value[1..], pattern)
  }

  return false when value == ""
  return segment_match(value[1..], pattern[1..]) when first == "?"
  if first == "[" {
    let rest = pattern[1..]
    var scan = if rest.starts_with("!") { 1 } else { 0 }
    if scan < rest.count_chars() and rest[scan..scan + 1] == "]" { scan += 1 }
    if let end = rest[scan..].find("]") {
      let close = scan + end
      return class_match(rest[..close], value[..1]) and segment_match(value[1..], rest[close + 1..])
    }
  }

  first == value[..1] and segment_match(value[1..], pattern[1..])
}

pure glob_match_parts(path: List[Str], pattern: List[Str]) -> Bool {
  return path.is_empty() when pattern.is_empty()
  if pattern[0] == "**" {
    return true when glob_match_parts(path, pattern[1..])
    return ! path.is_empty() and glob_match_parts(path[1..], pattern)
  }

  return false when path.is_empty()
  segment_match(path[0], pattern[0]) and glob_match_parts(path[1..], pattern[1..])
}

pure glob_match(path: Str, pattern: Str) -> Bool {
  return false when pattern.starts_with("/")
  let parts = [value for value in pattern.split("/") if value not in ["", "."]]
  if parts.is_empty() { false } else { glob_match_parts(path.split("/"), parts) }
}

pure pull_request_problem(document: Object, path: Str) -> Str? {
  let trigger = field(document, "on")
  var settings: Any = null
  if let Ok(value) = trigger.require(Str) {
    return "the workflow does not run on pull_request, so the fix PR cannot exercise the job" unless value == "pull_request"
  } else if let Ok(value) = trigger.require(List[Any]) {
    return "the workflow does not run on pull_request, so the fix PR cannot exercise the job" when "pull_request" not in value
  } else if let Ok(value) = trigger.require(Object) {
    return "the workflow does not run on pull_request, so the fix PR cannot exercise the job" when "pull_request" not in value
    settings = field(value, "pull_request")
  } else {
    return "the workflow does not run on pull_request, so the fix PR cannot exercise the job"
  }

  return null when settings == null
  guard let options = settings.require(Object) else { return "the workflow's pull_request trigger cannot be read" }
  let include = field(options, "paths")
  let exclude = field(options, "paths-ignore")
  for pattern in [include, exclude] {
    continue when pattern == null
    guard let list = pattern.require(List[Any]) else {
      return "the workflow's pull_request path filters cannot be evaluated"
    }
    for item in list {
      guard let value = item.require(Str) else { return "the workflow's pull_request path filters cannot be evaluated" }
      return "the workflow's pull_request path filters cannot be evaluated" when value.starts_with("!") or value == ""
    }
  }

  let paths = [path, lock_name]
  if include != null {
    let patterns = include.require(List[Str]) ?? []
    return "the workflow's pull_request path filters skip the files the fix PR changes" when [name for name in paths for pattern in patterns if glob_match(
      name,
      pattern,
    )].is_empty()
  }

  if exclude != null {
    let patterns = exclude.require(List[Str]) ?? []
    if [name for name in paths if [pattern for pattern in patterns if glob_match(name, pattern)].is_empty()].is_empty() {
      return "the workflow's pull_request path filters skip the files the fix PR changes"
    }
  }

  null
}

pure job_edit(job: Job, tools: List[Str], approved: Object, repository: Str) -> Result[Edit, Error] {
  fail "the job is conditional, so the fix PR may not run it" when "if" in job.job
  let runner = field(job.job, "runs-on").require(Str) ?? ""
  let triple = if runner == "ubuntu-26.04" {
    "x86_64-unknown-linux-musl"
  } else if runner == "ubuntu-26.04-arm" {
    "aarch64-unknown-linux-musl"
  } else if runner in ["xcode-27", "xcode-27-xlarge"] {
    "aarch64-apple-darwin"
  } else {
    ""
  }
  fail "runs-on is not one literal runner of ubuntu-26.04, ubuntu-26.04-arm, xcode-27, xcode-27-xlarge" when triple == ""
  for tool in tools {
    let pin = object(field(approved, tool))
    let assets = object(field(pin, "assets"))
    fail f"the approved {tool} release has no {triple} asset for runner {runner}" when triple not in assets
  }

  let affected = [gap.step for gap in job.gaps if gap.tool in tools] |> sort |> collect()
  let first = affected[0]
  let setups: List[Int] = collect {
    for index, raw in job.steps {
      let step = object(raw)
      guard let uses = field(step, "uses").require(Str) else { continue }
      yield index when uses.lower().starts_with(setup + "@") or uses in ["./setup", r"$/setup"]
    }
  }
  if setups.is_empty() {
    fail "no unconditional actions/checkout of this repository precedes the first step that runs it" when [step for step in job.steps[..first] if checkout(
      step,
    )].is_empty()
    return Ok({step: first, tools, extend: false})
  }

  fail "the job runs buildlib/setup more than once; merge the selection by hand" when setups.len() > 1
  let index = setups[0]
  fail "the job's buildlib/setup step runs after the command; move it by hand" when index > first
  guard let current = selection(object(job.steps[index]), repository) else {
    fail "the job's buildlib/setup step is conditional, invalid or has no literal tools input"
  }
  fail f"the job's buildlib/setup step reads {current.filename}, not {lock_name}" when current.filename != lock_name
  Ok({step: index, tools: [tool for tool in tools if tool not in words(current.tools)], extend: true})
}

pure node_member(nodes: List[Node], index: Int, name: Str) -> Int? {
  let node = nodes[index]
  return null unless node.kind == "mapping"
  for entry in node.entries { return entry.value when nodes[entry.key].text == name }
  null
}

pure start_line(source: Str, number: Int) -> Int {
  let lines = source.split("\n")
  var offset = 0
  for i in range(number - 1) { offset += lines[i].count_chars() + 1 }
  offset
}

pure suffix_line(line: Str) -> Str { if line.ends_with("\r") { "\r\n" } else { "\n" } }

pure change_order(change: Change) -> Int { 0 - change.start * 2 - change.priority }

pure rewrite(source: Str, edits: Map[Str, Edit], pin: actions_pins.Pin) -> Str? {
  return null when rx"(?u)(?:^|\s)[&*][A-Za-z0-9_-]+".matches(source)
  let docs = yaml.source(source) ?? []
  return null unless docs.len() == 1 and ! docs[0].is_empty()
  let nodes: List[Node] = docs[0]
  guard let jobs_index = node_member(nodes, 0, "jobs") else { return null }
  return null unless nodes[jobs_index].kind == "mapping"
  let lines = source.split("\n")
  var changes: List[Change] = []
  for {key: name, value: edit} in edits {
    guard let job_index = node_member(nodes, jobs_index, name) else { return null }
    guard let sequence_index = node_member(nodes, job_index, "steps") else { return null }
    let sequence = nodes[sequence_index]
    return null unless sequence.kind == "sequence" and edit.step < sequence.items.len()
    let step = nodes[sequence.items[edit.step]]
    let line_number = step.line - 1
    return null when line_number < 0 or line_number >= lines.len()
    let line = lines[line_number]
    let column = step.column - 1
    return null when column < 0 or column > line.count_chars()
    let prefix = line[..column]
    let dash = rx"^( *)- +$".captures(prefix)
    return null when dash.is_empty()
    if ! edit.extend {
      let indent = dash[1]
      var first_line = line_number
      while first_line > 0 and lines[first_line - 1].starts_with(indent + "#") { first_line -= 1 }
      let at = start_line(source, first_line + 1)
      let newline = suffix_line(line)
      let ref = actions_pins.action_ref(setup, pin, true)
      let block = indent + f"- uses: {ref}" + newline + indent + "  with:" + newline + indent + "    tools: " + edit.tools.join(
        " ",
      ) + newline + indent + "    lock: " + lock_name + newline
      changes += [{start: at, end: at, priority: 0, text: block}]
    } else {
      guard let with_index = node_member(nodes, sequence.items[edit.step], "with") else { return null }
      guard let tool_index = node_member(nodes, with_index, "tools") else { return null }
      let node = nodes[tool_index]
      return null unless node.kind == "scalar" and node.line == node.end_line
      let line_idx = node.line - 1
      return null when line_idx < 0 or line_idx >= lines.len()
      let old = lines[line_idx]
      let content = if old.ends_with("\r") { old[..old.count_chars() - 1] } else { old }
      let pos = node.column - 1
      return null when pos < 0 or pos > content.count_chars() or content[pos..].trim_end() != node.text
      let updated = node.text + (if edit.tools.is_empty() { "" } else { " " + edit.tools.join(" ") })
      let newline = if old.ends_with("\r") { "\r" } else { "" }
      let start = start_line(source, line_idx + 1)
      changes += [{start, end: start + old.count_chars(), priority: 1, text: content[..pos] + updated + newline}]
    }
  }

  var rewritten = source
  for item in (changes |> sort-by(change_order) |> collect()) {
    rewritten = rewritten[..item.start] + item.text + rewritten[item.end..]
  }

  let pinset: Map[Str, actions_pins.Pin] = {"laputa-systems/buildlib": pin}
  guard let result = action_uses.rewrite(rewritten, true, pinset, set.from([setup])) else { return null }
  # Validate the semantic effect against the intended job edits and pin updates.
  let original = object(yaml.decode(source) ?? null)
  var jobs = object(field(original, "jobs"))
  for {key: name, value: edit} in edits {
    var job = object(field(jobs, name))
    var steps = field(job, "steps").require(List[Any]) ?? []
    if edit.extend {
      var step = object(steps[edit.step])
      var settings = object(field(step, "with"))
      let current = field(settings, "tools").require(Str) ?? ""
      let updated = current + (if edit.tools.is_empty() { "" } else { " " + edit.tools.join(" ") })
      settings = settings.set("tools", updated)
      step = step.set("with", settings)
      steps[edit.step] = step
    } else {
      let added: Object = {
        uses: actions_pins.action_ref(setup, pin, true),
        with: {tools: edit.tools.join(" "), lock: lock_name},
      }
      steps = [@steps[..edit.step], added, @steps[edit.step..]]
    }

    jobs = jobs.set(name, job.set("steps", steps))
  }

  for {key: name, value: raw} in jobs {
    var job = object(raw)
    guard let steps = field(job, "steps").require(List[Any]) else { continue }
    var changed = steps
    for index, raw_step in steps {
      guard let step = raw_step.require(Object) else { continue }
      guard let ref = action_lock.parse_action_ref(field(step, "uses"), true) else { continue }
      if ref.name.lower() == setup { changed[index] = step.set("uses", action_lock.pinned(ref, pin)) }
    }

    job = job.set("steps", changed)
    jobs = jobs.set(name, job)
  }

  let expected = original.set("jobs", jobs)
  guard let decoded = yaml.decode(result.source) else { return null }
  if same(expected, decoded) { result.source } else { null }
}

proc lock_document(root: Path) -> Object? {
  let file = root / lock_name
  return null when (root / ".github").kind()? == "symlink"
  return null when file.kind()? == "symlink"
  if file.kind(follow_symlinks: true)? == null {
    let empty: Object = {schema: 1, tools: {}}
    return empty
  }

  guard let text = file.read_text() else { return null }
  guard let decoded = codec.decode("json", text) else { return null }
  guard let data = decoded.require(Object) else { return null }
  return null unless (data.keys() |> sort |> collect()) == ["schema", "tools"] and field(data, "schema") is 1 and field(
    data,
    "tools",
  ) is Object
  data
}

pure reason_key(path: Str, name: Str, executable: Str) -> Str { path + "\0" + name + "\0" + executable }

pure unpinned(gap: Gap) -> Str {
  if gap.tool not in known {
    f"buildlib has no {gap.tool} tool; add one and approve a {gap.owner} release first"
  } else {
    f"fleet/policy/tools-lock.toml approves no {gap.tool} release from {gap.owner}"
  }
}

pure job_names(source: Str, jobs: Object) -> List[Str] {
  let docs = yaml.source(source) ?? []
  return (jobs.keys() |> sort |> collect()) when docs.len() != 1 or docs[0].is_empty()
  let nodes: List[Node] = docs[0]
  guard let i = node_member(nodes, 0, "jobs") else { return jobs.keys() |> sort |> collect() }
  return (jobs.keys() |> sort |> collect()) when nodes[i].kind != "mapping"
  var names = [nodes[entry.key].text for entry in nodes[i].entries if nodes[entry.key].text in jobs]
  for name in (jobs.keys() |> sort |> collect()) { if name not in names { names += [name] } }
  names
}

proc analyze(root: Path, repository: Str, tags: List[Str]) -> Result[Analysis, Error] {
  let selected = workflows.files(root, repository, id, "fork" in tags)?
  return Ok({findings: [], plan: {}}) when selected.paths.is_empty() and selected.problems.is_empty()
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy_root = catalog.parent() / "policy"
  let policy_file = policy_root / "owned-tools.toml"
  guard let policy = ownedpolicy.load(policy_file) else { |problem|
    return Ok({
      findings: [finding.finding(repository, id, "fleet/policy/owned-tools.toml", problem.message, "operational")],
      plan: {},
    })
  }
  guard let approved = tools_lock.read_policy(policy_root / "tools-lock.toml") else { |problem|
    return Ok({
      findings: [finding.finding(repository, id, "fleet/policy/owned-tools.toml", problem.message, "operational")],
      plan: {},
    })
  }
  guard let pins = action_lock.read(root, policy_root / "actions.toml") else { |problem|
    return Ok({
      findings: [finding.finding(repository, id, "fleet/policy/owned-tools.toml", problem.message, "operational")],
      plan: {},
    })
  }
  let policy_text = policy_file.read_text()?
  let raw_policy = object(codec.decode("toml", policy_text)?)
  let raw_producers = object(field(raw_policy, "producers"))
  var owners: Map[Str, Str] = {}
  for producer in policy.producers {
    let raw = object(field(raw_producers, producer.repo))
    let bin = field(raw, "bin").require(List[Any]) ?? []
    continue when producer.repo == repository or ! bin.is_empty()
    for command in producer.commands { owners = owners.set(command.name, producer.repo) }
  }

  var findings = selected.problems
  var sources: List[Source] = []
  var jobs: List[Job] = []
  for path in selected.paths {
    guard let text = (root / path).read_text() else { |problem|
      findings += [finding.finding(repository, id, path, f"cannot read workflow: {problem.message}", "operational")]
      continue
    }
    guard let parsed = yaml.decode(text) else { |problem|
      findings += [
        finding.finding(repository, id, path, f"cannot parse workflow YAML: {problem.message}", "operational"),
      ]
      continue
    }
    guard let document = parsed.require(Object) else { continue }
    guard let job_table = field(document, "jobs").require(Object) else { continue }
    sources += [{path, text, document}]
    for name in job_names(text, job_table) {
      guard let job = field(job_table, name).require(Object) else { continue }
      if let found = job_gaps(root, repository, path, name, job, owners, approved, pins) { jobs += [found] }
    }
  }

  var reasons: Map[Str, Str] = {}
  var edits: Map[Str, Map[Str, Edit]] = {}
  var refusal = null
  if repository == "laputa-systems/buildlib" {
    refusal = "buildlib's own workflows exercise its setup action from the checkout"
  } else if ! findings.is_empty() {
    refusal = "a workflow in this repository cannot be read or parsed, so the fixer refuses to plan any change"
  }

  let pin = pins.pins.get("laputa-systems/buildlib")
  let lock = lock_document(root)
  if refusal == null and pin is Err(_) { refusal = "fleet/policy/actions.toml has no laputa-systems/buildlib pin" }
  if refusal == null and lock == null { refusal = f"{lock_name} is not a schema 1 tools lock the fixer can extend" }
  for job in jobs {
    let pinned = [gap for gap in job.gaps if gap.pinned]
    continue when pinned.is_empty()
    var reason = refusal
    if reason == null {
      let documents = [item.document for item in sources if item.path == job.path]
      reason = pull_request_problem(documents[0], job.path)
    }

    let tools_in_lock = if let doc = lock { object(field(doc, "tools")) } else { {} }
    let conflicts = set.from(
      [
        gap.tool
        for gap in pinned
        if gap.tool in tools_in_lock and ! same(field(tools_in_lock, gap.tool), field(approved, gap.tool))
      ],
    )
    for gap in pinned {
      if gap.tool in conflicts {
        reasons = reasons.set(
          reason_key(job.path, job.name, gap.executable),
          f"{lock_name} pins another {gap.tool} release; run the tools-lock fixer first",
        )
      }
    }

    let addons = if installs_packages(job.steps) { set.from(["node"]) } else { set.empty() }
    for gap in pinned {
      let k = reason_key(job.path, job.name, gap.executable)
      if gap.tool in addons and k not in reasons {
        reasons = reasons.set(
          k,
          "the job installs JavaScript packages, whose native addons target the runner's libc and cannot load in the owned musl Node",
        )
      }
    }

    let tools = set.from([gap.tool for gap in pinned if gap.tool not in conflicts and gap.tool not in addons])
      |> sort
      |> collect()
    if reason == null and ! tools.is_empty() {
      let outcome = job_edit(job, tools, approved, repository)
      if let Ok(edit) = outcome {
        let path_edits = edits.get(job.path) ?? {}
        edits = edits.set(job.path, path_edits.set(job.name, edit))
      } else if let Err(problem) = outcome {
        reason = problem.message
      }
    }

    if let message = reason {
      for gap in pinned {
        let k = reason_key(job.path, job.name, gap.executable)
        if k not in reasons { reasons = reasons.set(k, message) }
      }
    }
  }

  var file_plan: Map[Str, Str] = {}
  var added: Set[Str] = set.empty()
  for source in sources {
    guard let file_edits = edits.get(source.path) else { continue }
    guard let action_pin = pin else { fail "missing approved buildlib pin" }
    guard let result = rewrite(source.text, file_edits, action_pin) else {
      for job in jobs {
        if job.path == source.path and job.name in file_edits {
          for gap in job.gaps {
            let k = reason_key(job.path, job.name, gap.executable)
            if k not in reasons { reasons = reasons.set(k, "the workflow cannot be rewritten safely") }
          }
        }
      }

      continue
    }
    file_plan = file_plan.set(source.path, result)
    for job in jobs {
      if job.path == source.path and job.name in file_edits {
        for gap in job.gaps {
          if gap.pinned and reason_key(job.path, job.name, gap.executable) not in reasons {
            added = added.add(gap.tool)
          }
        }
      }
    }
  }

  if ! file_plan.is_empty() {
    guard let doc = lock else { fail "missing tools lock" }
    var locked_tools = object(field(doc, "tools"))
    for tool in added { locked_tools = locked_tools.set(tool, field(approved, tool)) }
    let updated = doc.set("tools", locked_tools)
    let content = jsonout.sorted_value(updated, 0)? + "\n"
    let current = (root / lock_name).read_text() ?? ""
    if current != content { file_plan = file_plan.set(lock_name, content) }
  }

  for job in jobs {
    for gap in job.gaps {
      let k = reason_key(job.path, job.name, gap.executable)
      let suffix = if ! gap.pinned {
        "; manual: " + unpinned(gap)
      } else if let Ok(reason) = reasons.get(k) {
        "; manual: " + reason
      } else {
        ""
      }
      let row = finding.finding(
        repository,
        id,
        job.path,
        "job " + ownedpolicy.repr(job.name) + " " + gap.message + suffix,
        fixable: gap.pinned and k not in reasons,
      )
      findings += [{...row, severity: "warning"}]
    }
  }

  Ok({findings, plan: file_plan})
}

## Report hosted commands that precede selection of their approved releases.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  Ok(analyze(root, repository, tags)?.findings)
}

## Produce a validated, action-locked file plan without touching the repository.
export proc plan(root: Path, repository: Str, tags: List[Str]) -> Result[Map[Str, Str], Error] {
  workflow_plan.lock(root, analyze(root, repository, tags)?.plan)
}
