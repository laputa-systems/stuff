##! CI, release and upstream observations, live or from the caches repomod's Python engine shares.

use cache
use claims
use github
use intent

const fork_workflow_names = ["ci", "lint", "test", "android", "prerelease", "release"]
const ci_states = ["passed", "failed", "pending", "cancelled", "skipped", "neutral", "none", "unknown", "stale"]

## Check states that count as a failure.
export const failing_checks = ["failure", "failed", "error", "timed_out", "action_required", "startup_failure"]

const passing_checks = ["success", "passed", "neutral", "skipped"]
const waiting_runs = ["queued", "requested", "waiting", "pending", "in_progress"]
const running_checks = ["queued", "requested", "waiting", "pending", "expected", "in_progress"]
const release_states = ["up-to-date", "behind", "diverged", "no-releases", "unknown"]
const upstream_states = ["identical", "ahead", "behind", "diverged", "unknown"]
const workflow_source = "actions-runs-v4"
const fork_check_source = "fork-workflows-v2"
const ci_ttl = 300
const comparison_ttl = 3600
# Reaches back to the last run of a weekly workflow.
const schedule_window = 691200
const nanoseconds = 1000000000
const no_head = "current remote default branch or HEAD is unavailable"
const no_release_cache = "no cached release result"
const unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-~"
const hex_digits = "0123456789ABCDEF"

## A release this many commits behind its default branch has fallen behind.
export const release_stale_commits = 10

## A workflow's latest run on the observed branch.
export type Workflow = {name: Str, state: Str, url: Str?, path: Str?}

## CI for one repository's default branch, with the checks behind its state.
export type Ci = {
  default_branch: Str?,
  sha: Str?,
  state: Str,
  checks: List[github.Check],
  cached: Bool,
  age: Int?,
  error: Str?,
  workflows: List[Workflow]?,
}

## Observations per repository. A repository without a comparable parent has no upstream entry.
export type Observed = {
  ci: Map[Str, Ci],
  releases: Map[Str, intent.Object],
  upstream: Map[Str, intent.Object],
}

pure string_field(value: Any) -> Str? {
  if let Ok(found) = value.require(Str) { found } else { null }
}

pure number(value: Any) -> Int? {
  if let Ok(found) = value.require(Int) { found } else { null }
}

pure commit_sha(value: Str?) -> Bool {
  let valid = rx"^[0-9a-fA-F]{40}$"
  value != null and valid.matches(value)
}

pure fork_workflow(location: Str) -> Bool {
  let file = location.split("@")[0].split("/")[-1]
  let parts = file.split(".")
  let stem = if parts.len() > 1 and parts[0] != "" { parts[..parts.len() - 1].join(".") } else { file }
  stem.lower() in fork_workflow_names
}

pure fork_check(check: github.Check) -> Bool {
  let workflow = check.workflow_name
  return workflow.lower() in fork_workflow_names when workflow != null
  let source = check.source
  return true when source == null
  source.lower() != "github actions"
}

pure fork_filtered(result: Ci) -> Ci {
  let workflows = result.workflows
  return result when workflows == null
  {
    ...result,
    checks: [check for check in result.checks if fork_check(check)],
    workflows: [item for item in workflows if fork_workflow(item.path ?? item.name)],
  }
}

pure severity(state: Str) -> Int {
  if state in failing_checks {
    5
  } else if state in running_checks {
    4
  } else if state == "cancelled" {
    3
  } else {
    0
  }
}

pure attempt_key(check: github.Check) -> Str {
  check.run ?? check.suite ?? ""
}

