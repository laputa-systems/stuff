##! Read-only checkout observations from Git porcelain and reflogs.

use forge_remotes
use github
use intent
use work_gate

## Local status and whether the checkout passed its Git and origin checks.
export type Local = {
  row: intent.Object,
  valid_origin: Bool,
  directory: Path,
}

const todo = "^### ([A-Z][A-Z0-9]*-[0-9]+) · P[0-9]+ · .+$"
type TicketRef = {id: Str}
type WorkRecord = {kind: work_gate.WorkKind, ref: TicketRef?, state: work_gate.State?}
const github_problem = "origin does not match the catalogued GitHub repository"

pure repository_of(suffix: Str) -> Str {
  let without_git = if suffix.ends_with(".git") { suffix[0..suffix.count_chars() - 4] } else { suffix }
  if without_git.ends_with("/") { without_git[..without_git.count_chars() - 1] } else { without_git }
}

# The path of an https://, ssh:// or scp-style `git@HOST:` remote that names `forge`, or null.
# An ssh:// or https:// authority may carry a port; `git@` is the only user accepted.
pure forge_path(url: Str, forge: Str) -> Str? {
  return null when forge == ""
  if url.lower().starts_with("git@") {
    let colon = url.find(":") ?? -1
    return null when colon < 0 or "/" in url[4..colon] or github.host_of(url[4..colon]) != forge
    return url[colon + 1..]
  }

  for scheme in ["https://", "ssh://"] {
    if url.lower().starts_with(scheme) {
      let rest = url[scheme.count_chars()..]
      guard let slash = rest.find("/") else { return null }
      let authority = if scheme == "ssh://" and rest.starts_with("git@") { rest[4..slash] } else { rest[..slash] }
      let port = authority[github.host_of(authority).count_chars()..]
      return null unless github.host_of(authority) == forge and rx"^(:[0-9]{1,5})?$".matches(port)
      return rest[slash + 1..]
    }
  }

  null
}

## Check whether a GitHub origin, or one on the forge `forge` (see `github.forge_host`), identifies the
## given repository. A remote on a forge names the repository only by its path: Niceforge Core's
## `ssh://git@HOST:PORT/SLUG.git` carries a slug that forge.json maps to OWNER/REPO and can differ from
## it, so that remote never matches here.
export pure origin_matches(name: Str, url: Str, forge = "") -> Bool {
  for prefix in ["https://github.com/", "ssh://git@github.com/", "ssh://github.com/", "git@github.com:"] {
    if url.lower().starts_with(prefix) {
      return repository_of(url[prefix.count_chars()..]).lower() == name.lower()
    }
  }

  guard let path = forge_path(url, forge) else { return false }
  repository_of(path).lower() == name.lower()
}

## Why `url` does not identify the catalogued repository `name`, or null when it does: a github.com remote, a
## forge remote that names the OWNER/REPO path, or a clone URL the forge is configured to report for that
## repository and no other (see `forge_remotes`).
export proc origin_problem(name: Str, url: Str) [fs, env, error] -> Str? {
  return null when origin_matches(name, url, github.forge_host())
  return github_problem when github.api_base() == github.public_api
  guard let remotes = forge_remotes.configured() else { |failure| return failure.message }
  guard let why = forge_remotes.refusal(name, url, remotes) else { return null }
  forge_remotes.describe(why, name)
}

## Exit status and output of a Git command in the selected checkout.
export type GitOutput = {ok: Bool, stdout: Str, stderr: Str}

## Run Git plumbing with locks, prompts and lazy fetches disabled.
export proc git(directory: Path, args: List[Str], limit = 5s) -> Result[GitOutput, Error] {
  let result = run.capture --text --timeout=limit GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 git \
    -C $directory -c core.fsmonitor=false @args
  Ok({ok: result.status.ok, stdout: result.stdout, stderr: result.stderr})
}

proc branch_time(directory: Path, name: Str) -> Int? {
  guard let log = git(directory, ["reflog", "show", "--date=unix", "--format=%gd%x09%gs", "HEAD"]) else { return null }
  return null unless log.ok
  for line in log.stdout.split("\n") {
    let fields = line.split("\t")
    if fields.len() >= 2 and fields[1].starts_with("checkout: moving from ") and fields[1].ends_with(f" to {name}") {
      let date = fields[0]
      if let Ok(epoch) = date[6..date.count_chars() - 1].parse_uint() { return epoch }
    }
  }

  null
}

proc unpushed_time(directory: Path) -> Result[Int?] {
  let log = git(directory, ["log", "--format=%ct", "@{upstream}..HEAD"])?
  fail "git log failed" unless log.ok
  var oldest: Int? = null
  for line in log.stdout.split("\n") {
    if line != "" {
      let observed = line as UInt
      if oldest == null or observed < oldest {
        oldest = observed
      }
    }
  }

  Ok(oldest)
}

pure days(at: Int?, now: Int) -> Int? {
  return null when at == null
  if now <= at { 0 } else { (now - at) / 86400 }
}

