##! Latest dependency versions and minimum release age policy.
use audit_cache as cache_helper
use audit_catalog as catalog
use audit_publications as publications
use audit_registry as registry
use casefold
use fleet.intent
use fnmatch

type Object = Map[Str, Any]

## Minimum npm release age and exemption patterns.
export type ReleasePolicy = {minimum_age_minutes: Int, exempt: List[Str]}

## A locked package to inspect.
export type LockedDependency = {ecosystem: Str, name: Str, locked: Str, direct: Bool, release_policy: ReleasePolicy?}

## Resolved value for a package identity.
export type Row = {ecosystem: Str, name: Str, version: Str?}

## Results, changed cache and shared registry pacing state.
export type Resolution = {results: List[Row], cache: Object, pacer: publications.Pacer}

## Optional direct lookup override, matching the Python fetcher hook.
export type Override = {ecosystem: Str, name: Str, version: Str?}

pure field(row: Object, name: Str) -> Any { intent.field(row, name) }

## Match package globs and optional exact versions using Python fnmatch rules.
export pure exempts(policy: ReleasePolicy, name: Str, version: Str) -> Bool {
  for entry in policy.exempt {
    let parts = entry.split("@")
    let prefix = if parts.len() > 1 { parts[..parts.len() - 1].join("@") } else { "" }
    let pattern = if prefix == "" { entry } else { prefix }
    let versions = if prefix == "" { "" } else { parts[-1] }
    let expression = regex.compile(fnmatch.glob_regex(pattern))
    if let Ok(compiled) = expression {
      if compiled.matches(name) and (versions == "" or version in [item.trim() for item in versions.split("||")]) {
        return true
      }
    }
  }

  false
}

pure version_key(version: Str) -> List[Int] {
  var cleaned = version.trim()
  if cleaned.starts_with("v") { cleaned = cleaned[1..] }
  if cleaned.starts_with("V") { cleaned = cleaned[1..] }
  cleaned = cleaned.split("+")[0].split("-")[0]
  let parts: List[Int] = collect {
    for piece in cleaned.split(".") {
      let capture = rx"^([0-9]+)".captures(piece)
      break when capture.is_empty()
      yield capture[1].parse_int() ?? 0
    }
  }
  if parts.is_empty() { [0] } else { parts }
}

pure compare(left: List[Int], right: List[Int]) -> Int {
  let n = if left.len() < right.len() { left.len() } else { right.len() }
  for index in range(n) {
    guard left[index] >= right[index] else { return -1 }
    return 1 when left[index] > right[index]
  }

  if left.len() < right.len() { -1 } else if left.len() > right.len() { 1 } else { 0 }
}

## Compare the numeric release components used by the upgrade rule.
export pure outdated(locked: Str, latest: Str) -> Bool {
  compare(version_key(locked), version_key(latest)) < 0
}

## Pick the greatest eligible version no newer than the registry's latest tag.
export pure newest_installable(
  name: Str,
  releases: registry.ReleaseHistory,
  policy: ReleasePolicy,
  now: Float,
) -> Str? {
  let ceiling = version_key(releases.latest)
  let cutoff = now - (policy.minimum_age_minutes * 60).float()
  var found = null
  var best_time = 0.0
  for entry in releases.published {
    let current = version_key(entry.key)
    continue when compare(current, ceiling) > 0
    continue unless entry.value <= cutoff or exempts(policy, name, entry.key)
    if found == null or compare(current, version_key(found)) > 0 or (compare(current, version_key(found)) == 0 and entry.value > best_time) {
      found = entry.key
      best_time = entry.value
    }
  }

  found
}

## Cache partition for a configured mirror or public source.
export pure latest_source(ecosystem: Str, sources: registry.RegistrySources?) -> Str {
  guard let source = sources else { return "public" }
  let selected = if ecosystem == "crates" {
    source.cargo
  } else if ecosystem == "npm" {
    source.npm
  } else if ecosystem == "pypi" {
    source.python
  } else if ecosystem == "go" {
    "https://proxy.golang.org"
  } else {
    null
  }
  if selected == null or selected == "" { "public" } else { selected }
}

## Key includes the locked version to preserve existing cache partitions.
export pure latest_cache_key(ecosystem: Str, source: Str, name: Str, locked: Str) -> Str {
  let folded = casefold.fold(name)
  if source == "public" { f"{ecosystem}:{folded}:{locked}" } else { f"{ecosystem}:{source}:{folded}:{locked}" }
}

pure history(raw: Any) -> registry.ReleaseHistory? {
  guard let data = raw.require(Object) else { return null }
  guard let latest = field(data, "latest").require(Str) else { return null }
  guard let published = field(data, "published").require(Object) else { return null }
  var dates: Map[Str, Float] = {}
  for entry in published {
    let number = if let Ok(value) = entry.value.require(Float) {
      value
    } else if let Ok(value) = entry.value.require(Int) {
      value.float()
    } else {
      return null
    }
    dates = dates.set(entry.key, number)
  }

  registry.ReleaseHistory(latest:, published: dates)
}

pure same(row: Row, item: LockedDependency) -> Bool { row.ecosystem == item.ecosystem and row.name == item.name }

pure replace(rows: List[Row], item: LockedDependency, version: Str?) -> List[Row] {
  [@[row for row in rows if ! same(row, item)], Row(ecosystem: item.ecosystem, name: item.name, version:)]
}

type ReleaseResult = {name: Str, found: registry.ReleaseHistory?}

type FetchResult = {item: LockedDependency, version: Str?}