## Aggregate the current checks of a commit, ignoring superseded attempts and statuses.
export pure check_state(checks: List[github.Check], complete: Bool) -> Str {
  return "unknown" unless complete
  var attempts: Map[Str, Int] = {}
  for check in checks {
    let attempt = check.attempt
    if check.suite != null and attempt != null {
      let key = attempt_key(check)
      if attempt > (attempts.get(key) ?? 0) {
        attempts = attempts.set(key, attempt)
      }
    }
  }

  var statuses: Map[Str, github.Check] = {}
  var independent: List[github.Check] = []
  for check in checks {
    let source = check.source ?? ""
    if source.starts_with("status:") {
      let updated = check.updated_at
      if updated == null {
        independent = [@independent, check]
        continue
      }

      let key = check.name.lower() + "\n" + source.lower()
      var replace = ! (key in statuses)
      if ! replace {
        let previous = statuses.get(key) ?? check
        let before = previous.updated_at
        replace = before == null or updated > before
          or (updated == before and severity(check.state.lower()) > severity(previous.state.lower()))
      }

      if replace {
        statuses = statuses.set(key, check)
      }

      continue
    }

    let attempt = check.attempt
    if check.suite != null and attempt != null and attempt < (attempts.get(attempt_key(check)) ?? 0) {
      continue
    }

    independent = [@independent, check]
  }

  let current = [item.value for item in statuses] + independent
  return "none" when current.is_empty()
  let states = [check.state.lower() for check in current]
  return "failed" when ! [state for state in states if state in failing_checks].is_empty()
  return "pending" when ! [state for state in states if state in running_checks].is_empty()
  return "cancelled" when "cancelled" in states
  if [state for state in states if ! (state in ["skipped", "neutral"])].is_empty() {
    return "neutral" when [state for state in states if state != "neutral"].is_empty()
    return "skipped"
  }

  return "passed" when [state for state in states if ! (state in passing_checks)].is_empty()
  return "stale" when "stale" in states
  "unknown"
}

## The label status shows for a CI result: its state, and for a cached one its age and commit.
export pure ci_label(result: Ci) -> Str {
  return result.state unless result.cached
  let age = result.age
  let shown = if age == null { "?" } else { f"{age}s" }
  let sha = result.sha ?? "unknown"
  let short = if sha.count_chars() > 12 { sha[..12] } else { sha }
  f"{result.state} cached {shown} sha {short}"
}

pure cached_check(item: intent.Object) -> github.Check? {
  let name = string_field(intent.field(item, "name"))
  let state = string_field(intent.field(item, "state"))
  return null when name == null or state == null
  github.Check(
    name:,
    state:,
    url: string_field(intent.field(item, "url")),
    source: string_field(intent.field(item, "source")),
    updated_at: string_field(intent.field(item, "updated_at")),
    suite: null,
    run: null,
    attempt: null,
    workflow_name: string_field(intent.field(item, "workflow_name")),
  )
}

pure cached_workflow(item: intent.Object) -> Workflow? {
  let name = string_field(intent.field(item, "name"))
  let state = string_field(intent.field(item, "state"))
  let url = intent.field(item, "url")
  return null when name == null or state == null or ! (state in ci_states) or ! (url == null or url is Str)
  Workflow(name:, state:, url: string_field(url), path: string_field(intent.field(item, "path")))
}

pure from_cache(entry: intent.Object, now: Int, stale: Bool, error: Str?) -> Ci {
  var checks: List[github.Check] = []
  for item in intent.field(entry, "checks").require(List[Any]) ?? [] {
    let found = cached_check(item.require(intent.Object) ?? {})
    if found != null {
      checks = [@checks, found]
    }
  }

  var workflows: List[Workflow]? = null
  if intent.field(entry, "workflow_source") is "actions-runs-v4" {
    if let Ok(items) = intent.field(entry, "workflows").require(List[Any]) {
      var found_workflows: List[Workflow] = []
      for item in items {
        let found = cached_workflow(item.require(intent.Object) ?? {})
        if found != null {
          found_workflows = [@found_workflows, found]
        }
      }

      workflows = found_workflows
    }
  }

  let reported = if stale { "stale" } else { string_field(intent.field(entry, "state")) ?? "unknown" }
  let state = if reported in ci_states { reported } else { "unknown" }
  Ci(
    default_branch: string_field(intent.field(entry, "default_branch")),
    sha: string_field(intent.field(entry, "sha")),
    state:,
    checks:,
    cached: true,
    age: cache.age(entry, now),
    error:,
    workflows:,
  )
}

pure unknown_ci(default_branch: Str?, sha: Str?, error: Str?, workflows: List[Workflow]?) -> Ci {
  let none: List[github.Check] = []
  Ci(default_branch:, sha:, state: "unknown", checks: none, cached: false, age: null, error:, workflows:)
}

pure usable_entry(cached: cache.Cached, name: Str, fork: Bool) -> intent.Object {
  let entry = cache.latest(cached, name)
  if fork and ! (intent.field(entry, "fork_check_source") is "fork-workflows-v2") { {} } else { entry }
}

## The CI status shows without contacting GitHub.
export pure offline_ci(cached: cache.Cached, name: Str, fork: Bool, refresh: Bool, now: Int) -> Ci {
  let empty: intent.Object = {}
  let entry = if refresh { empty } else { usable_entry(cached, name, fork) }
  let result = if entry.is_empty() {
    unknown_ci(null, null, cached.problem ?? "no cached CI result", null)
  } else {
    from_cache(entry, now, false, null)
  }

  if fork { fork_filtered(result) } else { result }
}

