##! Determine which direct dependencies can be upgraded under local constraints.
use audit_cache as cache
use audit_cargo as cargo
use audit_collection as collection
use audit_constraints as constraints
use audit_latest as latest
use audit_manifests as manifests
use audit_publications as publications
use audit_registry as registry
use audit_sandbox as sandbox
use audit_sources as sources
use breaking_upgrades
use casefold
use finding
use fleet.cache as files
use fleet.intent
use python_standard
use registry_policy
use typescript_stack

type Object = Map[Str, Any]

type Package = latest.LockedDependency

type Source = registry.RegistrySources

type Versions = Map[Str, Str]

type Release = {release: registry.CrateRelease?, entries: Object, pacer: publications.Pacer}

## Rule findings and the compatible manifest changes needed by the relock sandbox.
export type Review = {findings: List[finding.Finding], upgrades: Versions, cache: Object}

pure name_key(eco: Str, name: Str) -> Str {
  if eco == "crates" {
    manifests.normalize_rust(name)
  } else if eco == "pypi" {
    manifests.normalize_python(name)
  } else {
    casefold.fold(name)
  }
}

## Name the npm packages an upgrade must leave at their current version.
export pure held_npm(ignored: List[Str], frontend: Versions) -> List[Str] {
  let found = [rx"^audit-upgrades:npm:(.+)$".captures(rule) for rule in ignored]
  [@frontend.keys(), @[parts[1] for parts in found if ! parts.is_empty()]]
}

pure selected(items: List[Package], skipped: sources.Names, ignored: List[Str], frontend: Versions) -> List[Package] {
  var skip = skipped
  let managed = [casefold.fold(name) for name in frontend.keys()]
  skip = skip.set("npm", set.from((skip.get("npm") ?? set.from([])).to_list() + managed))
  for rule in ignored {
    let parts = rx"^audit-upgrades:(pypi|npm|crates|go):([A-Za-z0-9@_./+-]+)$".captures(rule)
    continue when parts.is_empty()
    let eco = parts[1]
    skip = skip.set(eco, (skip.get(eco) ?? set.from([])).add(name_key(eco, parts[2])))
  }

  [item for item in items if item.direct and name_key(item.ecosystem, item.name) not in (skip.get(item.ecosystem) ?? set.from(
    [],
  ))]
}

proc release_for(
  name: Str,
  version: Str,
  index: Str?,
  entries: Object,
  now: Float,
  pacer: publications.Pacer,
  replies: List[publications.Reply]?,
) -> Result[Release] {
  let key = (index ?? "public") + ":" + casefold.fold(name) + ":" + version
  if let Ok(entry) = intent.field(entries, key).require(Object) {
    if cache.fresh(intent.field(entry, "fetched_at"), now) {
      if let Ok(row) = intent.field(entry, "release").require(Object) {
        let rust = if let Ok(value) = intent.field(row, "rust_version").require(Str) { value } else { null }
        let requirements = intent.field(row, "requirements").require(List[List[Any]]) ?? []
        return Ok(Release(release: registry.CrateRelease(rust, requirements), entries:, pacer:))
      }
    }
  }

  let fetched = registry.crate_release(name, version, index, pacer, replies)?
  guard let release = fetched.release else { return Ok(Release(release: null, entries:, pacer: fetched.pacer)) }
  let value: Object = {rust_version: release.rust_version, requirements: release.requirements}
  let entry: Object = {release: value, fetched_at: now}
  Ok(Release(release:, entries: entries.set(key, entry), pacer: fetched.pacer))
}

pure order(item: Package) -> Str { item.ecosystem + ":" + casefold.fold(item.name) }

