##! Build validated fixes in a locked disposable worktree.

use apply
use fix_pr
use fix_push
use fleet.checkout
use fleet.github
use fleet.intent
use handoff_model as model
use rule
use sync
use sync_git

## One committed rule fix.
export type Commit = {rule: Str, head: Str}

## A rule or publication failure.
export type Failure = {rule: Str, message: Str}

## A safely retired stale branch.
export type Retired = {branch: Str, reason: Str}

## Result of attempting all selected fixers in one repository.
export type Outcome = {
  repository: Str,
  commits: List[Commit],
  branch: Str?,
  base_head: Str?,
  branch_head: Str?,
  canonical_head: Str?,
  canonical_branch: Str?,
  failures: List[Failure],
  skipped: Str?,
  recovery_ref: Str?,
  recovery_worktree: Str?,
  cleanup_error: Str?,
  replaced_head: Str?,
  retired_branches: List[Retired],
}

type Rebuild = {rules: List[Str], previous: List[Str]}

type Branches = {pending: List[Str], diverged: List[Str]}

## Start a report before eligibility and metadata checks.
export pure empty(repository: Str) -> Outcome {
  Outcome(
    repository:,
    commits: [],
    branch: null,
    base_head: null,
    branch_head: null,
    canonical_head: null,
    canonical_branch: null,
    failures: [],
    skipped: null,
    recovery_ref: null,
    recovery_worktree: null,
    cleanup_error: null,
    replaced_head: null,
    retired_branches: [],
  )
}

proc git(root: Path, args: List[Str]) -> Result[Str, Error] { sync_git.git(root, args) }

proc read(root: Path, repository: Str) -> Result[checkout.Local, Error] {
  checkout.read({}, repository, null, 0, override: root, limit: 120s)
}

proc workspace_directory(root: Path, repository: Str, create: Bool) -> Result[Path, Error] {
  let parts = repository.split("/")
  fail "invalid repository identity" unless parts.len() == 2 and [part for part in parts if part in ["", ".", ".."] or ! rx"^[A-Za-z0-9_.-]+$".matches(
    part,
  )].is_empty()
  var current = root
  for part in [".repomod", "worktrees", @parts] {
    current = current / part
    fail f"repomod worktree path contains a symlink: {current}" when current.is_symlink() ?? false
  }

  if create { current.mkdir() }
  Ok(current)
}

proc recoveries(root: Path, canonical: Path, repository: Str) -> Result[List[Str], Error] {
  let parts = repository.split("/")
  let prefix = f"refs/repomod/recovery/{parts[0].replace(".", with: "-")}/{parts[1].replace(".", with: "-")}/"
  let refs = [
    line
    for line in git(canonical, ["for-each-ref", "--format=%(refname)", prefix])?.split("\n")
    if line != ""
  ]
  let worktrees = workspace_directory(root, repository, false)?
  return Ok(refs) unless worktrees.is_dir() ?? false
  let children = fs.children(worktrees)?
  let paths = [f"{child.path}" for child in children if rx"^[0-9a-f]{32}$".matches(child.path.name())]
    |> sort
    |> collect()
  Ok([@refs, @paths])
}

proc ancestor(root: Path, older: Str, newer: Str) -> Result[Bool, Error] {
  let response = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $root merge-base --is-ancestor $older \
    $newer
  return Ok(true) when response.status.ok
  return Ok(false) when response.status.exited_with(1)
  fail if response.stderr.trim() == "" { "cannot inspect branch" } else { response.stderr.trim() }
}

proc branches(root: Path, base: Str) -> Result[Branches, Error] {
  let refs = git(root, ["for-each-ref", "--format=%(refname:short)", "refs/heads/repomod/fix/"])?
  var pending = []
  var diverged = []
  for branch in refs.split("\n") {
    continue when branch == ""
    let tip = git(root, ["rev-parse", "--verify", f"refs/heads/{branch}"])?.trim()
    continue when tip == base
    if ancestor(root, base, tip) {
      pending += [branch]
      continue
    }

    continue when ancestor(root, tip, base)
    let patches = [line for line in git(root, ["cherry", base, tip])?.split("\n") if line != ""]
    if patches.is_empty() or ! [line for line in patches if ! line.starts_with("- ")].is_empty() {
      diverged += [branch]
    }
  }

  Ok(Branches(pending:, diverged:))
}

