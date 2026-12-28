##! Require persisted kache around Cargo workflow builds.

use action_lock
use action_policy
use action_uses
use actions_pins
use casefold
use finding
use jsonout
use makefiles
use ownedpolicy
use tools_lock
use workflow_make
use workflow_plan
use workflows

type Object = Map[Str, Any]

type Exemption = {repository: Str, file: Str?, job: Str?, reason: Str, reassess: Str, ticket: Str?, review: Str?}

type Make = {recipes: Map[Str, List[Str]], deps: Map[Str, List[Str]]}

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

type Edit = {start: Int, end: Int, text: Str}

type MakeData = {source: Str, parts: Make}

type Rewrite = {source: Str, jobs: Set[Str]}

const id = "compile-cache"
const policy_name = "fleet/policy/compile-cache.toml"
const lock_name = ".github/tools.lock.json"
const setup = "laputa-systems/buildlib/setup"
const restore = "laputa-systems/buildlib/kache-restore"
const save = "laputa-systems/buildlib/kache-save"
const cargo = rx"(?mu)(?:^|[;&|])\s*[@+-]?(?:[A-Za-z_][A-Za-z_0-9]*=\S+\s+)*(?:cargo|musl-cargo|\$\(CARGO\))\s+(?:\+\S+\s+)?(?:build|check|clippy|doc|install|nextest|run|rustc|test|bench)\b"
const direct = rx"(?u)^cargo (?:\+[-.0-9A-Za-z]+ )?(?:build|check|clippy|test|nextest run)\b[ \w.,:+/=-]*$"
const custom = rx"(?u)(?:^|\s)--(?:target|config)(?:\s|=|$)"
const script = rx"^(?:\./)?(?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*\.sh$"
const target = rx"^([A-Za-z0-9_./%-][^:]*):([^=]*)$"

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure keys(row: Object) -> List[Str] { [entry.key for entry in row] |> sort |> collect() }

pure text(row: Object, key: Str, where: Str) -> Result[Str, Error] {
  let value = field(row, key).require(Str) ?? ""
  fail f"{where} needs a non-empty {key}" when value.trim() == ""
  Ok(value)
}

proc exemptions(repository: Str) -> Result[List[Exemption], Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy_file = catalog.parent() / "policy" / "compile-cache.toml"
  fail "compile-cache policy is a symlink" when policy_file.is_symlink() ?? false
  let source = policy_file.read_text() ?? { fail f"cannot load compile-cache policy: {.message}" }
  Ok([item for item in parse_exemptions(source)? if casefold.fold(item.repository) == casefold.fold(repository)])
}

pure parse_exemptions(source: Str) -> Result[List[Exemption], Error] {
  let decoded = toml.decode(source) ?? { fail f"cannot load compile-cache policy: {.message}" }
  let doc = decoded.require(Object) ?? {}
  fail "unknown or missing compile-cache policy, or invalid version" unless [key for key in keys(doc) if key not in [
    "version",
    "exempt",
  ]].is_empty() and field(doc, "version") is 1
  let entries = if "exempt" in doc {
    field(doc, "exempt").require(List[Any]) ?? { |_| fail "compile-cache policy exempt must be an array of tables" }
  } else {
    []
  }
  var scopes: Set[Str] = set.from([])
  let result: List[Exemption] = collect {
    for index, raw in entries {
      let where = f"compile-cache exempt entry {index + 1}"
      let row = raw.require(Object) ?? { |_|
        fail f"{where} must be a table"
      }
      fail f"{where} has an unknown field" unless [key for key in keys(row) if key not in [
        "repository",
        "file",
        "job",
        "reason",
        "reassess",
        "ticket",
        "review",
      ]].is_empty()
      fail f"{where} names a job without its file" when "job" in row and "file" not in row
      let name = text(row, "repository", where)?
      let file = if "file" in row { text(row, "file", where)? } else { null }
      let job = if "job" in row { text(row, "job", where)? } else { null }
      let reason = text(row, "reason", where)?
      let reassess = text(row, "reassess", where)?
      let ticket = if "ticket" in row { text(row, "ticket", where)? } else { null }
      let review = if "review" in row { text(row, "review", where)? } else { null }
      if ticket != null or review != null {
        guard file != null and job != null and ticket != null and review != null else {
          fail f"{where} needs file, job, ticket and review together"
        }
        fail f"{where} needs a specific workflow job" unless rx"^[.]github/workflows/[A-Za-z0-9_.-]+[.]ya?ml$".matches(file) and rx"^[A-Za-z_][A-Za-z0-9_-]*$".matches(job)
        fail f"{where} needs a producer ticket" unless rx"^https://github[.]com/(joshuarli|laputa-systems)/[A-Za-z0-9_.-]+/(issues/[1-9][0-9]*|blob/[a-f0-9]{40}/TODO[.]md#[a-z0-9-]+)$".matches(ticket)
      }
      let scope_key = json.encode([casefold.fold(name), file, job])?
      fail "compile-cache policy repeats an exemption scope" when scope_key in scopes
      scopes = set.from([@scopes.to_list(), scope_key])
      yield Exemption(repository: name, file:, job:, reason:, reassess:, ticket:, review:)
    }
  }
  Ok(result)
}