## Resolve each registry independently and carry its fresh results into the shared cache.
export proc review(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  document: Object,
  now: Float,
  configured: Source?,
  replies: List[publications.Reply]? = null,
  overrides: List[latest.Override]? = null,
) [fs, net, env, time, error, io] -> Result[Review, Error] {
  let locked = collection.collect_locked(root, repository, tags)?
  let skipped = sources.non_registry_names(root, python_standard.approved()?)?
  let direct = selected(locked.locked, skipped, ignored, typescript_stack.frontend_versions(repository)?)
  return Ok(Review(findings: [], upgrades: {}, cache: document)) when direct.is_empty()
  let registries = sources.dependency_registries(root)?
  let breaking = breaking_upgrades.current()?
  var groups: Map[Str, List[Package]] = {}
  var origins: Map[Str, Source?] = {}
  let keys: List[Str] = collect {
    for item in direct {
      let origin = sources.sources_for_dependency(item, configured, registries)
      let key = codec.encode("json", origin)?
      if key not in groups {
        yield key
        origins = origins.set(key, origin)
      }

      groups = groups.set(key, (groups.get(key) ?? []) + [item])
    }
  }
  var working = document
  var pacer = publications.Pacer(0)
  var resolved: Map[Str, Str?] = {}
  for key in keys {
    let result = latest.resolve_latest(
      groups.get(key)?,
      false,
      false,
      working,
      now,
      origins.get(key)?,
      pacer,
      replies,
      overrides,
    )?
    working = result.cache
    pacer = result.pacer
    for row in result.results { resolved = resolved.set(row.ecosystem + ":" + row.name, row.version) }
  }

  let dependencies = cargo.direct(root)?.dependencies
  let rust_reqs = constraints.rust_version_reqs(dependencies)
  let python = constraints.python_specifiers(manifests.python_direct(root)?.specs)
  let versions = constraints.rust_versions(root)?
  var releases = intent.field(working, "crate_releases").require(Object) ?? {}
  var upgrades: Versions = {}
  var unresolved: Set[Str] = set.empty()
  let findings: List[finding.Finding] = collect {
    for item in (direct |> sort-by(order) |> collect()) {
      let key = item.ecosystem + ":" + item.name
      guard let newest = resolved.get(key) ?? null else {
        unresolved = unresolved.add(key)
        continue
      }
      continue unless latest.outdated(item.locked, newest)
      var fixable = true
      var conflict = null
      var broken = null
      if item.ecosystem == "crates" {
        let name = manifests.normalize_rust(item.name)
        var change = false
        for dep in dependencies {
          continue unless manifests.normalize_rust(dep.name) == name
          guard let req = dep.version_req else { continue }
          continue when cargo.req_satisfies(req, newest)
          change = true
          if sandbox.requested(req, newest) == null { fixable = false }
        }

        if fixable {
          let origin = sources.sources_for_dependency(item, configured, registries)
          let result = release_for(item.name, newest, origin?.cargo, releases, now, pacer, replies)?
          releases = result.entries
          pacer = result.pacer
          if let release = result.release {
            let lowest = constraints.lowest_rust_version(versions, item.name)
            conflict = constraints.msrv_conflict(release.rust_version, lowest)
            if conflict == null { conflict = constraints.pin_conflict(release.requirements, rust_reqs)? }
          }
        }

        broken = breaking_upgrades.reason(breaking, item.name, item.locked, newest)
        fixable = fixable and conflict == null and broken == null
        if change and fixable { upgrades = upgrades.set(name, newest) }
      }

      if item.ecosystem == "pypi" {
        for spec in python.get(item.name) ?? [] {
          guard constraints.specifier_admits(spec, newest) else {
            fixable = false
            break
          }
        }
      }

      let reasons: List[Str] = collect {
        if let text = conflict { yield text }
        if let text = broken { yield text }
      }
      let blocker = if reasons.is_empty() { "" } else { "; manual because " + reasons.join("; ") }
      var row = finding.finding(
        repository,
        "audit-upgrades",
        null,
        f"{key} {item.locked} is outdated; latest is {newest}{blocker}",
        fixable:,
      )
      row.code = f"{key}@{newest}"
      yield row
    }

    for name in (unresolved.to_list() |> sort |> collect()) {
      yield finding.finding(
        repository,
        "audit-upgrades",
        null,
        f"could not resolve latest version for {name}",
        kind: "operational",
      )
    }
  }
  if ! releases.is_empty() { working = working.set("crate_releases", releases) }
  Ok(Review(findings:, upgrades:, cache: working))
}

