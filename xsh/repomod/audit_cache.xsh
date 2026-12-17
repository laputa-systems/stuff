##! Audit cache reads, concurrent merges, and targeted invalidation.

use casefold
use fleet.intent
use jsonout

## Original cache state and a working copy prepared for audit lookups.
export type Session = {original: intent.Object, working: intent.Object}

## Whether a numeric fetch time remains within the 24-hour cache lifetime.
export pure fresh(fetched_at: Any, now: Float) -> Bool {
  let timestamp = if let Ok(value) = fetched_at.require(Int) {
    value.float()
  } else if let Ok(value) = fetched_at.require(Float) {
    value
  } else {
    return false
  }
  return false when codec.encode("json", timestamp) is Err(_)
  now - timestamp < 86400.0
}

## Read the cache, treating an unavailable or malformed file as empty.
export proc read(path: Path) [fs] -> intent.Object {
  let empty: intent.Object = {}
  guard let contents = path.read_text() else { return empty }
  guard let value = codec.decode("json", contents) else { return empty }
  value.require(intent.Object) ?? empty
}

## Read a session without holding a lock across the caller's lookup work.
export proc begin(path: Path) [fs] -> Session {
  let original = read(path)
  var working = original
  for section in ["latest", "osv"] {
    if ! (intent.field(working, section) is intent.Object) { working = working.set(section, {}) }
  }

  {original, working}
}

pure integer(value: Any) -> Int? {
  if let Ok(number) = value.require(Int) { return number }
  if let Ok(boolean) = value.require(Bool) { return if boolean { 1 } else { 0 } }
  null
}

pure equal(left: Any, right: Any) -> Bool {
  return true when left == right
  let first = integer(left)
  let second = integer(right)
  return first == second when first != null and second != null
  if first != null {
    if let Ok(number) = right.require(Float) {
      if let Ok(rounded) = number.floor() { return rounded == first and number == rounded.float() }
    }
  }

  if second != null {
    if let Ok(number) = left.require(Float) {
      if let Ok(rounded) = number.floor() { return rounded == second and number == rounded.float() }
    }
  }

  if let Ok(a) = left.require(intent.Object) {
    guard let b = right.require(intent.Object) else { return false }
    return false when a.len() != b.len()
    for item in a {
      return false unless item.key in b
      return false unless equal(item.value, b.get(item.key) ?? null)
    }

    return true
  }

  if let Ok(a) = left.require(List[Any]) {
    guard let b = right.require(List[Any]) else { return false }
    return false when a.len() != b.len()
    for index, value in a { return false unless equal(value, b[index]) }
    return true
  }

  false
}

pure merge_section(current: Any, original: Any, working: Any) -> Any {
  return current when equal(working, original)
  guard let updated = working.require(intent.Object) else { return working }
  guard let existing = current.require(intent.Object) else { return working }
  var initial: intent.Object = {}
  if original != null {
    guard let parsed = original.require(intent.Object) else { return working }
    initial = parsed
  }

  var merged = existing
  for name in initial.keys() { if name not in updated { merged = merged.remove(name) } }
  for item in updated {
    if item.key not in initial or ! equal(initial.get(item.key) ?? null, item.value) {
      merged = merged.set(item.key, item.value)
    }
  }

  merged
}

## Merge the caller's changes against the newest cache at section and entry granularity.
export pure merge(current: intent.Object, original: intent.Object, working: intent.Object) -> intent.Object {
  var merged = current
  for name in original.keys() { if name not in working { merged = merged.remove(name) } }
  for item in working {
    let value = merge_section(intent.field(merged, item.key), intent.field(original, item.key), item.value)
    merged = merged.set(item.key, value)
  }

  merged
}

pure compact(value: Any) -> Result[Str, Error] {
  if let Ok(object) = value.require(intent.Object) {
    let keys = object.keys() |> sort |> collect()
    let fields = [jsonout.string(name) + ":" + compact(object.get(name)?)? for name in keys]
    return Ok("{" + fields.join(",") + "}")
  }

  if let Ok(items) = value.require(List[Any]) {
    return Ok("[" + [compact(item)? for item in items].join(",") + "]")
  }

  if let Ok(text) = value.require(Str) { return Ok(jsonout.string(text)) }
  codec.encode("json", value)
}

proc write_merged(path: Path, original: intent.Object, working: intent.Object) {
  let updated = merge(read(path), original, working)
  path.write_atomic(compact(updated)? + "\n")
  Ok(())
}

## Merge and atomically persist a session under an interprocess lock.
export proc commit(path: Path, original: intent.Object, working: intent.Object) [fs, error] -> Result[Unit, Error] {
  path.parent().mkdir()
  let lock_file = path.parent() / (path.name() + ".lock")
  let lock = fs.lock(lock_file)?
  with held = lock { write_merged(path, original, working) }?
  Ok(())
}

## Remove cached latest versions for selected registries and optionally package names.
export proc forget_latest(path: Path, sources: List[Str], names: List[Str]? = null) [fs, error] -> Result[Int, Error] {
  let session = begin(path)
  var working = session.working
  var total = 0
  let ecosystems = ["crates", "npm", "pypi"]
  let sections = if names == null { ["latest", "npm_releases"] } else { ["latest"] }
  for section in sections {
    guard let entries = intent.field(working, section).require(intent.Object) else { continue }
    let prefixes = if section == "npm_releases" {
      [source + ":" for source in sources]
    } else if names == null {
      [f"{ecosystem}:{source}:" for source in sources for ecosystem in ecosystems]
    } else {
      [f"{ecosystem}:{source}:{casefold.fold(name)}:" for source in sources for ecosystem in ecosystems for name in names]
    }
    var kept = entries
    for row in entries {
      if ! [prefix for prefix in prefixes if row.key.starts_with(prefix)].is_empty() {
        kept = kept.remove(row.key)
        total += 1
      }
    }

    working = working.set(section, kept)
  }

  commit(path, session.original, working)
  Ok(total)
}
