##! Git operations and publication checks for synchronization.

use fleet.checkout
use fleet.forge_remotes
use fleet.intent

const oid = rx"^[0-9a-fA-F]{40}$"

## Run Git without prompting; return stdout or a Git diagnostic.
export proc git(directory: Path, args: List[Str]) [process, error] -> Result[Str, Error] {
  let result = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory @args
  if ! result.status.ok {
    let error_text = result.stderr.trim()
    let detail = if error_text == "" { result.stdout.trim() } else { error_text }
    let command = if args.len() > 1 { args[..2].join(" ") } else { args.join(" ") }
    fail f"git {command} failed: {detail}"
  }

  Ok(result.stdout)
}

## Prepare and verify a staged full-history clone before publishing it.
export proc clone(directory: Path, repository: Str, branch: Str) [fs, process, env, error] -> Result[Unit, Error] {
  let url = forge_remotes.clone_url(repository)?
  let parent = directory.parent()
  parent.mkdir()
  fail f"checkout parent is a symlink: {parent}" when parent.is_symlink() ?? false
  let scratch = fs.tempdir_in(parent)?
  defer { scratch.close() }
  let staging = fp"{scratch.host_path()?}/checkout"
  let _ = git(
    parent,
    [
      "clone",
      "--filter=blob:none",
      "--no-tags",
      "--single-branch",
      f"--branch={branch}",
      url,
      f"{staging}",
    ],
  )?
  let observed = git(staging, ["config", "--get-all", "remote.origin.url"])?.trim()
  fail f"cloned origin does not match catalogued repository {repository}" unless observed == url
  let _ = git(staging, ["symbolic-ref", "refs/remotes/origin/HEAD", f"refs/remotes/origin/{branch}"])?
  fail f"checkout path appeared during clone: {directory}" when (directory.exists() ?? false) or (directory.is_symlink() ?? false)
  staging.rename(to: directory, overwrite: false)
  Ok()
}

## Read and validate the checkout's current commit identity.
export proc head(directory: Path) [process, error] -> Result[Str, Error] {
  let value = git(directory, ["rev-parse", "HEAD"])?.trim()
  fail "git returned an invalid HEAD object id" unless oid.matches(value)
  Ok(value)
}

## Determine whether Git considers a checkout shallow.
export proc shallow(directory: Path) [process, error] -> Result[Bool, Error] {
  Ok(git(directory, ["rev-parse", "--is-shallow-repository"])?.trim() == "true")
}

## Refresh a default branch and its symbolic remote HEAD.
export proc fetch_default(directory: Path, branch: Str) [process, error] -> Result[Unit, Error] {
  let target = f"refs/remotes/origin/{branch}"
  let _ = git(directory, ["fetch", "--no-tags", "origin", f"+refs/heads/{branch}:{target}"])?
  let _ = git(directory, ["symbolic-ref", "refs/remotes/origin/HEAD", target])?
  Ok()
}

proc ancestor(directory: Path, older: Str, newer: Str) -> Result[Bool] {
  let result = run.capture --text --timeout=120s GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 git -C $directory \
    merge-base --is-ancestor $older $newer
  return Ok(false) when result.status.exited_with(1)
  fail if result.stderr.trim() == "" { "git merge-base failed" } else { result.stderr.trim() } unless result.status.ok
  Ok(true)
}

## Fast-forward only if Git proves ancestry and the checkout still matches its pre-fetch state.
export proc fast_forward(
  data: intent.Object,
  name: Str,
  directory: Path,
  branch: Str,
  start: Str,
) [fs, process, env, error] -> Result[Str, Error] {
  let target = f"refs/remotes/origin/{branch}"
  if ancestor(directory, start, target) {
    let current = checkout.read(data, name, branch, 0, limit: 120s)?
    let snapshot = git(
      directory,
      ["-c", "core.fsmonitor=false", "status", "--porcelain=v2", "--untracked-files=all", "--branch", "-z"],
    )?
    let headers = snapshot.split("\0")
    if current.directory != directory or ! current.valid_origin or ! (intent.field(current.row, "dirty") is false)
      or ! (f"# branch.head {branch}" in headers) or ! (f"# branch.oid {start}" in headers)
      or ! [line for line in headers if line != "" and ! line.starts_with("# ")].is_empty() {
      return Ok("checkout changed during sync")
    }

    let _ = git(directory, ["merge", "--ff-only", target])?
    return Ok("fast-forwarded")
  }

  if ancestor(directory, target, start) {
    return Ok("local branch is ahead of the remote default branch")
  }

  Ok("local and remote default branches have diverged or ancestry is unknown")
}

type Removal = {identity: List[Int], refs: Map[Str, Str], worktrees: Str, origin: Str, head: Str, blocker: Str?}

