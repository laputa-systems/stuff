##! Enrich tracked dependency inventories with registry and OSV observations.
use audit_catalog as catalog
use audit_latest as latest
use audit_publications as publications
use audit_registry as registry
use audit_vulns as vulns
use casefold
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_model as model
use fleet.intent

type Object = Map[Str, Any]

type Item = {purl: Str, component: Str, ecosystem: Str, name: Str, version: Str, registry: Bool}

## Offline observations and optional replacements for the Python fetcher hooks.
export type Fixtures = {
  latest_replies: List[publications.Reply],
  crate_replies: List[publications.Reply],
  source_replies: List[publications.Reply],
  size_replies: List[publications.Reply],
  osv: List[Any],
  latest_overrides: List[latest.Override]?,
  source_overrides: List[publications.SourceRow]?,
  size_overrides: List[publications.SizeRow]?,
  mirror: Map[Str, Any],
}

## Final report and shared crates.io pacing state.
export type Outcome = {report: enrichment.EnrichReport, pacer: publications.Pacer}

pure field(row: Object, key: Str) -> Any { intent.field(row, key) }

pure api_ecosystem(value: Str) -> Str? {
  if value == "cargo" {
    "crates"
  } else if value == "pypi" {
    "pypi"
  } else if value == "npm" {
    "npm"
  } else if value == "golang" {
    "go"
  } else {
    null
  }
}

pure selected_data(data: graph.Graph, selected: List[Str]?) -> List[model.RepositoryData] {
  let names = if selected == null { null } else { set.from([casefold.fold(name) for name in selected]) }
  [row.value for row in data.repositories if names == null or casefold.fold(row.key) in names]
}

pure items(data: List[model.RepositoryData]) -> List[Item] {
  var found: Map[Str, Item] = {}
  for repository in data {
    let components: Map[Str, model.Component] = {item.purl: item for item in repository.components}
    for instance in repository.instances {
      continue when instance.purl in found
      guard let component = components.get(instance.component) else { continue }
      guard let ecosystem = api_ecosystem(component.ecosystem) else { continue }
      guard let version = instance.version else { continue }
      let is_registry = ecosystem in ["crates", "pypi", "npm"] and instance.source_kind == "registry" and ! instance.first_party
      found = found.set(
        instance.purl,
        Item(purl: instance.purl, component: component.purl, ecosystem:, name: component.name, version:, registry: is_registry),
      )
    }
  }

  [found.get(key)? for key in found.keys() |> sort |> collect()]
}

pure source_for(sources: registry.RegistrySources, ecosystem: Str) -> Str {
  let value = if ecosystem == "crates" {
    sources.cargo
  } else if ecosystem == "npm" {
    sources.npm
  } else if ecosystem == "pypi" {
    sources.python
  } else {
    return "https://proxy.golang.org"
  }
  if value == null or value == "" { "public" } else { value }
}

pure package_identity(ecosystem: Str, name: Str) -> Str { ecosystem + "\0" + name }

pure version_key(ecosystem: Str, name: Str, version: Str) -> Str { package_identity(ecosystem, name) + "\0" + version }

pure mirror_fixture(url: Str, responses: Map[Str, Any]) -> Result[Map[Str, List[Str]], Error] {
  let catalog_url = catalog.mirror_catalog_url(url)?
  guard let document = responses.get(catalog_url) else {
    let safe = model.redact_url(catalog_url, drop_query_and_fragment: true)
    fail f"{safe} could not be read"
  }
  catalog.parse_mirror_catalog(catalog_url, document)
}

