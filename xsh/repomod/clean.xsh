##! Remove catalogued generated artifacts from verified checkouts.

use fleet.checkout
use fleet.intent
use sync

enum Action {
    Absent,
    Planned,
    Removed,
    Skipped,
    Failed,
}

type Outcome = {repository: Str, name: Str, action: Action, message: Str}

type Prepared = {name: Str, root: FsRoot, dev: Int, ino: Int}

pure outcome(repository: Str, name: Str, action: Action, message: Str) -> Outcome {
  Outcome(repository:, name:, action:, message:)
}

pure names(tags: List[Str]) -> List[Str] {
  var found: Set[Str] = set.empty()
  if "rust" in tags { found = found.add("target") }
  if "python" in tags {
    for item in [".venv", "venv", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache"] {
      found = found.add(item)
    }
  }

  if "javascript" in tags or "typescript" in tags { found = found.add("node_modules") }
  if "zig" in tags { found = found.add(".zig-cache").add("zig-cache") }
  if "swift" in tags { found = found.add(".build") }
  [item for item in found] |> sort-by(name_key) |> collect()
}

pure name_key(name: Str) -> Str { name.lower() }

## Check that the current entry still names the directory held during inspection.
export proc unchanged(parent: FsRoot, relative: RelPath, dev: Int, ino: Int) -> Result[Bool, Error] {
  let current = parent.stat(relative)?
  Ok(current.kind == "dir" and current.dev == dev and current.ino == ino)
}

proc remove_contents(root: FsRoot) {
  loop {
    let listing = root.children(p".")?
    fail "artifact directory enumeration failed" unless listing.enumeration_succeeded or listing.state == "truncated"
    for child in listing.children {
      let attempt = try { remove_entry(root, child)? }
      if let Err(problem) = attempt {
        fail problem.message unless problem is NotFound
      }
    }

    break when listing.enumeration_succeeded
  }

  Ok()
}

proc remove_entry(root: FsRoot, child: RelPath) -> Result[Unit, Error] {
  let info = root.stat(child)?
  if info.kind == "dir" {
    let sub = root.open_root(child)?
    defer { sub.close() }
    let observed = sub.stat(p".")?
    fail "artifact directory changed during removal" when observed.dev != info.dev or observed.ino != info.ino
    remove_contents(sub)
    let final = root.stat(child)?
    fail "artifact directory changed during removal" when final.dev != info.dev or final.ino != info.ino
    root.remove(child, dir: true)
  } else {
    root.remove(child)
  }

  Ok()
}

proc remove_artifact(top: FsRoot, relative: RelPath, item: Prepared) {
  remove_contents(item.root)
  fail "changed during removal" unless unchanged(top, relative, item.dev, item.ino)
  top.remove(relative, dir: true)
  Ok()
}

proc finish(top: FsRoot, name: Str, item: Prepared, dry: Bool) -> Result[Outcome] {
  let relative = fp"{item.name}".require(RelPath)?
  if ! top.exists(relative, follow_symlinks: false) {
    return Ok(outcome(name, item.name, .Absent, f"{item.name}: already removed"))
  }

  if ! unchanged(top, relative, item.dev, item.ino) {
    return Ok(outcome(name, item.name, .Skipped, f"{item.name}: changed during inspection; refusing to remove"))
  }

  if dry {
    return Ok(outcome(name, item.name, .Planned, f"{item.name}: generated build artifact"))
  }

  remove_artifact(top, relative, item)
  Ok(outcome(name, item.name, .Removed, f"{item.name}: generated build artifact"))
}

type Inspection = {prepared: Prepared?, row: Outcome?}

proc prepare(top: FsRoot, name: Str, item: Str, tracked: List[Str]) -> Result[Inspection] {
  let relative = fp"{item}".require(RelPath)?
  if item in tracked {
    return Ok({prepared: null, row: outcome(name, item, .Skipped, f"{item}: tracked by Git; refusing to remove")})
  }

  let info = top.stat(relative)?
  if info.kind == "symlink" {
    return Ok({prepared: null, row: outcome(name, item, .Skipped, f"{item}: symlink; refusing to remove")})
  }

  if info.kind != "dir" {
    return Ok({prepared: null, row: outcome(name, item, .Skipped, f"{item}: not a directory")})
  }

  let child = top.open_root(relative)?
  errdefer { child.close() }
  let actual = child.stat(p".")?
  if actual.dev != info.dev or actual.ino != info.ino {
    child.close()
    return Ok(
      {prepared: null, row: outcome(name, item, .Skipped, f"{item}: changed during inspection; refusing to remove")},
    )
  }

  if child.exists(p".git", follow_symlinks: false) {
    child.close()
    return Ok({prepared: null, row: outcome(name, item, .Skipped, f"{item}: contains a checkout; refusing to remove")})
  }

  Ok({prepared: Prepared(name: item, root: child, dev: actual.dev, ino: actual.ino), row: null})
}