## Cached CI marked stale, for a repository whose current head was not checked.
export pure stale_ci(cached: cache.Cached, name: Str, fork: Bool, error: Str, now: Int) -> Ci {
  let entry = usable_entry(cached, name, fork)
  let result = if entry.is_empty() {
    unknown_ci(null, null, error, null)
  } else {
    from_cache(entry, now, true, error)
  }

  if fork { fork_filtered(result) } else { result }
}

pure release_record(
  tag: Str?,
  release_sha: Str?,
  url: Str?,
  published_at: Str?,
  head_sha: Str?,
  commits_since: Any,
  state: Str,
  cached: Bool,
  age_seconds: Any,
  error: Str?,
  prerelease: Bool,
) -> intent.Object {
  let row: intent.Object = {
    tag,
    release_sha,
    url,
    published_at,
    head_sha,
    commits_since,
    state,
    cached,
    age_seconds,
    error,
    prerelease,
  }

  row
}

pure unknown_release(head_sha: Str?, error: Str) -> intent.Object {
  release_record(null, null, null, null, head_sha, null, "unknown", false, null, error, false)
}

pure cached_release(entry: intent.Object, now: Int) -> intent.Object? {
  let state = string_field(intent.field(entry, "state")) ?? ""
  let commits = intent.field(entry, "commits_since")
  return null unless state in release_states
  return null when cache.epoch_ns(intent.field(entry, "fetched_at")) < 0
  return null unless commits == null or commits is Int
  release_record(
    string_field(intent.field(entry, "tag")),
    string_field(intent.field(entry, "release_sha")),
    string_field(intent.field(entry, "url")),
    string_field(intent.field(entry, "published_at")),
    string_field(intent.field(entry, "head_sha")),
    commits,
    state,
    true,
    cache.age(entry, now),
    string_field(intent.field(entry, "error")),
    intent.field(entry, "prerelease") is true,
  )
}

## The release status shows without contacting GitHub.
export pure offline_release(cached: cache.Cached, name: Str, now: Int) -> intent.Object {
  cached_release(cache.latest(cached, name), now) ?? unknown_release(null, no_release_cache)
}

## The cached release with the reason it could not be refreshed, or an unknown one.
export pure stale_release(cached: cache.Cached, name: Str, head_sha: Str?, error: Str, now: Int) -> intent.Object {
  let found = cached_release(cache.latest(cached, name), now)
  return unknown_release(head_sha, error) when found == null
  found.set("error", error)
}

pure upstream_record(
  parent: Str,
  parent_branch: Str?,
  parent_sha: Str?,
  behind_by: Any,
  ahead_by: Any,
  state: Str,
  cached: Bool,
  age_seconds: Any,
  error: Str?,
) -> intent.Object {
  let row: intent.Object = {parent, parent_branch, parent_sha, behind_by, ahead_by, state, cached, age_seconds, error}
  row
}

pure cached_upstream(entry: intent.Object, now: Int) -> intent.Object? {
  let parent = string_field(intent.field(entry, "parent")) ?? ""
  let state = string_field(intent.field(entry, "state")) ?? ""
  let behind = number(intent.field(entry, "behind_by"))
  let ahead = number(intent.field(entry, "ahead_by"))
  return null when parent == "" or behind == null or ahead == null or ! (state in upstream_states)
  return null when cache.epoch_ns(intent.field(entry, "fetched_at")) < 0
  upstream_record(
    parent,
    string_field(intent.field(entry, "parent_branch")),
    string_field(intent.field(entry, "parent_sha")),
    behind,
    ahead,
    state,
    true,
    cache.age(entry, now),
    null,
  )
}

## The upstream comparison status shows without contacting GitHub, or null when none is cached.
export pure offline_upstream(cached: cache.Cached, name: Str, now: Int) -> intent.Object? {
  cached_upstream(cache.latest(cached, name), now)
}

