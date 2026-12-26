##! Validate and plan approved consumer tool lock pins.

use finding
use fleet.github
use fleet.intent
use jsonout
use ownedpolicy

type Object = Map[Str, Any]

const id = "tools-lock"
const policy_relative = "fleet/policy/tools-lock.toml"

## Repository locations supported by the tools lock and release handoff rules.
export const lock_paths = ["tools.lock.json", ".github/tools.lock.json", "tools/sync/tools.lock.json"]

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

pure keys(object: Object) -> List[Str] { [item.key for item in object] |> sort |> collect() }

pure value(object: Object, key: Str) -> Any { object.get(key) ?? null }

pure approved_entry(raw: Any, where: Str) -> Result[Object, Error] {
  guard let entry = raw.require(Object) else { fail f"{where} must be a table" }
  let required = ["repository", "tag", "product", "version", "assets"]
  let missing = [key for key in required if key not in entry] |> sort |> collect()
  let extra = [key for key in keys(entry) if key not in required]
  var problems = []
  if ! missing.is_empty() { problems = [@problems, "missing " + missing.join(", ")] }
  if ! extra.is_empty() { problems = [@problems, "unexpected " + extra.join(", ")] }
  if ! problems.is_empty() { fail f"{where}: {problems.join("; ")}" }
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
  let source = file.read_text() ?? { fail f"cannot load tools-lock policy: {.message}" }
  let decoded = codec.decode("toml", source) ?? { fail f"cannot load tools-lock policy: {.message}" }
  let data = decoded.require(Object) ?? {}
  fail "unknown or missing tools-lock policy, or invalid version" unless [key for key in keys(data) if key not in [
    "version",
    "tools",
  ]].is_empty() and value(data, "version") is 1
  guard let raw = value(data, "tools").require(Object) else { fail "tools-lock policy needs a [tools] table" }
  var approved: Object = {}
  for {key: name, value: entry} in raw {
    fail "tools-lock policy tool names must be non-empty strings" when name == ""
    approved = approved.set(name, approved_entry(entry, f"tools.{name}")?)
  }

  Ok(approved)
}

pure repr(raw: Any) -> Str {
  guard raw != null else { return "None" }
  return ownedpolicy.repr(raw.require(Str) ?? "") when raw is Str
  return if raw is true { "True" } else { "False" } when raw is Bool
  if raw is List[Any] {
    let items = raw.require(List[Any]) ?? []
    return "[" + [repr(item) for item in items].join(", ") + "]"
  }

  if raw is Object {
    let object = raw.require(Object) ?? {}
    var entries = []
    for key in keys(object) { entries = [@entries, ownedpolicy.repr(key) + ": " + repr(value(object, key))] }
    return "{" + entries.join(", ") + "}"
  }

  codec.encode("json", raw) ?? "None"
}

pure same(left: Any, right: Any) -> Bool {
  let first = jsonout.sorted_value(left, 0) ?? ""
  let second = jsonout.sorted_value(right, 0) ?? ""
  first == second and first != ""
}

## The approved entry with only the platforms the lock's entry already has, because a consumer pins the
## ones it uses and an older buildlib rejects a lock that names a platform it doesn't know.
export pure approved_for(raw: Any, approved: Any) -> Any {
  let entry = approved.require(Object) ?? {}
  let locked = value(raw.require(Object) ?? {}, "assets").require(Object) ?? {}
  var assets: Object = {}
  for {key: triple, value: pin} in value(entry, "assets").require(Object) ?? {} {
    if triple in locked { assets = assets.set(triple, pin) }
  }
  if assets.is_empty() { approved } else { entry.set("assets", assets) }
}

pure entry_findings(
  document: Object,
  relative: Str,
  repository: Str,
  approved: Object,
  source: Str,
) -> List[finding.Finding] {
  let schema = value(document, "schema")
  if ! (schema is Int) or ! (schema is 1) {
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
    let entry = approved_for(raw, value(approved, tool))
    continue when same(raw, entry)
    let raw_entry = raw.require(Object) ?? {}
    let expected_entry = entry.require(Object) ?? {}
    let tag = repr(value(raw_entry, "tag"))
    let expected = repr(value(expected_entry, "tag"))
    findings = [
      @findings,
      finding.finding(
        repository,
        id,
        relative,
        f"{relative} pins {tool} at {tag}; policy approves {expected}",
        fixable: true,
      ),
    ]
  }

  findings
}

