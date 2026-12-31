##! Synchronize catalogued checkouts under the repomod repository lock.

use fleet.api
use fleet.checkout
use fleet.forge_remotes
use fleet.github
use fleet.intent
use fleet.views
use selection
use stdlib.git
use sync_git

const git_limit = 120s
const max_workers = 32

## A synchronization result in repository order.
export type Outcome = {repository: Str, action: Str, message: Str, failed: Bool}

## How one `repomod sync` run behaves: report only, leave archived checkouts and the catalog alone,
## print one JSON document instead of lines, and how many repositories run at once.
export type Options = {dry: Bool, keep_archived: Bool, machine: Bool, workers: Int}

type Job = {name: Str, remote: intent.Object}

pure outcome(repository: Str, action: Str, message: Str, failed = false) -> Outcome {
  Outcome(repository:, action:, message:, failed: failed or action == "failed")
}

pure upstream(remote: intent.Object) -> Str {
  if let Ok(parent) = intent.field(remote, "parent").require(Str) {
    if let Ok(branch) = intent.field(remote, "parent_branch").require(Str) {
      return f"; would ensure the upstream {parent} remote and fetch {branch}"
    }
  }

  ""
}

## Interpret local checkout and remote metadata without applying any changes.
export pure plan(repository: Str, local: checkout.Local, remote: intent.Object) -> Outcome {
  let state = intent.field(local.row, "local")
  let archived = intent.field(remote, "archived") is true
  if state is "missing" {
    if archived {
      return outcome(repository, "skipped", "repository is archived; no checkout to remove")
    }

    return outcome(repository, "planned", f"would clone into {local.directory}{upstream(remote)}")
  }

  if ! local.valid_origin {
    let problem = intent.field(local.row, "local_error").require(Str) ?? "invalid checkout"
    return outcome(repository, "failed", problem)
  }

  if archived {
    return outcome(repository, "failed", "archived checkout requires publication inspection")
  }

  outcome(
    repository,
    "planned",
    "would fetch remote default branch and fast-forward only a clean checkout on it" + upstream(remote),
  )
}

pure name_key(name: Str) -> Str { name.lower() }

## Resolve the shared repository lock without traversing symlinks.
export proc lock_path(data: intent.Object, name: Str) -> Result[Path, Error] {
  let parts = name.split("/")
  let root = checkout.workspace_path(data)?
  var directory = root
  for segment in [".repomod", "locks", parts[0]] {
    directory = fp"{directory}/{segment}"
    fail f"repomod lock path contains a symlink: {directory}" when directory.is_symlink() ?? false
  }

  directory.mkdir()
  let lock = fp"{directory}/{parts[1]}.lock"
  fail f"repomod lock path contains a symlink: {lock}" when lock.is_symlink() ?? false
  Ok(lock)
}

proc archived_checkout(data: intent.Object, name: Str, local: checkout.Local, dry: Bool) -> Result[Outcome] {
  let state = intent.field(local.row, "local")
  if state is "missing" {
    return Ok(outcome(name, "skipped", "repository is archived; no checkout to remove"))
  }

  if ! local.valid_origin {
    let problem = intent.field(local.row, "local_error").require(Str) ?? "invalid checkout"
    let subject = if state is "invalid" { "path" } else { "checkout" }
    return Ok(
      if dry {
        outcome(name, "failed", problem)
      } else {
        outcome(name, "skipped", f"{problem}; refusing to remove an unverified {subject}", true)
      },
    )
  }

  if let blocker = sync_git.removal_blocker(data, name, local)? {
    return Ok(outcome(name, "skipped", f"{blocker}; refusing to remove archived checkout", true))
  }

  if dry {
    return Ok(outcome(name, "planned", f"would remove archived checkout at {local.directory}"))
  }

  local.directory.remove(missing_ok: false)
  Ok(outcome(name, "removed", "removed archived checkout"))
}

proc update_upstream(directory: Path, parent: Str, branch: Str) -> Result[Str] {
  fail "invalid GitHub upstream repository" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(parent)
  let url = forge_remotes.clone_url(parent)?
  let existing = git.text(directory, ["config", "--get-all", "remote.upstream.url"]) ?? ""
  let urls = [line.trim() for line in existing.split("\n") if line.trim() != ""]
  var action = ""
  if urls.is_empty() {
    let _ = git.text(directory, ["remote", "add", "upstream", url])?
    action = "added and "
  } else if urls != [url] {
    let _ = git.text(directory, ["remote", "set-url", "upstream", url])?
    action = "repointed and "
  }

  for setting in [["promisor", "true"], ["partialclonefilter", "blob:none"], ["tagOpt", "--no-tags"]] {
    let _ = git.text(directory, ["config", f"remote.upstream.{setting[0]}", setting[1]])?
  }

  let _ = git.text(
    directory,
    ["fetch", "--no-tags", "--filter=blob:none", "upstream", f"+refs/heads/{branch}:refs/remotes/upstream/{branch}"],
  )?
  Ok(f"; upstream {parent} {action}fetched")
}

