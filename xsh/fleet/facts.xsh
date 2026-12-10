##! Local fleet observations and partial source coverage.

use checkout
use github
use intent
use observers
use views

const ttl = 300
const nanoseconds = 1000000000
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

type Cached = {entries: intent.Object, problem: Str?}

type Metadata = {rows: intent.Object, coverage: intent.Object}

type Reconciliation = {conflicts: List[intent.Object], coverage: intent.Object}

type Planning = {rows: List[intent.Object], coverage: intent.Object}

proc cache_file(name: Str) -> Path {
  let home = e"HOME" ?? ""
  let root = e"XDG_CACHE_HOME" ?? home + "/.cache"
  fp"{root}/repomod/{name}"
}

proc read_cache(file: Path) -> Cached {
  let empty: intent.Object = {}
  let result = codec.read("json", file)
  if let Err(problem) = result {
    return {entries: empty, problem: null} when problem is NotFound

    return {entries: empty, problem: f"CI cache is unreadable: {problem.message}"}
  } else {
    if let Ok(data) = result {
      if let Ok(table) = data.require(intent.Object) {
        if intent.field(table, "version") is 1 {
          let raw = intent.field(table, "entries")
          if let Ok(entries) = raw.require(intent.Object) {
            return {entries, problem: null}
          }
        }
      }
    }
  }

  {entries: empty, problem: "CI cache has an unsupported format"}
}

pure epoch_ns(raw: Any) -> Int {
  if let Ok(seconds) = raw.require(Int) {
    return seconds * nanoseconds when seconds >= 0 and seconds < 9223372036
  } else if let Ok(seconds) = raw.require(Float) {
    return (seconds * 1000000000.0).floor() ?? -1
  }

  -1
}

pure cached_latest(cache: Cached, name: Str) -> intent.Object {
  var latest: intent.Object = {}
  var latest_at = -1
  for item in cache.entries {
    if item.key.starts_with(name + "@") {
      if let Ok(row) = item.value.require(intent.Object) {
        let fetched = epoch_ns(intent.field(row, "fetched_at"))
        if fetched > latest_at {
          latest = row
          latest_at = fetched
        }
      }
    }
  }

  latest
}

pure age(row: intent.Object, now: Int) -> Int {
  let fetched = epoch_ns(intent.field(row, "fetched_at"))
  if fetched > now { 0 } else { (now - fetched) / nanoseconds }
}

## Status rows and source coverage from fleet observations.
export type StatusReport = {rows: List[intent.Object], coverage: intent.Object}

pure public_pull(pull: intent.Object) -> intent.Object {
  {key: intent.field(pull, key) for key in ["number", "url", "mergeable", "merge_state"]}
}