## Observations from the caches alone.
export proc offline(
  names: List[Str],
  forks: Set[Str],
  refresh: Bool,
  now: Int,
) [fs, env, error] -> Result[Observed, Error] {
  let forge = github.api_base()
  let ci_cache = cache.read(cache.forge_file(forge, "ci.json"))
  let release_cache = cache.read(cache.forge_file(forge, "releases-v2.json"))
  let upstream_cache = cache.read(cache.forge_file(forge, "upstream.json"))
  var ci: Map[Str, Ci] = {}
  var releases: Map[Str, intent.Object] = {}
  var upstream: Map[Str, intent.Object] = {}
  for name in names {
    ci = ci.set(name, offline_ci(ci_cache, name, name in forks, refresh, now))
    releases = releases.set(name, offline_release(release_cache, name, now))
    let parent = offline_upstream(upstream_cache, name, now)
    if parent != null {
      upstream = upstream.set(name, parent)
    }
  }

  Ok({ci, releases, upstream})
}

type Head = {branch: Str?, sha: Str?, error: Str?}

pure head(remotes: intent.Object, name: Str) -> Result[Head] {
  let remote = intent.object_at(remotes, name)?
  let branch = string_field(intent.field(remote, "default_branch"))
  let sha = string_field(intent.field(remote, "sha"))
  let reported = string_field(intent.field(remote, "error"))
  let usable = reported == null and branch != null and commit_sha(sha)
  Ok({branch, sha, error: if usable { null } else { reported ?? no_head }})
}

pure workflow_state(status: Str?, conclusion: Str?) -> Str {
  if status != null and status.lower() != "completed" {
    return if status.lower() in waiting_runs { "pending" } else { "unknown" }
  }

  let outcome = (conclusion ?? "").lower()
  if outcome == "success" {
    "passed"
  } else if outcome in ["failure", "timed_out", "action_required", "startup_failure"] {
    "failed"
  } else if outcome in ["cancelled", "skipped", "neutral", "stale"] {
    outcome
  } else {
    "unknown"
  }
}

type Latest = {
  workflow: Str,
  run_number: Int,
  run_attempt: Int,
  created_at: Str,
  id: Str,
  result: Workflow,
}

pure newer(candidate: Latest, previous: Latest) -> Bool {
  return candidate.run_number > previous.run_number when candidate.run_number != previous.run_number
  return candidate.run_attempt > previous.run_attempt when candidate.run_attempt != previous.run_attempt
  return candidate.created_at > previous.created_at when candidate.created_at != previous.created_at
  candidate.id > previous.id
}

pure workflow_name(item: Workflow) -> Str {
  item.name.lower()
}

type Workflows = {items: List[Workflow]?, error: Str?}

pure workflow_runs(answer: github.Response) -> List[intent.Object]? {
  let document = answer.value.require(intent.Object) ?? {}
  if let Ok(runs) = intent.field(document, "workflow_runs").require(List[intent.Object]) { runs } else { null }
}

# Whether a repository has runs since `start` that its newest page does not show.
pure partial_runs(answer: github.Response, start: Str) -> Bool {
  let runs = workflow_runs(answer) ?? []
  return false when runs.is_empty()
  let document = answer.value.require(intent.Object) ?? {}
  let total = number(intent.field(document, "total_count")) ?? runs.len()
  let oldest = string_field(intent.field(runs[-1], "created_at")) ?? ""
  total > runs.len() and oldest > start
}

pure latest_workflows(
  name: Str,
  answer: github.Response,
  scheduled: github.Response?,
  branch: Str?,
  fork: Bool,
) -> Workflows {
  return {items: null, error: answer.error} when answer.error != null
  let invalid = Workflows(items: null, error: f"GitHub returned an invalid workflow runs for {name}")
  guard let newest = workflow_runs(answer) else { return invalid }
  var runs = newest
  var error = null
  if let older = scheduled {
    error = older.error
    if let found = workflow_runs(older) {
      runs = runs + found
    } else if error == null {
      return invalid
    }
  }

  var latest: List[Latest] = []
  var positions: Map[Str, Int] = {}
  for entry in runs {
    continue when branch != null and string_field(intent.field(entry, "head_branch")) != branch

    let title = string_field(intent.field(entry, "name")) ?? ""
    continue when title == ""

    let location = string_field(intent.field(entry, "path"))
    continue when fork and ! fork_workflow(location ?? title)

    let workflow = number(intent.field(entry, "workflow_id"))
    let run_number = number(intent.field(entry, "run_number"))
    let run_attempt = number(intent.field(entry, "run_attempt"))
    let created_at = string_field(intent.field(entry, "created_at"))
    let id = number(intent.field(entry, "id"))
    let url = string_field(intent.field(entry, "html_url"))
    return invalid when workflow == null or run_number == null or run_attempt == null
    return invalid when created_at == null or id == null
    let status = string_field(intent.field(entry, "status"))
    let state = workflow_state(status, string_field(intent.field(entry, "conclusion")))
    let found = Latest(
      workflow: f"{workflow}",
      run_number:,
      run_attempt:,
      created_at:,
      id: f"{id}",
      result: Workflow(name: title, state:, url:, path: location),
    )
    let position = positions.get(found.workflow) ?? -1
    if position < 0 {
      positions = positions.set(found.workflow, latest.len())
      latest = [@latest, found]
    } else if newer(found, latest[position]) {
      latest[position] = found
    }
  }

  let items = [item.result for item in latest]
  {items: items |> sort-by(workflow_name) |> collect(), error: error}
}

