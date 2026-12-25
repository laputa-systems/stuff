##! Enforce the fleet-wide pull request limit before any fix branch is pushed.

use casefold
use fix_pr
use fix_push
use fix_repository
use fleet.checkout
use fleet.github
use fleet.intent
use merge
use sync

## Validated branch identity captured before publication.
export type Branch = {
  repository: Str,
  name: Str,
  default_branch: Str,
  base: Str,
  head: Str,
  canonical_head: Str,
  canonical_branch: Str,
  replaces: Str?,
}

## Only a settled fix branch with a recheckable checkout identity can be published.
export pure candidate(outcome: fix_repository.Outcome, default_branch: Str) -> Branch? {
  return null when outcome.recovery_worktree != null or ! [
    failure
    for failure in outcome.failures
    if failure.rule in ["publish", "rebuild"]
  ].is_empty()
  guard let name = outcome.branch else { return null }
  guard let base = outcome.base_head else { return null }
  guard let head = outcome.branch_head else { return null }
  return null when base == head
  guard let canonical_head = outcome.canonical_head else { return null }
  guard let canonical_branch = outcome.canonical_branch else { return null }
  Branch(
    repository: outcome.repository,
    name:,
    default_branch:,
    base:,
    head:,
    canonical_head:,
    canonical_branch:,
    replaces: outcome.replaced_head,
  )
}

## One repository's final publication status.
export type ResultRow = {repository: Str, state: Str, message: Str?}

pure branch_key(item: Branch) -> Str { casefold.fold(item.repository) }

pure result_key(item: ResultRow) -> Str { casefold.fold(item.repository) }

pure row(branch: Branch, state: Str, message: Str?) -> ResultRow {
  ResultRow(repository: branch.repository, state:, message:)
}

## Return a reason for every held repository, including all repositories if any listing failed.
export pure held(branches: List[Branch], listings: List[merge.Listing], cap: Int) -> Result[Map[Str, Str], Error] {
  fail "the pull request cap must be between 1 and 8" unless cap >= 1 and cap <= 8
  var open: Set[Str] = set.empty()
  let errors = collect {
    for listing in listings {
      if let problem = listing.error { yield f"{listing.repository}: {problem}" }
      for pull in listing.pulls {
        if ! pull.archived { open = open.add(f"{listing.repository}:{pull.branch}") }
      }
    }
  }
  var count = open.len()
  var published = 0
  var result: Map[Str, Str] = {}
  let failures = errors |> sort |> collect()
  for item in (branches |> sort-by(branch_key) |> collect()) {
    let cost = if f"{item.repository}:{item.name}" in open { 0 } else { 1 }
    if ! failures.is_empty() {
      result = result.set(
        item.repository,
        f"held: cannot count open repomod fix pull requests ({failures[0]}); rerun repomod fix",
      )
    } else if published < cap and count + cost <= cap {
      published += 1
      count += cost
    } else {
      result = result.set(
        item.repository,
        f"held at the pull request cap: {open.len()} repomod fix pull requests were open and a run may leave at most {cap}; {item.name} stays local, and the next repomod fix publishes it once open fix pull requests merge or close",
      )
    }
  }

  Ok(result)
}

proc push(data: intent.Object, item: Branch) -> Result[fix_push.Outcome, Error] {
  let lock = fs.lock(sync.lock_path(data, item.repository)?)?
  defer { fs.unlock(lock) }
  let directory = checkout.location(data, item.repository)?
  fix_push.push_fix_branch(
    item.repository,
    directory,
    item.name,
    item.default_branch,
    item.base,
    item.head,
    item.canonical_head,
    item.canonical_branch,
    replaces: item.replaces,
  )
}

proc publish_one(data: intent.Object, item: Branch, connection: github.Client, auto_merge: Bool) -> ResultRow {
  guard let result = push(data, item) else { |problem| return row(item, "failed", problem.message) }
  return row(item, result.state, result.message) unless result.state == "pushed"
  guard let pr = fix_pr.ensure_fix_pull_request(item.repository, item.name, item.default_branch, auto_merge, connection) else { |problem|
    return row(item, "pr-failed", problem.message)
  }
  let choice = pr.auto_merge
  let reason = choice.reason ?? ""
  match choice.state {
    "enabled" => row(item, "pushed", f"{pr.url}; auto-merge enabled")
    "skipped" => row(item, "pushed", f"{pr.url}; auto-merge skipped: {reason}")
    "held" => {
      let note = if choice.disabled_existing { "; disabled the existing request" } else { "" }
      row(item, "pushed", f"{pr.url}; auto-merge held{note}")
    }
    else => row(item, "pr-automerge-failed", f"{pr.url}; auto-merge failed: {reason}")
  }
}

## Count the entire active fleet before publishing a bounded batch.
export proc publish(
  data: intent.Object,
  names: List[Str],
  branches: List[Branch],
  cap: Int,
  connection: github.Client,
  auto_merge: Bool,
) [fs, net, process, env, time, error] -> Result[List[ResultRow], Error] {
  return Ok([]) when branches.is_empty()
  let listings = names |> par-map(jobs: 8) { |name| merge.list_one(connection, name) } |> collect()
  let blocked = held(branches, listings, cap)?
  let pending = [item for item in branches if item.repository not in blocked]
  let results = pending |> par-map(jobs: 4) { |item| publish_one(data, item, connection, auto_merge) } |> collect()
  let deferred = [row(item, "held", blocked.get(item.repository)?) for item in branches if item.repository in blocked]
  Ok(results + deferred |> sort-by(result_key) |> collect())
}
