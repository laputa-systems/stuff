##! Turn one rule's fix plan into a checked commit in a disposable worktree.
##!
##! Write the plan only
##! inside the rule's declared paths, run its validator, refuse a fix that leaves a fixable
##! finding or adds an error to any native rule that applies, and commit with the rule's
##! message, refusing a commit hook that changes what was staged. Any refusal resets the
##! worktree to where it started.

use finding
use handoff_model as model
use rule

## The new commit, if any, and the reason no fix was made or what still needs manual review.
export type Outcome = {commit: Str?, message: Str?}

const warning_only_rules = ["python-network-tests"]
const manual_review = "policy violations need manual review: "

proc git(directory: Path, args: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory @args
  if ! result.status.ok {
    let error_text = result.stderr.trim()
    let detail = if error_text == "" { result.stdout.trim() } else { error_text }
    fail if detail == "" { f"git {args[0]} failed" } else { detail }
  }

  Ok(result.stdout)
}

proc head(directory: Path) -> Result[Str, Error] {
  Ok(git(directory, ["rev-parse", "HEAD"])?.trim())
}

pure path_key(path: Str) -> Str {
  path.lower() + "\0" + path
}

pure row_key(row: finding.Finding) -> Str {
  (row.file ?? "") + "\0" + row.message
}

pure sorted_paths(paths: List[Str]) -> List[Str] {
  let unique = set.from(paths) |> collect()
  unique |> sort-by(path_key) |> collect()
}

## The paths Git reports as changed or untracked, as Python's `_changed_paths` reads them.
export proc changed_paths(directory: Path) [process, error] -> Result[List[Str], Error] {
  let records = git(directory, ["status", "--porcelain=v1", "--untracked-files=all", "-z"])?.split("\0")
  var paths = []
  var index = 0
  while index < records.len() {
    let record = records[index]
    index = index + 1
    continue when record == ""
    fail "Git returned malformed porcelain status" when record.byte_len() < 4
    paths = [@paths, record[3..]]
    let status = record[..2]
    if "R" in status or "C" in status { index = index + 1 }
  }

  Ok(sorted_paths(paths))
}

proc staged_paths(directory: Path) -> Result[List[Str], Error] {
  Ok(
    sorted_paths([path for path in git(directory, ["diff", "--cached", "--name-only", "-z"])?.split("\0") if path != ""]),
  )
}

proc reset(directory: Path, start: Str) {
  let _ = git(directory, ["reset", "--hard", start])?
  let _ = git(directory, ["clean", "-fdx"])?
  Ok()
}

## Refuse a plan path that is unsafe or outside the rule's scope, as Python's `_validate_path` does.
export proc checked_path(directory: Path, relative: Str, patterns: List[Str]) [fs, error] -> Result[Path, Error] {
  let parts = relative.split("/")
  let unsafe = relative == "" or relative.starts_with("/") or ".." in parts or "\\" in relative
  fail f"fixer returned an unsafe path: '{relative}'" when unsafe
  let normal = ! ("" in parts) and ! ("." in parts)
  fail f"fixer attempted to change a path outside its allowed scope: {relative}" unless normal and rule.allowed(
    relative,
    patterns,
  )
  var current = directory
  for part in parts {
    current = fp"{current}/{part}"
    fail f"fixer path contains a symlink: {relative}" when current.is_symlink() ?? false
  }

  Ok(current)
}

proc write_plan(directory: Path, plan: rule.FixPlan, patterns: List[Str]) -> Result[List[Str], Error] {
  var written = []
  for relative in sorted_paths([key for key in plan.keys()]) {
    let path = checked_path(directory, relative, patterns)?
    path.parent().mkdir()
    path.write(plan.get(relative)?)
    written = [@written, relative]
  }

  Ok(written)
}

pure signature(row: finding.Finding) -> Str {
  let message = if let Ok(found) = regex.compile("^line [0-9]+: ") {
    found.replace(row.message, with: "")
  } else {
    row.message
  }

  [row.rule, row.file ?? "\u{1}", message, row.severity, row.kind].join("\0")
}

proc policy_errors(
  directory: Path,
  repository: rule.Repo,
  released: model.Handoff?,
) -> Result[List[finding.Finding], Error] {
  var rows = []
  for entry in rule.registry(released) {
    continue when entry.id in warning_only_rules
    if entry.id not in repository.ignored and rule.applies(entry, repository.tags) {
      rows = rows + [row for row in rule.check(entry.id, directory, repository, released)? if row.severity == "error" and row.kind == "violation"]
    }
  }

  Ok(rows)
}

pure manual(rows: List[finding.Finding]) -> Str? {
  let remaining = [row for row in rows if row.severity == "error" and row.kind == "violation" and ! row.fixable]
  return null when remaining.is_empty()
  let ordered = remaining |> sort-by(row_key) |> collect()
  manual_review + [f"{row.file ?? "repository"}: {row.message}" for row in ordered].join("; ")
}

pure fixable(rows: List[finding.Finding]) -> Bool {
  ! [row for row in rows if row.fixable].is_empty()
}