pure scope(item: Exemption) -> Str {
  var parts = [item.repository]
  if let file = item.file { parts += [file] }
  if let job = item.job { parts += [job] }
  parts.join(" ")
}

## Preserve existing debt, but never let an old entry cover a new or changed exception.
export pure unreviewed_changes(before: Str, after: Str) -> Result[List[Str], Error] {
  let prior = parse_exemptions(before)?
  Ok([scope(item) for item in parse_exemptions(after)? if item.ticket == null and item not in prior])
}

pure stale(repository: Str, entries: List[Exemption], used: Set[Int]) -> List[finding.Finding] {
  collect {
    for index, item in entries {
      if index not in used {
        yield finding.finding(
          repository,
          id,
          policy_name,
          f"stale exemption for {scope(item)}: it matches no finding in this repository; delete it from {policy_name}",
        )
      }
    }
  }
}

pure words(value: Str) -> List[Str] { [part.text for part in rx"(?u)\S+".find(value)] }

pure make_parts(source: Str) -> Make {
  var recipes: Map[Str, List[Str]] = {}
  var deps: Map[Str, List[Str]] = {}
  var current = ""
  for line in source.split("\n") {
    if line == "" or line.starts_with(" ") or line.starts_with("\t") {
      if current != "" { recipes = recipes.set(current, [@recipes.get(current) ?? [], line.trim()]) }
      continue
    }

    if line.trim().starts_with("#") or ! target.matches(line) {
      current = ""
      continue
    }

    let parts = target.captures(line)
    let names = [name for name in words(parts[1]) if "%" not in name and "$" not in name]
    if names.is_empty() {
      current = ""
      continue
    }

    current = names[0]
    if current not in recipes { recipes = recipes.set(current, []) }
    deps = deps.set(
      current,
      [
        name
        for name in words(parts[2].split("#")[0])
        if "%" not in name and "$" not in name and "=" not in name
      ],
    )
  }

  Make(recipes:, deps:)
}

proc script_compiles(root: Path, word: Str) -> Bool {
  return false unless script.matches(word) and ".." not in word.split("/")
  let file = root / word
  return false when file.kind()? != "file"
  cargo.matches(file.read_text() ?? "")
}

proc cargo_targets(root: Path, parts: Make) -> Set[Str] {
  var builds: Set[Str] = set.from([])
  for {key: name, value: lines} in parts.recipes {
    let source = lines.join("\n")
    var found = cargo.matches(source)
    for word in words(source) { if script_compiles(root, word) { found = true } }
    if found { builds = set.from([@builds.to_list(), name]) }
  }

  var changed = true
  while changed {
    changed = false
    for {key: name, value: deps} in parts.deps {
      if name not in builds and ! [item for item in deps if item in builds].is_empty() {
        builds = set.from([@builds.to_list(), name])
        changed = true
      }
    }
  }

  builds
}

