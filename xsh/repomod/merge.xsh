##! List and merge repomod pull requests with their observed head commits.

use ci_paths
use fleet.github
use fleet.intent
use fleet_policy
use sync

## A selected pull request and its observed head.
export type Pull = {number: Int, url: Str, branch: Str, sha: Str, draft: Bool, archived: Bool}

## One repository's listing and any failure.
export type Listing = {repository: Str, pulls: List[Pull], error: Str?}

## The outcome of one pull request.
export enum State { Merged, WouldMerge, Skipped, Failed }

## One pull request and its result.
export type Outcome = {repository: Str, pull: Pull, state: State, detail: Str?}

## The complete report for selected repositories.
export type Report = {names: List[Str], listings: List[Listing], outcomes: List[Outcome], dry: Bool}

## Rendered output and exit code.
export type Rendered = {stdout: Str, stderr: Str, listing_stderr: Str, code: Int}

pure field(row: intent.Object, name: Str) -> Any { intent.field(row, name) }

## Validate and filter the REST pull request list.
export pure parse_listing(name: Str, value: Any) -> Listing {
  let empty: List[Pull] = []
  let invalid = Listing(repository: name, pulls: empty, error: "GitHub returned an invalid pull request page")
  guard let items = value.require(List[Any]) else { return invalid }
  var pulls: List[Pull] = []
  for raw in items {
    guard let item = raw.require(intent.Object) else { return invalid }
    guard let number = field(item, "number").require(Int) else { return invalid }
    guard let url = field(item, "html_url").require(Str) else { return invalid }
    guard let _ = field(item, "node_id").require(Str) else { return invalid }
    return invalid when ! ("merged_at" in item) or ! ("auto_merge" in item)
    let merged_at = field(item, "merged_at")
    return invalid when merged_at != null and ! (merged_at is Str)
    let auto_merge = field(item, "auto_merge")
    return invalid when auto_merge != null and ! (auto_merge is intent.Object)
    let status = field(item, "state")
    return invalid when "state" in item and ! (status is "open" or status is "closed")
    guard let head = field(item, "head").require(intent.Object) else { return invalid }
    guard let branch = field(head, "ref").require(Str) else { return invalid }
    guard let sha = field(head, "sha").require(Str) else { return invalid }
    let draft_value = field(item, "draft")
    return invalid when "draft" in item and ! (draft_value is Bool)
    let draft = draft_value.require(Bool) ?? false
    return invalid unless "repo" in head
    let source = field(head, "repo")
    var source_name = ""
    var archived = false
    if source != null {
      guard let repo = source.require(intent.Object) else { return invalid }
      guard let full = field(repo, "full_name").require(Str) else { return invalid }
      source_name = full
      if "archived" in repo {
        guard let flag = field(repo, "archived").require(Bool) else { return invalid }
        archived = flag
      }
    }

    continue unless rx"^repomod/fix/[0-9a-f]{32}$".matches(branch) and source_name.lower() == name.lower()
    if number < 1 or ! rx"^[0-9a-fA-F]{40}$".matches(sha) {
      return Listing(repository: name, pulls: empty, error: "GitHub returned an invalid repomod pull request")
    }

    pulls = [@pulls, Pull(number:, url:, branch:, sha: sha.lower(), draft:, archived:)]
  }

  Listing(repository: name, pulls: pulls |> sort-by(pull_number) |> collect(), error: null)
}

pure pull_number(pull: Pull) -> Int { pull.number }

pure name_key(name: Str) -> Str { name.lower() }

## Fetch one repository’s open repomod pull requests, retaining failures for cap checks.
export proc list_one(connection: github.Client, name: Str) [net, time, error] -> Listing {
  let route = f"repos/{name}/pulls?state=open&per_page=100"
  guard let items = github.read_list(connection, route, "pull request") else { |problem|
    return Listing(repository: name, pulls: [], error: problem.message)
  }
  parse_listing(name, items)
}