pure missing(directory: Path, state: Str, problem: Str?) -> Local {
  let row: intent.Object = {
    local: state,
    stale_local_work: false,
    branch_checked_out_at: null,
    oldest_unpushed_commit_at: null,
    branch: null,
    staged: 0,
    unstaged: 0,
    untracked: 0,
    ahead: null,
    behind: null,
    tracking_ref: null,
    tracking_counts_are_last_fetched: true,
    origin_valid: false,
    local_error: problem,
    dirty: false,
    todo_items: 0,
  }
  {row, valid_origin: false, directory}
}

## A checkout Git didn't describe in time. Unknown counts are null, so nothing reads it as clean.
export pure unobserved(problem: Str) -> intent.Object {
  let row = missing(p".", "not observed", problem).row
  row.set("stale_local_work", null)
    .set("staged", null)
    .set("unstaged", null)
    .set("untracked", null)
    .set("origin_valid", null)
    .set("dirty", null)
    .set("todo_items", null)
}

## Expand the workspace path using the same settings as checkout observation.
export proc workspace_path(data: intent.Object) [env, error] -> Result[Path, Error] {
  let workspace = intent.object_at(data, "workspace")?
  let root = e"REPOMOD_ROOT" ?? intent.field(workspace, "root").require(Str)?
  let home = e"HOME" ?? ""
  let base = if root == "~" { home } else if root.starts_with("~/") { home + root[1..] } else { root }
  fail "workspace root must resolve to an absolute path" unless base.starts_with("/") and (! root.starts_with("~/") or home != "")
  Ok(fp"{base}")
}

## Resolve a checkout's catalog path without traversing a checkout symlink.
export proc location(data: intent.Object, name: Str) [fs, env, error] -> Result[Path, Error] {
  let workspace = intent.object_at(data, "workspace")?
  let parts = name.split("/")
  fail f"checkout path escapes configured root: {name}" unless parts.len() == 2 and [part for part in parts if part in [
    ".",
    "..",
  ] or ! rx"^[A-Za-z0-9_.-]+$".matches(part)].is_empty()
  let personal = intent.field(workspace, "personal_owner").require(Str)?
  let segments = if personal.lower() == parts[0].lower() { [parts[1]] } else { parts }
  var directory = workspace_path(data)?
  for segment in segments {
    directory = fp"{directory}/{segment}"
    if directory.is_symlink() ?? false {
      fail f"checkout path contains a symlink: {directory}"
    }
  }

  Ok(directory)
}

## Accept an explicit checkout only when it is the root of this repository's Git work tree, reached without symlinks.
export proc validated(requested: Path, name: Str) [fs, process, env, error] -> Result[Path, Error] {
  let absolute = path.absolute(requested)?
  var component = ""
  for segment in f"{absolute}".split("/") {
    continue when segment == ""

    component = f"{component}/{segment}"
    fail f"checkout path contains a symlink: {component}" when fp"{component}".is_symlink() ?? false
  }

  fail f"checkout is not a directory: {absolute}" unless absolute.is_dir() ?? false
  let marker = fp"{absolute}/.git"
  let rooted = (marker.exists() ?? false) and ! (marker.is_symlink() ?? true)
  let inside = git(absolute, ["rev-parse", "--is-inside-work-tree"])?
  fail f"checkout is not a Git work tree: {absolute}" unless rooted and inside.ok and inside.stdout.trim() == "true"
  let remote = git(absolute, ["config", "--get-all", "remote.origin.url"])?
  let urls = [line.trim() for line in remote.stdout.split("\n") if line.trim() != ""]
  fail f"checkout origin does not match {name}: {absolute}" unless remote.ok and urls.len() == 1
  if let problem = origin_problem(name, urls[0]) {
    let reason = if github.api_base() == github.public_api { "" } else { f" ({problem})" }
    fail f"checkout origin does not match {name}: {absolute}{reason}"
  }

  Ok(absolute)
}

# IDs of the open typed tickets in the checkout. A record that cannot be read makes the count unknown.
proc open_tickets(directory: Path) -> Result[List[Str], Error] {
  let folder = directory / "work/tickets"
  fail "linked work directory" when ((directory / "work").is_symlink() ?? false) or (folder.is_symlink() ?? false)
  return Ok([]) unless folder.is_dir() ?? false
  let ids = collect {
    for entry in fs.children(folder)? {
      continue unless entry.path.ext() == "json"
      fail "work record is not a regular file" unless entry.kind == "file"
      let record = json.decode(entry.path.read_text()?)?.require(WorkRecord)?
      continue unless record.kind == .Ticket and record.state == .Open
      guard let ref = record.ref else { fail "ticket has no identity" }
      yield ref.id
    }
  }
  Ok(ids)
}

