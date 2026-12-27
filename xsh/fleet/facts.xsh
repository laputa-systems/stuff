##! Local fleet observations and partial source coverage.

use cache
use checkout
use forge_remotes
use github
use intent
use observers
use remote_status
use views

const ttl = 300
const nanoseconds = 1000000000
const checkout_jobs = 4
const metadata_fields = [
  "repository",
  "default_branch",
  "sha",
  "archived",
  "error",
  "parent",
  "parent_branch",
  "parent_sha",
  "private",
  "committed_at",
]

proc utc(epoch: Int) -> Result[Str, Error] {
  time.format(epoch, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)
}

pure source(data: Any, errors: Map[Str, Str], observations: List[Str]) -> Result[intent.Object] {
  let unique = {value: true for value in observations}
  Ok({
    fingerprint: intent.fingerprint(data)?,
    complete: errors.is_empty(),
    errors,
    observations: unique.keys(),
  })
}

type Metadata = {rows: intent.Object, coverage: intent.Object}

type Reconciliation = {conflicts: List[intent.Object], coverage: intent.Object}

type Planning = {rows: List[intent.Object], coverage: intent.Object}

## Status rows and source coverage from fleet observations.
export type StatusReport = {rows: List[intent.Object], coverage: intent.Object}

pure public_pull(pull: intent.Object) -> intent.Object {
  {key: intent.field(pull, key) for key in ["number", "url", "mergeable", "merge_state"]}
}

proc unobserved(
  inventory: Map[Str, intent.Object],
  targets: List[Str],
  remotes: intent.Object,
  now: Int,
  offline: Bool,
) -> Result[remote_status.Observed, Error] {
  var forks: Set[Str] = set.empty()
  for name in targets {
    if "fork" in intent.field(inventory.get(name)?, "tags").require(List[Str])? {
      forks = forks.add(name)
    }
  }

  var observed = remote_status.offline(targets, forks, false, now)?
  return Ok(observed) when offline
  let forge = github.api_base()
  let ci_cache = cache.read(cache.forge_file(forge, "ci.json"))
  let release_cache = cache.read(cache.forge_file(forge, "releases-v2.json"))
  for name in targets {
    let remote = intent.object_at(remotes, name)?
    let error = intent.field(remote, "error").require(Str) ?? "current remote default branch or HEAD is unavailable"
    observed = {
      ci: observed.ci.set(name, remote_status.stale_ci(ci_cache, name, name in forks, error, now)),
      releases: observed.releases.set(name, remote_status.stale_release(release_cache, name, null, error, now)),
      upstream: observed.upstream.remove(name),
    }
  }

  Ok(observed)
}

proc default_branch(remotes: intent.Object, observed: remote_status.Observed, name: Str) -> Result[Str?, Error] {
  let remote = intent.object_at(remotes, name)?
  return Ok(observed.ci.get(name)?.default_branch) when remote.is_empty()
  intent.field(remote, "default_branch").require()
}

proc local_status(
  data: intent.Object,
  name: Str,
  branch: Str?,
  now: Int,
  override: Path?,
  limit: Duration,
) -> intent.Object {
  match checkout.read(data, name, branch, now, override, limit:) {
    Ok(local) => local.row
    Err(ProcessError.Timeout {..}) => checkout.unobserved("Git took too long to describe the checkout")
    Err(problem) => checkout.unobserved(problem.message)
  }
}