pure simple(command: Str) -> Bool { direct.matches(command) and ! custom.matches(command) }

pure simple_targets(source: Str, parts: Make) -> Set[Str] {
  return set.from([]) when rx"(?mu)^\s*(?:-?include|sinclude)\s|\$\(eval\b|\b(?:RUSTC_WRAPPER|KACHE_CACHE_DIR)\b".matches(
    source,
  )
  set.from(
    [
      name
      for {key: name, value: lines} in parts.recipes
      if (parts.deps.get(name) ?? []).is_empty() and ! [line for line in lines if simple(line)].is_empty() and [line for line in lines if line != "" and ! simple(
        line,
      )].is_empty()
    ],
  )
}

pure compiles(step: Object, targets: Set[Str]) -> Bool {
  guard let command = field(step, "run").require(Str) else { return false }
  return true when cargo.matches(command)
  for line in command.split("\n") {
    guard [name for name in workflow_make.targets(line) if name in targets].is_empty() else { return true }
  }

  false
}

pure cache_step(step: Object, name: Str, pins: action_lock.ActionPins, path: Str) -> Bool {
  action_lock.approves_step(pins, field(step, "uses"), name, path) and "if" not in step and ("continue-on-error" not in step or field(
    step,
    "continue-on-error",
  ) is false)
}

pure resolve(nodes: List[Node], index: Int) -> Int { nodes[index].target ?? index }

pure fields(nodes: List[Node], index: Int, key: Str) -> List[Int] {
  let i = resolve(nodes, index)
  return [] unless nodes[i].kind == "mapping"
  [entry.value for entry in nodes[i].entries if nodes[resolve(nodes, entry.key)].kind == "scalar" and nodes[resolve(
    nodes,
    entry.key,
  )].text == key]
}

pure node_keys(nodes: List[Node], index: Int) -> List[Str] {
  let i = resolve(nodes, index)
  if nodes[i].kind == "mapping" { [nodes[resolve(nodes, item.key)].text for item in nodes[i].entries] } else { [] }
}

pure scalar(nodes: List[Node], index: Int, key: Str) -> Str? {
  let items = fields(nodes, index, key)
  return null unless items.len() == 1
  let node = nodes[resolve(nodes, items[0])]
  if node.kind == "scalar" { node.text } else { null }
}

pure defaults(nodes: List[Node], index: Int) -> Bool {
  let entries = fields(nodes, index, "defaults")
  return true when entries.is_empty()
  return false unless entries.len() == 1 and node_keys(nodes, entries[0]) == ["run"]
  let run_value = fields(nodes, entries[0], "run")
  run_value.len() == 1 and nodes[resolve(nodes, run_value[0])].kind == "mapping" and [key for key in node_keys(
    nodes,
    run_value[0],
  ) if key != "shell"].is_empty()
}

pure line_offset(source: Str, line: Int) -> Int {
  var pos = 0
  var current = 1
  while current < line and pos < source.count_chars() {
    let character = source[pos..pos + 1]
    pos += 1
    if character == "\n" { current += 1 }
  }

  pos
}

pure pad(n: Int) -> Str { [" " for _ in range(n)].join("") }

pure order(item: Edit) -> Int { 0 - item.start }

