##! Remove unreferenced checkouts under the shared removal contract.

use fleet.checkout
use fleet.forge_remotes
use fleet.intent
use fleet.views
use sync
use sync_git

## A garbage collection result.
export type Outcome = {repository: Str, action: Str, message: Str, failed: Bool}

type Unreadable = {path: Path, message: Str}

type Found = {leaves: List[Path], directories: List[Path], unreadable: List[Unreadable]}

pure outcome(repository: Str, action: Str, message: Str) -> Outcome {
  {repository, action, message, failed: action in ["failed", "skipped"]}
}

proc scan(directory: Path, protected: List[Path], depth: Int) -> Result[Found] {
  var leaves = []
  var directories = []
  var unreadable: List[Unreadable] = []
  let listed = try { directory.glob("*")? + directory.glob(".*")? }
  if let Err(problem) = listed {
    return Ok({leaves, directories, unreadable: [{path: directory, message: problem.message}]})
  }

  for entry in listed? {
    continue when entry in protected
    let nested = [item for item in protected if f"{item}".starts_with(f"{entry}/")]
    if ! nested.is_empty() {
      if (entry.is_dir() ?? false) and ! (entry.is_symlink() ?? false) {
        let found = scan(entry, protected, depth + 1)?
        leaves = leaves + found.leaves
        directories = directories + found.directories
        unreadable = unreadable + found.unreadable
      }
    } else if depth >= 2 or (entry.is_symlink() ?? false) or ! (entry.is_dir() ?? false) or (fp"{entry}/.git".exists() ?? false) {
      leaves = [@leaves, entry]
    } else {
      let found = scan(entry, protected, depth + 1)?
      leaves = leaves + found.leaves
      directories = [@directories, @found.directories, entry]
      unreadable = unreadable + found.unreadable
    }
  }

  Ok({leaves, directories, unreadable})
}

proc one(data: intent.Object, names: List[Str], root: Path, entry: Path, dry: Bool, force: Bool) -> Result[Outcome] {
  let label = f"{entry.relative_to(root)}"
  let parts = label.split("/")
  let workspace = intent.object_at(data, "workspace")?
  let owner = intent.field(workspace, "personal_owner").require(Str)?
  let name = if parts.len() >= 2 { f"{parts[0]}/{parts[1]}" } else { f"{owner}/{parts[0]}" }
  let lock = fs.lock(sync.lock_path(data, name)?)?
  defer { fs.unlock(lock) }
  return Ok(outcome(label, "skipped", "path is a symlink; refusing to remove")) when entry.is_symlink() ?? false
  return Ok(outcome(label, "absent", "already removed")) unless entry.exists() ?? false
  let resolved = entry.resolve()?
  let base = root.resolve()?
  return Ok(outcome(label, "failed", "path escapes the workspace root")) unless f"{resolved}".starts_with(f"{base}/")
  if ! (entry.is_dir() ?? false) {
    return Ok(outcome(label, "skipped", "not a directory; pass --force to remove")) unless force
    if ! dry { entry.unlink() }
    return Ok(outcome(label, if dry { "planned" } else { "removed" }, "stray file"))
  }

  let current = checkout.read(data, name, null, 0, override: entry, limit: 120s)?
  if intent.field(current.row, "local") is "invalid" {
    return Ok(outcome(label, "skipped", "directory is not a valid Git checkout; refusing to remove an unverified path"))
  }

  let remote = checkout.git(entry, ["config", "--get-all", "remote.origin.url"])?
  let origin = remote.stdout.trim()
  let claimed = forge_remotes.claimants(origin, forge_remotes.configured()?)
  for repo in names {
    if checkout.origin_problem(repo, origin) == null or repo.lower() in claimed {
      return Ok(outcome(label, "skipped", f"origin matches catalogued {repo}; move the checkout instead"))
    }
  }

  if let blocker = sync_git.removal_blocker(data, name, current, force:, uncatalogued: true)? {
    return Ok(outcome(label, "skipped", blocker))
  }

  return Ok(outcome(label, "skipped", "repository changed during removal inspection")) when (entry.is_symlink() ?? true) or entry.resolve()? != resolved
  let observed_remote = checkout.git(entry, ["config", "--get-all", "remote.origin.url"])?
  return Ok(outcome(label, "skipped", "repository changed during removal inspection")) when observed_remote != remote
  if ! dry { entry.remove(missing_ok: false) }
  Ok(
    outcome(
      label,
      if dry {
        "planned"
      } else {
        "removed"
      },
      if force {
        "forced checkout removal"
      } else {
        "clean published checkout"
      },
    ),
  )
}

proc one_result(data: intent.Object, names: List[Str], root: Path, entry: Path, dry: Bool, force: Bool) -> Outcome {
  match one(data, names, root, entry, dry, force) {
    Ok(row) => row
    Err(problem) => outcome(f"{entry.relative_to(root)}", "failed", problem.message)
  }
}

pure key(row: Outcome) -> Str { row.repository.lower() }

## Collect and remove unreferenced paths in the workspace.
export proc collect(
  data: intent.Object,
  dry: Bool,
  force: Bool,
  workers: Int,
) [fs, process, env, error] -> Result[List[Outcome], Error] {
  fail "jobs must be at least one" when workers < 1
  let root = checkout.workspace_path(data)?
  return Ok([]) unless root.exists() ?? false
  let inventory = views.inventory(data)?
  let names = [row.key for row in inventory]
  var protected = [fp"{root}/.repomod"]
  for name in names {
    let location = checkout.location(data, name)
    if let Ok(value) = location {
      protected = [@protected, value]
    } else if let Err(problem) = location {
      fail problem.message unless problem.message.starts_with("checkout path contains a symlink: ")
    }
  }

  let found = scan(root, protected, 1)?
  let jobs = if workers < 32 { workers } else { 32 }
  var rows = found.leaves |> par-map(jobs:) { |entry| one_result(data, names, root, entry, dry, force) } |> collect()
  for item in found.unreadable {
    rows = [@rows, outcome(f"{item.path.relative_to(root)}", "skipped", f"cannot read directory: {item.message}")]
  }

  let blocked = [item.path for item in found.unreadable]
  for entry in found.directories {
    continue when entry in blocked
    if (entry.glob("*")? + entry.glob(".*")?).is_empty() {
      let label = f"{entry.relative_to(root)}"
      if ! dry { entry.remove_dir() }
      rows = [@rows, outcome(label, if dry { "planned" } else { "removed" }, "empty directory")]
    }
  }

  Ok(rows |> sort-by(key) |> collect())
}