pure object(value: Any) -> intent.Object { value.require(intent.Object) ?? {} }

pure text(row: intent.Object, name: Str) -> Str { field(row, name).require(Str) ?? "" }

pure rows(document: intent.Object, name: Str) -> Result[List[intent.Object], Error] {
  let found: List[intent.Object] = field(document, name).require()?
  let total: Int = field(document, "total_count").require()?
  fail f"GitHub reported more {name} than one page holds" when total > found.len()
  Ok(found)
}

## Whether a workflow always does work on a pull request into this base. A path filter, a branch
## pattern, a narrowed event type or a condition on every job can leave it out, so such a
## workflow is optional. One that skips only prose, work records and the policy workflow stays
## required, so a pull request that changes nothing else is left for a manual merge.
export pure runs_always(source: Str, base: Str) -> Result[Bool, Error] {
  let document: intent.Object = yaml.decode(source)?.require()?
  let jobs = object(field(document, "jobs"))
  return Ok(false) when [job for job in jobs if "if" not in object(job.value)].is_empty()
  let trigger = field(document, "on")
  return Ok(trigger is "pull_request") when trigger is Str
  if let Ok(events) = trigger.require(List[Any]) { return Ok("pull_request" in events) }
  let events: intent.Object = trigger.require()?
  return Ok(false) unless "pull_request" in events
  let filters = object(field(events, "pull_request"))
  for key in ["paths", "paths-ignore", "branches-ignore"] {
    continue when key == "paths-ignore" and ci_paths.light(filters)
    return Ok(false) when key in filters
  }

  if "branches" in filters {
    return Ok(false) unless base in (field(filters, "branches").require(List[Any]) ?? [])
  }

  if "types" in filters {
    let types = field(filters, "types").require(List[Any]) ?? []
    return Ok("opened" in types and "synchronize" in types)
  }

  Ok(true)
}

## GitHub's answers about one pull request head, and the workflows that must have run on it.
export type Head = {
  pull: intent.Object,
  statuses: intent.Object,
  checks: intent.Object,
  runs: intent.Object,
  expected: List[Str],
}

pure pull_reason(current: intent.Object, sha: Str) -> Str? {
  return "head moved after listing" unless text(object(field(current, "head")), "sha").lower() == sha
  return "pull request is not open" unless text(current, "state") == "open"
  return "GitHub has not computed mergeability; retry" when field(current, "mergeable") == null
  return "conflicts with its base" when field(current, "mergeable") is false
  return "cannot be rebased onto its base" when field(current, "rebaseable") is false
  return "branch rules block the merge" when text(current, "mergeable_state") == "blocked"
  null
}