pure cache_check(check: github.Check) -> intent.Object {
  {
    name: check.name,
    state: check.state,
    url: check.url,
    source: check.source,
    updated_at: check.updated_at,
    workflow_name: check.workflow_name,
  }
}

pure cache_checks(checks: List[github.Check]) -> List[intent.Object] {
  [cache_check(check) for check in checks]
}

pure cache_workflows(items: List[Workflow]) -> List[intent.Object] {
  [{name: item.name, state: item.state, url: item.url, path: item.path} for item in items]
}

pure joined(messages: List[Str?]) -> Str? {
  var found = []
  for message in messages {
    if message != null {
      found = [@found, message]
    }
  }

  if found.is_empty() { null } else { found.join("; ") }
}

## Observe default-branch CI, refreshing the shared cache.
export proc live_ci(
  connection: github.Client,
  names: List[Str],
  forks: Set[Str],
  remotes: intent.Object,
  refresh: Bool,
  now: Int,
) [fs, net, env, time, error] -> Result[Map[Str, Ci], Error] {
  let file = cache.forge_file(connection.base, "ci.json")
  let cached = cache.read(file)
  var results: Map[Str, Ci] = {}
  var commits: Map[Str, Str] = {}
  var heads: Map[Str, Head] = {}
  var query = []
  for name in names {
    let current = head(remotes, name)?
    let entry = usable_entry(cached, name, name in forks)
    if current.error != null {
      results = results.set(name, stale_ci(cached, name, name in forks, current.error, now))
      continue
    }

    let fetched = cache.epoch_ns(intent.field(entry, "fetched_at"))
    if ! entry.is_empty() and ! refresh and intent.field(entry, "workflow_source") is "actions-runs-v4"
      and string_field(intent.field(entry, "sha")) == current.sha
      and fetched >= 0
      and now - fetched < ci_ttl * nanoseconds {
      results = results.set(name, from_cache(entry, now, false, null))
      continue
    }

    query = [@query, name]
    heads = heads.set(name, current)
    commits = commits.set(name, current.sha ?? "")
  }

  if ! query.is_empty() {
    let rollups = github.check_contexts(connection, commits)?
    let calls = [github.Call(path: f"repos/{name}/actions/runs?per_page=100", query: null) for name in query]
    let answers = github.exchange(connection, calls)?
    # A busy repository's newest runs cover less than a day, so a weekly run is asked for by itself.
    let start = claims.stamp(now / nanoseconds - schedule_window)?
    let busy = [query[index] for index in range(query.len()) if partial_runs(answers[index], start)]
    let schedule = f"actions/runs?event=schedule&created=%3E%3D{start}&per_page=100"
    let found = github.exchange(connection, [github.Call(path: f"repos/{name}/{schedule}", query: null) for name in busy])?
    let scheduled: Map[Str, github.Response] = {[busy[index]]: found[index] for index in range(busy.len())}
    var entries = cached.entries
    var changed = false
    for index, name in query {
      let current = heads.get(name)?
      let runs = latest_workflows(name, answers[index], scheduled.get(name) ?? null, current.branch, name in forks)
      let error: Str? = if name in rollups.errors { rollups.errors.get(name)? } else { null }
      if error != null {
        let combined = joined([error, runs.error])
        let old = usable_entry(cached, name, name in forks)
        if old.is_empty() {
          results = results.set(name, unknown_ci(current.branch, current.sha, combined, runs.items))
        } else {
          let stale = from_cache(old, now, true, combined)
          let workflows = if runs.items == null { stale.workflows } else { runs.items }
          results = results.set(name, {...stale, workflows})
        }

        continue
      }

      var checks = rollups.checks.get(name)?
      if name in forks {
        checks = [check for check in checks if fork_check(check)]
      }

      let state = check_state(checks, true)
      let state_error: Str? = if state == "unknown" { "check rollup was incomplete" } else { null }
      results = results.set(
        name,
        Ci(
          default_branch: current.branch,
          sha: current.sha,
          state:,
          checks:,
          cached: false,
          age: 0,
          error: joined([state_error, runs.error]),
          workflows: runs.items,
        ),
      )
      var entry: intent.Object = {
        default_branch: current.branch,
        sha: current.sha,
        state,
        checks: cache_checks(checks),
        fetched_at: now.float() / 1000000000.0,
      }

      let items = runs.items
      if items != null {
        entry = entry.set("workflow_source", workflow_source).set("workflows", cache_workflows(items))
      }

      if name in forks {
        entry = entry.set("fork_check_source", fork_check_source)
      }

      entries = entries.set(f"{name}@{current.sha ?? ""}", entry)
      changed = true
    }

    if changed {
      cache.update(file, cached.entries, entries)
    }
  }

  let filtered: Map[Str, Ci] = {
    item.key: if item.key in forks { fork_filtered(item.value) } else { item.value }
    for item in results
  }

  Ok(filtered)
}