## Collect native checkout status around GitHub observations. Without `observed`, CI,
## releases and upstreams come from the caches. A checkout Git can't describe, or not within `limit`,
## is reported as not observed.
export proc status_report(
  data: intent.Object,
  inventory: Map[Str, intent.Object],
  targets: List[Str],
  remotes: intent.Object,
  now: Int,
  offline: Bool,
  pulls: github.Pulls?,
  override: Path? = null,
  observed: remote_status.Observed? = null,
  limit = 5s,
) [fs, process, env, time, error] -> Result[StatusReport, Error] {
  let remote_rows: remote_status.Observed = observed ?? unobserved(inventory, targets, remotes, now, offline)?
  let _ = checkout.workspace_path(data)?
  let branches = {name: default_branch(remotes, remote_rows, name)? for name in targets}
  let locals = targets
    |> par-map(jobs: checkout_jobs) { |name| local_status(data, name, branches[name], now / nanoseconds, override, limit) }
    |> collect()
  var rows: List[intent.Object] = []
  for index, name in targets {
    let tags = intent.field(inventory.get(name)?, "tags").require(List[Str])?
    let remote = intent.object_at(remotes, name)?
    let ci = remote_rows.ci.get(name)?
    let local_row = locals[index]
    let workflows: Any = if ci.workflows == null {
      null
    } else {
      [{name: item.name, state: item.state, url: item.url} for item in ci.workflows]
    }
    let all_pulls: Any = if pulls == null {
      null
    } else {
      [public_pull(pull) for pull in pulls.rows.get(name)?]
    }
    let pull_error: Str? = if pulls == null {
      null
    } else if let Ok(problem) = pulls.errors.get(name) {
      problem
    } else {
      null
    }
    let upstream_row: Any = if name in remote_rows.upstream { remote_rows.upstream.get(name)? } else { null }
    rows = [
      @rows,
      local_row.set("repository", name)
        .set("default_branch", branches[name])
        .set("default_sha", intent.field(remote, "sha"))
        .set("ci", remote_status.ci_label(ci))
        .set("ci_state", ci.state)
        .set("ci_sha", ci.sha)
        .set("ci_cached", ci.cached)
        .set("ci_age_seconds", ci.age)
        .set("ci_error", ci.error)
        .set("ci_exempt", "exempt-ci" in tags)
        .set("workflows", workflows)
        .set("open_prs", all_pulls)
        .set("prs_error", pull_error)
        .set("upstream", upstream_row)
        .set("release", remote_rows.releases.get(name)?),
    ]
  }

  var coverage: intent.Object = {}
  for facet in ["ci", "releases", "upstream", "checkout"] {
    let field = if facet == "ci" {
      "ci_state"
    } else if facet == "releases" {
      "release"
    } else if facet == "upstream" {
      "upstream"
    } else {
      "local"
    }
    var values: intent.Object = {}
    var errors: Map[Str, Str] = {}
    var observations = []
    for row in rows {
      let name = intent.field(row, "repository").require(Str)?
      let value = intent.field(row, field)
      let detail = value.require(intent.Object) ?? {}
      let problem = if facet == "ci" {
        intent.field(row, "ci_error")
      } else if facet == "checkout" {
        intent.field(row, "local_error")
      } else {
        intent.field(detail, "error")
      }
      values = values.set(name, value)
      if let Ok(message) = problem.require(Str) {
        errors = errors.set(name, message)
      } else if value is null {
        errors = errors.set(name, f"{facet} coverage unavailable")
      }

      if facet == "checkout" {
        observations = [@observations, utc(time.now() * 1000000)?]
      } else {
        let seconds = if facet == "ci" {
          intent.field(row, "ci_age_seconds")
        } else {
          intent.field(detail, "age_seconds")
        }
        if let Ok(cached_age) = seconds.require(Int) {
          observations = [@observations, utc(now - cached_age * nanoseconds)?]
        }
      }
    }

    coverage = coverage.set(facet, source(values, errors, observations)?)
  }

  Ok({rows, coverage})
}

proc git_head(name: Str, deadline: Int) -> Result[intent.Object] {
  fail "fleet Git observation deadline exhausted" when time.monotonic()? >= deadline
  let url = forge_remotes.clone_url(name)?
  let probe = try run.capture --text --timeout=5s GIT_TERMINAL_PROMPT=0 git ls-remote --symref $url HEAD
  guard let result = probe else { fail "Git remote probe failed" }
  fail "Git remote not readable (absence not established)" unless result.status.ok
  var row: intent.Object = {}
  for line in result.stdout.lines() {
    let parts = line.split("\t")
    continue unless parts.len() == 2 and parts[1] == "HEAD"
    if parts[0].starts_with("ref: refs/heads/") {
      row = row.set("default_branch", parts[0][16..])
    } else if rx"^[0-9a-f]{40}$".matches(parts[0]) {
      row = row.set("sha", parts[0])
    }
  }

  Ok(row)
}