## Why this exact head must not merge, or null when it may. Every check must have completed
## without failing and at least one must have passed. A skipped check counts as optional unless
## it is the whole outcome of an expected workflow.
export pure gate_reason(head: Head, sha: Str, policy_required = false) -> Result[Str?, Error] {
  let blocked = pull_reason(head.pull, sha)
  return Ok(blocked) when blocked != null

  let state = github.rollup(head.statuses, head.checks)?
  return Ok("head checks failed") when state == "FAILURE"
  return Ok("head checks are not complete") when state == "PENDING"

  var latest: Map[Str, intent.Object] = {}
  for item in rows(head.runs, "workflow_runs")? {
    let path = text(item, "path").split("@")[0]
    let number: Int = field(item, "run_number").require()?
    let seen: Int = if path in latest { field(latest.get(path)?, "run_number").require()? } else { 0 }
    if number > seen { latest = latest.set(path, item) }
  }

  for {key: path, value: item} in latest {
    return Ok(f"{path} has not completed") unless text(item, "status") == "completed"
    let conclusion = text(item, "conclusion")
    let optional = conclusion in ["skipped", "neutral"] and path not in head.expected
    return Ok(f"{path} concluded {conclusion}") unless conclusion == "success" or optional
  }

  for path in head.expected {
    return Ok(f"{path} has not run on this head") unless path in latest
  }

  if policy_required {
    guard let run_row = latest.get(fleet_policy.path) else { return Ok("missing the required fleet-policy workflow") }
    let suite: Int = field(run_row, "check_suite_id").require()?
    let path = text(run_row, "path")
    if suite <= 0 or text(run_row, "event") != "pull_request" or text(run_row, "head_sha") != sha or
      (path != fleet_policy.path and ! path.starts_with(f"{fleet_policy.path}@refs/")) or text(run_row, "conclusion") != "success" {
      return Ok("fleet-policy workflow did not pass on this pull request head")
    }
    let jobs = [item for item in rows(head.checks, "check_runs")? if text(item, "name") == "fleet-policy"]
    if jobs.len() != 1 or text(jobs[0], "head_sha") != sha or text(jobs[0], "conclusion") != "success" or
      field(object(field(jobs[0], "app")), "id") != 15368 or field(object(field(jobs[0], "check_suite")), "id") != suite {
      return Ok("fleet-policy check does not uniquely match the required workflow suite")
    }
  }
  return Ok("head has no CI checks") when state == null
  let passed = [item for item in rows(head.checks, "check_runs")? if field(item, "conclusion") is "success"]
  let status_count: Int = field(head.statuses, "total_count").require()?
  return Ok("every head check was skipped") when passed.is_empty() and status_count == 0
  Ok(null)
}

proc expected_workflows(connection: github.Client, repository: Str, sha: Str, base: Str) -> Result[List[Str], Error] {
  let replies = github.fetch(
    connection,
    [f"repos/{repository}/contents/.github/workflows?ref={sha}", f"repos/{repository}/actions/workflows?per_page=100"],
  )?
  return Ok([]) when replies[0].status == 404
  for reply in replies {
    fail reply.problem when reply.problem != null
  }

  let entries: List[intent.Object] = replies[0].value.require()?
  let known = rows(replies[1].value.require()?, "workflows")?
  let disabled = [text(item, "path") for item in known if text(item, "state").starts_with("disabled")]
  let paths = [
    text(entry, "path")
    for entry in entries
    if rx"\.ya?ml$".matches(text(entry, "path")) and text(entry, "path") not in disabled
  ]
  let files = github.fetch(connection, [f"repos/{repository}/contents/{path}?ref={sha}" for path in paths])?
  let expected = collect {
    for index, path in paths {
      let reply = files[index]
      fail reply.problem when reply.problem != null
      let source = text(object(reply.value), "content").replace("\n", with: "").base64_decode()?.utf8()?
      yield path when runs_always(source, base)
    }
  }

  Ok(expected)
}

# GitHub computes mergeability after the first read asks for it.
proc read_pull(connection: github.Client, route: Str) -> Result[intent.Object, Error] {
  var current: intent.Object = {}
  for attempt in range(4) {
    if attempt > 0 { time.sleep(1s) }
    let reply = github.fetch(connection, [route])?[0]
    fail reply.problem when reply.problem != null
    current = reply.value.require()?
    break when field(current, "mergeable") != null
  }

  Ok(current)
}

proc ineligible(connection: github.Client, repository: Str, pull: Pull) -> Result[Str?, Error] {
  let current = read_pull(connection, f"repos/{repository}/pulls/{pull.number}")?
  let replies = github.fetch(
    connection,
    [
      f"repos/{repository}/commits/{pull.sha}/status",
      f"repos/{repository}/commits/{pull.sha}/check-runs?per_page=100",
      f"repos/{repository}/actions/runs?head_sha={pull.sha}&event=pull_request&per_page=100",
    ],
  )?
  for reply in replies {
    fail reply.problem when reply.problem != null
  }

  let base = text(object(field(current, "base")), "ref")
  let head = Head(
    pull: current,
    statuses: replies[0].value.require()?,
    checks: replies[1].value.require()?,
    runs: replies[2].value.require()?,
    expected: expected_workflows(connection, repository, pull.sha, base)?,
  )
  let repository_data = object(field(object(field(current, "base")), "repo"))
  let private = field(repository_data, "private") is true
  gate_reason(head, pull.sha, policy_required: fleet_policy.eligible(repository, private)?)
}