## Percent-encode every byte of a URL component outside the unreserved set.
export pure quote(value: Str) -> Str {
  var encoded = ""
  for index in range(value.count_chars()) {
    let character = value[index..index + 1]
    if character in unreserved {
      encoded = encoded + character
      continue
    }

    let raw = bytes.from_text(character)
    for position in range(raw.len()) {
      let byte = raw.byte_at(position) ?? 0
      encoded = encoded + "%" + hex_digits[byte / 16..byte / 16 + 1] + hex_digits[byte % 16..byte % 16 + 1]
    }
  }

  encoded
}

pure repo_route(name: Str) -> Str {
  "repos/" + [quote(part) for part in name.split("/")].join("/")
}

pure get(route: Str) -> github.Call {
  github.Call(path: route, query: null)
}

type Comparison = {status: Str, ahead: Int, behind: Int}

pure comparison(answer: github.Response) -> Comparison? {
  let document = answer.value.require(intent.Object) ?? {}
  let status = string_field(intent.field(document, "status"))
  let ahead = number(intent.field(document, "ahead_by"))
  let behind = number(intent.field(document, "behind_by"))
  return null when status == null or ahead == null or behind == null
  Comparison(status:, ahead:, behind:)
}

type Candidate = {
  name: Str,
  head_sha: Str,
  tag: Str?,
  target: Str?,
  url: Str?,
  published_at: Str?,
  prerelease: Bool,
  release_sha: Str?,
}

pure resolved_sha(resolved: Map[Str, Str], name: Str) -> Str? {
  for item in resolved {
    return item.value when item.key == name
  }

  null
}

type Releases = {rows: Map[Str, intent.Object], entries: intent.Object, changed: Bool}

pure store_release(found: Releases, candidate: Candidate, commits: Int?, state: Str, now: Int) -> Releases {
  let row = release_record(
    candidate.tag,
    candidate.release_sha,
    candidate.url,
    candidate.published_at,
    candidate.head_sha,
    commits,
    state,
    false,
    null,
    null,
    candidate.prerelease,
  )
  let entry: intent.Object = {
    tag: candidate.tag,
    release_sha: candidate.release_sha,
    url: candidate.url,
    published_at: candidate.published_at,
    head_sha: candidate.head_sha,
    commits_since: commits,
    state,
    fetched_at: now.float() / 1000000000.0,
    prerelease: candidate.prerelease,
  }

  {
    rows: found.rows.set(candidate.name, row),
    entries: found.entries.set(f"{candidate.name}@{candidate.head_sha}", entry),
    changed: true,
  }
}

pure failed_release(found: Releases, candidate: Candidate, error: Str) -> Releases {
  {...found, rows: found.rows.set(candidate.name, unknown_release(candidate.head_sha, error))}
}

pure with_release_sha(candidate: Candidate, resolved: Map[Str, Str]) -> Candidate {
  let release_sha = if commit_sha(candidate.target) { candidate.target } else { resolved_sha(resolved, candidate.name) }
  {...candidate, release_sha}
}

pure compare_call(candidate: Candidate) -> github.Call {
  let released = quote(candidate.release_sha ?? candidate.tag ?? "")
  get(f"{repo_route(candidate.name)}/compare/{released}..." + quote(candidate.head_sha))
}

