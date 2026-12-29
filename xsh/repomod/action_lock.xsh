##! Read approved action pins and per-workflow lock coverage.

use actions_pins
use fleet.intent
use ownedpolicy

type Object = Map[Str, Any]

const lock_path = ".github/workflows/actions.lock"
const sha = rx"(?i)^[0-9a-f]{40}$"

## A remote action invocation and whether it can use a lockfile tag.
export type ActionRef = {name: Str, ref: Str, lockable: Bool}

## The lockfile's resolved commits and direct workflow coverage.
export type ActionLock = {commits: Map[Str, Str], workflows: Map[Str, Set[Str]]}

## Validated policy pins and a repository's lockfile.
export type ActionPins = {pins: Map[Str, actions_pins.Pin], lock: ActionLock}

## A structured approval problem and its user-facing description.
export type Issue = {kind: Str, message: Str}

pure value(row: Object, key: Str) -> Any { intent.field(row, key) }

pure repr(raw: Any) -> Str {
  return "None" when raw == null
  return ownedpolicy.repr(raw.require(Str) ?? "") when raw is Str
  return if raw is true { "True" } else { "False" } when raw is Bool
  if let Ok(items) = raw.require(List[Any]) { return "[" + [repr(item) for item in items].join(", ") + "]" }
  if let Ok(fields) = raw.require(Object) {
    return "{" + [ownedpolicy.repr(entry.key) + ": " + repr(entry.value) for entry in fields].join(", ") + "}"
  }

  codec.encode("json", raw) ?? "None"
}

## Parse a static remote action reference, excluding local and dynamic uses.
export pure parse_action_ref(raw: Any, lockable: Bool) -> ActionRef? {
  guard let text = raw.require(Str) else { return null }
  return null when r"${{" in text or text.starts_with("./") or text.starts_with(r"$/") or text.starts_with("docker://")
  let pattern = rx"(?u)^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[^@ \t\n\r\f\x0b]+)?)@([^@ \t\n\r\f\x0b]+)\z"
  return null unless pattern.matches(text)
  let parts = pattern.captures(text)
  ActionRef(name: parts[1], ref: parts[2], lockable:)
}

## Return the repository action key used for policy and lock lookup.
export pure action_name(reference: ActionRef) -> Str {
  let name = reference.name.lower()
  if name == "laputa-systems/buildlib/ci-filter" { name } else { name.split("/")[..2].join("/") }
}

## Return the full original invocation text.
export pure spec(reference: ActionRef) -> Str { f"{reference.name}@{reference.ref}" }

## Return the normalized action key and original reference for the lockfile.
export pure lock_key(reference: ActionRef) -> Str { f"{action_name(reference)}@{reference.ref}" }

## Render the policy-approved form of an action reference.
export pure pinned(reference: ActionRef, pin: actions_pins.Pin) -> Str {
  actions_pins.action_ref(reference.name, pin, reference.lockable)
}

## Return the union of the direct lock keys covered by all workflows.
export pure direct_keys(lock: ActionLock) -> Set[Str] {
  var keys: Set[Str] = set.from([])
  for entry in lock.workflows { keys = set.from([@keys.to_list(), @entry.value.to_list()]) }
  keys
}