proc commit(directory: Path, before: Str, entry: rule.Rule, paths: List[Str]) -> Result[Str, Error] {
  let message = entry.commit_message ?? ""
  fail f"fixer {entry.id} has no commit message or changed files" when paths.is_empty() or message == ""
  let _ = git(directory, ["add", "--", @paths])?
  let staged = staged_paths(directory)?
  fail f"fixer {entry.id} staged files outside its planned changes" when staged.is_empty() or ! [path for path in staged if ! (path in paths)].is_empty()
  let expected_tree = git(directory, ["write-tree"])?.trim()
  let committed = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory commit -m $message
  let after = head(directory)?
  if ! committed.status.ok {
    reset(directory, before)
    let detail = if committed.stderr.trim() != "" { committed.stderr.trim() } else { committed.stdout.trim() }
    fail if detail == "" { "git commit failed" } else { detail }
  }

  let parent = run.capture --text --timeout=120s git -C $directory rev-parse "HEAD^"
  let actual_tree = git(directory, ["rev-parse", "HEAD^{tree}"])?.trim()
  if ! parent.status.ok or parent.stdout.trim() != before or actual_tree != expected_tree {
    reset(directory, before)
    fail f"commit hook changed the staged commit for fixer {entry.id}"
  }

  let changed = [
    path
    for path in git(directory, ["diff-tree", "--no-commit-id", "--name-only", "-r", "-z", "HEAD"])?.split("\0")
    if path != ""
  ]
  if changed.is_empty() or ! [path for path in changed if ! (path in paths)].is_empty() {
    reset(directory, before)
    fail f"commit hook changed files outside fixer {entry.id}'s planned changes"
  }

  Ok(after)
}

proc attempt(
  directory: Path,
  repository: rule.Repo,
  entry: rule.Rule,
  before: Str,
  released: model.Handoff?,
) -> Result[Outcome, Error] {
  let findings = rule.check(entry.id, directory, repository, released)?
  return Ok(Outcome(commit: null, message: manual(findings))) unless fixable(findings)
  return Ok(Outcome(commit: null, message: "rule has fixable findings but no fixer")) unless entry.fixer
  return Ok(Outcome(commit: null, message: "disposable worktree was not clean before the fixer")) unless changed_paths(
    directory,
  )?.is_empty()
  var baseline: Map[Str, Int] = {}
  for row in policy_errors(directory, repository, released)? {
    let key = signature(row)
    baseline[key] = (baseline.get(key) ?? 0) + 1
  }

  let plan = rule.plan(entry.id, directory, repository, released)?
  fail "fixer modified files directly instead of returning an explicit file plan" unless changed_paths(directory)?.is_empty()
  return Ok(Outcome(commit: null, message: "fixer returned no changes for a fixable finding")) when plan.is_empty()
  let planned = write_plan(directory, plan, entry.allowed_paths)?
  let changed = changed_paths(directory)?
  if changed.is_empty() {
    return Ok(Outcome(commit: null, message: null)) unless fixable(
      rule.check(entry.id, directory, repository, released)?,
    )
    return Ok(Outcome(commit: null, message: "fixer produced no repository changes and the finding remains"))
  }

  fail "fixer changed paths outside its explicit file plan" unless [path for path in changed if ! (path in planned)].is_empty()
  fail "fixer changed a path outside its declared scope" unless [path for path in changed if ! rule.allowed(
    path,
    entry.allowed_paths,
  )].is_empty()
  let problems = if entry.validator { rule.validate(entry.id, directory, repository, changed)? } else { [] }
  fail problems.join("; ") unless problems.is_empty()
  var introduced = []
  for row in policy_errors(directory, repository, released)? {
    let key = signature(row)
    let left = baseline.get(key) ?? 0
    if left > 0 {
      baseline[key] = left - 1
    } else {
      introduced = [@introduced, row]
    }
  }

  if ! introduced.is_empty() {
    let details = [f"{row.rule}: {row.file ?? "repository"}: {row.message}" for row in introduced].join("; ")
    fail "fixer introduced policy violations: " + details
  }

  fail "fixer postcondition failed; fixable findings remain" when fixable(
    rule.check(entry.id, directory, repository, released)?,
  )
  let commit_id = commit(directory, before, entry, changed)?
  if ! changed_paths(directory)?.is_empty() {
    reset(directory, before)
    fail "commit hook left uncommitted changes in the disposable worktree"
  }

  let after = rule.check(entry.id, directory, repository, released)?
  if fixable(after) {
    reset(directory, before)
    fail "commit hook invalidated the fixer postcondition"
  }

  Ok(Outcome(commit: commit_id, message: manual(after)))
}

## Fix one rule in a disposable worktree and commit the result. On any refusal the worktree is
## reset to its starting commit and the outcome carries the reason.
export proc apply(
  directory: Path,
  repository: rule.Repo,
  id: Str,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[Outcome, Error] {
  let entry = rule.find(id, released)?
  fail f"rule {id} is ignored for {repository.name}" when id in repository.ignored
  let before = head(directory)?
  let result = try { attempt(directory, repository, entry, before, released)? }
  if let Err(problem) = result {
    reset(directory, before)
    return Ok(Outcome(commit: null, message: problem.message))
  }

  result
}