proc fetch_releases(
  connection: github.Client,
  pending: List[Candidate],
  entries: intent.Object,
  now: Int,
) -> Result[Releases, Error] {
  var found: Releases = Releases(rows: {}, entries:, changed: false)
  let release_calls = [get(f"{repo_route(candidate.name)}/releases?per_page=20") for candidate in pending]
  let listed = github.exchange(connection, release_calls)?
  var tagged: List[Candidate] = []
  var untagged: List[Candidate] = []
  for index, candidate in pending {
    let answer = listed[index]
    if answer.error != null {
      found = failed_release(found, candidate, answer.error)
      continue
    }

    let invalid = f"GitHub returned an invalid releases for {candidate.name}"
    guard let releases = answer.value.require(List[intent.Object]) else {
      found = failed_release(found, candidate, invalid)
      continue
    }

    let published = [item for item in releases if github.current_release(item)]
    if published.is_empty() {
      untagged = [@untagged, candidate]
      continue
    }

    let release = published[0]
    let tag = string_field(intent.field(release, "tag_name")) ?? ""
    if tag == "" {
      found = failed_release(found, candidate, f"GitHub returned invalid release data for {candidate.name}")
      continue
    }

    tagged = [
      @tagged,
      {
        ...candidate,
        tag: tag,
        target: string_field(intent.field(release, "target_commitish")),
        url: string_field(intent.field(release, "html_url")),
        published_at: string_field(intent.field(release, "published_at")),
        prerelease: intent.field(release, "prerelease") is true,
      },
    ]
  }

  let tag_calls = [get(f"{repo_route(candidate.name)}/tags?per_page=30") for candidate in untagged]
  let versions = github.exchange(connection, tag_calls)?
  let version = rx"v?[0-9]+\.[0-9]+\.[0-9]+"
  for index, candidate in untagged {
    let answer = versions[index]
    if answer.error != null {
      found = failed_release(found, candidate, answer.error)
      continue
    }

    guard let tags = answer.value.require(List[intent.Object]) else {
      found = failed_release(found, candidate, f"GitHub returned an invalid tags for {candidate.name}")
      continue
    }

    let names = [string_field(intent.field(item, "name")) ?? "" for item in tags]
    let matching = [name for name in names if name != "" and ! version.find(name).is_empty()]
    if matching.is_empty() {
      found = store_release(found, candidate, null, "no-releases", now)
    } else {
      tagged = [@tagged, {...candidate, tag: matching[0]}]
    }
  }

  let unresolved = [candidate for candidate in tagged if ! commit_sha(candidate.target)]
  let tag_heads = [get(f"{repo_route(item.name)}/commits/{quote(item.tag ?? "")}") for item in unresolved]
  let commits = github.exchange(connection, tag_heads)?
  var resolved: Map[Str, Str] = {}
  for index, candidate in unresolved {
    let document = commits[index].value.require(intent.Object) ?? {}
    let sha = string_field(intent.field(document, "sha"))
    if commit_sha(sha) {
      resolved = resolved.set(candidate.name, sha ?? "")
    }
  }

  let compared = [with_release_sha(candidate, resolved) for candidate in tagged]
  let answers = github.exchange(connection, [compare_call(candidate) for candidate in compared])?
  for index, candidate in compared {
    let answer = answers[index]
    if answer.error != null {
      found = failed_release(found, candidate, answer.error)
      continue
    }

    let result = comparison(answer)
    if result == null {
      found = failed_release(found, candidate, f"GitHub returned an invalid comparison for {candidate.name}")
      continue
    }

    let state = if result.ahead == 0 and result.behind == 0 {
      "up-to-date"
    } else if result.behind == 0 {
      "behind"
    } else {
      "diverged"
    }

    found = store_release(found, candidate, result.ahead, state, now)
  }

  Ok(found)
}

## Observe each repository's latest release against its default branch, through the shared cache.
export proc live_releases(
  connection: github.Client,
  names: List[Str],
  remotes: intent.Object,
  refresh: Bool,
  now: Int,
) -> Result[Map[Str, intent.Object], Error] {
  let file = cache.forge_file(connection.base, "releases-v2.json")
  let cached = cache.read(file)
  var results: Map[Str, intent.Object] = {}
  var pending: List[Candidate] = []
  for name in names {
    let current = head(remotes, name)?
    if current.error != null {
      results = results.set(name, stale_release(cached, name, current.sha, current.error, now))
      continue
    }

    let entry = cache.latest(cached, name)
    let fetched = cache.epoch_ns(intent.field(entry, "fetched_at"))
    if ! refresh and fetched >= 0 and now - fetched < comparison_ttl * nanoseconds
      and string_field(intent.field(entry, "head_sha")) == current.sha {
      let found = cached_release(entry, now)
      if found != null {
        results = results.set(name, found)
        continue
      }
    }

    pending = [
      @pending,
      Candidate(
        name:,
        head_sha: current.sha ?? "",
        tag: null,
        target: null,
        url: null,
        published_at: null,
        prerelease: false,
        release_sha: null,
      ),
    ]
  }

  if ! pending.is_empty() {
    let fetched = fetch_releases(connection, pending, cached.entries, now)?
    for item in fetched.rows {
      results = results.set(item.key, item.value)
    }

    if fetched.changed {
      cache.update(file, cached.entries, fetched.entries)
    }
  }

  Ok(results)
}

