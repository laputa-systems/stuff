##! Verify and publish validated fix commits under the caller's repository lock.

use diagnostic
use fleet.checkout
use fleet.intent
use git_reads
use stdlib.git

## Publication status and optional explanation.
export type Outcome = {state: Str, message: Str?}

## Remote policy baseline and locally unpublished policy paths.
export type PolicyStatus = {branch: Str, paths: List[Str]}

pure result(state: Str, message: Str?) -> Outcome { Outcome(state:, message:) }

## Quote a single argument for a recovery command.
export pure shell_quote(value: Str) -> Str {
  return value when value != "" and rx"^[A-Za-z0-9_@%+=:,./-]+$".matches(value)
  "'" + value.replace("'", with: "'\\''") + "'"
}

pure lossy(input: Bytes) -> Str { diagnostic.lossy(input).replace("\r\n", with: "\n").replace("\r", with: "\n") }

## Fetch the default tracking ref and report modified or untracked policy sources.
export proc unpublished_policy(root: Path, pin_head = false) [process, error] -> Result[PolicyStatus, Error] {
  let default = checkout.git(root, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], limit: 120s)?
  let name = default.stdout.trim()
  fail f"cannot resolve origin/HEAD in {root}; run git -C {shell_quote(f"{root}")} remote set-head origin --auto" unless default.ok and name.starts_with(
    "origin/",
  )
  let branch = name[7..]
  let reference = f"refs/remotes/origin/{branch}"
  let _ = git.text(root, ["fetch", "--quiet", "--no-tags", "origin", f"+refs/heads/{branch}:{reference}"])?
  if pin_head {
    fail f"cannot pin Stuff HEAD until it matches {name}" unless git.commit_id(root, "HEAD")? == git.commit_id(root, reference)?
  }
  let sources = [
    "repomod",
    "xsh/repomod",
    "xsh/fleet",
    "fleet/policy",
    "fleet/registries.toml",
    "fleet/upgrades.toml",
    "fleet/dependency-roles.toml",
  ]
  let changed = git.text(root, ["diff", "--name-only", "-z", reference, "--", @sources])?
  let untracked = git_reads.listed(root, ["--others", "--exclude-standard", "--", @sources])?
  let paths = set.from([file for file in [@changed.split("\0"), @untracked] if file != ""]).to_list()
    |> sort
    |> collect()
  Ok(PolicyStatus(branch: name, paths:))
}

## Read and validate a single advertised remote branch, or return null if absent.
export proc remote_ref(root: Path, branch: Str, label: Str) [process, error] -> Result[Str?, Error] {
  let reference = f"refs/heads/{branch}"
  let valid = checkout.git(root, ["check-ref-format", reference], limit: 120s)?
  fail f"invalid {label} name: {branch}" unless valid.ok
  let response = run.capture --bytes --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $root ls-remote --exit-code origin \
    $reference
  let stdout = lossy(response.stdout)
  let stderr = lossy(response.stderr)
  return Ok(null) when response.status.exited_with(2) and stdout.trim() == ""
  if ! response.status.ok {
    let detail = if stderr.trim() != "" {
      stderr.trim()
    } else if stdout.trim() != "" {
      stdout.trim()
    } else {
      "remote branch was not found"
    }
    fail f"cannot verify {label} {branch}: {detail}"
  }

  let lines = [line for line in stdout.split("\n") if line != ""]
  fail f"{label} {branch} returned an invalid reference" unless lines.len() == 1
  let fields = rx"(?u)\s+".replace(lines[0].trim(), with: " ").split(" ")
  fail f"{label} {branch} returned an invalid reference" unless fields.len() == 2 and fields[1] == reference and rx"^[0-9a-f]{40}$".matches(
    fields[0],
  )
  Ok(fields[0])
}

## Require the remote default branch to exist.
export proc remote_branch_head(root: Path, branch: Str) [process, error] -> Result[Str, Error] {
  guard let value = remote_ref(root, branch, "remote default branch")? else {
    fail f"cannot verify remote default branch {branch}: remote branch was not found"
  }
  Ok(value)
}

## Publish exactly the validated commit, rechecking checkout identity and the remote baseline.
export proc push_fix_branch(
  repository: Str,
  directory: Path,
  branch: Str,
  default_branch: Str,
  base_head: Str,
  branch_head: Str,
  canonical_head: Str,
  canonical_branch: Str,
  replaces: Str? = null,
) [fs, process, env, error] -> Result[Outcome, Error] {
  return Ok(result("failed", "fix branch name is invalid")) unless rx"^repomod/fix/[0-9a-f]{32}$".matches(branch)
  return Ok(result("skipped", "directory is not a valid Git checkout")) when directory.is_symlink() ?? false
  let current = checkout.read({}, repository, null, 0, override: directory, limit: 120s)?
  let row = current.row
  if intent.field(row, "local") in ["missing", "invalid"] {
    return Ok(result("skipped", intent.field(row, "local_error").require(Str) ?? "checkout is unavailable"))
  }

  return Ok(result("failed", intent.field(row, "local_error").require(Str) ?? "origin is invalid")) unless current.valid_origin
  return Ok(result("skipped", "checkout is dirty")) when intent.field(row, "dirty") is true
  if intent.field(row, "branch") != canonical_branch or git.commit_id(directory, "HEAD")? != canonical_head {
    return Ok(result("skipped", "canonical checkout changed since fixing"))
  }

  let local = checkout.git(directory, ["rev-parse", "--verify", f"refs/heads/{default_branch}"], limit: 120s)?
  return Ok(result("skipped", f"local default branch {default_branch} is unavailable; sync before publishing fixes")) when ! local.ok or local.stdout.trim() == ""
  return Ok(result("skipped", "local default branch changed since fixing; sync before publishing fixes")) when local.stdout.trim() != base_head
  let fix = checkout.git(directory, ["rev-parse", "--verify", f"refs/heads/{branch}"], limit: 120s)?
  return Ok(result("failed", "fix branch tip changed before push")) when ! fix.ok or fix.stdout.trim() != branch_head
  let remote = remote_branch_head(directory, default_branch)
  guard let remote_head = remote else { |problem| return Ok(result("failed", problem.message)) }
  return Ok(result("skipped", "remote default branch changed; sync before publishing fixes")) when remote_head != base_head
  var lease = []
  if let previous = replaces {
    let lookup = remote_ref(directory, branch, "remote fix branch")
    guard let published = lookup else { |problem| return Ok(result("failed", problem.message)) }
    if let observed = published {
      return Ok(result("failed", "remote fix branch moved since repomod last fixed it; integrate or delete it")) when observed != previous
      lease = [f"--force-with-lease=refs/heads/{branch}:{previous}"]
    }
  }

  let confirmed = checkout.read({}, repository, null, 0, override: directory, limit: 120s)?
  if confirmed != current or git.commit_id(directory, "HEAD")? != canonical_head {
    return Ok(result("skipped", "checkout changed before push"))
  }

  let refspec = f"{branch_head}:refs/heads/{branch}"
  let pushed = run.capture --bytes --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory push @lease origin $refspec
  if ! pushed.status.ok {
    let stderr = lossy(pushed.stderr).trim()
    let stdout = lossy(pushed.stdout).trim()
    return Ok(result("failed", if stderr != "" { stderr } else if stdout != "" { stdout } else { "git push failed" }))
  }

  Ok(result("pushed", null))
}