proc git_availability(names: List[Str], deadline: Int) -> Result[Metadata] {
  let results = names |> par-map(jobs: 8) { |name| git_head(name, deadline) } |> collect()
  var rows: intent.Object = {}
  var errors: Map[Str, Str] = {}
  for index, result in results {
    if let Ok(row) = result {
      rows = rows.set(names[index], row)
    } else if let Err(problem) = result {
      errors = errors.set(names[index], problem.message)
    }
  }

  let at = if rows.is_empty() { [] } else { [utc(time.now() * 1000000)?] }
  Ok({rows, coverage: source(rows, errors, at)?})
}

proc metadata(
  file: Path,
  names: List[Str],
  freshness: Str,
  now: Int,
) [fs, net, process, env, time, error] -> Result[Metadata, Error] {
  let cached = cache.read(file)
  var rows: intent.Object = {}
  var stable: intent.Object = {}
  var errors: Map[Str, Str] = {}
  var observations = []
  var needed = []
  for name in names {
    if freshness != "refresh" {
      let entry = intent.object_at(cached.entries, name) ?? {}
      let raw = intent.field(entry, "fetched_at")
      let fetched = cache.epoch_ns(raw)
      if fetched >= 0 and fetched <= now and (freshness == "offline" or now - fetched < ttl * nanoseconds) {
        let remote = intent.object_at(entry, "remote") ?? {}
        let missing = [key for key in ["repository", "default_branch", "sha", "archived"] if ! (key in remote)]
        let extra = [key for key in remote.keys() if ! (key in metadata_fields)]
        if missing.is_empty() and extra.is_empty() {
          let at = utc(fetched)?
          let core: intent.Object = {key: intent.field(remote, key) for key in metadata_fields}
          let observed = core.set("observed_at", at)
          stable = stable.set(name, observed)
          rows = rows.set(name, observed.set("age_seconds", (now - fetched) / nanoseconds))
          observations = [@observations, at]
          let problem = intent.field(core, "error").require(Str?)?
          if problem != null {
            errors = errors.set(name, problem)
          }

          continue
        }
      }
    }

    if freshness == "offline" {
      errors = errors.set(name, cached.problem ?? "no cached repository metadata")
    } else {
      needed = [@needed, name]
    }
  }

  if ! needed.is_empty() {
    let fetched = github.metadata(needed, github.client())?
    let epoch = time.now() * 1000000
    let at = utc(epoch)?
    observations = [@observations, at]
    var entries = cached.entries
    var changed = false
    for entry in fetched {
      let remote = entry.value.require(intent.Object)?
      let observed = remote.set("observed_at", at)
      stable = stable.set(entry.key, observed)
      rows = rows.set(entry.key, observed.set("age_seconds", 0))
      if let Ok(problem) = intent.field(remote, "error").require(Str) {
        errors = errors.set(entry.key, problem)
      } else if intent.field(remote, "archived") is null or intent.field(remote, "private") is null {
        errors = errors.set(entry.key, "missing archive or visibility observation")
      } else {
        let cache_entry: intent.Object = {remote, fetched_at: epoch.float() / 1000000000.0}
        entries = entries.set(entry.key, cache_entry)
        changed = true
      }
    }

    if changed {
      let written = try { cache.update(file, cached.entries, entries)? }
      if let Err(problem) = written {
        errors = errors.set("cache", problem.message)
      }
    }
  }

  Ok({rows, coverage: source(stable, errors, observations)?})
}

pure reconcile(campaigns: Map[Str, intent.Object]) -> Result[Reconciliation] {
  var conflicts: List[intent.Object] = []
  var reviews: intent.Object = {}
  var errors: Map[Str, Str] = {}
  for campaign in campaigns {
    let {key: name, value: data, ..} = campaign
    if ! ("reconciliation" in data) {
      errors = errors.set(name, "no reviewed campaign sources recorded")
      continue
    }

    let review = intent.object_at(data, "reconciliation")?
    reviews = reviews.set(name, review)
    let unresolved = intent.field(review, "unresolved").require(Str?)?
    if unresolved != null {
      errors = errors.set(name, unresolved)
    }

    if "conflict" in review {
      let conflict = intent.object_at(review, "conflict")?
      let repositories = intent.field(data, "repositories").require(List[Str])?
      conflicts = conflicts + [
        conflict.set("campaign", name)
          .set("repository", repositories[0])
          .set("sources", intent.field(review, "sources")),
      ]
    }
  }

  Ok({conflicts, coverage: source(reviews, errors, [])?})
}