proc inspect(data: intent.Object, name: Str, dry: Bool) -> Result[List[Outcome]] {
  let parts = name.split("/")
  let repos = intent.object_at(data, "repos")?
  let owner = intent.object_at(repos, parts[0])?
  let tags = intent.field(owner, parts[1]).require(List[Str])?
  let wanted = names(tags)
  return Ok([]) when wanted.is_empty()
  let directory = checkout.location(data, name)?
  return Ok([]) unless directory.exists() ?? false
  let top = fs.open_root(directory)?
  defer { top.close() }
  let checkout_identity = top.stat(p".")?
  var present = []
  for item in wanted {
    let relative = fp"{item}".require(RelPath)?
    if top.exists(relative, follow_symlinks: false) { present = [@present, item] }
  }

  return Ok([]) when present.is_empty()
  let local = checkout.read(data, name, null, 0, limit: 120s)?
  let observed = fs.stat(directory)?
  fail "checkout changed during inspection" when observed.dev != checkout_identity.dev or observed.ino != checkout_identity.ino
  if intent.field(local.row, "local") is "invalid" or ! local.valid_origin {
    let detail = intent.field(local.row, "local_error").require(Str) ?? "checkout origin does not match the catalog"
    return Ok([outcome(name, "", .Failed, f"{detail}; refusing to clean an unverified checkout")])
  }

  if intent.field(local.row, "dirty") is true {
    return Ok([outcome(name, "", .Skipped, "checkout has uncommitted changes; refusing to clean")])
  }

  let args = ["ls-files", "-z", "--", @present]
  let tracked = checkout.git(directory, args, limit: 120s)?
  fail tracked.stderr.trim() unless tracked.ok
  let tracked_names = [item.split("/")[0] for item in tracked.stdout.split("\0") if item != ""]
  var rows: List[Outcome] = []
  var prepared: List[Prepared] = []
  defer { for item in prepared { item.root.close() } }
  for item in present {
    let attempt = prepare(top, name, item, tracked_names)
    if let Ok(result) = attempt {
      if let row = result.row { rows = [@rows, row] }
      if let entry = result.prepared { prepared = [@prepared, entry] }
    } else if let Err(problem) = attempt {
      rows = [@rows, outcome(name, item, .Failed, f"{item}: {problem.message}")]
    }
  }

  if ! prepared.is_empty() {
    let lock = fs.lock(sync.lock_path(data, name)?)?
    defer { fs.unlock(lock) }
    let locked_identity = fs.stat(directory)?
    fail "checkout changed during inspection" when locked_identity.dev != checkout_identity.dev or locked_identity.ino != checkout_identity.ino
    for item in prepared {
      let attempt = finish(top, name, item, dry)
      if let Ok(row) = attempt {
        rows = [@rows, row]
      } else if let Err(problem) = attempt {
        rows = [@rows, outcome(name, item.name, .Failed, f"{item.name}: {problem.message}")]
      }
    }
  }

  Ok(rows)
}

proc one(data: intent.Object, name: Str, dry: Bool) -> List[Outcome] {
  let attempt = inspect(data, name, dry)
  if let Ok(rows) = attempt { return rows }
  if let Err(problem) = attempt { return [outcome(name, "", .Failed, problem.message)] }
  [outcome(name, "", .Failed, "clean failed")]
}

pure order(row: Outcome) -> Str { row.repository.lower() + "\0" + row.name.lower() }

## Clean selected repositories and report each artifact.
export proc run_clean(data: intent.Object, names: List[Str], dry: Bool, workers: Int) -> Result[Int, Error] {
  fail "--workers must be at least one" when workers < 1
  let jobs = if workers < 32 { workers } else { 32 }
  let batches = names |> par-map(jobs:) { |name| one(data, name, dry) } |> collect()
  var rows: List[Outcome] = []
  for batch in batches { rows = rows + batch }
  let ordered = rows |> sort-by(order) |> collect()
  if ordered.is_empty() { print "no cached build artifacts" }
  for row in ordered {
    let action = match row.action {
      Absent => "absent",
      Planned => "planned",
      Removed => "removed",
      Skipped => "skipped",
      Failed => "failed",
    }
    let line = f"{row.repository}: {action}: {row.message}"
    if row.action == .Failed { io.write_stderr(f"{line}\n") } else { print $line }
  }

  Ok(if [row for row in ordered if row.action == .Failed].is_empty() { 0 } else { 1 })
}