## Enrich selected repositories using explicit state, time, registry sources and optional offline fixtures.
export proc enrich(
  data: graph.Graph,
  selected: List[Str]?,
  offline: Bool,
  refresh: Bool,
  cache_path: Path,
  now: Float,
  sources: registry.RegistrySources,
  pacer: publications.Pacer,
  fixtures: Fixtures?,
) [fs, net, time, error, io] -> Result[Outcome, Error] {
  let cache = enrichment.load_cache(cache_path)?
  let repositories = selected_data(data, selected)
  let candidates = items(repositories)
  let pending = [
    item
    for item in candidates
    if ! offline and (refresh or item.purl not in cache.results or ! enrichment.is_fresh(
      cache.results.get(item.purl) ?? {},
      now,
    ) or ! (field(cache.results.get(item.purl) ?? {}, "upstream_checked") is true))
  ]
  let has_latest_override = fixtures != null and fixtures.latest_overrides != null
  let has_source_override = fixtures != null and fixtures.source_overrides != null
  let has_size_override = fixtures != null and fixtures.size_overrides != null
  var unsourced: Map[Str, publications.Package] = {}
  let unsized: List[Item] = collect {
    for item in candidates {
      if ! offline and (has_source_override or ! has_latest_override) and item.ecosystem in ["crates", "pypi", "npm"] and (refresh or item.component not in cache.sources) {
        unsourced = unsourced.set(item.component, publications.Package(ecosystem: item.ecosystem, name: item.name))
      }

      let old: Object? = if let Ok(value) = cache.results.get(item.purl) { value } else { null }
      if ! offline and (has_size_override or ! has_latest_override) and item.registry and (refresh or enrichment.needs_size(
        item.ecosystem,
        old,
      )) {
        yield item
      }
    }
  }
  var crate_names: Set[Str] = set.empty()
  if ! has_latest_override {
    for item in pending { if item.ecosystem == "crates" { crate_names = crate_names.add(item.name) } }
  }

  if ! has_source_override {
    for entry in unsourced { if entry.value.ecosystem == "crates" { crate_names = crate_names.add(entry.value.name) } }
  }

  let crate_replies = fixtures?.crate_replies
  let latest_replies = fixtures?.latest_replies
  let source_replies = fixtures?.source_replies
  let size_replies = fixtures?.size_replies
  let observations = fixtures?.osv
  let overrides = fixtures?.latest_overrides
  var current_pacer = pacer
  var errors = []
  var crates: Map[Str, publications.CrateRecord?] = {}
  if ! crate_names.is_empty() {
    let result = publications.resolve_crates(crate_names.to_list() |> sort |> collect(), current_pacer, crate_replies)?
    current_pacer = result.pacer
    if let problem = result.error {
      errors += [problem]
    } else {
      for row in result.rows { crates = crates.set(row.name, row.record) }
    }
  }

  var latest_values: Map[Str, Str?] = {}
  var latest_sources: Map[Str, Str] = {}
  var unresolved: Set[Str] = set.empty()
  var latest_items: Map[Str, latest.LockedDependency] = {}
  let public = registry.RegistrySources(cargo: null, npm: null, python: null)
  for item in pending {
    let package_key = package_identity(item.ecosystem, item.name)
    if package_key not in latest_items {
      latest_items = latest_items.set(
        package_key,
        latest.LockedDependency(
          ecosystem: item.ecosystem,
          name: item.name,
          locked: item.version,
          direct: true,
          release_policy: null,
        ),
      )
    }
  }

  let upstream: List[latest.LockedDependency] = collect {
    for entry in latest_items {
      let item = entry.value
      if item.ecosystem == "crates" and ! has_latest_override {
        if item.name not in crates {
          unresolved = unresolved.add(entry.key)
          continue
        }

        let record = crates.get(item.name) ?? null
        latest_values = latest_values.set(entry.key, record?.latest)
        latest_sources = latest_sources.set(entry.key, "public")
      } else {
        yield item
      }
    }
  }
  if ! upstream.is_empty() {
    let found = latest.resolve_latest(upstream, false, true, {}, now, null, current_pacer, latest_replies, overrides)?
    current_pacer = found.pacer
    for row in found.results {
      let id = package_identity(row.ecosystem, row.name)
      latest_values = latest_values.set(id, row.version)
      latest_sources = latest_sources.set(id, source_for(public, row.ecosystem))
    }
  }

  if ! has_latest_override {
    let missing: List[latest.LockedDependency] = collect {
      for entry in latest_items {
        let item = entry.value
        continue when entry.key in unresolved
        let old = latest_values.get(entry.key) ?? null
        let previous = latest_sources.get(entry.key) ?? ""
        yield item when old == null and source_for(sources, item.ecosystem) != previous
      }
    }
    if ! missing.is_empty() {
      let result = latest.resolve_latest(missing, false, true, {}, now, sources, current_pacer, latest_replies, null)?
      current_pacer = result.pacer
      for row in result.results {
        let id = package_identity(row.ecosystem, row.name)
        latest_values = latest_values.set(id, row.version)
        latest_sources = latest_sources.set(id, source_for(sources, row.ecosystem))
      }
    }
  }

  var advisory_map: Map[Str, List[Object]] = {}
  var vuln_error = null
  if ! pending.is_empty() {
    let queries = [
      vulns.Candidate(ecosystem: item.ecosystem, name: item.name, locked: item.version)
      for item in pending
    ]
    let response = vulns.resolve(queries, false, true, {}, now, observations)
    if let Ok(result) = response {
      for row in result.results {
        let item = row.candidate
        advisory_map = advisory_map.set(version_key(item.ecosystem, item.name, item.locked), row.advisories)
      }
    } else if let Err(problem) = response {
      vuln_error = problem.message
    }
  }

  if ! unresolved.is_empty() and errors.is_empty() {
    errors += [f"crates.io returned no data for {unresolved.len()} crates; run enrich again"]
  }

  var results = cache.results
  for item in pending {
    let old = results.get(item.purl) ?? {}
    if let problem = vuln_error {
      results = results.set(item.purl, old.set("vuln_error", problem))
      continue
    }

    let id = package_identity(item.ecosystem, item.name)
    continue when id in unresolved
    let origin: Str? = if let Ok(value) = latest_sources.get(id) { value } else { null }
    let entry: Object = {
      latest: latest_values.get(id) ?? null,
      latest_source: origin,
      upstream_checked: true,
      vulns: advisory_map.get(version_key(item.ecosystem, item.name, item.version)) ?? [],
      fetched_at: now,
    }
    results = results.set(item.purl, if "size" in old { entry.set("size", field(old, "size")) } else { entry })
  }

  var found_sources: Map[Str, List[Str]] = {}
  for entry in crates {
    found_sources = found_sources.set(
      package_identity("crates", entry.key),
      if entry.value == null {
        []
      } else {
        entry.value.urls
      },
    )
  }

  let other_packages: List[publications.Package] = [
    entry.value
    for entry in unsourced
    if entry.value.ecosystem != "crates" or has_source_override
  ]
  if ! other_packages.is_empty() {
    let source_rows = if fixtures != null and fixtures.source_overrides != null {
      fixtures.source_overrides
    } else {
      publications.resolve_source_urls(other_packages, source_replies)?
    }
    for row in source_rows {
      found_sources = found_sources.set(package_identity(row.package.ecosystem, row.package.name), row.urls)
    }
  }

  var source_urls = cache.sources
  var sources_fetched = 0
  for entry in unsourced {
    let id = package_identity(entry.value.ecosystem, entry.value.name)
    if let Ok(urls) = found_sources.get(id) {
      source_urls = source_urls.set(entry.key, urls)
      sources_fetched += 1
    }
  }

  let unresolved_sources = unsourced.len() - sources_fetched
  if unresolved_sources > 0 { errors += [f"{unresolved_sources} package source lookups failed; run enrich again"] }
  var sizes_fetched = 0
  if ! unsized.is_empty() {
    let packages = [
      publications.Versioned(ecosystem: item.ecosystem, name: item.name, version: item.version)
      for item in unsized
    ]
    var size_rows: List[publications.SizeRow] = []
    if fixtures != null and fixtures.size_overrides != null {
      size_rows = fixtures.size_overrides
    } else {
      let result = publications.resolve_sizes(packages, current_pacer, size_replies)?
      current_pacer = result.pacer
      size_rows = result.rows
    }

    for item in unsized {
      let matching = [
        row
        for row in size_rows
        if row.package.ecosystem == item.ecosystem and row.package.name == item.name and row.package.version == item.version
      ]
      if ! matching.is_empty() {
        results = results.set(
          item.purl,
          (results.get(item.purl) ?? {}).set("size", enrichment.size_dict(matching[-1].size)),
        )
        sizes_fetched += 1
      }
    }
  }

  if unsized.len() > sizes_fetched {
    let missed = unsized.len() - sizes_fetched
    errors += [f"{missed} package size lookups failed; run enrich again"]
  }

  let fetched_at = if ! pending.is_empty() and vuln_error == null { now } else { cache.fetched_at }
  var mirrors = cache.mirror
  var fetched_mirror = false
  if ! offline and ((fixtures != null and ! fixtures.mirror.is_empty()) or ! has_latest_override) {
    let targets: List[Str?] = [sources.cargo, sources.npm, sources.python]
    let ecosystems = ["cargo", "npm", "pypi"]
    for index, origin in targets {
      guard let url = origin else { continue }
      let fetched: Result[Map[Str, List[Str]], Error] = if fixtures == null {
        catalog.read_mirror_catalog(url)
      } else {
        mirror_fixture(url, fixtures.mirror)
      }
      if let Ok(packages) = fetched {
        mirrors = mirrors.set(ecosystems[index], enrichment.MirrorCatalog(url:, fetched_at: now, packages:))
        fetched_mirror = true
      } else if let Err(problem) = fetched {
        errors += [problem.message]
      }
    }
  }

  if ! pending.is_empty() or sources_fetched > 0 or sizes_fetched > 0 or fetched_mirror {
    let document: Object = {fetched_at, results, sources: source_urls, mirror: enrichment.mirror_dict(mirrors)}
    enrichment.write_cache(cache.path, document)
  }

  if let problem = vuln_error { errors = [problem, @errors] }
  var checked = 0
  var stale = 0
  var unchecked = 0
  var vulnerable = 0
  var total = 0
  for repo in repositories {
    let components: Map[Str, model.Component] = {component.purl: component for component in repo.components}
    for instance in repo.instances {
      total += 1
      guard let component = components.get(instance.component) else {
        unchecked += 1
        continue
      }
      if api_ecosystem(component.ecosystem) == null or instance.version == null {
        unchecked += 1
        continue
      }

      guard let entry = results.get(instance.purl) else {
        unchecked += 1
        continue
      }
      guard let values = field(entry, "vulns").require(List[Any]) else {
        unchecked += 1
        continue
      }
      if ! enrichment.is_fresh(entry, now) {
        stale += 1
      } else {
        checked += 1
        if ! values.is_empty() { vulnerable += 1 }
      }
    }
  }

  let updated = enrichment.Enrichment(path: cache.path, fetched_at:, results:, sources: source_urls, mirror: mirrors)
  let report = enrichment.EnrichReport(
    cache: updated,
    fetched: pending.len(),
    checked:,
    stale:,
    not_checked: unchecked,
    vulnerable:,
    total:,
    sources_fetched:,
    sizes_fetched:,
    errors:,
  )
  Ok(Outcome(report:, pacer: current_pacer))
}