proc dependencies(file: Path, selected: List[Str]) [fs, error] -> Result[Planning, Error] {
  let empty: List[intent.Object] = []
  guard let raw = codec.read("json", file) else { |problem|
    return Ok({rows: empty, coverage: source(null, {index: problem.message}, [])?})
  }
  let index = raw.require(intent.Object) ?? {}
  let entries = intent.field(index, "repositories")
  guard let repos = entries.require(intent.Object) else {
    return Ok({rows: empty, coverage: source(null, {index: "invalid repository index"}, [])?})
  }
  var rows: List[intent.Object] = []
  var errors: Map[Str, Str] = {}
  for name in intent.sorted(selected) {
    let row = intent.object_at(repos, name) ?? {}
    let state = intent.field(row, "state").require(Str?) ?? null
    if state != null {
      if state != "complete" {
        errors = errors.set(name, f"inventory state: {state}")
      }

      let entry = if "repository" in row { row } else { row.set("repository", name) }
      rows = rows + [entry]
    } else {
      errors = errors.set(name, "no inventory entry")
    }
  }

  Ok({rows, coverage: source(rows, errors, [])?})
}

proc upgrades(file: Path, selected: List[Str]) -> Result[Planning, Error] {
  let empty: List[intent.Object] = []
  let loaded = try {
    let content = file.read_text()?
    let value = codec.decode("toml", content)?
    let manifest = value.require(intent.Object)?
    let components = intent.object_at(manifest, "components")?
    let rows: List[intent.Object] = [
      {component: f"{repo.key}#{name}", repository: repo.key}
      for repo in components
      if repo.key in selected
      for name in repo.value.require(intent.Object)?.keys()
    ]
    let coverage = source(rows, {}, [])?.set("fingerprint", "sha256:" + hash.sha256(bytes.from_text(content)).hex())
    {rows, coverage}
  }
  if let Err(problem) = loaded {
    return Ok({rows: empty, coverage: source(null, {manifest: problem.message}, [])?})
  }

  loaded
}

