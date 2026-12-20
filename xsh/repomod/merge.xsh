##! List and merge repomod pull requests with their observed head commits.

use fleet.github
use fleet.intent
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
  guard let rows = github.read_list(connection, route, "pull request") else { |problem|
    return Listing(repository: name, pulls: [], error: problem.message)
  }
  parse_listing(name, rows)
}

## Only merge a head whose checks have completed and passed on that exact SHA.
## A pending, failed, or absent rollup leaves the pull request open; the
## caller merges private repositories on recorded local gates instead.
export pure gate_reason(rollup: Str?) -> Str? {
  if rollup == "SUCCESS" {
    null
  } else if rollup == "PENDING" {
    "head checks are not complete"
  } else if rollup == "FAILURE" {
    "head checks failed"
  } else if rollup == null {
    "head has no CI checks"
  } else {
    "head checks are not green"
  }
}

proc merge_one(connection: github.Client, listing: Listing, dry: Bool) [net, time, error] -> List[Outcome] {
  var outcomes: List[Outcome] = []
  for pull in listing.pulls {
    var state: State = .Skipped
    var detail: Str? = "pull request is a draft"
    if ! pull.draft {
      if dry {
        state = .WouldMerge
        detail = null
      } else {
        let gate = github.rest_rollup(connection, listing.repository, pull.sha)
        if let Err(problem) = gate {
          detail = "could not read head checks: " + problem.message
        } else if let Ok(rollup) = gate {
          if let reason = gate_reason(rollup) {
            detail = reason
          } else {
            let route = f"repos/{listing.repository}/pulls/{pull.number}/merge"
            let body: intent.Object = {merge_method: "rebase", sha: pull.sha}
            let reply = github.write_bounded(connection, [github.Write(path: route, body:)], 1)
            state = .Failed
            if let Ok(responses) = reply {
              let response = responses[0]
              if response.error != null {
                detail = response.error
              } else {
                let returned = response.value.require(intent.Object) ?? {}
                if ! (field(returned, "merged") is Bool) {
                  detail = "GitHub returned an invalid pull request merge"
                } else if field(returned, "merged") is false {
                  detail = "GitHub did not confirm the merge"
                } else {
                  let sha = field(returned, "sha").require(Str) ?? ""
                  if rx"^[0-9a-fA-F]{40}$".matches(sha) {
                    state = .Merged
                    detail = sha
                  } else {
                    detail = "GitHub merged the pull request without a commit SHA"
                  }
                }
              }
            } else if let Err(problem) = reply {
              detail = problem.message
            }
          }
        }
      }
    }

    outcomes = [@outcomes, Outcome(repository: listing.repository, pull:, state:, detail:)]
  }

  outcomes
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