proc removal_state(directory: Path) -> Result[Removal] {
  let marker = fp"{directory}/.git"
  let root_info = fs.stat(directory)?
  let git_info = fs.stat(marker)?
  let refs = git(directory, ["for-each-ref", "--format=%(refname) %(objectname)"])?
  let worktrees = git(directory, ["worktree", "list", "--porcelain", "-z"])?
  let registered = [line[9..] for line in worktrees.split("\0") if line.starts_with("worktree ")]
  let blocker = if ! marker.is_dir() or marker.is_symlink() {
    "checkout uses shared Git storage"
  } else if registered != [f"{directory.resolve()?}"] {
    "repository has another registered worktree"
  } else {
    null
  }
  let origin = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory config --get-all \
    remote.origin.url
  fail f"git config failed: {origin.stderr.trim()}" unless origin.status.ok or origin.status.exited_with(1)
  Ok(
    Removal(
      identity: [root_info.dev, root_info.ino, git_info.dev, git_info.ino],
      refs: {
        [line.split(" ")[0]]: line.split(" ")[1]
        for line in refs.split("\n")
        if line != ""
      },
      worktrees:,
      origin: origin.stdout,
      head: head(directory)?,
      blocker:,
    ),
  )
}

proc advertised(directory: Path, remote: Str) -> Result[Map[Str, Str]] {
  let lines = git(directory, ["ls-remote", "--refs", "--", remote])?
  var refs: Map[Str, Str] = {}
  for line in lines.split("\n") {
    continue when line == ""
    let fields = line.split("\t")
    fail f"invalid advertised ref from {remote}" unless fields.len() == 2 and oid.matches(fields[0])
    refs = refs.set(fields[1], fields[0])
  }

  Ok(refs)
}

proc reachable(directory: Path, older: Str, newer: Str) -> Result[Bool] {
  let object = f"{newer}^{{commit}}"
  let probe = run.capture --text --timeout=120s GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 git -C $directory cat-file \
    -e $object
  Ok(probe.status.ok and ancestor(directory, older, newer)?)
}

proc unpublished(directory: Path, refs: Map[Str, Str]) -> Result[Str?] {
  let origin = advertised(directory, "origin")?
  var tips = [row.value for row in origin]
  var branches = [row.value for row in origin if row.key.starts_with("refs/heads/")]
  for remote in git(directory, ["remote"])?.split("\n") {
    continue when remote in ["", "origin"]
    let rows = advertised(directory, remote)?
    tips = tips + [row.value for row in rows]
    branches = branches + [row.value for row in rows if row.key.starts_with("refs/heads/")]
  }

  for row in refs {
    var published = false
    if row.key.starts_with("refs/remotes/") {
      published = row.value in tips
      if ! published {
        for tip in branches {
          if reachable(directory, row.value, tip) {
            published = true
            break
          }
        }
      }
    } else {
      let remote = origin.get(row.key) ?? ""
      published = remote == row.value or (remote != "" and row.key.starts_with("refs/heads/") and reachable(
        directory,
        row.value,
        remote,
      )?)
    }

    return Ok(f"ref {row.key} has no verified published counterpart") unless published
  }

  Ok(null)
}

## Refuse deletion unless checkout, worktree and ref publication checks all pass.
export proc removal_blocker(
  data: intent.Object,
  name: Str,
  current: checkout.Local,
  force = false,
  uncatalogued = false,
) [fs, process, env, error] -> Result[Str?, Error] {
  let directory = current.directory
  let before = removal_state(directory)?
  return Ok(before.blocker) when before.blocker != null
  for row in before.refs {
    if row.key != "refs/stash" and ! row.key.starts_with("refs/heads/") and ! row.key.starts_with("refs/tags/") and ! row.key.starts_with(
      "refs/remotes/",
    ) {
      return Ok(f"repository has recovery or unpublished ref {row.key}")
    }
  }

  if ! force {
    let stash = [row for row in git(directory, ["stash", "list", "--format=%H"])?.split("\n") if row != ""].len()
    return Ok("checkout has uncommitted changes") when intent.field(current.row, "dirty") is true
    guard let branch = intent.field(current.row, "branch").require(Str) else { return Ok("HEAD is detached") }
    guard let tracking = intent.field(current.row, "tracking_ref").require(Str) else {
      return Ok(f"branch {branch} has no upstream")
    }
    guard let ahead = intent.field(current.row, "ahead").require(Int) else {
      return Ok(f"branch {branch} has an unknown number of unpushed commits")
    }
    return Ok(f"branch {branch} is {ahead} commits ahead of {tracking}") when ahead != 0
    return Ok(f"repository has {stash} stash {if stash == 1 { "entry" } else { "entries" }}") when stash > 0
    if let blocker = unpublished(directory, before.refs)? {
      return Ok(blocker)
    }
  }

  let observed = checkout.read(data, name, null, 0, override: if uncatalogued { directory } else { null }, limit: 120s)?
  if (! uncatalogued and ! observed.valid_origin) or observed.row != current.row or observed.directory != directory or removal_state(
    directory,
  )? != before {
    return Ok("repository changed during removal inspection")
  }

  Ok(null)
}