## For every upgrade some repository must make by hand, list the repositories that can take it safely:
## their declared constraints admit it and it crosses no release in breaking-upgrades.toml.
export pure consumers(rows: List[finding.Finding]) -> List[Str] {
  var safe: Map[Str, Set[Str]] = {}
  var manual: Map[Str, Set[Str]] = {}
  for row in rows {
    guard row.rule == "audit-upgrades" else { continue }
    guard let target = row.code else { continue }
    if row.fixable {
      safe = safe.set(target, (safe.get(target) ?? set.empty()).add(row.repository))
    } else {
      manual = manual.set(target, (manual.get(target) ?? set.empty()).add(row.repository))
    }
  }

  collect {
    for target in intent.sorted(manual.keys()) {
      let blocked = manual[target]
      let ready = [name for name in intent.sorted((safe.get(target) ?? set.empty()).to_list()) if name not in blocked]
      let listed = if ready.is_empty() { "no repository" } else { ready.join(", ") }
      yield f"{target}: safe for {listed}; manual for {intent.sorted(blocked.to_list()).join(", ")}"
    }
  }
}

## Resolve upgrades against configured registries or public upstream for mirror planning.
export proc inspect(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  upstream: Bool,
) [fs, net, env, time, error, io] -> Result[Review, Error] {
  let path = files.file("audit.json")
  let session = cache.begin(path)
  let origin = if upstream { null } else { sources.configured_sources(root)? }
  let result = review(root, repository, tags, ignored, session.working, f"{time.now()}" as Float / 1000.0, origin)?
  cache.commit(path, session.original, result.cache)
  Ok(result)
}

## Keep the upgrade commands of ecosystems that have a fixable finding.
export proc repair_tasks(
  tasks: List[sandbox.UpgradeTask],
  findings: List[finding.Finding],
) [error] -> Result[List[sandbox.UpgradeTask], Error] {
  let ecosystems: Map[Str, Str] = {uv: "pypi", pnpm: "npm", cargo: "crates", go: "go"}
  var fixable: Set[Str] = set.empty()
  for row in findings {
    continue unless row.fixable
    guard let code = row.code else { fail f"fixable upgrade names no package: {row.message}" }
    fixable = fixable.add(code.split(":")[0])
  }
  let affected: List[sandbox.UpgradeTask] = collect {
    for item in tasks {
      guard let ecosystem = ecosystems.get(item.tool) else { fail f"upgrade tool {item.tool} has no ecosystem" }
      yield item when ecosystem in fixable
    }
  }
  Ok(affected)
}

## Prepare a validated file plan without running package managers in the checkout.
export proc plan(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
) [fs, net, process, env, time, error, io] -> Result[Versions, Error] {
  let tasks = sandbox.tasks(root, tags)?
  fail "nothing to upgrade" when tasks.is_empty()
  let reviewed = inspect(root, repository, tags, ignored, false)?
  let affected = repair_tasks(tasks, reviewed.findings)?
  return Ok({}) when affected.is_empty()
  let policy = registry_policy.current()?
  let temp = fs.tempdir()?
  defer { temp.close() }
  let work = temp.host_path()? / "sandbox" / root.name()
  let held = held_npm(ignored, typescript_stack.frontend_versions(repository)?)
  let result = sandbox.upgrade_with_locks(
    root,
    affected,
    work,
    false,
    reviewed.upgrades,
    policy.python_index,
    policy.npm_registry,
    held,
  )?
  sandbox.changed_plan(root, work, result.cargo_locks)
}