type Fork = {name: Str, parent: Str, parent_branch: Str, parent_sha: Str?, fork_sha: Str, branch: Str}

pure comparison_route(fork: Fork) -> Str {
  let base = quote(fork.parent_branch)
  let head_ref = quote(fork.name.split("/")[0]) + ":" + quote(fork.branch)
  f"{repo_route(fork.parent)}/compare/{base}...{head_ref}"
}

proc live_upstream(
  connection: github.Client,
  names: List[Str],
  remotes: intent.Object,
  refresh: Bool,
  now: Int,
) -> Result[Map[Str, intent.Object], Error] {
  let file = cache.forge_file(connection.base, "upstream.json")
  let cached = cache.read(file)
  var results: Map[Str, intent.Object] = {}
  var pending: List[Fork] = []
  for name in names {
    let remote = intent.object_at(remotes, name)?
    let parent = string_field(intent.field(remote, "parent"))
    let parent_branch = string_field(intent.field(remote, "parent_branch"))
    let branch = string_field(intent.field(remote, "default_branch"))
    let sha = string_field(intent.field(remote, "sha"))
    if string_field(intent.field(remote, "error")) != null or parent == null or parent_branch == null or branch == null
      or sha == null {
      continue
    }

    let parent_sha = string_field(intent.field(remote, "parent_sha"))
    let entry = cache.latest(cached, name)
    let fetched = cache.epoch_ns(intent.field(entry, "fetched_at"))
    if ! refresh and parent_sha != null and fetched >= 0 and now - fetched < comparison_ttl * nanoseconds
      and string_field(intent.field(entry, "fork_sha")) == sha
      and string_field(intent.field(entry, "parent_sha")) == parent_sha {
      let found = cached_upstream(entry, now)
      if found != null {
        results = results.set(name, found)
        continue
      }
    }

    pending = [
      @pending,
      Fork(
        name:,
        parent:,
        parent_branch:,
        parent_sha:,
        fork_sha: sha,
        branch:,
      ),
    ]
  }

  let calls = [get(comparison_route(fork)) for fork in pending]
  let answers = github.exchange(connection, calls)?
  var entries = cached.entries
  var changed = false
  for index, fork in pending {
    let answer = answers[index]
    let result = comparison(answer)
    if answer.error != null or result == null {
      let problem = answer.error ?? f"GitHub returned an invalid comparison for {fork.parent}"
      results = results.set(
        fork.name,
        upstream_record(fork.parent, fork.parent_branch, fork.parent_sha, null, null, "unknown", false, null, problem),
      )
      continue
    }

    results = results.set(
      fork.name,
      upstream_record(
        fork.parent,
        fork.parent_branch,
        fork.parent_sha,
        result.behind,
        result.ahead,
        result.status,
        false,
        null,
        null,
      ),
    )
    let entry: intent.Object = {
      parent: fork.parent,
      parent_branch: fork.parent_branch,
      parent_sha: fork.parent_sha ?? "",
      fork_sha: fork.fork_sha,
      behind_by: result.behind,
      ahead_by: result.ahead,
      state: result.status,
      fetched_at: now.float() / 1000000000.0,
    }

    entries = entries.set(f"{fork.name}@{fork.fork_sha}", entry)
    changed = true
  }

  if changed {
    cache.update(file, cached.entries, entries)
  }

  Ok(results)
}

## Observe GitHub for repositories whose metadata was just read, refreshing the shared caches.
export proc live(
  connection: github.Client,
  names: List[Str],
  forks: Set[Str],
  remotes: intent.Object,
  refresh: Bool,
  now: Int,
) [fs, net, env, time, error] -> Result[Observed, Error] {
  Ok({
    ci: live_ci(connection, names, forks, remotes, refresh, now)?,
    releases: live_releases(connection, names, remotes, refresh, now)?,
    upstream: live_upstream(connection, names, remotes, refresh, now)?,
  })
}