pure safe_job(nodes: List[Node], job: Int, steps: List[Int], build: Int, targets: Set[Str]) -> Bool {
  let runner = scalar(nodes, job, "runs-on") ?? ""
  return false unless runner in ["ubuntu-26.04", "ubuntu-26.04-arm", "xcode-27"]
  return false unless [key for key in node_keys(nodes, job) if key not in [
    "name",
    "runs-on",
    "timeout-minutes",
    "permissions",
    "steps",
    "defaults",
  ]].is_empty() and defaults(nodes, job)
  var checkout = false
  for index, item in steps {
    let n = nodes[item]
    return false unless n.target == null and n.kind == "mapping" and n.style != "flow" and n.anchor == null and n.tag == null
    return false unless [key for key in node_keys(nodes, item) if key not in [
      "name",
      "uses",
      "id",
      "run",
      "with",
      "shell",
    ]].is_empty()
    if let action = scalar(nodes, item, "uses") {
      return false unless action.split("@")[0].lower() in [
        "actions/checkout",
        "actions/upload-artifact",
        "dtolnay/rust-toolchain",
      ]
      if index < build and action.starts_with("actions/checkout@") { checkout = true }
    } else if ! fields(nodes, item, "uses").is_empty() {
      return false
    }

    if let raw = scalar(nodes, item, "run") {
      let command = raw.trim()
      if command != "rustup show active-toolchain" and ! simple(command) {
        let make = rx"^make ([A-Za-z0-9_-]+)$"
        return false unless make.matches(command) and make.captures(command)[1] in targets
      }
    }

    return false when scalar(nodes, item, "id") is "repomod-kache"
  }

  checkout
}

pure empty_names() -> Set[Str] { set.from([]) }

pure rewrite(source: Str, pin: actions_pins.Pin, targets: Set[Str]) -> Result[Rewrite, Error] {
  let empty = Rewrite(source:, jobs: empty_names())
  return Ok(empty) when rx"(?u)(?:^|\s)[&*][A-Za-z0-9_-]+".matches(source)
  let docs = yaml.source(source)?
  return Ok(empty) unless docs.len() == 1 and ! docs[0].is_empty()
  let nodes = docs[0]
  return Ok(empty) unless nodes[0].kind == "mapping" and [key for key in node_keys(nodes, 0) if key not in [
    "name",
    "on",
    "permissions",
    "concurrency",
    "defaults",
    "jobs",
  ]].is_empty() and defaults(nodes, 0)
  let trigger = fields(nodes, 0, "on")
  return Ok(empty) unless trigger.len() == 1
  let tn = nodes[resolve(nodes, trigger[0])]
  let triggers = if tn.kind == "scalar" {
    [tn.text]
  } else if tn.kind == "sequence" {
    [nodes[resolve(nodes, item)].text for item in tn.items]
  } else {
    node_keys(nodes, trigger[0])
  }
  return Ok(empty) unless "pull_request" in triggers and [name for name in triggers if name not in [
    "pull_request",
    "push",
    "workflow_dispatch",
  ]].is_empty()
  let jobs_fields = fields(nodes, 0, "jobs")
  return Ok(empty) unless jobs_fields.len() == 1 and nodes[resolve(nodes, jobs_fields[0])].kind == "mapping"
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  let setup_ref = actions_pins.action_ref(setup, pin, true)
  let restore_ref = actions_pins.action_ref(restore, pin, true)
  let save_ref = actions_pins.action_ref(save, pin, true)
  var repaired: Set[Str] = set.from([])
  let edits: List[Edit] = collect {
    for entry in nodes[resolve(nodes, jobs_fields[0])].entries {
      let name_node = nodes[resolve(nodes, entry.key)]
      let job = resolve(nodes, entry.value)
      continue unless name_node.kind == "scalar" and nodes[job].kind == "mapping"
      let sequences = fields(nodes, job, "steps")
      continue unless sequences.len() == 1
      let sequence = nodes[resolve(nodes, sequences[0])]
      continue unless sequence.kind == "sequence" and sequence.style != "flow" and sequence.target == null and ! sequence.items.is_empty()
      let steps = sequence.items
      var build = -1
      for index, step in steps {
        let command = scalar(nodes, step, "run") ?? ""
        if simple(command.trim()) or (rx"^make ([A-Za-z0-9_-]+)$".matches(command.trim()) and rx"^make ([A-Za-z0-9_-]+)$".captures(
          command.trim(),
        )[1] in targets) {
          build = index
          break
        }
      }

      continue when build < 0 or ! safe_job(nodes, job, steps, build, targets)
      let first = nodes[steps[build]]
      let last = nodes[steps[-1]]
      let indent = first.column - 3
      continue when indent < 0 or last.column != first.column
      let before = line_offset(source, first.line)
      let after = line_offset(source, last.end_line + 1)
      let prefix = pad(indent)
      let insertion = prefix + f"- uses: {setup_ref}" + newline + prefix + "  with:" + newline + prefix + "    tools: kache" + newline + prefix + f"    lock: {lock_name}" + newline + prefix + "- id: repomod-kache" + newline + prefix + f"  uses: {restore_ref}" + newline + prefix + "  with:" + newline + prefix + "    target: native" + newline
      let ending = prefix + f"- uses: {save_ref}" + newline + prefix + "  with:" + newline + prefix + r"    key: ${{ steps.repomod-kache.outputs.key }}" + newline + prefix + r"    cache-hit: ${{ steps.repomod-kache.outputs.cache-hit }}" + newline
      let leading = if after > 0 and ! source[..after].ends_with("\n") { newline } else { "" }
      yield @[Edit(start: before, end: before, text: insertion), Edit(start: after, end: after, text: leading + ending)]
      repaired = set.from([@repaired.to_list(), name_node.text])
    }
  }
  var result = source
  for item in (edits |> sort-by(order) |> collect()) { result = result[..item.start] + item.text + result[item.end..] }
  Ok(Rewrite(result, repaired))
}

