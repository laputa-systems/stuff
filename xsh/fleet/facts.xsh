##! Local fleet observations and partial source coverage.

use intent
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

type Reconciliation = {conflicts: List[intent.Object], coverage: intent.Object, environment: intent.Object}

type Planning = {rows: List[intent.Object], coverage: intent.Object}

proc read_cache() -> Cached {
  let empty: intent.Object = {}
  let home = e"HOME" ?? ""
  let root = e"XDG_CACHE_HOME" ?? home + "/.cache"
  let cache = fp"{root}/repomod/fleet-metadata-v1.json"
  let result = codec.read("json", cache)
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

proc metadata(cache: Cached, names: List[Str], freshness: Str, now: Int) [time, error] -> Result[Metadata, Error] {
  var rows: intent.Object = {}
  var stable: intent.Object = {}
  var errors: Map[Str, Str] = {}
  var observations = []
  for name in names {
    let absent = if freshness == "offline" {
      cache.problem ?? "no cached repository metadata"
    } else {
      "live repository metadata is not supported"
    }
    if freshness != "refresh" {
      let entry = intent.object_at(cache.entries, name) ?? {}
      let raw = intent.field(entry, "fetched_at")
      let fetched = if raw is Int {
        if raw >= 0 and raw <= now / nanoseconds { raw * nanoseconds } else { -1 }
      } else if let Ok(seconds) = raw.require(Float) {
        (seconds * 1000000000.0).floor() ?? -1
      } else {
        -1
      }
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

    errors = errors.set(name, absent)
  }

  Ok({rows, coverage: source(stable, errors, observations)?})
}

pure reconcile(campaigns: Map[Str, intent.Object]) -> Result[Reconciliation] {
  var conflicts: List[intent.Object] = []
  var reviews: intent.Object = {}
  var errors: Map[Str, Str] = {}
  var environment_errors: Map[Str, Str] = {}
  for campaign in campaigns {
    let {key: name, value: data, ..} = campaign
    let environment = intent.field(data, "environment").require(Str?)?
    if environment != null {
      environment_errors = environment_errors.set(environment, "no environment observer")
    }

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

  let empty: intent.Object = {}
  Ok({conflicts, coverage: source(reviews, errors, [])?, environment: source(empty, environment_errors, [])?})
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

## Collect offline or cached observations, without remote requests.
export proc collect(
  data: intent.Object,
  request: views.Snapshot,
  fleet: Path,
  now: Int,
) [fs, env, time, error] -> Result[intent.Object, Error] {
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
    let remote = metadata(read_cache(), [row.value for row in by_id], request.freshness, now)?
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

  if "status" in request.views {
    let targets = [
      name
      for name in included
      if intent.field(inventory.get(name)?, "management") is "managed"
        and ! (intent.field(inventory.get(name)?, "recorded_archived") is true)
    ]
    let rows: List[intent.Object] = []
    facts = facts.set("status", rows)
    for facet in ["ci", "releases", "upstream", "open_prs", "checkout"] {
      let errors = {name: f"{facet} coverage unavailable" for name in targets}
      sources = sources.set(facet, source(empty, errors, [])?)
    }
  }

  if ! [name for name in request.views if name in ["brief", "campaigns", "ready", "blockers", "conflicts"]].is_empty() {
    sources = sources.set("campaign_reconciliation", observations.coverage).set("environment", observations.environment)
  }

  Ok(facts.set("sources", sources))
}

## Render the wall-clock snapshot timestamp in the fleet interchange format.
export proc timestamp(epoch: Int) [time] -> Result[Str, Error] {
  utc(epoch)
}
