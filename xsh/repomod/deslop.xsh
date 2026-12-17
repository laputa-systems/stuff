##! Check and plan the registered Cargo mutation lane.
use action_policy
use actions_pins
use ci_workflow
use finding
use retention
use workflow_make
use workflow_plan
use workflows

const id = "mutants-diff-lane"
const policy_name = "fleet/policy/rust-tools.toml"
const retention_name = "fleet/policy/retention.toml"
const gate_config = ".cargo/mutants-gate.toml"
const hint = "declare the required mutation scope in .cargo/mutants-gate.toml: scope (the files holding the important contract) and critical (a regex naming its functions); the fixer never writes a default scope"
const legacy_names = ["mutants_gate.py", "test_mutants_gate.py"]
const make_block = "\nBASE ?= origin/main\n\n.PHONY: mutants-selftest mutants-diff\nmutants-selftest:\n\tpython3 -B -m unittest discover -s scripts -p 'test_mutants_gate.py'\n\nmutants-diff: mutants-selftest\n\tpython3 -B scripts/mutants_gate.py \"$(BASE)\"\n"

type Object = Map[Str, Any]

type Lane = {found: Bool, job: Bool}

type Source = {path: Str, text: Str, document: Object}

type Sources = {files: workflows.Files, rows: List[Source]}

pure legacy_digest(name: Str) -> Str {
  if name == "mutants_gate.py" {
    "54f0f541c22140ac3e6370eac56329fd93d9e50fcf2ece6c64a33d4309dd3b30"
  } else {
    "9a30582600fb9d6d732acbf86cb6effff6e7177b5f8053c5cd51d10bc25c73f8"
  }
}

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure keys(row: Object) -> List[Str] { [entry.key for entry in row] |> sort |> collect() }

proc tool_pin(catalog: Path) -> Result[Str, Error] {
  let file = catalog.parent() / "policy/rust-tools.toml"
  fail "rust-tools policy is a symlink" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot load rust-tools policy: {.message}" }
  let decoded = toml.decode(source) ?? { fail f"cannot load rust-tools policy: {.message}" }
  let data = decoded.require(Object) ?? {}
  fail "unknown or missing rust-tools policy, or invalid tools table" unless keys(data) == ["tools"] and field(
    data,
    "tools",
  ) is Object
  let tools = field(data, "tools").require(Object)?
  let pin = field(tools, "cargo-mutants").require(Str) ?? ""
  fail "invalid cargo-mutants pin in rust-tools policy" unless rx"(?u)^\d+\.\d+\.\d+$".matches(pin)
  Ok(pin)
}

pure gate_issue(config: Object) -> Str? {
  if let Ok(entries) = field(config, "critical").require(List[Any]) {
    return "critical must name at least one file" when entries.is_empty()
    for item in entries {
      guard let row = item.require(Object) else {
        return "each [[critical]] table holds only file and an optional regex"
      }
      return "each [[critical]] table holds only file and an optional regex" unless [key for key in keys(row) if key not in [
        "file",
        "regex",
      ]].is_empty()
      let file = field(row, "file").require(Str) ?? ""
      return "each [[critical]] file must be one explicit .rs file, not a directory or glob" when ! file.ends_with(
        ".rs",
      ) or rx"[*?\[]".matches(file)
      if "regex" in row and field(row, "regex") != null {
        let expression = field(row, "regex").require(Str) ?? ""
        return "a [[critical]] regex must name functions" when expression.trim() == ""
      }
    }
  } else {
    let scope = field(config, "scope").require(List[Any]) ?? []
    return "gate config must declare scope as an explicit list of .rs files, not a directory or glob" when scope.is_empty()
    for item in scope {
      let file = item.require(Str) ?? ""
      return "gate config must declare scope as an explicit list of .rs files, not a directory or glob" when ! file.ends_with(
        ".rs",
      ) or rx"[*?\[]".matches(file)
    }

    let critical = field(config, "critical").require(Str) ?? ""
    return "gate config must declare critical, a regex naming the important functions; the gate never mutates a whole tree by default" when critical.trim() == ""
  }

  return "gate config must declare irrelevant as a list of patterns" unless field(config, "irrelevant") is List[Any]
  null
}

proc gate_findings(root: Path, repository: Str) -> Result[List[finding.Finding], Error] {
  let file = root / gate_config
  return Ok([finding.finding(repository, id, gate_config, "missing gate config; " + hint)]) unless file.exists() ?? false
  let source = file.read_text() ?? {
    return Ok([finding.finding(repository, id, gate_config, .message, "operational")])
  }
  let parsed = toml.decode(source) ?? {
    return Ok([finding.finding(repository, id, gate_config, f"invalid gate config: {.message}; " + hint)])
  }
  guard let doc = parsed.require(Object) else {
    return Ok([finding.finding(repository, id, gate_config, "invalid gate config; " + hint)])
  }
  if let issue = gate_issue(doc) { return Ok([finding.finding(repository, id, gate_config, issue + "; " + hint)]) }
  Ok([])
}