## Observe a catalog checkout without fetching, taking Git locks, or following checkout symlinks.
export proc read(
  data: intent.Object,
  name: Str,
  default_branch: Str?,
  now: Int,
  override: Path? = null,
  limit = 5s,
) [fs, process, env, error] -> Result[Local, Error] {
  var directory = p"."
  if override == null {
    guard let found = location(data, name) else { |problem|
      let prefix = "checkout path contains a symlink: "
      if problem.message.starts_with(prefix) {
        return Ok(missing(fp"{problem.message[prefix.count_chars()..]}", "invalid", problem.message))
      }

      fail problem.message
    }
    directory = found
  } else {
    directory = override
  }

  return Ok(missing(directory, "missing", null)) unless directory.exists() ?? false
  let marker = fp"{directory}/.git"
  let invalid = missing(directory, "invalid", "directory is not a valid Git checkout")
  return Ok(invalid) when (marker.is_symlink() ?? false) or ! (marker.exists() ?? false)
  let porcelain = ["status", "--porcelain=v2", "--untracked-files=all", "--branch", "-z"]
  let status = git(directory, porcelain, limit)?
  if ! status.ok {
    let inside = git(directory, ["rev-parse", "--is-inside-work-tree"])?
    return Ok(invalid) unless inside.ok and inside.stdout.trim() == "true"
    let problem = status.stderr.trim()
    fail f"git status --porcelain=v2 failed: {problem}"
  }

  var branch = null
  var tracking = null
  var ahead = null
  var behind = null
  var staged = 0
  var unstaged = 0
  var untracked = 0
  var rename = false
  for record in status.stdout.split("\0") {
    if rename {
      rename = false
    } else if record.starts_with("# branch.head ") {
      let head = record[14..]
      branch = if head == "(detached)" { null } else { head }
    } else if record.starts_with("# branch.upstream ") {
      tracking = record[18..]
    } else if record.starts_with("# branch.ab ") {
      let counts = record[12..].split(" ")
      ahead = counts[0][1..] as UInt
      behind = counts[1][1..] as UInt
    } else if record.starts_with("? ") {
      untracked = untracked + 1
    } else if record.starts_with("1 ") or record.starts_with("2 ") or record.starts_with("u ") {
      staged = staged + (if record[2..3] == "." { 0 } else { 1 })
      unstaged = unstaged + (if record[3..4] == "." { 0 } else { 1 })
      rename = record.starts_with("2 ")
    }
  }

  if branch == null {
    let head = git(directory, ["symbolic-ref", "--quiet", "--short", "HEAD"])?
    if head.ok {
      branch = head.stdout.trim()
    }
  }

  let remote = git(directory, ["config", "--get-all", "remote.origin.url"])?
  let urls = [line.trim() for line in remote.stdout.split("\n") if line.trim() != ""]
  let error = if ! remote.ok or urls.len() != 1 {
    "origin is missing or has multiple URLs"
  } else {
    origin_problem(name, urls[0])
  }
  let origin_valid = error == null
  let ahead_count = ahead ?? 0
  let behind_count = behind ?? 0
  let oldest = if ahead_count > 0 { unpushed_time(directory)? } else { null }
  let since = if branch != null and branch != default_branch { branch_time(directory, branch) } else { null }
  let unpushed_days = days(oldest, now)
  let branch_days = days(since, now)
  let dirty_count = staged + unstaged + untracked
  var label = if ! origin_valid {
    "invalid origin"
  } else if branch == null {
    "detached"
  } else if dirty_count > 0 {
    f"dirty ({dirty_count})"
  } else if ahead_count > 0 and behind_count > 0 {
    f"diverged {ahead_count}/{behind_count} (last fetch)"
  } else if ahead_count > 0 {
    f"ahead {ahead_count} (last fetch)"
  } else if behind_count > 0 {
    f"behind {behind_count} (last fetch)"
  } else {
    "clean"
  }
  if origin_valid and branch != null {
    if unpushed_days != null {
      label = label + f", oldest unpushed {unpushed_days}d"
    }

    if branch != default_branch {
      label = label + f" on {branch}"
      if branch_days != null {
        label = label + f" for {branch_days}d"
      }
    }
  }

  let todo_file = fp"{directory}/TODO.md"
  let pattern = regex.compile(todo)?
  let listed = collect {
    if ! (todo_file.is_symlink() ?? false) and (todo_file.is_file() ?? false) {
      for line in todo_file.read_text()?.split("\n") {
        let heading = pattern.captures(line)
        yield heading[1] unless heading.is_empty()
      }
    }
  }
  let typed = open_tickets(directory)
  let todo_items = if let Ok(ids) = typed { [@listed, @ids] |> unique-by . |> count() } else { null }

  let row: intent.Object = {
    local: label,
    stale_local_work: (branch_days ?? 0) >= 7 or (unpushed_days ?? 0) >= 7,
    branch_checked_out_at: since,
    oldest_unpushed_commit_at: oldest,
    branch,
    staged,
    unstaged,
    untracked,
    ahead,
    behind,
    tracking_ref: tracking,
    tracking_counts_are_last_fetched: true,
    origin_valid,
    local_error: error,
    dirty: dirty_count > 0,
    todo_items,
  }
  Ok({row, valid_origin: origin_valid, directory})
}