proc rebuild(
  root: Path,
  base: Str,
  tip: Str,
  repository: rule.Repo,
  selected: List[Str],
  released: model.Handoff?,
) -> Result[Rebuild?, Error] {
  let registry = rule.registry(released)
  let commits = git(root, ["log", "--reverse", "--no-merges", "--format=%H", f"{base}..{tip}"])?
  var chosen = []
  for commit in commits.split("\n") {
    continue when commit == ""
    let message = git(root, ["log", "-1", "--format=%B", commit])?.trim()
    let matches = [
      entry
      for entry in registry
      if entry.fixer and entry.commit_message != null and entry.commit_message.trim() == message
    ]
    return Ok(null) when matches.is_empty()
    let id = matches[-1].id
    if id not in repository.ignored and id not in chosen { chosen += [id] }
  }

  let previous = chosen
  for id in selected { if id not in chosen { chosen += [id] } }
  Ok(Rebuild(rules: chosen, previous:))
}

proc stale_blocker(
  root: Path,
  base: Str,
  branch: Str,
  repo: rule.Repo,
  selected: List[Str],
  checked_out: Str?,
  released: model.Handoff?,
) -> Result[Str?, Error] {
  return Ok("it is checked out in the canonical checkout") when branch == checked_out
  let tip = git(root, ["rev-parse", "--verify", f"refs/heads/{branch}"])?.trim()
  return Ok("it carries a commit that is not a repomod fixer's") when rebuild(root, base, tip, repo, selected, released)? == null
  let published = fix_push.remote_ref(root, branch, "remote fix branch")?
  if let observed = published {
    return Ok(f"origin's {branch} points at {observed[..12]}, not the local tip {tip[..12]}") when observed != tip
  }

  Ok(null)
}

pure diverged_failure(root: Path, branch: Str, state: Str, action: Str) -> Str {
  f"fix branch {branch} diverged from the current default branch and {state}; {action}, then delete it with git -C {fix_push.shell_quote(f"{root}")} branch -D {branch} and rerun fix"
}

proc tree(root: Path, commit: Str) -> Result[Str, Error] {
  Ok(git(root, ["rev-parse", "--verify", f"{commit}^{{tree}}"])?.trim())
}

proc cleanup(root: Path, worktree: Path) {
  let _ = git(root, ["worktree", "remove", "--force", f"{worktree}"])?
  Ok(())
}