## The commit GitHub recorded when it merged this exact head, or null when it did not merge it.
export pure merged_commit(current: intent.Object, sha: Str) -> Str? {
  let commit = text(current, "merge_commit_sha")
  let landed = field(current, "merged") is true and text(object(field(current, "head")), "sha").lower() == sha
  if landed and rx"^[0-9a-fA-F]{40}$".matches(commit) { commit } else { null }
}

# A lost or unusable merge response does not say whether GitHub merged the pull request. Ask for its state
# instead of reporting a failure that a later run could not find again.
proc reconcile(connection: github.Client, repository: Str, pull: Pull, problem: Str) -> Outcome {
  let observed = github.fetch(connection, [f"repos/{repository}/pulls/{pull.number}"])
  guard let replies = observed else { |unread|
    return Outcome(repository:, pull:, state: .Failed, detail: f"{problem}; merge result unknown: {unread.message}")
  }
  let reply = replies[0]
  if reply.problem != null {
    return Outcome(repository:, pull:, state: .Failed, detail: f"{problem}; merge result unknown: {reply.problem}")
  }
  let commit = merged_commit(object(reply.value), pull.sha)
  return Outcome(repository:, pull:, state: .Merged, detail: commit) when commit != null
  Outcome(repository:, pull:, state: .Failed, detail: problem)
}

proc submit(connection: github.Client, repository: Str, pull: Pull) -> Outcome {
  let route = f"repos/{repository}/pulls/{pull.number}/merge"
  let body: intent.Object = {merge_method: "rebase", sha: pull.sha}
  let reply = github.write_bounded(connection, [github.Write(path: route, body:)], 1)
  var state: State = .Failed
  var detail = null
  match reply {
    Err(problem) => detail = problem.message
    Ok(responses) => {
      let response = responses[0]
      let returned = object(response.value)
      let sha = text(returned, "sha")
      if response.error != null {
        detail = response.error
      } else if ! (field(returned, "merged") is Bool) {
        detail = "GitHub returned an invalid pull request merge"
      } else if field(returned, "merged") is false {
        detail = "GitHub did not confirm the merge"
      } else if rx"^[0-9a-fA-F]{40}$".matches(sha) {
        state = .Merged
        detail = sha
      } else {
        detail = "GitHub merged the pull request without a commit SHA"
      }
    }
  }

  return Outcome(repository:, pull:, state:, detail:) when state == .Merged
  reconcile(connection, repository, pull, detail ?? "GitHub did not confirm the merge")
}

proc merge_one(connection: github.Client, listing: Listing, dry: Bool) -> List[Outcome] {
  let repository = listing.repository
  collect {
    for pull in listing.pulls {
      var reason: Str? = "pull request is a draft"
      if ! pull.draft {
        match ineligible(connection, repository, pull) {
          Ok(found) => reason = found
          Err(problem) => reason = "could not verify the head: " + problem.message
        }
      }

      yield if reason != null {
        Outcome(repository:, pull:, state: .Skipped, detail: reason)
      } else if dry {
        Outcome(repository:, pull:, state: .WouldMerge, detail: null)
      } else {
        submit(connection, repository, pull)
      }
    }
  }
}

pure plural(count: Int, one: Str, many: Str) -> Str {
  let word = if count == 1 { one } else { many }
  f"{count} {word}"
}

