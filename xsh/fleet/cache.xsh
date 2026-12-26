##! Versioned JSON observation caches.

use github
use intent

const nanoseconds = 1000000000

## Cache entries, with the reason they are missing when the file cannot be used.
export type Cached = {entries: intent.Object, problem: Str?}

## Locate a repomod cache file under the user's cache directory.
export proc file(name: Str) [env] -> Path {
  let home = e"HOME" ?? ""
  let root = e"XDG_CACHE_HOME" ?? home + "/.cache"
  fp"{root}/repomod/{name}"
}

## Locate a cache of what one GitHub API origin reported. Repository names repeat across forges,
## so every origin except github.com has its own directory.
export proc forge_file(base: Str, name: Str) [env] -> Path {
  return file(name) when base == github.public_api
  file("forges/" + hash.sha256(bytes.from_text(base)).hex()[..32] + "/" + name)
}

## Read a cache; an absent file is empty and an unusable one reports why.
export proc read(location: Path) -> Cached {
  let empty: intent.Object = {}
  let result = codec.read("json", location)
  if let Err(problem) = result {
    return {entries: empty, problem: null} when problem is NotFound

    return {entries: empty, problem: f"CI cache is unreadable: {problem.message}"}
  } else {
    if let Ok(data) = result {
      if let Ok(table) = data.require(intent.Object) {
        if intent.field(table, "version") is 1 {
          let raw = intent.field(table, "entries")
          if let Ok(entries) = raw.require(intent.Object) {
            return {entries, problem: null}
          }
        }
      }
    }
  }

  {entries: empty, problem: "CI cache has an unsupported format"}
}

## Atomically replace a cache with the given entries.
export proc write(location: Path, entries: intent.Object) [fs, error] -> Result[Unit, Error] {
  location.parent().mkdir()
  location.write_atomic(codec.encode("json", {version: 1, entries})? + "\n")
  Ok()
}

## Save what this process fetched: the entries of `updated` that `original`, as it was read, does not
## have. Another process may have saved its own since then, so they go into the cache as it is now,
## under a lock, and never over an entry fetched later.
export proc update(location: Path, original: intent.Object, updated: intent.Object) [fs, error] -> Result[Unit, Error] {
  location.parent().mkdir()
  let lock = fs.lock(location.parent())?
  with held = lock {
    var entries = read(location).entries
    for entry in updated {
      continue when entry.key in original and original.get(entry.key)? == entry.value
      let present = intent.object_at(entries, entry.key) ?? {}
      let fetched = intent.object_at(updated, entry.key) ?? {}
      continue when epoch_ns(intent.field(present, "fetched_at")) > epoch_ns(intent.field(fetched, "fetched_at"))
      entries = entries.set(entry.key, entry.value)
    }
    write(location, entries)?
  }?
  Ok()
}

## Convert a cached epoch-seconds value to nanoseconds, or -1 when it is not a usable time.
export pure epoch_ns(raw: Any) -> Int {
  if let Ok(seconds) = raw.require(Int) {
    return seconds * nanoseconds when seconds >= 0 and seconds < 9223372036
  } else if let Ok(seconds) = raw.require(Float) {
    return (seconds * 1000000000.0).floor() ?? -1
  }

  -1
}

## Return the newest entry stored for a repository under any commit, or an empty record.
export pure latest(cached: Cached, name: Str) -> intent.Object {
  var newest: intent.Object = {}
  var newest_at = -1
  for item in cached.entries {
    if item.key.starts_with(name + "@") {
      if let Ok(row) = item.value.require(intent.Object) {
        let fetched = epoch_ns(intent.field(row, "fetched_at"))
        if fetched > newest_at {
          newest = row
          newest_at = fetched
        }
      }
    }
  }

  newest
}

## Whole seconds since an entry was fetched, never negative.
export pure age(row: intent.Object, now: Int) -> Int {
  let fetched = epoch_ns(intent.field(row, "fetched_at"))
  if fetched > now { 0 } else { (now - fetched) / nanoseconds }
}