## Check lock files against the supplied policy path.
export proc check_policy(
  root: Path,
  repository: Str,
  policy: Path,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let approved = read_policy(policy) ?? {
    return Ok([finding.finding(repository, id, policy_relative, .message, "operational")])
  }
  var findings: List[finding.Finding] = []
  for relative in lock_paths {
    let file = root / relative
    continue when file.kind()? == "symlink" or file.kind(follow_symlinks: true)? == null
    let text = file.read_text() ?? {
      findings = [
        @findings,
        finding.finding(repository, id, relative, f"cannot read {relative}: {.message}", "operational"),
      ]
      continue
    }
    let decoded = codec.decode("json", text) ?? {
      let kind = match . {
        CodecError.DuplicateKey {..} => "operational",
        else => "violation",
      }
      findings = [
        @findings,
        finding.finding(repository, id, relative, f"{relative} is not a valid JSON object: {.message}", kind),
      ]
      continue
    }
    guard let document = decoded.require(Object) else {
      findings = [
        @findings,
        finding.finding(repository, id, relative, f"{relative} is not a valid JSON object: expected an object"),
      ]
      continue
    }
    findings = findings + entry_findings(document, relative, repository, approved, text)
  }

  Ok(findings)
}

# A lock the repair can edit, or null.
proc editable(file: Path) -> Object? {
  return null when (file.is_symlink() ?? false) or ! (file.exists() ?? false)
  guard let text = file.read_text() else { return null }
  guard let decoded = codec.decode("json", text) else { return null }
  guard let document = decoded.require(Object) else { return null }
  return null unless value(document, "schema") is Int and value(document, "schema") is 1
  document
}

# Release routes and their publication times. Only a release the lock pins may be deleted.
proc publication_times(routes: List[Str], approved: List[Str]) -> Result[Map[Str, Str], Error] {
  var times: Map[Str, Str] = {}
  let replies = github.fetch(github.client(), routes)?
  for index, reply in replies {
    continue when reply.status == 404 and routes[index] not in approved
    fail f"cannot read {routes[index]} to compare releases: {reply.problem ?? ""}" when reply.problem != null
    let release = reply.value.require(intent.Object)?
    times = times.set(routes[index], intent.field(release, "published_at").require(Str)?)
  }

  Ok(times)
}

pure release_route(repository: Str, tag: Str) -> Str { f"repos/{repository}/releases/tags/{tag}" }

type Pin = {relative: Str, tool: Str, tag: Str, locked: Str, wanted: Str}

# A pin published after the approved release means the policy is behind, not the consumer.
proc refuse_newer_pins(root: Path, approved: Object, published: Map[Str, Str]?) {
  let pins: List[Pin] = collect {
    for relative in lock_paths {
      guard let document = editable(root / relative) else { continue }
      let tools = value(document, "tools").require(Object) ?? {}
      for {key: tool, value: raw} in approved {
        let entry = raw.require(Object) ?? {}
        let current = value(tools, tool).require(Object) ?? {}
        guard let tag = value(current, "tag").require(Str) else { continue }
        let repository = value(entry, "repository").require(Str)?
        let wanted = value(entry, "tag").require(Str)?
        continue when tag == wanted or value(current, "repository") != repository
        yield Pin(
          relative:,
          tool:,
          tag:,
          locked: release_route(repository, tag),
          wanted: release_route(repository, wanted),
        )
      }
    }
  }
  return Ok(()) when pins.is_empty()
  let routes = set.from([pin.locked for pin in pins] + [pin.wanted for pin in pins]).to_list() |> sort |> collect()
  let times = published ?? publication_times(routes, [pin.wanted for pin in pins])?
  let newer = [
    f"{pin.tool} {pin.tag} in {pin.relative}" for pin in pins
    if pin.locked in times and pin.wanted in times and times.get(pin.locked)? > times.get(pin.wanted)?
  ]
  fail f"{newer.join(", ")}: published after the approved release; approve it in {policy_relative} instead of downgrading" unless newer.is_empty()
  Ok(())
}

## Plan lock rewrites using the supplied policy path, refusing to replace a pin newer than the approved
## release. `published` replaces GitHub's publication times, keyed by release route.
export proc plan_policy(
  root: Path,
  policy: Path,
  published: Map[Str, Str]? = null,
) [fs, net, process, env, error] -> Result[Map[Str, Str], Error] {
  guard let approved = read_policy(policy) else { return Ok({}) }
  let changes = pin_approved(root, approved)?
  if ! changes.is_empty() { refuse_newer_pins(root, approved, published) }
  Ok(changes)
}

## Update only declared tools present in the supplied set of approved releases.
export proc pin_approved(root: Path, approved: Object) [fs, error] -> Result[Map[Str, Str], Error] {
  var changes: Map[Str, Str] = {}
  for relative in lock_paths {
    guard let document = editable(root / relative) else { continue }
    guard let tools = value(document, "tools").require(Object) else { continue }
    var updated = tools
    var changed = false
    for {key: name, value: entry} in approved {
      continue unless name in tools
      let expected = approved_for(value(tools, name), entry)
      continue when same(value(tools, name), expected)
      updated = updated.set(name, expected)
      changed = true
    }

    continue unless changed
    let result = jsonout.sorted_value(document.set("tools", updated), 0)? + "\n"
    if result != (root / relative).read_text()? { changes = changes.set(relative, result) }
  }

  Ok(changes)
}

## Use the policy beside the launcher's catalog, regardless of the calling directory.
export proc policy_file() [env] -> Path {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  catalog.parent() / "policy" / "tools-lock.toml"
}