proc legacy_gate(root: Path) -> Result[Bool, Error] {
  for name in legacy_names {
    let file = root / "scripts" / name
    return Ok(false) when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
    let data = file.read_bytes()?
    return Ok(false) when hash.sha256(data).hex() != legacy_digest(name)
  }

  Ok(true)
}

proc has_target(root: Path) -> Bool {
  let file = root / "Makefile"
  return false unless file.is_file() ?? false
  guard let source = file.read_text() else { return false }
  guard let declared = workflow_make.declared(source) else { return false }
  return false unless "mutants-diff" in declared
  for line in source.split("\n") {
    continue when line == "" or rx"(?u)^\s".matches(line) or line.starts_with("#") or ":" not in line
    let pieces = rx"(?u)\s+".replace(line.split(":")[0].trim(), with: " ").split(" ")
    return true when "mutants-diff" in pieces and ".PHONY" not in pieces
  }

  false
}

proc sources(root: Path, repository: Str) -> Result[Sources, Error] {
  var files = workflows.files(root, repository, id, false)?
  var rows = []
  for path in files.paths {
    guard let source = (root / path).read_text() else { |problem|
      files = {
        ...files,
        problems: [
          @files.problems,
          finding.finding(repository, id, path, f"cannot read workflow: {problem.message}", "operational"),
        ],
      }
      continue
    }
    guard let decoded = yaml.decode(source) else { continue }
    guard let document = decoded.require(Object) else { continue }
    let trigger = ci_workflow.trigger_problem(document, root)?
    if trigger.pull_request and trigger.problem == null { rows = [@rows, Source(path:, text: source, document:)] }
  }

  Ok(Sources(files:, rows:))
}

pure lane(items: List[Source]) -> Lane {
  var found = false
  var job = false
  for item in items {
    found = true
    let jobs = field(item.document, "jobs").require(Object) ?? {}
    if "mutants" in jobs { job = true }
  }

  Lane(found:, job:)
}

proc base_findings(items: List[Source], repository: Str) -> List[finding.Finding] {
  let result = collect {
    for source in items {
      let jobs = field(source.document, "jobs").require(Object) ?? {}
      let job = field(jobs, "mutants").require(Object) ?? {}
      let steps = field(job, "steps").require(List[Any]) ?? []
      for raw in steps {
        guard let step = raw.require(Object) else { continue }
        guard let command = field(step, "run").require(Str) else { continue }
        continue unless ci_workflow.make_command(command, set.from(["mutants-diff"]))
        let environment = field(step, "env").require(Object) ?? field(job, "env").require(Object) ?? {}
        let base = field(environment, "BASE_REF").require(Str) ?? ""
        if "github.base_ref" not in base {
          yield finding.finding(
            repository,
            id,
            source.path,
            "mutants-diff job step must pass BASE_REF through env (github.base_ref)",
          )
        }

        break
      }
    }
  }
  result
}

## Check the registered Rust mutation lane, its scope and its workflow.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags and "fork-diverged" not in tags
  return Ok([]) unless (root / "Cargo.toml").is_file() ?? false
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = retention.policy(catalog) ?? {
    return Ok([finding.finding(repository, id, retention_name, .message, "operational")])
  }
  let mutation = field(policy, "mutation-lane").require(Object)?
  let registered = field(mutation, "repositories").require(List[Str])?
  return Ok([]) when repository not in registered
  let pin = tool_pin(catalog) ?? { return Ok([finding.finding(repository, id, policy_name, .message, "operational")]) }
  let found = sources(root, repository)?
  let selected = lane(found.rows)
  let fixable = selected.found and ! selected.job
  let target = retention.targets(root, repository, id, "mutants-diff")?
  let checked = retention.mutation(root, repository, ["rust"], catalog.parent() / "policy", id:, pin:)?
  var result = [{...item, fixable: true} for item in target]
  result += [{...item, fixable: fixable} for item in checked]
  result += base_findings(found.rows, repository)
  result += gate_findings(root, repository)?
  let legacy = legacy_gate(root)
  if let Err(problem) = legacy {
    result += [finding.finding(repository, id, "scripts", problem.message, "operational")]
  } else if legacy {
    result += [
      finding.finding(
        repository,
        id,
        "scripts/mutants_gate.py",
        "reference mutation gate does not classify .github/workflows/actions.lock",
        fixable: true,
      ),
    ]
  }

  Ok(result)
}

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

