##! Validate and plan approved consumer tool lock pins.

use finding
use jsonout
use ownedpolicy

type Object = Map[Str, Any]
const id = "tools-lock"
const policy_relative = "fleet/policy/tools-lock.toml"
const lock_paths = ["tools.lock.json", ".github/tools.lock.json", "tools/sync/tools.lock.json"]
const known = ["gluon", "rg", "fd", "jaq", "ast-grep", "bun", "git", "ssh", "oxish", "cmake", "node", "cpython", "llvm", "llvm-dev", "ffmpeg-runtime", "ffmpeg-tools", "ffmpeg-play-sdk", "ffmpeg-fixtures", "mold", "zig", "kache", "kache-engine", "shuck"]

pure keys(object: Object) -> List[Str] { [item.key for item in object] |> sort() |> collect() }
pure value(object: Object, key: Str) -> Any { object.get(key) ?? null }

pure approved_entry(raw: Any, where: Str) -> Result[Object, Error] {
  guard let entry = raw.require(Object) else { fail f"{where} must be a table" }
  let required = ["repository", "tag", "product", "version", "assets"]
  let missing = [key for key in required if key not in entry] |> sort() |> collect()
  let extra = [key for key in keys(entry) if key not in required]
  var problems = []
  if !missing.is_empty() { problems = [@problems, "missing " + missing.join(", ")] }
  if !extra.is_empty() { problems = [@problems, "unexpected " + extra.join(", ")] }
  if !problems.is_empty() { fail f"{where}: {problems.join("; ")}" }
  for key in ["repository", "tag", "product", "version"] {
    fail f"{where}.{key} must be a string" unless value(entry, key) is Str
  }
  guard let assets = value(entry, "assets").require(Object) else { fail f"{where}.assets must be a non-empty table" }
  fail f"{where}.assets must be a non-empty table" when assets.is_empty()
  for {key: triple, value: pin_raw} in assets {
    fail f"{where}.assets keys must be target triples" when triple == ""
    let asset_where = f"{where}.assets.{triple}"
    guard let pin = pin_raw.require(Object) else { fail f"{asset_where} must be a table" }
    fail f"{asset_where} must contain only name, size, and sha256" unless keys(pin) == ["name", "sha256", "size"]
    let name = value(pin, "name").require(Str) ?? ""
    fail f"{asset_where}.name must be a non-empty string" when name == ""
    guard let size = value(pin, "size").require(Int) else { fail f"{asset_where}.size must be a non-negative integer" }
    fail f"{asset_where}.size must be a non-negative integer" when size < 0
    let sha = value(pin, "sha256").require(Str) ?? ""
    fail f"{asset_where}.sha256 must be 64 lowercase hex digits" unless rx"^[0-9a-f]{64}$".matches(sha)
  }
  Ok(entry)
}

## Read and validate a policy file.
export proc read_policy(file: Path) [fs, error] -> Result[Object, Error] {
  fail "tools-lock policy is a symlink" when file.is_symlink() ?? false
  let source = file.read_text() ?? { |problem| fail f"cannot load tools-lock policy: {problem.message}" }
  let decoded = codec.decode("toml", source) ?? { |problem| fail f"cannot load tools-lock policy: {problem.message}" }
  let data = decoded.require(Object) ?? {}
  fail "unknown or missing tools-lock policy, or invalid version" unless [key for key in keys(data) if key not in ["version", "tools"]].is_empty() and value(data, "version") is 1
  guard let raw = value(data, "tools").require(Object) else { fail "tools-lock policy needs a [tools] table" }
  var approved: Object = {}
  for {key: name, value: entry} in raw {
    fail "tools-lock policy tool names must be non-empty strings" when name == ""
    approved = approved.set(name, approved_entry(entry, f"tools.{name}")?)
  }
  Ok(approved)
}

pure repr(raw: Any) -> Str {
  if raw == null { return "None" }
  if raw is Str { return ownedpolicy.repr(raw.require(Str) ?? "") }
  if raw is Bool { return if raw is true { "True" } else { "False" } }
  if raw is List[Any] {
    let items = raw.require(List[Any]) ?? []
    return "[" + [repr(item) for item in items].join(", ") + "]"
  }
  if raw is Object {
    let object = raw.require(Object) ?? {}
    var entries: List[Str] = []
    for key in keys(object) { entries = [@entries, ownedpolicy.repr(key) + ": " + repr(value(object, key))] }
    return "{" + entries.join(", ") + "}"
  }
  codec.encode("json", raw) ?? "None"
}