## Collect fleet observations, keeping offline snapshots free of network requests.
export proc collect(
  data: intent.Object,
  request: views.Snapshot,
  fleet: Path,
  now: Int,
) [fs, net, process, env, time, error] -> Result[intent.Object, Error] {
  let deadline = time.monotonic()? + 45 * nanoseconds
  let selected = request.repositories
  let relevant = views.relevant_campaigns(data, selected)?
  let inventory = views.inventory(data)?
  let names = selected + [name for row in relevant for name in intent.field(row.value, "repositories").require(List[Str])?]
  let by_id = {[name.lower()]: name for name in names if ! ("management_exclusion" in inventory.get(name)?)}
  let included = [name for name in selected if name.lower() in by_id]
  let observations = reconcile(relevant)?
  let empty: intent.Object = {}
  var facts: intent.Object = {environments: empty, conflicts: observations.conflicts}
  var sources: intent.Object = {}
  if ! [name for name in request.views if ! (name in views.extra_views)].is_empty() {
    let store = cache.forge_file(github.api_base(), "fleet-metadata-v1.json")
    let remote = metadata(store, [row.value for row in by_id], request.freshness, now)?
    sources = sources.set("github.metadata", remote.coverage)
    facts = facts.set("metadata", remote.rows)
    if request.freshness != "offline" {
      let missing = [
        row.value
        for row in by_id
        if intent.field(intent.object_at(remote.rows, row.value)?, "archived") is null
      ]
      if ! missing.is_empty() {
        let fallback = git_availability(missing, deadline)?
        sources = sources.set("git.availability", fallback.coverage)
        facts = facts.set("git_availability", fallback.rows)
      }
    }
  }

  if "dependencies" in request.views {
    let result = dependencies(fp"{fleet}/dependencies/v1/index.json", included)?
    facts = facts.set("dependencies", result.rows)
    sources = sources.set("dependency_inventory", result.coverage)
  }

  if "upgrades" in request.views {
    let result = upgrades(fp"{fleet}/upgrades.toml", included)?
    facts = facts.set("upgrades", result.rows)
    sources = sources.set("upgrade_manifest", result.coverage)
  }

  let campaign_views = ! [name for name in request.views if name in [
    "brief",
    "campaigns",
    "ready",
    "blockers",
    "conflicts",
  ]].is_empty()
  let status = "status" in request.views
  let metadata_rows = intent.object_at(facts, "metadata")?
  let targets = [
    name
    for name in included
    if status and intent.field(inventory.get(name)?, "management") is "managed"
      and ! (intent.field(inventory.get(name)?, "recorded_archived") is true)
      and ! (intent.field(intent.object_at(metadata_rows, name)?, "archived") is true)
  ]
  let work = {
    name: true
    for entry in relevant
    if campaign_views and (intent.field(entry.value, "disposition") is "active" or intent.field(
      entry.value,
      "disposition",
    ) is "proposed")
    for name in intent.field(entry.value, "repositories").require(List[Str])?
    if name.lower() in by_id
  }
  let pr_targets = {name: true for name in targets + work.keys()}
  var observed_pulls: github.Pulls? = null
  if request.freshness != "offline" and ! pr_targets.is_empty() {
    let pulls = github.pull_requests(pr_targets.keys(), github.client())?
    observed_pulls = pulls
    let seen = ! [item.key for item in pulls.rows if ! (item.key in pulls.errors) or ! item.value.is_empty()].is_empty()
    let at = if seen { [utc(time.now() * 1000000)?] } else { [] }
    sources = sources.set("open_prs", source(pulls.rows, pulls.errors, at)?)
    facts = facts.set("campaign_prs", observers.campaign_pulls(relevant, pulls.rows)?)
  } else if status or ! pr_targets.is_empty() {
    let no_prs: List[Any] = []
    let prs = {name: no_prs for name in pr_targets.keys()}
    let errors = {name: "open PR observations unavailable" for name in pr_targets.keys()}
    sources = sources.set("open_prs", source(prs, errors, [])?)
    facts = facts.set("campaign_prs", empty)
  }

  if status {
    let report = status_report(
      data,
      inventory,
      targets,
      metadata_rows,
      now,
      request.freshness == "offline",
      observed_pulls,
    )?
    facts = facts.set("status", report.rows)
    for item in report.coverage {
      sources = sources.set(item.key, item.value)
    }
  }

  if campaign_views {
    let environment = observers.environments(relevant)?
    let observed = if environment.observed.is_empty() { [] } else { [utc(time.now() * 1000000)?] }
    let offline = request.freshness == "offline" or by_id.is_empty()
    let reviewed = observers.source_review(relevant, offline)?
    let review_at = if offline or reviewed.rows.is_empty() { [] } else { [utc(time.now() * 1000000)?] }
    facts = facts.set("environments", environment.observed).set("source_drift", reviewed.drift)
    sources = sources.set("campaign_reconciliation", observations.coverage)
      .set("environment", source(environment.observed, environment.errors, observed)?)
      .set("campaign_source_freshness", source(reviewed.rows, reviewed.errors, review_at)?)
    if ! work.is_empty() {
      let work_observed = observers.agent_work(data, work.keys(), relevant, now / nanoseconds)?
      let at = if work_observed.active.is_empty() { [] } else { [utc(time.now() * 1000000)?] }
      facts = facts.set("active_agents", work_observed.active)
      sources = sources.set("agent_work", source(work_observed.active, work_observed.errors, at)?)
    }
  }

  Ok(facts.set("sources", sources))
}

## Render the wall-clock snapshot timestamp in the fleet interchange format.
export proc timestamp(epoch: Int) [time] -> Result[Str, Error] {
  utc(epoch)
}