pure job_text(checkout: actions_pins.Pin, install: actions_pins.Pin, pin: Str, newline: Str) -> Str {
  let checkout_ref = actions_pins.action_ref("actions/checkout", checkout, true)
  let install_ref = actions_pins.action_ref("taiki-e/install-action", install, true)
  let parts = [
    "  mutants:",
    "    name: mutants",
    "    runs-on: ubuntu-26.04-arm",
    "    permissions:",
    "      contents: read",
    "    steps:",
    f"      - uses: {checkout_ref}",
    "        with:",
    "          persist-credentials: false",
    "          fetch-depth: 0",
    f"      - uses: {install_ref}",
    "        with:",
    f"          tool: cargo-mutants@{pin}",
    "      - name: mutants",
    "        env:",
    r"          BASE_REF: ${{ github.base_ref }}",
    "        run: make mutants-diff BASE=\"origin/\$BASE_REF\"",
  ]
  parts.join(newline) + newline
}

pure insert_job(source: Str, job: Str) -> Result[Str?, Error] {
  let documents = yaml.source(source)?
  return Ok(null) unless documents.len() == 1 and ! documents[0].is_empty()
  let nodes: List[Node] = documents[0]
  return Ok(null) unless nodes[0].kind == "mapping" and nodes[0].anchor == null and nodes[0].tag == null
  let candidates = [
    entry.value
    for entry in nodes[0].entries
    if nodes[entry.key].kind == "scalar" and nodes[entry.key].text == "jobs"
  ]
  return Ok(null) unless candidates.len() == 1
  let node = nodes[candidates[0]]
  return Ok(null) unless node.kind == "mapping" and node.target == null and node.anchor == null and node.tag == null
  return Ok(null) when node.style == "flow" and ! node.entries.is_empty()
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  let lines = source.split("\n")
  var offset = 0
  for line in lines {
    let plain = if line.ends_with("\r") { line[..line.count_chars() - 1] } else { line }
    let block = rx"^jobs:[ \t]*(?:#.*)?$".matches(plain)
    let empty = rx"^jobs:[ \t]*\{[ \t]*\}[ \t]*$".matches(plain)
    if block or empty {
      let end = offset + line.count_chars()
      let next = if end < source.count_chars() { end + 1 } else { end }
      let header = if empty {
        "jobs:" + newline
      } else if next == end {
        source[offset..end] + newline
      } else {
        source[offset..next]
      }
      let result = source[..offset] + header + job + source[next..]
      let _ = yaml.decode(result)?
      return Ok(result)
    }

    offset += line.count_chars() + 1
  }

  Ok(null)
}

## Plan mutation tooling and an action-locked PR job without writing the checkout.
export proc plan(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let _ = tags
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let pin = tool_pin(catalog)?
  let is_legacy = legacy_gate(root)?
  var changes: Map[Str, Str] = {}
  for name in legacy_names {
    let relative = f"scripts/{name}"
    let target = root / relative
    if is_legacy or ! (target.exists() ?? false) {
      fail f"cannot plan {relative}: path contains a symlink" when ((root / "scripts").is_symlink() ?? false) or (target.is_symlink() ?? false)
      let template = p"repomod/fixers" / name
      let content = template.read_text() ?? { fail f"mutants gate template {name} unreadable: {.message}" }
      changes = changes.set(relative, content)
    }
  }

  if ! has_target(root) {
    let file = root / "Makefile"
    fail "cannot plan Makefile: path is a symlink" when file.is_symlink() ?? false
    let existing = if file.is_file() ?? false {
      file.read_text() ?? { fail f"cannot read Makefile: {.message}" }
    } else {
      ""
    }
    let trimmed = rx"\n+$".replace(existing, with: "")
    changes = changes.set("Makefile", trimmed + (if existing != "" { "\n" } else { "" }) + make_block)
  }

  let found = sources(root, repository)?
  let selected = lane(found.rows)
  return Ok(changes) when ! selected.found or selected.job
  fail "cannot determine pull_request workflow: workflow sources contain problems" unless found.files.problems.is_empty()
  let pins = action_policy.read(root)?.pins
  guard let checkout = pins.get("actions/checkout") else {
    fail "actions.toml is missing the actions/checkout or taiki-e/install-action pin"
  }
  guard let install = pins.get("taiki-e/install-action") else {
    fail "actions.toml is missing the actions/checkout or taiki-e/install-action pin"
  }
  for source in found.rows {
    let newline = if "\r\n" in source.text { "\r\n" } else { "\n" }
    let inserted = insert_job(source.text, job_text(checkout, install, pin, newline))?
    guard let updated = inserted else { fail f"cannot insert the mutants job into {source.path}" }
    changes = changes.set(source.path, updated)
    return workflow_plan.lock(root, changes)
  }

  fail "cannot determine the pull_request workflow to hold the mutants job"
}