type Config = {pin: actions_pins.Pin, lock: Str}

proc config(root: Path, repository: Str, pins: action_lock.ActionPins) -> Result[Config?, Error] {
  return Ok(null) when repository in ["joshuarli/ctrs", "joshuarli/kache"] or (root / ".github").kind()? == "symlink"
  let file = root / lock_name
  return Ok(null) when file.kind()? == "symlink"
  guard let pin = pins.pins.get("laputa-systems/buildlib") else { return Ok(null) }
  guard let approved = tools_lock.read_policy(tools_lock.policy_file()) else { return Ok(null) }
  return Ok(null) unless "kache" in approved and "kache-engine" in approved
  let source = if file.kind(follow_symlinks: true)? != null {
    file.read_text() ?? { |_| return Ok(null) }
  } else {
    r"""{"schema":1,"tools":{}}"""
  }
  let decoded = codec.decode("json", source) ?? { |_| return Ok(null) }
  let document = decoded.require(Object) ?? { |_| return Ok(null) }
  return Ok(null) unless keys(document) == ["schema", "tools"] and field(document, "schema") is 1
  var locked = field(document, "tools").require(Object) ?? { |_| return Ok(null) }
  for name in ["kache", "kache-engine"] {
    let expected = field(approved, name)
    if name in locked and jsonout.sorted_value(field(locked, name), 0)? != jsonout.sorted_value(expected, 0)? {
      return Ok(null)
    }

    locked = locked.set(name, expected)
  }

  Ok(Config(pin:, lock: jsonout.sorted_value(document.set("tools", locked), 0)? + "\n"))
}

proc make_data(root: Path) -> Result[MakeData, Error] {
  let empty = Make(recipes: {}, deps: {})
  guard let file = makefiles.selected(root)? else { return Ok({source: "", parts: empty}) }
  return Ok({source: "", parts: empty}) when file.kind()? != "file"
  let source = file.read_text() ?? { fail f"cannot read Make recipes: {.message}" }
  Ok(MakeData(source:, parts: make_parts(source)))
}