## Read and validate a repository lockfile, rejecting symlinked path components.
export proc read_lock(root: Path) [fs, error] -> Result[ActionLock, Error] {
  let path = root / lock_path
  for relative in [".github", ".github/workflows", lock_path] {
    fail f"cannot read {lock_path}: lockfile path contains a symlink" when (root / relative).kind()? == "symlink"
  }

  let present = path.kind(follow_symlinks: true)? != null
  return Ok(ActionLock(commits: {}, workflows: {})) unless present
  fail f"cannot read {lock_path}: expected a regular lockfile" unless path.kind()? == "file"
  let source = path.read_text() ?? { fail f"cannot read {lock_path}: {.message}" }
  let decoded = yaml.decode(source) ?? { fail f"cannot read {lock_path}: {.message}" }
  guard let doc = decoded.require(Object) else { fail f"cannot read {lock_path}: expected a v0.0.3 lockfile" }
  fail f"cannot read {lock_path}: expected a v0.0.3 lockfile" unless value(doc, "version") is "v0.0.3"
  let empty: Object = {}
  let dependency_value: Any = if "dependencies" in doc { value(doc, "dependencies") } else { empty }
  let workflow_value: Any = if "workflows" in doc { value(doc, "workflows") } else { empty }
  guard let dependencies = dependency_value.require(Object) else {
    fail f"cannot read {lock_path}: expected dependencies and workflows mappings"
  }
  guard let workflows = workflow_value.require(Object) else {
    fail f"cannot read {lock_path}: expected dependencies and workflows mappings"
  }
  var commits: Map[Str, Str] = {}
  for entry in dependencies {
    let detail = entry.value.require(Object) ?? {}
    let commit = value(detail, "commit").require(Str) ?? ""
    fail f"cannot read {lock_path}: invalid dependency commit for {ownedpolicy.repr(entry.key)}" unless commit.starts_with(
      "sha1-",
    ) and sha.matches(commit[5..])
    commits = commits.set(entry.key, commit[5..].lower())
  }

  var coverage: Map[Str, Set[Str]] = {}
  for entry in workflows {
    let items = entry.value.require(List[Any]) ?? { |_|
      fail f"cannot read {lock_path}: invalid dependency list for {ownedpolicy.repr(entry.key)}"
    }
    let keys = collect {
      for item in items {
        guard let key = item.require(Str) else {
          fail f"cannot read {lock_path}: invalid dependency in {ownedpolicy.repr(entry.key)}: {repr(item)}"
        }
        fail f"cannot read {lock_path}: invalid dependency in {ownedpolicy.repr(entry.key)}: {ownedpolicy.repr(key)}" when key not in commits
        yield key
      }
    }
    coverage = coverage.set(entry.key, set.from(keys))
  }

  Ok(ActionLock(commits:, workflows: coverage))
}

## Read the approved policy and repository's lockfile.
export proc read(root: Path, policy_file: Path) [fs, error] -> Result[ActionPins, Error] {
  let source = policy_file.read_text() ?? { fail f"cannot read approved action pins at {policy_file}: {.message}" }
  let _ = codec.decode("toml", source) ?? { fail f"cannot read approved action pins at {policy_file}: {.message}" }
  let pins = actions_pins.parse(source)?
  let lock = read_lock(root)?
  Ok(ActionPins(pins:, lock:))
}

## Diagnose an action reference against approved pins and workflow coverage.
export pure issue(pins: ActionPins, reference: ActionRef, path: Str) -> Issue? {
  let action = action_name(reference)
  guard let pin = pins.pins.get(action) else {
    return Issue(kind: "unknown-action", message: f"no approved pin for {action}")
  }
  let current = spec(reference)
  var commit = ""
  if sha.matches(reference.ref) {
    commit = reference.ref.lower()
  } else if ! reference.lockable or actions_pins.lock_policy(pin) == "inline-sha" {
    return Issue(kind: "missing-lock-pin", message: f"{current} requires an inline SHA")
  } else {
    let key = lock_key(reference)
    let covered = pins.lock.workflows.get(path) ?? set.from([])
    if key not in covered {
      return Issue(kind: "missing-lock-pin", message: f"{current} has no lock pin for this workflow")
    }

    commit = pins.lock.commits.get(key) ?? ""
  }

  if commit != pin.sha {
    Issue(kind: "mismatched-pin", message: f"{current} resolves to {commit}, expected approved SHA {pin.sha}")
  } else {
    null
  }
}

## Test whether a workflow step is an approved invocation of the named action.
export pure approves_step(pins: ActionPins, raw: Any, name: Str, path: Str) -> Bool {
  guard let reference = parse_action_ref(raw, true) else { return false }
  reference.name.lower() == name and issue(pins, reference, path) == null
}