proc fetch_history(name: Str, source: Str?, fixtures: List[publications.Reply]?) -> ReleaseResult {
  let result = registry.release_history(name, source, fixtures) ?? null
  ReleaseResult(name:, found: result)
}

proc fetch_one(
  item: LockedDependency,
  sources: registry.RegistrySources?,
  pacer: publications.Pacer,
  fixtures: List[publications.Reply]?,
) -> FetchResult {
  let response = registry.latest(item.ecosystem, item.name, sources, pacer, fixtures)
  let version = if let Ok(value) = response { value.version } else { null }
  FetchResult(item:, version:)
}

## Resolve latest versions and return the updated cache; supplied overrides bypass ordinary latest lookups.
export proc resolve_latest(
  locked: List[LockedDependency],
  offline: Bool,
  refresh: Bool,
  cache: Object,
  now: Float,
  sources: registry.RegistrySources?,
  pacer: publications.Pacer,
  fixtures: List[publications.Reply]?,
  overrides: List[Override]?,
) [net, time, error, io] -> Result[Resolution, Error] {
  var latest_entries = field(cache, "latest").require(Object) ?? {}
  var release_entries = field(cache, "npm_releases").require(Object) ?? {}
  let original_releases = release_entries
  var rows: List[Row] = []
  var current_pacer = pacer
  let aged = [item for item in locked if item.release_policy != null and item.release_policy.minimum_age_minutes > 0]
  let source = sources?.npm
  let partition = if source == null or source == "" { "public" } else { source }
  var releases: Map[Str, registry.ReleaseHistory?] = {}
  let names = set.from([item.name for item in aged]).to_list() |> sort |> collect()
  let missing_releases: List[Str] = collect {
    for name in names {
      let key = partition + ":" + casefold.fold(name)
      let entry = field(original_releases, key).require(Object) ?? {}
      let raw_history = field(entry, "releases")
      var found = history(raw_history)
      if raw_history is Object and (offline or (! refresh and cache_helper.fresh(field(entry, "fetched_at"), now))) {
        fail "invalid npm releases cache" when found == null
        releases = releases.set(name, found)
      } else if offline {
        releases = releases.set(name, null)
      } else {
        yield name
      }
    }
  }
  let fetched_releases = missing_releases
    |> par-map(jobs: 8) { |name| fetch_history(name, source, fixtures) }
    |> collect()
  for entry in fetched_releases {
    releases = releases.set(entry.name, entry.found)
    if let found = entry.found {
      let key = partition + ":" + casefold.fold(entry.name)
      release_entries = release_entries.set(key, {releases: found, fetched_at: now})
    }
  }

  for item in aged {
    let found = releases.get(item.name) ?? null
    let policy = item.release_policy
    let version = if found == null or policy == null { null } else { newest_installable(item.name, found, policy, now) }
    rows = replace(rows, item, version)
  }

  let missing: List[LockedDependency] = collect {
    for item in locked {
      continue unless [row for row in rows if same(row, item)].is_empty()
      if overrides != null {
        let matching = [value for value in overrides if value.ecosystem == item.ecosystem and value.name == item.name]
        let version = if matching.is_empty() { null } else { matching[-1].version }
        rows = replace(rows, item, version)
        continue
      }

      let key = latest_source(item.ecosystem, sources) |> latest_cache_key(item.ecosystem, _, item.name, item.locked)
      let entry = field(latest_entries, key).require(Object) ?? {}
      let cached: Str? = if let Ok(value) = field(entry, "version").require(Str) { value } else { null }
      if cached != null and ((! refresh and cache_helper.fresh(field(entry, "fetched_at"), now)) or offline) {
        rows = replace(rows, item, cached)
      } else if offline or item.ecosystem not in ["npm", "pypi", "crates", "go"] {
        rows = replace(rows, item, null)
      } else {
        yield item
      }
    }
  }
  let independent = [item for item in missing if item.ecosystem != "crates"]
  let completed = independent |> par-map(jobs: 8) { |item| fetch_one(item, sources, pacer, fixtures) } |> collect()
  for result in completed {
    let {item, version, ..} = result
    rows = replace(rows, item, version)
    let key = latest_cache_key(item.ecosystem, latest_source(item.ecosystem, sources), item.name, item.locked)
    latest_entries = latest_entries.set(key, {version, fetched_at: now})
  }

  for item in missing {
    continue unless item.ecosystem == "crates"
    let response = registry.latest(item.ecosystem, item.name, sources, current_pacer, fixtures)
    let outcome: registry.LatestOutcome? = if let Ok(value) = response { value } else { null }
    let version = outcome?.version
    if outcome != null { current_pacer = outcome.pacer }
    rows = replace(rows, item, version)
    let key = latest_cache_key(item.ecosystem, latest_source(item.ecosystem, sources), item.name, item.locked)
    latest_entries = latest_entries.set(key, {version, fetched_at: now})
  }

  var updated = cache.set("latest", latest_entries)
  if ! aged.is_empty() { updated = updated.set("npm_releases", release_entries) }
  Ok(Resolution(results: rows, cache: updated, pacer: current_pacer))
}

## Validate a fetched package size and key it by the requested version.
export pure fetched(
  ecosystem: Str,
  name: Str,
  version: Str,
  size: catalog.PackageSize?,
) -> Result[Map[Str, catalog.PackageSize], Error] {
  guard let value = size else { fail f"{ecosystem} size of {name} could not be read" }
  let result: Map[Str, catalog.PackageSize] = {}
  Ok(result.set(version, value))
}