pure json_text(raw: Any, level: Int) -> Result[Str, Error] {
  if raw is Object {
    let object = raw.require(Object)?
    var members: List[jsonout.Member] = []
    for key in keys(object) { members = [@members, jsonout.Member(key:, value: json_text(value(object, key), level + 1)?)] }
    return Ok(jsonout.object(level, members))
  }
  if raw is List[Any] {
    let items = raw.require(List[Any])?
    var rendered = []
    for item in items { rendered = [@rendered, json_text(item, level + 1)?] }
    return Ok(jsonout.array(level, rendered))
  }
  if raw is Str { return Ok(jsonout.string(raw.require(Str)?)) }
  codec.encode("json", raw)
}

pure same(left: Any, right: Any) -> Bool {
  let first = json_text(left, 0) ?? ""
  let second = json_text(right, 0) ?? ""
  first == second and first != ""
}

pure entry_findings(document: Object, relative: Str, repository: Str, approved: Object, source: Str) -> List[finding.Finding] {
  let schema = value(document, "schema")
  if !(schema is Int) or !(schema is 1) {
    let shown = repr(schema)
    return [finding.finding(repository, id, relative, f"{relative} schema must be 1, found {shown}")]
  }
  guard let tools = value(document, "tools").require(Object) else {
    return [finding.finding(repository, id, relative, f"{relative} tools must be an object")]
  }
  var findings: List[finding.Finding] = []
  let order = json.declared_keys(source, path: ["tools"]) ?? keys(tools)
  for tool in order {
    let raw = value(tools, tool)
    if tool not in known {
      let name = ownedpolicy.repr(tool)
      findings = [@findings, finding.finding(repository, id, relative, f"{relative} records unknown tool {name}")]
      continue
    }
    continue unless tool in approved
    let entry = value(approved, tool)
    continue when same(raw, entry)
    let raw_entry = raw.require(Object) ?? {}
    let expected_entry = entry.require(Object) ?? {}
    let tag = repr(value(raw_entry, "tag"))
    let expected = repr(value(expected_entry, "tag"))
    findings = [@findings, finding.finding(repository, id, relative, f"{relative} pins {tool} at {tag}; policy approves {expected}", fixable: true)]
  }
  findings
}

## Check lock files against the supplied policy path.
export proc check_policy(root: Path, repository: Str, policy: Path) [fs, error] -> Result[List[finding.Finding], Error] {
  let approved = read_policy(policy) ?? { |problem| return Ok([finding.finding(repository, id, policy_relative, problem.message, "operational")]) }
  var findings: List[finding.Finding] = []
  for relative in lock_paths {
    let file = root / relative
    continue when (file.is_symlink() ?? false) or !(file.exists() ?? false)
    let text = file.read_text() ?? { |problem|
      findings = [@findings, finding.finding(repository, id, relative, f"cannot read {relative}: {problem.message}", "operational")]
      continue
    }
    let decoded = codec.decode("json", text) ?? { |problem|
      let kind = match problem {
        CodecError.DuplicateKey {..} => "operational"
        else => "violation"
      }
      findings = [@findings, finding.finding(repository, id, relative, f"{relative} is not a valid JSON object: {problem.message}", kind)]
      continue
    }
    guard let document = decoded.require(Object) else {
      findings = [@findings, finding.finding(repository, id, relative, f"{relative} is not a valid JSON object: expected an object")]
      continue
    }
    findings = findings + entry_findings(document, relative, repository, approved, text)
  }
  Ok(findings)
}

## Plan lock rewrites using the supplied policy path.
export proc plan_policy(root: Path, policy: Path) [fs, error] -> Result[Map[Str, Str], Error] {
  let approved = read_policy(policy) ?? { |problem| return Ok({}) }
  var changes: Map[Str, Str] = {}
  for relative in lock_paths {
    let file = root / relative
    continue when (file.is_symlink() ?? false) or !(file.exists() ?? false)
    let text = file.read_text() ?? { |problem| continue }
    let decoded = codec.decode("json", text) ?? { |problem| continue }
    guard let document = decoded.require(Object) else { continue }
    continue unless value(document, "schema") is Int and value(document, "schema") is 1
    guard let tools = value(document, "tools").require(Object) else { continue }
    var updated = tools
    var changed = false
    for {key: name, value: entry} in approved {
      if name in tools and !same(value(tools, name), entry) {
        updated = updated.set(name, entry)
        changed = true
      }
    }
    continue unless changed
    let result = json_text(document.set("tools", updated), 0)? + "\n"
    if result != text { changes = changes.set(relative, result) }
  }
  Ok(changes)
}

## Check the checkout against the fleet policy.
export proc check(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  check_policy(root, repository, fp"fleet/policy/tools-lock.toml")
}

## Return the approved lock rewrite plan.
export proc plan(root: Path, repository: Str) [fs, error] -> Result[Map[Str, Str], Error] {
  plan_policy(root, fp"fleet/policy/tools-lock.toml")
}