## Render deterministic findings, summary, and failure status.
export pure render(report: Report) -> Rendered {
  var out = ""
  var err = ""
  var listing_stderr = ""
  let failures = [entry for entry in report.listings if entry.error != null]
  let pending = [entry for entry in report.listings if entry.error == null and ! entry.pulls.is_empty()]
  var total = 0
  for entry in pending { total = total + entry.pulls.len() }
  for entry in failures {
    let message = entry.error ?? ""
    listing_stderr = listing_stderr + f"{entry.repository}: failed: {message}\n"
  }

  var merged = 0
  var would = 0
  var skipped = 0
  var failed = 0
  for name in (report.names |> sort-by(name_key) |> collect()) {
    for outcome in report.outcomes {
      continue unless outcome.repository == name
      let pull = outcome.pull
      if outcome.state == .Merged {
        merged = merged + 1
        let sha = outcome.detail ?? ""
        out = out + f"{name}: #{pull.number} merged {sha[..12]} {pull.url}\n"
      } else if outcome.state == .WouldMerge {
        would = would + 1
        out = out + f"{name}: #{pull.number} would merge {pull.branch} {pull.url}\n"
      } else {
        let label = if outcome.state == .Skipped { "skipped" } else { "failed" }
        if outcome.state == .Skipped { skipped = skipped + 1 } else { failed = failed + 1 }
        let message = outcome.detail ?? ""
        err = err + f"{name}: #{pull.number} {label}: {message} {pull.url}\n"
      }
    }
  }

  let scanned = report.names.len() - failures.len()
  var summary = if total == 0 {
    "summary: no repomod pull requests in " + plural(scanned, "repository", "repositories")
  } else {
    let action = if report.dry { "would merge" } else { "merged" }
    let completed = if report.dry { would } else { merged }
    "summary: " + plural(total, "repomod pull request", "repomod pull requests") + " in " + plural(
      pending.len(),
      "repository",
      "repositories",
    ) + f"; {action} {completed}; skipped {skipped}; failed {failed}"
  }
  if ! failures.is_empty() { summary = summary + "; " + plural(failures.len(), "listing failed", "listings failed") }
  out = out + summary + "\n"
  Rendered(stdout: out, stderr: err, listing_stderr:, code: if failures.is_empty() and failed == 0 { 0 } else { 1 })
}

## List and merge selected repositories, reporting progress and results.
export proc run_merge(
  names: List[Str],
  dry: Bool,
  workers: Int,
) [net, process, env, time, error, io] -> Result[Int, Error] {
  fail "--workers must be at least one" when workers < 1
  let connection = github.client()
  let count = plural(names.len(), "repository", "repositories")
  io.write_stderr(f"Listing repomod pull requests in {count}...\n")
  let list_jobs = if workers < 24 { workers } else { 24 }
  let terminal = unix.isatty(fd: 2)
  let results = names |> par-map(jobs: list_jobs) { |name| list_one(connection, name) }
  var listings: List[Listing] = []
  for listing in results {
    listings = [@listings, listing]
    sync.progress("Listing repomod pull requests", listings.len(), names.len(), "", terminal)
  }

  var total = 0
  for listing in listings { total = total + listing.pulls.len() }
  let early = render(Report(names:, listings:, outcomes: [], dry:))
  io.write_stderr(early.listing_stderr)
  let found = plural(total, "repomod pull request", "repomod pull requests")
  io.write_stderr(f"Found {found} across {count}.\n")
  let pending = [listing for listing in listings if listing.error == null and ! listing.pulls.is_empty()]
  let jobs = if workers < 16 { workers } else { 16 }
  let grouped = pending |> par-map(jobs:) { |listing| merge_one(connection, listing, dry) } |> collect()
  var outcomes: List[Outcome] = []
  for group in grouped { outcomes = outcomes + group }
  let rendered = render(Report(names:, listings:, outcomes:, dry:))
  io.write_stderr(rendered.stderr)
  io.write_stdout(rendered.stdout)
  Ok(rendered.code)
}
