##! Push clean catalogued branches under repository locks.

use fleet.checkout
use fleet.intent
use sync_git

enum State { Skipped, Failed, Pushed }

type Outcome = {repository: Str, state: State, message: Str?}

pure result(name: Str, state: State, message: Str?) -> Outcome {
  Outcome(repository: name, state:, message:)
}

proc lock_path(data: intent.Object, name: Str) -> Result[Path] {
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

proc push_one(data: intent.Object, name: Str) -> Result[Outcome] {
  let _ = checkout.location(data, name)?
  let lock = fs.lock(lock_path(data, name)?)?
  defer { fs.unlock(lock) }
  let current = checkout.read(data, name, null, 0, limit: 120s)?
  let row = current.row
  let state = intent.field(row, "local")
  if state is "missing" or state is "invalid" {
    return Ok(result(name, .Skipped, intent.field(row, "local_error").require(Str) ?? "checkout is unavailable"))
  }
  if ! current.valid_origin {
    return Ok(result(name, .Failed, intent.field(row, "local_error").require(Str) ?? "origin is invalid"))
  }
  return Ok(result(name, .Skipped, "checkout is dirty")) when intent.field(row, "dirty") is true
  guard let branch = intent.field(row, "branch").require(Str) else {
    return Ok(result(name, .Skipped, "HEAD is detached"))
  }
  let tracking = intent.field(row, "tracking_ref").require(Str) ?? ""
  return Ok(result(name, .Skipped, "branch has no origin upstream")) unless tracking.starts_with("origin/")
  return Ok(result(name, .Skipped, "upstream branch does not match the current branch")) unless tracking == f"origin/{branch}"
  return Ok(result(name, .Failed, "branch is behind its last-fetched upstream; sync before pushing")) when (intent.field(row, "behind").require(Int) ?? 0) > 0
  return Ok(result(name, .Skipped, "no local commits ahead of the last-fetched upstream")) when (intent.field(row, "ahead").require(Int) ?? 0) == 0
  let head = sync_git.head(current.directory)?
  let confirmed = checkout.read(data, name, null, 0, limit: 120s)?
  if confirmed != current or sync_git.head(current.directory)? != head {
    return Ok(result(name, .Skipped, "checkout changed before push"))
  }
  let refspec = f"{head}:refs/heads/{branch}"
  let pushed = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $current.directory push origin $refspec
  if ! pushed.status.ok {
    let detail = if pushed.stderr.trim() != "" { pushed.stderr.trim() } else if pushed.stdout.trim() != "" { pushed.stdout.trim() } else { "git push failed" }
    return Ok(result(name, .Failed, detail))
  }
  Ok(result(name, .Pushed, null))
}

proc one(data: intent.Object, name: Str) -> Outcome {
  let attempt = push_one(data, name)
  if let Ok(row) = attempt { return row }
  if let Err(problem) = attempt { return result(name, .Failed, problem.message) }
  result(name, .Failed, "push failed")
}

pure name_key(name: Str) -> Str { name.lower() }

## Push selected repositories and report each outcome.
export proc run_push(data: intent.Object, names: List[Str], workers: Int) -> Result[Int, Error] {
  fail "--workers must be at least one" when workers < 1
  let ordered = names |> sort-by(name_key) |> collect()
  let jobs = if workers < 32 { workers } else { 32 }
  let rows = ordered |> par-map(jobs:) { |name| one(data, name) } |> collect()
  for row in rows {
    let suffix = if row.message == null { "" } else { f": {row.message}" }
    let state = match row.state {
      Skipped => "skipped"
      Failed => "failed"
      Pushed => "pushed"
    }
    let line = f"{row.repository}: {state}{suffix}"
    if row.state == .Failed { io.write_stderr(f"{line}\n") } else { print $line }
  }
  Ok(if [row for row in rows if row.state == .Failed].is_empty() { 0 } else { 1 })
}