## Collect native checkout status and available GitHub observations.
export proc status_report(
  data: intent.Object,
  inventory: Map[Str, intent.Object],
  targets: List[Str],
  remotes: intent.Object,
  now: Int,
  offline: Bool,
  pulls: github.Pulls?,
  override: Path? = null,
) [fs, process, env, time, error] -> Result[StatusReport, Error] {
  let ci = read_cache(cache_file("ci.json"))
  let releases = read_cache(cache_file("releases-v2.json"))
  let upstream = read_cache(cache_file("upstream.json"))
  let ci_states = ["passed", "failed", "pending", "cancelled", "skipped", "neutral", "none", "unknown", "stale"]
  var rows: List[intent.Object] = []
  for name in targets {
    let tags = intent.field(inventory.get(name)?, "tags").require(List[Str])?
    let remote = intent.object_at(remotes, name)?
    let cached = cached_latest(ci, name)
    let usable = ! cached.is_empty() and (! ("fork" in tags) or intent.field(cached, "fork_check_source") is "fork-workflows-v2")
    let remote_error = intent.field(remote, "error").require(Str) ?? "current remote default branch or HEAD is unavailable"
    let ci_error = if offline { if usable { null } else { ci.problem ?? "no cached CI result" } } else { remote_error }
    let reported = intent.field(cached, "state").require(Str) ?? ""
    let state = if ! usable {
      "unknown"
    } else if ! offline {
      "stale"
    } else if reported in ci_states {
      reported
    } else {
      "unknown"
    }
    let ci_age = if usable { age(cached, now) } else { null }
    let ci_sha = if usable { intent.field(cached, "sha").require(Str?)? } else { null }
    let ci_label = if ci_age != null {
      let sha = ci_sha ?? "unknown"
      f"{state} cached {ci_age}s sha {sha[0..if sha.count_chars() < 12 { sha.count_chars() } else { 12 }]}"
    } else {
      state
    }
    let default_branch = if ! remote.is_empty() {
      intent.field(remote, "default_branch").require(Str?)?
    } else if usable {
      intent.field(cached, "default_branch").require(Str?)?
    } else {
      null
    }
    let local = checkout.read(data, name, default_branch, now / nanoseconds, override)?
    let release = cached_latest(releases, name)
    let release_state = intent.field(release, "state").require(Str) ?? ""
    let release_hit = release_state in ["up-to-date", "behind", "diverged", "no-releases", "unknown"]
      and (intent.field(release, "commits_since") is null or intent.field(release, "commits_since") is Int)
    let release_row: intent.Object = if release_hit {
      let strings: intent.Object = {
        key: if let Ok(value) = intent.field(release, key).require(Str) { value } else { null }
        for key in ["tag", "release_sha", "url", "published_at", "head_sha"]
      }
      strings.set("state", release_state)
        .set("cached", true)
        .set("age_seconds", age(release, now))
        .set("commits_since", intent.field(release, "commits_since"))
        .set("prerelease", intent.field(release, "prerelease") is true)
        .set("error", if offline { intent.field(release, "error") } else { remote_error })
    } else {
      {
        tag: null,
        release_sha: null,
        url: null,
        published_at: null,
        head_sha: null,
        commits_since: null,
        state: "unknown",
        cached: false,
        age_seconds: null,
        prerelease: false,
        error: if offline { "no cached release result" } else { remote_error },
      }
    }
    let parent = cached_latest(upstream, name)
    let parent_state = intent.field(parent, "state").require(Str) ?? ""
    let parent_name = intent.field(parent, "parent").require(Str) ?? ""
    let upstream_row: Any = if offline and parent_name != "" and parent_state in [
      "identical",
      "ahead",
      "behind",
      "diverged",
      "unknown",
    ]
      and intent.field(parent, "behind_by") is Int and intent.field(parent, "ahead_by") is Int {
      let stable: intent.Object = {
        key: intent.field(parent, key)
        for key in ["parent", "parent_branch", "parent_sha", "behind_by", "ahead_by", "state"]
      }
      stable.set("cached", true).set("age_seconds", age(parent, now)).set("error", null)
    } else {
      null
    }
    let workflows: Any = if usable and intent.field(cached, "workflow_source") is "actions-runs-v4" {
      if let Ok(items) = intent.field(cached, "workflows").require(List[intent.Object]) {
        [{name: intent.field(item, "name"), state: intent.field(item, "state"), url: intent.field(item, "url")} for item in items if intent.field(
          item,
          "name",
        ) is Str and (intent.field(item, "state").require(Str) ?? "") in ci_states if intent.field(item, "url") is null or intent.field(
          item,
          "url",
        ) is Str]
      } else {
        null
      }
    } else {
      null
    }
    let local_row: intent.Object = local.row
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
    rows = [
      @rows,
      local_row.set("repository", name)
        .set("default_branch", default_branch)
        .set("default_sha", intent.field(remote, "sha"))
        .set("ci", ci_label)
        .set("ci_state", state)
        .set("ci_sha", ci_sha)
        .set("ci_cached", usable)
        .set("ci_age_seconds", ci_age)
        .set("ci_error", ci_error)
        .set("ci_exempt", "exempt-ci" in tags)
        .set("workflows", workflows)
        .set("open_prs", all_pulls)
        .set("prs_error", pull_error)
        .set("upstream", upstream_row)
        .set("release", release_row),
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

proc metadata(
  file: Path,
  names: List[Str],
  freshness: Str,
  now: Int,
) [fs, net, env, time, error] -> Result[Metadata, Error] {
  let cache = read_cache(file)
  var rows: intent.Object = {}
  var stable: intent.Object = {}
  var errors: Map[Str, Str] = {}
  var observations = []
  var needed = []
  for name in names {
    if freshness != "refresh" {
      let entry = intent.object_at(cache.entries, name) ?? {}
      let raw = intent.field(entry, "fetched_at")
      let fetched = epoch_ns(raw)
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
      errors = errors.set(name, cache.problem ?? "no cached repository metadata")
    } else {
      needed = [@needed, name]
    }
  }

  if ! needed.is_empty() {
    let fetched = github.metadata(needed, github.client())?
    let epoch = time.now() * 1000000
    let at = utc(epoch)?
    observations = [@observations, at]
    var entries = cache.entries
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
      let written = try {
        file.parent().mkdir()
        file.write_atomic(codec.encode("json", {version: 1, entries})? + "\n")
      }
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
    let remote = metadata(cache_file("fleet-metadata-v1.json"), [row.value for row in by_id], request.freshness, now)?
    sources = sources.set("github.metadata", remote.coverage)
    facts = facts.set("metadata", remote.rows)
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
