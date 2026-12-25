##! Compose Cargo, source-lock and tool-lock release handoff checks and plans.
use finding
use fleet.intent
use handoff_cargo as cargo
use handoff_model as model
use handoff_sources as sources
use jsonout
use ownedpolicy
use tools_lock

type Object = Map[Str, Any]

type ToolLock = {relative: Str, tools: Object}

## Rule identifier.
export const id = "release-handoff"

## Paths the handoff fixer may change.
export const allowed_paths = [
  "Cargo.toml",
  "**/Cargo.toml",
  "Cargo.lock",
  "**/Cargo.lock",
  "sources.lock.json",
  "**/sources.lock.json",
  "tools.lock.json",
  ".github/tools.lock.json",
  "tools/sync/tools.lock.json",
]

pure value(row: Object, key: Str) -> Any { intent.field(row, key) }

pure same(a: Any, b: Any) -> Bool { (jsonout.sorted_value(a, 0) ?? "") == (jsonout.sorted_value(b, 0) ?? "?") }

pure repr(item: Any) -> Str {
  guard item != null else { return "None" }
  return ownedpolicy.repr(item.require(Str) ?? "") when item is Str
  return if item is true { "True" } else { "False" } when item is Bool
  if let Ok(items) = item.require(List[Any]) { return "[" + [repr(element) for element in items].join(", ") + "]" }
  if let Ok(object) = item.require(Object) {
    let keys = object.keys() |> sort |> collect()
    return "{" + [ownedpolicy.repr(key) + ": " + repr(value(object, key)) for key in keys].join(", ") + "}"
  }

  codec.encode("json", item) ?? "None"
}

proc tool_locks(root: Path) -> Result[List[ToolLock], Error] {
  let locks: List[ToolLock] = collect {
    for relative in tools_lock.lock_paths {
      let file = root / relative
      continue when (file.is_symlink() ?? false) or ! (file.exists() ?? false)
      let decoded = codec.decode("json", file.read_text()?)?
      guard let row = decoded.require(Object) else { continue }
      guard let tools = value(row, "tools").require(Object) else { continue }
      yield ToolLock(relative:, tools:)
    }
  }
  Ok(locks)
}

## Discover the producer's Cargo, source-lock and tool-lock pins.
export proc pins(root: Path, producer: model.Producer) [fs, error] -> Result[model.Pins, Error] {
  let found = cargo.pins(root, producer)?
  var kinds = found.kinds
  for kind in sources.pins(root, producer)? { kinds = kinds.add(kind) }
  for lock in tool_locks(root)? {
    for {key: name, value: _} in producer.tools {
      if name in lock.tools { kinds = kinds.add("tools-lock") }
    }
  }

  Ok(model.Pins(crates: found.crates, kinds:))
}

## Check each pin class in the same order as the original handoff rule.
export proc check(
  root: Path,
  repository: Str,
  handoff: model.Handoff,
) [fs, error] -> Result[List[finding.Finding], Error] {
  var rows = cargo.findings(root, repository, handoff)? + sources.findings(root, repository, handoff)?
  for lock in tool_locks(root)? {
    for {key: name, value: approved} in handoff.producer.tools {
      continue unless name in lock.tools
      let existing = value(lock.tools, name)
      continue when same(existing, approved)
      let entry = existing.require(Object) ?? {}
      let old_tag = repr(value(entry, "tag"))
      let new_tag = repr(value(approved, "tag"))
      rows += [
        finding.finding(
          repository,
          id,
          lock.relative,
          f"{lock.relative} pins {name} at {old_tag}; fleet/policy/tools-lock.toml approves {new_tag}",
          fixable: true,
        ),
      ]
    }
  }

  Ok(rows)
}

## Build a combined plan without touching the checkout.
export proc plan(root: Path, handoff: model.Handoff) [fs, net, process, env, error] -> Result[Map[Str, Str], Error] {
  var changes = sources.plan(root, handoff)?
  var approved: Object = {}
  for {key: name, value: entry} in handoff.producer.tools { approved = approved.set(name, entry) }
  for {key: path, value: content} in tools_lock.pin_approved(root, approved)? { changes = changes.set(path, content) }
  for {key: path, value: content} in cargo.plan(root, handoff)? { changes = changes.set(path, content) }
  Ok(changes)
}

## Commit subject for a resolved producer release.
export pure commit_message(handoff: model.Handoff) -> Str {
  let names = handoff.producer.repository.split("/")
  let name = names[-1]
  let rev = if handoff.revision.byte_len() <= 12 { handoff.revision } else { handoff.revision[..12] }
  f"build(deps): adopt {name} {rev}"
}