## Check Cargo workflow jobs and report stale exemptions.
export proc check(root: Path, repository: Str) [fs, env, error] -> Result[List[finding.Finding], Error] {
  let entries = exemptions(repository) ?? {
    return Ok([finding.finding(repository, id, policy_name, .message, "operational")])
  }
  var used: Set[Int] = set.from([])
  return Ok(stale(repository, entries, used)) unless (root / "Cargo.toml").kind()? == "file"
  let make = make_data(root) ?? {
    let file = makefiles.selected(root) ?? null
    let name = file?.name() ?? "Makefile"
    return Ok([finding.finding(repository, id, name, .message, "operational")])
  }
  let targets = cargo_targets(root, make.parts)
  let pins = action_policy.read(root) ?? { return Ok([finding.finding(repository, id, null, .message, "operational")]) }
  let cfg = config(root, repository, pins)?
  let simple_make = if cfg == null { empty_names() } else { simple_targets(make.source, make.parts) }
  let files = workflows.files(root, repository, id, false)?
  var results = files.problems
  for path in files.paths {
    let source = (root / path).read_text() ?? {
      results += [finding.finding(repository, id, path, f"cannot read workflow: {.message}", "operational")]
      continue
    }
    let data = yaml.decode(source) ?? {
      results += [finding.finding(repository, id, path, f"cannot parse workflow YAML: {.message}", "operational")]
      continue
    }
    guard let document = data.require(Object) else { continue }
    guard let jobs = field(document, "jobs").require(Object) else { continue }
    let repaired = if cfg == null {
      empty_names()
    } else {
      (rewrite(source, cfg.pin, simple_make) ?? Rewrite(source:, jobs: empty_names())).jobs
    }
    for {key: name, value} in jobs {
      guard let job = value.require(Object) else { continue }
      guard let raw = field(job, "steps").require(List[Any]) else { continue }
      let steps: List[Object] = collect {
        for row in raw { if let Ok(step) = row.require(Object) { yield step } }
      }
      let builds = collect { for index, step in steps { yield index when compiles(step, targets) } }
      continue when builds.is_empty()
      let before = [step for step in steps[..builds[0]] if cache_step(step, restore, pins, path)]
      let after = [step for step in steps[builds[-1] + 1..] if cache_step(step, save, pins, path)]
      continue when ! before.is_empty() and ! after.is_empty()
      let covered = collect {
        for index, item in entries {
          if (item.file == null or item.file == path) and (item.job == null or item.job == name) { yield index }
        }
      }
      if ! covered.is_empty() {
        used = set.from([@used.to_list(), @covered])
        continue
      }

      let quoted = ownedpolicy.repr(name)
      let row = finding.finding(
        repository,
        id,
        path,
        f"job {quoted} must restore the buildlib kache store before compiling and save it afterwards",
        fixable: name in repaired,
      )
      results += [{...row, severity: "warning"}]
    }
  }

  Ok(results + stale(repository, entries, used))
}

## Return source-preserving cache setup changes and a validated action lock plan.
export proc plan(root: Path, repository: Str) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) unless (root / "Cargo.toml").is_file() ?? false
  let pins = action_policy.read(root)?
  guard let cfg = config(root, repository, pins)? else { return Ok({}) }
  let files = workflows.files(root, repository, id, false)?
  return Ok({}) unless files.problems.is_empty()
  let make = make_data(root) ?? { |_| MakeData("", Make(recipes: {}, deps: {})) }
  let targets = simple_targets(make.source, make.parts)
  var changes: Map[Str, Str] = {}
  var sources: Map[Str, Str] = {}
  for path in files.paths {
    let source = (root / path).read_text() ?? { |_| return Ok({}) }
    sources = sources.set(path, source)
    let decoded = yaml.decode(source)
    continue when decoded is Err(_)
    let updated = rewrite(source, cfg.pin, targets) ?? { |_| continue }
    if ! updated.jobs.is_empty() { changes = changes.set(path, updated.source) }
  }

  return Ok({}) when changes.is_empty()
  for {key: path, value: source} in sources {
    let current = changes.get(path) ?? source
    let updated = action_uses.rewrite(current, true, pins.pins, set.from([setup])) ?? { |_| continue }
    if updated.source != current { changes = changes.set(path, updated.source) }
  }

  changes = changes.set(lock_name, cfg.lock)
  workflow_plan.lock(root, changes)
}