proc upstream_note(directory: Path, remote: intent.Object) -> Str {
  if let Ok(parent) = intent.field(remote, "parent").require(Str) {
    if let Ok(branch) = intent.field(remote, "parent_branch").require(Str) {
      let changed = update_upstream(directory, parent, branch)
      if let Ok(note) = changed { return note }
      if let Err(problem) = changed { return f"; upstream {parent} unavailable: {problem.message}" }
    }
  }

  ""
}

proc synchronize(data: intent.Object, name: Str, remote: intent.Object) -> Result[Outcome] {
  let _ = checkout.location(data, name)?
  let lock = fs.lock(lock_path(data, name)?)?
  defer { fs.unlock(lock) }
  update_locked(data, name, remote)
}

proc update_locked(data: intent.Object, name: Str, remote: intent.Object) -> Result[Outcome] {
  let local = checkout.read(data, name, null, 0, limit: git_limit)?
  if intent.field(remote, "archived") is true {
    return archived_checkout(data, name, local, false)
  }

  if let Ok(problem) = intent.field(remote, "error").require(Str) {
    return Ok(outcome(name, "failed", problem))
  }

  fail "GitHub repository is unavailable" when remote.is_empty()
  fail "GitHub did not confirm repository is active" unless intent.field(remote, "archived") is false
  guard let branch = intent.field(remote, "default_branch").require(Str) else {
    fail "GitHub did not report a default branch"
  }
  let directory = local.directory
  if intent.field(local.row, "local") is "missing" {
    sync_git.clone(directory, name, branch)
    return Ok(outcome(name, "cloned", f"cloned {branch}{upstream_note(directory, remote)}"))
  }

  fail intent.field(local.row, "local_error").require(Str) ?? "invalid checkout origin" unless local.valid_origin
  var notes = ""
  if sync_git.shallow(directory) {
    let completed = git.text(
      directory,
      [
        "fetch",
        "--no-tags",
        "--filter=blob:none",
        "--unshallow",
        "origin",
        f"+refs/heads/{branch}:refs/remotes/origin/{branch}",
      ],
    )
    if let Err(problem) = completed {
      return Ok(outcome(name, "failed", f"could not complete history from shallow clone: {problem.message}"))
    }

    fail "could not complete history from shallow clone" when sync_git.shallow(directory)
    notes = "; completed full history"
  }

  notes = notes + upstream_note(directory, remote)
  let start = git.commit_id(directory, "HEAD")?
  sync_git.fetch_default(directory, branch)
  if intent.field(local.row, "dirty") is true {
    return Ok(outcome(name, "fetched", f"worktree is dirty; checked out files were not changed{notes}"))
  }

  guard let current = intent.field(local.row, "branch").require(Str) else {
    return Ok(outcome(name, "fetched", f"HEAD is detached; checked out files were not changed{notes}"))
  }
  if current != branch {
    return Ok(outcome(name, "fetched", f"on branch {current}; default is {branch}{notes}"))
  }

  if start.lower() == (intent.field(remote, "sha").require(Str) ?? "").lower() {
    return Ok(outcome(name, "current", f"already at GitHub's reported default branch tip{notes}"))
  }

  let message = sync_git.fast_forward(data, name, directory, branch, start)?
  Ok(outcome(name, if message == "fast-forwarded" { "updated" } else { "fetched" }, message + notes))
}

proc kept_checkout(data: intent.Object, name: Str) -> Result[Outcome] {
  let local = checkout.read(data, name, null, 0, limit: git_limit)?
  let missing = intent.field(local.row, "local") is "missing"
  Ok(
    outcome(
      name,
      "skipped",
      if missing {
        "repository is archived; no checkout"
      } else {
        "repository is archived; checkout kept"
      },
    ),
  )
}

proc observe(data: intent.Object, name: Str, remote: intent.Object, dry: Bool, keep: Bool) -> Result[Outcome] {
  return kept_checkout(data, name) when keep and intent.field(remote, "archived") is true
  guard dry else { return synchronize(data, name, remote) }
  let local = checkout.read(data, name, null, 0, limit: git_limit)?
  if intent.field(remote, "archived") is true {
    return archived_checkout(data, name, local, true)
  }

  Ok(plan(name, local, remote))
}

proc result_for(data: intent.Object, job: Job, dry: Bool, keep: Bool) -> Outcome {
  let result = observe(data, job.name, job.remote, dry, keep)
  if let Ok(row) = result { return row }
  if let Err(problem) = result { return outcome(job.name, "failed", problem.message) }
  outcome(job.name, "failed", "could not synchronize checkout")
}

