##! Generate and validate GitHub Actions lockfiles inside disposable worktrees.

use action_lock
use actions_pins
use casefold
use sync_git

## A checked preparation callback for an isolated worktree.
export type Prepare = proc(scratch: Path, context: Any) [fs, process, env, error] -> Result[Unit, Error]

const lock_path = ".github/workflows/actions.lock"

## Run actions-lock with approved pin and existing-coverage checks.
export proc generate(
  root: Path,
  workflows: List[Str],
  pins: Map[Str, actions_pins.Pin],
  migrate: Bool,
) [fs, process, env, error] -> Result[action_lock.ActionLock, Error] {
  guard let gh = process.which("gh") else {
    fail "gh with actions-lock support is required to fix GitHub Actions workflows"
  }
  let previous = action_lock.read_lock(root)?
  var options = [
    "--no-narrow",
    "--no-interactive",
    if migrate { "--migrate-local-actions" } else { "--ignore-local-actions" },
  ]
  for key in action_lock.direct_keys(previous) {
    let name = key.split("@")[0].lower()
    if let Ok(pin) = pins.get(name) {
      guard previous.commits.get(key)? == pin.sha else {
        options += ["--accept-moved"]
        break
      }
    }
  }

  let auth_result = try { cd (root) { run.capture --text --timeout=30s $gh auth token }? }
  if let Err(problem) = auth_result {
    if problem is ProcessError.Timeout { fail "gh timed out while locking GitHub Actions workflows" }
    fail "gh auth token failed while preparing to lock GitHub Actions workflows"
  }

  let auth = auth_result?
  let token = auth.stdout.trim()
  fail "gh auth token failed while preparing to lock GitHub Actions workflows" when ! auth.status.ok or token == ""
  let execution = try {
    cd (root) {
      run.capture --bytes --timeout=120s GH_TOKEN=$token GH_ACTIONS_LOCK_REPO_ROOT=$root $gh actions-lock @options \
        @workflows
    }?
  }
  if let Err(problem) = execution {
    if problem is ProcessError.Timeout { fail "gh timed out while locking GitHub Actions workflows" }
    fail "gh actions-lock failed to run"
  }

  let result = execution?
  if ! result.status.ok {
    let status = if result.status.signaled() { 0 - result.status.signal_number()? } else { result.status.exit_code()? }
    fail f"gh actions-lock failed with exit status {status}"
  }

  let updated = action_lock.read_lock(root)?
  let keys = action_lock.direct_keys(updated).to_list() |> sort |> collect()
  for key in keys {
    let commit = updated.commits.get(key)?
    let name = key.split("@")[0].lower()
    let ref = key.split("@")[1..].join("@")
    if let Ok(pin) = pins.get(name) {
      if ref == pin.version {
        fail f"{lock_path}: {key} resolved to {commit}, expected approved SHA {pin.sha}" when commit != pin.sha
      } else if key in previous.commits and commit != previous.commits.get(key)? {
        fail f"{lock_path}: {key} changed without a catalog approval"
      }
    } else if key in previous.commits and commit != previous.commits.get(key)? {
      fail f"{lock_path}: {key} changed without a catalog approval"
    }
  }

  fail f"gh actions-lock did not produce {lock_path}" unless (root / lock_path).is_file() ?? false
  for entry in previous.workflows {
    if entry.key not in workflows {
      guard let after = updated.workflows.get(entry.key) else {
        fail f"gh actions-lock changed lock coverage for {entry.key}"
      }
      fail f"gh actions-lock changed lock coverage for {entry.key}" when after != entry.value
    }
  }

  Ok(updated)
}

pure order(name: Str) -> Str { casefold.fold(name) }

## Read allowed changes produced by a tool, refusing removed, renamed, or unsafe paths.
export proc changed_paths(root: Path, allowed: Set[Str]) [fs, process, error] -> Result[Map[Str, Str], Error] {
  let output = sync_git.git(root, ["status", "--porcelain=v1", "--untracked-files=all", "-z"])?
  let records = output.split("\0")
  var names = []
  for record in records {
    continue when record == ""
    fail "Git returned malformed status for the GitHub Actions fixer" when record.byte_len() < 4
    let state = record[..2]
    let relative = record[3..]
    fail f"GitHub Actions fixer removed or renamed {relative}" when "D" in state or "R" in state or "C" in state
    fail f"GitHub Actions fixer changed an undeclared file: {relative}" when relative not in allowed
    if relative not in names { names += [relative] }
  }

  var plan: Map[Str, Str] = {}
  for relative in (names |> sort-by(order) |> collect()) {
    var current = root
    for part in relative.split("/") {
      current = current / part
      fail f"GitHub Actions fixer changed a non-regular file: {relative}" when current.is_symlink() ?? false
    }

    let file = root / relative
    fail f"GitHub Actions fixer changed a non-regular file: {relative}" unless file.is_file() ?? false
    let text = file.read_text() ?? { fail f"cannot read GitHub Actions fixer output {relative}: {.message}" }
    plan = plan.set(relative, text)
  }

  Ok(plan)
}

proc cleanup_fallback(root: Path, scratch: Path) {
  let removed = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $root worktree remove --force $scratch
  fail "scratch cleanup failed: could not remove GitHub Actions scratch worktree" unless removed.status.ok
  Ok()
}

## Run a preparation callback in a detached worktree and collect its allowed changes.
## The callback receives `(scratch: Path, context: Any)` and must return Result[Unit, Error].
export proc scratch_plan(
  root: Path,
  allowed: Set[Str],
  prepare: Prepare,
  context: Any,
) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let parent = fp"{e"TMPDIR" ?? ".work/tmp"}"
  parent.mkdir()
  let scratch_root = parent.resolve()?
  let entropy = p"/dev/urandom".read_prefix(16)?
  fail "could not obtain scratch worktree entropy" when entropy.len() != 16
  let scratch = scratch_root / f"gha-{hash.sha256(entropy).hex()}"
  fail f"GitHub Actions scratch worktree already exists: {scratch}" when (scratch.exists() ?? false) or (scratch.is_symlink() ?? false)
  var needs_cleanup = true
  var added = false
  defer {
    if needs_cleanup and (added or (scratch.exists() ?? false) or (scratch.is_symlink() ?? false)) {
      cleanup_fallback(root, scratch)
    }
  }
  let outcome = try {
    let _ = sync_git.git(root, ["worktree", "add", "--detach", f"{scratch}", "HEAD"])?
    added = true
    prepare(scratch, context)
    changed_paths(scratch, allowed)?
  }
  var cleanup = null
  if added or (scratch.exists() ?? false) or (scratch.is_symlink() ?? false) {
    let removed = try {
      run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $root worktree remove --force $scratch
    }
    if let Err(problem) = removed {
      cleanup = problem.message
    } else {
      let status = removed?
      if ! status.status.ok {
        cleanup = if status.stderr.trim() == "" {
          "could not remove GitHub Actions scratch worktree"
        } else {
          status.stderr.trim()
        }
      }
    }
  }

  needs_cleanup = false
  if let Err(problem) = outcome {
    guard cleanup == null else { fail f"{problem.message}; scratch cleanup failed: {cleanup}" }
    fail problem.message
  }

  if cleanup != null { fail f"scratch cleanup failed: {cleanup}" }
  outcome
}