proc work(
  root: Path,
  canonical: Path,
  repo: rule.Repo,
  selected: List[Str],
  base: Str,
  prior: Str?,
  earlier: Rebuild?,
  previous: Str?,
  initial: Outcome,
  released: model.Handoff?,
) -> Result[Outcome, Error] {
  var outcome = initial
  let parent = workspace_directory(root, repo.name, true)?
  let run_id = hash.sha256(random.bytes(32)?).hex()[..32]
  let worktree = parent / run_id
  let created = prior == null
  let branch = prior ?? f"repomod/fix/{run_id}"
  var registered = false
  var cleanup_attempted = false
  defer {
    # Detached rebuild commits have no branch until settlement; retain them for recovery on interruption.
    if registered and ! cleanup_attempted and earlier == null and (worktree.exists() ?? false) {
      let _ = cleanup(canonical, worktree)
    }
  }
  let execution = try {
    if created {
      let _ = git(canonical, ["worktree", "add", "-b", branch, f"{worktree}", base])?
    } else if earlier != null {
      let _ = git(canonical, ["worktree", "add", "--detach", f"{worktree}", base])?
    } else {
      let _ = git(canonical, ["worktree", "add", f"{worktree}", branch])?
    }

    registered = true
    outcome.branch = branch
    outcome.base_head = base
    let ids = if let value = earlier { value.rules } else { selected }
    for id in ids {
      let entry = rule.find(id, released)?
      continue unless rule.applies(entry, repo.tags)
      let applied = apply.apply(worktree, repo, id, released)?
      if let commit = applied.commit { outcome.commits += [Commit(rule: id, head: commit)] }
      if let message = applied.message { outcome.failures += [Failure(rule: id, message:)] }
    }

    if let reconstruction = earlier {
      if let previous_head = previous {
        let tip = sync_git.head(worktree)?
        let committed = [item.rule for item in outcome.commits]
        let failed = [
          item.rule
          for item in outcome.failures
          if ! item.message.starts_with("policy violations need manual review: ")
        ]
        let dropped = [id for id in reconstruction.previous if id not in committed and id in failed]
        if ! dropped.is_empty() or tree(canonical, tip)? == tree(canonical, previous_head)? {
          outcome.commits = []
        } else {
          let _ = git(canonical, ["branch", "-f", branch, tip])?
          outcome.replaced_head = previous_head
          if tip == base {
            outcome.failures += [
              Failure(
                rule: "branch",
                message: f"every fix on {branch} was withdrawn; close its pull request and delete the branch",
              ),
            ]
          }
        }
      }
    }

    Ok(())
  }
  if let Err(problem) = execution { outcome.failures += [Failure(rule: "repository", message: problem.message)] }
  if ! registered and (worktree.exists() ?? false) { outcome.recovery_worktree = f"{worktree}" }
  if registered and earlier != null and execution is Err(_) and (worktree.exists() ?? false) {
    cleanup_attempted = true
    outcome.recovery_worktree = f"{worktree}"
    let observed = checkout.git(canonical, ["rev-parse", "--verify", f"refs/heads/{branch}"], limit: 120s)
    if let Ok(ref) = observed { if ref.ok and ref.stdout.trim() != base { outcome.branch_head = ref.stdout.trim() } }
  }

  if registered and outcome.recovery_worktree == null and (worktree.exists() ?? false) {
    let branch_tip = if earlier == null {
      sync_git.head(worktree)
    } else {
      try { git(canonical, ["rev-parse", "--verify", f"refs/heads/{branch}"])?.trim() }
    }
    cleanup_attempted = true
    if let Err(problem) = branch_tip {
      outcome.recovery_worktree = f"{worktree}"
      outcome.failures += [Failure(rule: "repository", message: problem.message)]
    } else {
      let tip = branch_tip?
      if tip != base { outcome.branch_head = tip }
      let removed = cleanup(canonical, worktree)
      if let Err(problem) = removed {
        outcome.cleanup_error = problem.message
        if worktree.exists() ?? false { outcome.recovery_worktree = f"{worktree}" }
      }
    }
  }

  let finalizing = try {
    if registered and created and outcome.commits.is_empty() and outcome.recovery_worktree == null {
      let ref = checkout.git(canonical, ["rev-parse", "--verify", f"refs/heads/{branch}"], limit: 120s)?
      let actual = ref.stdout.trim()
      if ref.ok and actual != "" and actual != base {
        outcome.branch_head = actual
      } else if ref.ok {
        let deletion = git(canonical, ["branch", "-D", branch])
        if let Err(problem) = deletion {
          outcome.cleanup_error = problem.message
        } else {
          outcome.branch = null
          outcome.base_head = null
          outcome.branch_head = null
        }
      }
    }

    if outcome.branch_head != null {
      let current = read(canonical, repo.name)?
      if intent.field(current.row, "dirty") is true or ! current.valid_origin or intent.field(current.row, "branch") != outcome.canonical_branch or sync_git.head(
        canonical,
      )? != outcome.canonical_head {
        outcome.failures += [
          Failure(
            rule: "publish",
            message: "canonical checkout changed during fixing; commits remain on the fix branch",
          ),
        ]
      }
    }

    Ok(())
  }
  if let Err(problem) = finalizing {
    outcome.failures += [Failure(rule: "repository", message: problem.message)]
    if created and ! outcome.commits.is_empty() {
      outcome.branch = branch
      outcome.branch_head = outcome.commits[-1].head
    }
  }

  Ok(outcome)
}