## Redraw a terminal progress line or emit one line per completed operation.
export proc progress(stage: Str, completed: Int, total: Int, detail: Str, terminal: Bool) [error, io] {
  let message = f"{stage}: {completed}/{total} complete{detail}"
  if terminal {
    io.write_stderr("\r" + message + "\u{1b}[K")
    io.write_stderr("\n") when completed == total
  } else {
    io.write_stderr(message + "\n")
  }
}

proc untrack(catalog: Path, name: Str, dry: Bool) -> Outcome {
  if dry {
    return outcome(name, "planned", "would untrack archived repository from catalog")
  }

  let recorded = api.record_archived(catalog, name)
  if let Ok(changed) = recorded {
    return if changed {
      outcome(name, "untracked", "recorded in catalog.toml (archived on GitHub)")
    } else {
      outcome(name, "skipped", "already untracked from catalog")
    }
  }

  if let Err(problem) = recorded { return outcome(name, "failed", problem.message) }
  outcome(name, "failed", "could not update the catalog")
}

## Synchronize only the named checkouts, for a fix or release that owns the selection. Results
## other than current go to stderr, archived repositories stay in the catalog, and a failure exits 1.
export proc run_checkouts(
  data: intent.Object,
  names: List[Str],
  workers: Int,
  connection: github.Client,
) [fs, net, process, env, error, io] -> Result[Int, Error] {
  let remotes = github.metadata(names, connection)?
  var queued: List[Job] = []
  let ordered = names |> sort-by(name_key) |> collect()
  for name in ordered {
    queued = [@queued, {name, remote: intent.object_at(remotes, name)?}]
  }

  let jobs = if workers < max_workers { workers } else { max_workers }
  let rows = queued |> par-map(jobs:) { |job| result_for(data, job, false, false) } |> collect()
  for row in rows {
    io.write_stderr(f"{row.repository}: sync {row.action}: {row.message}\n") when row.action != "current"
  }

  Ok(if [row for row in rows if row.failed].is_empty() { 0 } else { 1 })
}

## Synchronize the selected catalog or report a dry-run plan. Progress is reported after each
## group of `2 * workers` repositories, because parallel results arrive a group at a time.
export proc run_sync(
  data: intent.Object,
  catalog: Path,
  options: Options,
) [fs, net, process, env, error, io] -> Result[Int, Error] {
  let {dry, keep_archived: keep, machine, workers} = options
  let inventory = views.inventory(data)?
  let catalogued = [
    repo.key
    for repo in inventory
    if intent.field(repo.value, "management") is "managed"
  ]
  let managed = selection.tiered(inventory, catalogued, .Synchronization, false)?
  let active = [name for name in managed if ! (intent.field(inventory.get(name)?, "recorded_archived") is true)]
  let retired = [name for name in managed if intent.field(inventory.get(name)?, "recorded_archived") is true]
  let terminal = unix.isatty(fd: 2)
  io.write_stderr(f"Fetching GitHub metadata for {active.len()} repositories...\n")
  let query = if keep { active } else { active + retired }
  let remotes = github.metadata(query, github.client())?
  let batches = (query.len() + 19) / 20
  var completed = 1
  while completed <= batches {
    progress("GitHub metadata batches", completed, batches, "", terminal)
    completed = completed + 1
  }

  io.write_stderr(f"Syncing {active.len()} repositories...\n")
  let names = active + [name for name in retired if ! keep and intent.field(
    intent.object_at(remotes, name)?,
    "archived",
  ) is true]
    |> sort-by(name_key)
    |> collect()
  var queued: List[Job] = []
  for name in names {
    queued = [@queued, {name, remote: intent.object_at(remotes, name)?}]
  }

  let jobs = if workers < max_workers { workers } else { max_workers }
  var rows: List[Outcome] = []
  var offset = 0
  while offset < queued.len() {
    let end = if offset + 2 * jobs < queued.len() { offset + 2 * jobs } else { queued.len() }
    let finished = queued[offset..end] |> par-map(jobs:) { |job| result_for(data, job, dry, keep) } |> collect()
    for row in finished {
      rows = [@rows, row]
      progress("Repository progress", rows.len(), names.len(), f" ({row.repository}: {row.action})", terminal)
    }

    offset = end
  }

  for row in rows {
    print f"{row.repository}: {row.action}: {row.message}" unless machine
  }

  let untracked = [
    untrack(catalog, row.repository, dry)
    for row in rows
    if ! keep and ! row.failed and intent.field(intent.object_at(remotes, row.repository)?, "archived") is true
  ]
  for row in untracked {
    print f"{row.repository}: {row.action}: {row.message}" unless machine
  }

  let failed = ! [row for row in rows + untracked if row.failed].is_empty()
  if machine {
    print (codec.encode("json", {schema: 1, dry_run: dry, failed, repositories: rows + untracked})?)
  }

  Ok(if failed { 1 } else { 0 })
}