proc locked(
  data: intent.Object,
  canonical: Path,
  repo: rule.Repo,
  selected: List[Str],
  default_branch: Str,
  remote_head: Str?,
  connection: github.Client,
  initial: Outcome,
  released: model.Handoff?,
) -> Result[Outcome, Error] {
  var outcome = initial
  let current = read(canonical, repo.name)?
  if intent.field(current.row, "local") in ["missing", "invalid"] {
    outcome.skipped = intent.field(current.row, "local_error").require(Str) ?? "checkout is unavailable"
    return Ok(outcome)
  }

  if ! current.valid_origin {
    outcome.skipped = intent.field(current.row, "local_error").require(Str) ?? "checkout origin is invalid"
    return Ok(outcome)
  }

  if intent.field(current.row, "dirty") is true {
    outcome.skipped = "checkout is dirty"
    return Ok(outcome)
  }

  guard let active = intent.field(current.row, "branch").require(Str) else {
    outcome.skipped = "checkout HEAD is detached"
    return Ok(outcome)
  }
  let local = checkout.git(canonical, ["rev-parse", "--verify", f"refs/heads/{default_branch}"], limit: 120s)?
  if ! local.ok or local.stdout.trim() == "" {
    outcome.skipped = f"local default branch {default_branch} is unavailable; sync before fixing"
    return Ok(outcome)
  }

  let base = local.stdout.trim()
  outcome.canonical_head = sync_git.head(canonical)?
  outcome.canonical_branch = active
  if remote_head != null and base != remote_head {
    outcome.skipped = "local default branch differs from GitHub default branch; sync before fixing"
    return Ok(outcome)
  }

  let root = checkout.workspace_path(data)?
  let evidence = recoveries(root, canonical, repo.name)?
  if ! evidence.is_empty() {
    for item in evidence {
      if item.starts_with("refs/") and outcome.recovery_ref == null {
        outcome.recovery_ref = item
      } else if ! item.starts_with("refs/") and outcome.recovery_worktree == null {
        outcome.recovery_worktree = item
      }
    }

    outcome.failures += [
      Failure(rule: "recovery", message: "unresolved repomod recovery state: " + evidence.join(", ")),
    ]
    return Ok(outcome)
  }

  let result = branches(canonical, base)
  guard let found = result else { |problem|
    outcome.failures += [Failure(rule: "branch", message: problem.message)]
    return Ok(outcome)
  }
  for branch in found.diverged {
    var retire_reason = null
    let assessment = try {
      let review = fix_pr.fix_branch_review(repo.name, branch, connection)?
      fail "GitHub returned an invalid fix branch review state" unless review.state in [
        "merged",
        "open",
        "closed",
        "unpublished",
      ]
      continue when review.state == "merged"
      fail "GitHub returned a fix branch review without a URL" when review.state in ["open", "closed"] and review.url == null
      if review.state == "open" {
        outcome.failures += [
          Failure(
            rule: "branch",
            message: diverged_failure(
              canonical,
              branch,
              f"its pull request {review.url ?? ""} is open",
              "merge or close the pull request",
            ),
          ),
        ]
        return Ok(outcome)
      }

      let reason = if review.state == "closed" {
        f"its pull request {review.url ?? ""} was closed without merging"
      } else {
        "it has no pull request"
      }
      let blocker = stale_blocker(canonical, base, branch, repo, selected, active, released)?
      if let why = blocker {
        outcome.failures += [
          Failure(
            rule: "branch",
            message: diverged_failure(canonical, branch, f"{reason}, but {why}", "inspect it and keep any work you need"),
          ),
        ]
        return Ok(outcome)
      }

      retire_reason = reason
      Ok(())
    }
    if let Err(problem) = assessment {
      outcome.failures += [Failure(rule: "branch", message: f"cannot verify fix branch {branch}: {problem.message}")]
      return Ok(outcome)
    }

    if let reason = retire_reason {
      let deletion = git(canonical, ["branch", "-D", branch])
      if let Err(problem) = deletion {
        outcome.failures += [Failure(rule: "repository", message: problem.message)]
        return Ok(outcome)
      }

      outcome.retired_branches += [Retired(branch:, reason:)]
    }
  }

  if found.pending.len() > 1 {
    outcome.branch = found.pending[0]
    outcome.failures += [
      Failure(
        rule: "branch",
        message: f"fix branches {found.pending.join(", ")} all descend from the current default branch; publish or delete all but one with git -C {fix_push.shell_quote(f"{canonical}")} branch -D BRANCH before fixing",
      ),
    ]
    return Ok(outcome)
  }

  let prior = if found.pending.is_empty() { null } else { found.pending[0] }
  var previous = null
  var earlier = null
  if let branch = prior {
    previous = git(canonical, ["rev-parse", "--verify", f"refs/heads/{branch}"])?.trim()
    earlier = rebuild(canonical, base, previous ?? "", repo, selected, released)?
  }

  let worked = work(root, canonical, repo, selected, base, prior, earlier, previous, outcome, released)
  if let Err(problem) = worked {
    outcome.failures += [Failure(rule: "repository", message: problem.message)]
    return Ok(outcome)
  }

  worked
}

## Run a repository's fixers under its repository lock, retaining recoverable state on failure.
export proc fix_repository(
  data: intent.Object,
  repository: rule.Repo,
  selected: List[Str],
  default_branch: Str,
  remote_head: Str?,
  connection: github.Client,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[Outcome, Error] {
  var outcome = empty(repository.name)
  if selected.is_empty() {
    outcome.skipped = "all selected fixer rules are ignored"
    return Ok(outcome)
  }

  let operation = try {
    let canonical = checkout.location(data, repository.name)?
    let initial = read(canonical, repository.name)?
    if intent.field(initial.row, "local") in ["missing", "invalid"] {
      outcome.skipped = intent.field(initial.row, "local_error").require(Str) ?? "checkout is unavailable"
      return Ok(outcome)
    }

    let lock = fs.lock(sync.lock_path(data, repository.name)?)?
    defer { fs.unlock(lock) }
    locked(data, canonical, repository, selected, default_branch, remote_head, connection, outcome, released)?
  }
  if let Err(problem) = operation {
    outcome.failures += [Failure(rule: "repository", message: problem.message)]
    return Ok(outcome)
  }

  operation
}
