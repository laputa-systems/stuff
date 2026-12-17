##! Dependency declarations and fleet-wide analysis.
use casefold
use dependency_graph as graph
use dependency_model as model
use dependency_roles as roles
use dependency_versions as versions
use fleet.intent

## One direct, non-local dependency declaration in a repository.
export type Declaration = {
  repository: Str,
  instance: model.Instance,
  component: model.Component,
  version: Str,
  scopes: Set[Str],
}

## Repositories using one version.
export type VersionUse = {version: Str, repositories: List[Str]}

## Outdated direct declarations of one component.
export type Outdated = {component: model.Component, latest: Str, uses: List[VersionUse]}

## Advisory information for one component version.
export type Vulnerable = {
  component: model.Component,
  version: Str,
  advisories: List[Str],
  latest: Str?,
  direct_in: List[Str],
  transitive_in: List[Str],
}

## Source of an alignment target.
export enum TargetBasis { ApprovedPin, Latest, NewestInUse, MostCommon }

## Version alignment of one component.
export type Split = {component: model.Component, target: Str, basis: TargetBasis, uses: List[VersionUse]}

## Role options and the packages used in each repository.
export type RoleUse = {role: roles.Role, options: Map[Str, List[Str]], packages: Map[Str, Map[Str, List[Str]]]}

## Per-repository totals for prioritization.
export type Scorecard = {
  repository: Str,
  vulnerable: Int,
  behind: Int,
  off_target: Int,
  mixed_roles: List[Str],
  off_preferred: List[Str],
}

pure ordered(values: Set[Str]) -> List[Str] {
  var result = []
  for value in values {
    var index = 0
    while index < result.len() and casefold.fold(result[index]) <= casefold.fold(value) { index += 1 }
    result = [@result[..index], value, @result[index..]]
  }

  result
}

pure declaration_version(instance: model.Instance) -> Str? {
  guard instance.purl.starts_with("pkg:docker/") else { return instance.version }
  let tag = instance.version ?? "latest"
  if "?" in instance.purl {
    let query = instance.purl.split("?")[1..].join("?")
    for pair in query.split("&") {
      let parts = pair.split("=")
      if parts[0] == "digest" and parts.len() > 1 and parts[1] != "" {
        return tag + "@" + (parts[1..].join("=").percent_decode(plus_as_space: false) ?? parts[1..].join("="))
      }
    }
  }

  tag
}

## Collect direct non-local declarations, combining scopes of repeated edges.
export pure declarations(data: graph.Graph) -> List[Declaration] {
  var by_repo: Map[Str, Map[Str, Declaration]] = {}
  for {key: repository, value: snapshot} in data.repositories {
    let projects = set.from([item.id for item in snapshot.projects])
    var found: Map[Str, Declaration] = {}
    for edge in snapshot.edges {
      continue unless edge.relation == "direct" and edge.from_id in projects
      guard let instance = data.instances.get(edge.to_id) else { continue }
      continue when instance.source_kind in ["path", "workspace"]
      guard let version = declaration_version(instance) else { continue }
      guard let component = data.components.get(instance.component) else { continue }
      let old = found.get(instance.id)
      let scopes = if let Ok(previous) = old { previous.scopes.add(edge.scope) } else { set.from([edge.scope]) }
      found = found.set(instance.id, {repository, instance, component, version, scopes})
    }

    by_repo = by_repo.set(repository, found)
  }

  let result: List[Declaration] = collect {
    for name in ordered(set.from(data.repositories.keys())) {
      let found = by_repo.get(name) ?? {}
      for id in (found.keys() |> sort |> collect()) { yield found.get(id)? }
    }
  }
  result
}

## List repositories tagged as forks.
export pure forks(data: graph.Graph) -> List[Str] {
  var names: Set[Str] = set.empty()
  for {key: name, value: _} in data.repositories {
    if "fork" in (data.tags.get(name) ?? []) { names = names.add(name) }
  }

  ordered(names)
}

## Exclude declarations in fork repositories.
export pure owned(data: graph.Graph, found: List[Declaration]) -> List[Declaration] {
  let upstream = set.from(forks(data))
  [item for item in found if item.repository not in upstream]
}

## Options which have at least one repository using them.
export pure in_use(row: RoleUse) -> List[Str] { [entry.key for entry in row.options if ! entry.value.is_empty()] }

pure chosen(row: RoleUse) -> Map[Str, Set[Str]] {
  var result: Map[Str, Set[Str]] = {}
  for {key: option, value: repositories} in row.options {
    for repository in repositories {
      if repository not in row.role.exceptions {
        result = result.set(repository, (result.get(repository) ?? set.empty()).add(option))
      }
    }
  }

  result
}

## Repositories choosing incompatible role options.
export pure overlapping(row: RoleUse) -> List[Str] {
  let choices = chosen(row)
  ordered(set.from([entry.key for entry in choices if entry.value.len() > 1 and ! roles.allows(row.role, entry.value)]))
}

## Repositories choosing options outside the preferred combination.
export pure off_preferred(row: RoleUse) -> List[Str] {
  guard let preferred = row.role.preferred else { return [] }
  let choices = chosen(row)
  ordered(
    set.from(
      [
        entry.key
        for entry in choices
        if entry.value != set.from([preferred]) and ! roles.allows(row.role, entry.value)
      ],
    ),
  )
}

pure role_before(a: RoleUse, b: RoleUse) -> Bool {
  let am = overlapping(a).len()
  let bm = overlapping(b).len()
  return am > bm when am != bm
  let ao = off_preferred(a).len()
  let bo = off_preferred(b).len()
  return ao > bo when ao != bo
  let ai = in_use(a).len()
  let bi = in_use(b).len()
  return ai > bi when ai != bi
  a.role.name < b.role.name
}

## Group direct declarations by curated role and option.
export pure role_uses(policy: List[roles.Role], found: List[Declaration]) -> List[RoleUse] {
  var result: List[RoleUse] = []
  for role in policy {
    var options: Map[Str, List[Str]] = {}
    var packages: Map[Str, Map[Str, List[Str]]] = {}
    for {key: option, value: names} in role.options {
      var repositories: Set[Str] = set.empty()
      for item in found {
        continue unless item.component.ecosystem == role.ecosystem and item.component.name in names
        repositories = repositories.add(item.repository)
        let repo = packages.get(item.repository) ?? {}
        let present = set.from(repo.get(option) ?? [])
        packages = packages.set(
          item.repository,
          repo.set(option, present.add(item.component.name) |> sort |> collect()),
        )
      }

      options = options.set(option, ordered(repositories))
    }

    let row: RoleUse = RoleUse(role:, options:, packages:)
    var index = 0
    while index < result.len() and ! role_before(row, result[index]) { index += 1 }
    result = [@result[..index], row, @result[index..]]
  }

  result
}

## Extract a comparable release from a version string.
export pure release(ecosystem: Str, value: Str) -> List[Str]? {
  return versions.release(value) when ecosystem == "pypi"
  let source = if value.starts_with("v") { value[1..] } else { value }
  return null unless rx"^[0-9]+(?:\.|$)".matches(source)
  let result: List[Str] = collect {
    for piece in source.split(".") {
      let digits = rx"^([0-9]+)".captures(piece)
      break when digits.is_empty()
      yield rx"^0+([0-9])".replace(digits[1], with: "$1")
      break when digits[1] != piece
    }
  }
  if result.is_empty() { null } else { result }
}

pure number_compare(a: Str, b: Str) -> Int {
  let aa = rx"^0+".replace(a, with: "")
  let bb = rx"^0+".replace(b, with: "")
  if aa.byte_len() != bb.byte_len() { return if aa.byte_len() < bb.byte_len() { -1 } else { 1 } }
  if aa == bb { 0 } else if aa < bb { -1 } else { 1 }
}

pure compare(ecosystem: Str, a: Str, b: Str) -> Int {
  let valid_a = release(ecosystem, a) != null
  let valid_b = release(ecosystem, b) != null
  return if valid_a { 1 } else { -1 } when valid_a != valid_b
  return 0 unless valid_a
  return versions.order(a, b) ?? 0 when ecosystem == "pypi"
  let left = release(ecosystem, a) ?? []
  let right = release(ecosystem, b) ?? []
  let length = if left.len() > right.len() { left.len() } else { right.len() }
  for index in range(length) {
    let x = if index < left.len() { left[index] } else { "0" }
    let y = if index < right.len() { right[index] } else { "0" }
    let comparison = number_compare(x, y)
    return comparison when comparison != 0
  }

  let aa = a.split("@")[0].split("+")[0].split("-")
  let bb = b.split("@")[0].split("+")[0].split("-")
  return 1 when aa.len() == 1 and bb.len() > 1
  return -1 when bb.len() == 1 and aa.len() > 1
  return 0 when aa.len() == 1
  let ap = aa[1..].join("-").split(".")
  let bp = bb[1..].join("-").split(".")
  let size = if ap.len() > bp.len() { ap.len() } else { bp.len() }
  for index in range(size) {
    return -1 when index >= ap.len()
    return 1 when index >= bp.len()
    let x = ap[index]
    let y = bp[index]
    let xn = rx"^[0-9]+$".matches(x)
    let yn = rx"^[0-9]+$".matches(y)
    if xn and yn {
      let c = number_compare(x, y)
      return c when c != 0
    } else if xn != yn {
      return if xn { -1 } else { 1 }
    } else if x != y {
      return if x < y { -1 } else { 1 }
    }
  }

  0
}

## True when both versions are comparable and the current one precedes latest.
export pure is_behind(ecosystem: Str, current: Str, latest: Str) -> Bool {
  release(ecosystem, current) != null and release(ecosystem, latest) != null and compare(ecosystem, current, latest) < 0
}

pure latest(enrichment: Map[Str, intent.Object], item: model.Instance) -> Str? {
  let entry = enrichment.get(item.purl) ?? {}
  let value = entry.get("latest") ?? null
  if let Ok(text) = value.require(Str) { text } else { null }
}

type Target = {version: Str, basis: TargetBasis}

pure key(component: model.Component) -> Str { component.ecosystem + "\0" + component.name }

pure latest_targets(found: List[Declaration], enrichment: Map[Str, intent.Object]) -> Map[Str, Target] {
  var candidates: Map[Str, Set[Str]] = {}
  var published: Map[Str, Set[Str]] = {}
  var ecosystems: Map[Str, Str] = {}
  for item in found {
    let k = key(item.component)
    ecosystems = ecosystems.set(k, item.component.ecosystem)
    candidates = candidates.set(k, (candidates.get(k) ?? set.empty()).add(item.version))
    if let value = latest(enrichment, item.instance) {
      candidates = candidates.set(k, (candidates.get(k) ?? set.empty()).add(value))
      published = published.set(k, (published.get(k) ?? set.empty()).add(value))
    }
  }

  var result: Map[Str, Target] = {}
  for {key: k, value: releases} in published {
    let ecosystem = ecosystems.get(k) ?? ""
    var best = ""
    var initial = true
    for value in candidates.get(k) ?? set.empty() {
      let relation = compare(ecosystem, value, best)
      if initial or relation > 0 or (relation == 0 and value > best) {
        best = value
        initial = false
      }
    }

    result = result.set(k, {version: best, basis: if best in releases { .Latest } else { .NewestInUse }})
  }

  result
}

pure uses(component: model.Component, values: Map[Str, Set[Str]]) -> List[VersionUse] {
  var result: List[VersionUse] = []
  for {key: version, value: repositories} in values {
    let row: VersionUse = VersionUse(version:, repositories: ordered(repositories))
    var index = 0
    while index < result.len() and compare(component.ecosystem, version, result[index].version) <= 0 { index += 1 }
    result = [@result[..index], row, @result[index..]]
  }

  result
}

## Count repository uses in an outdated row.
export pure outdated_repositories(row: Outdated) -> Int {
  var result = 0
  for item in row.uses { result += item.repositories.len() }
  result
}

## Collect and rank direct dependencies behind their newest known release.
export pure outdated(found: List[Declaration], enrichment: Map[Str, intent.Object]) -> List[Outdated] {
  let targets = latest_targets(found, enrichment)
  var components: Map[Str, model.Component] = {}
  var grouped: Map[Str, Map[Str, Set[Str]]] = {}
  for item in found {
    let k = key(item.component)
    guard let target = targets.get(k) else { continue }
    continue unless is_behind(item.component.ecosystem, item.version, target.version)
    if k not in components { components = components.set(k, item.component) }
    let group = grouped.get(k) ?? {}
    grouped = grouped.set(k, group.set(item.version, (group.get(item.version) ?? set.empty()).add(item.repository)))
  }

  var result: List[Outdated] = []
  for {key: k, value: by_version} in grouped {
    let component = components.get(k)?
    let row: Outdated = Outdated(component:, latest: targets.get(k)?.version, uses: uses(component, by_version))
    var index = 0
    while index < result.len() and (outdated_repositories(result[index]) > outdated_repositories(row) or (outdated_repositories(
      result[index],
    ) == outdated_repositories(row) and casefold.fold(result[index].component.name) <= casefold.fold(row.component.name))) {
      index += 1
    }

    result = [@result[..index], row, @result[index..]]
  }

  result
}

## Repositories whose version differs from a split's target.
export pure off_target(row: Split) -> List[Str] {
  collect {
    for item in row.uses { if item.version != row.target { for repository in item.repositories { yield repository } } }
  }
}

pure fallback(component: model.Component, entries: List[VersionUse]) -> Target {
  var selected: VersionUse? = null
  for item in entries {
    continue when release(component.ecosystem, item.version) == null
    if let old = selected {
      let order = compare(component.ecosystem, item.version, old.version)
      if order > 0 or (order == 0 and (item.repositories.len() > old.repositories.len() or (item.repositories.len() == old.repositories.len() and item.version > old.version))) {
        selected = item
      }
    } else {
      selected = item
    }
  }

  if let item = selected { return {version: item.version, basis: .NewestInUse} }
  var best = entries[0]
  for item in entries[1..] {
    if item.repositories.len() > best.repositories.len() or (item.repositories.len() == best.repositories.len() and item.version > best.version) {
      best = item
    }
  }

  {version: best.version, basis: .MostCommon}
}

## Find version splits, respecting approved GitHub pins and ignoring Alpine.
export pure splits(found: List[Declaration], enrichment: Map[Str, intent.Object], pins: Map[Str, Str]) -> List[Split] {
  let targets = latest_targets(found, enrichment)
  var components: Map[Str, model.Component] = {}
  var grouped: Map[Str, Map[Str, Set[Str]]] = {}
  for item in found {
    continue when item.component.ecosystem == "apk"
    let name = item.component.name.split("?")[0]
    let id = if item.component.ecosystem == "docker" { "pkg:docker/" + name } else { item.component.purl }
    if id not in components {
      components = components.set(
        id,
        {purl: id, ecosystem: item.component.ecosystem, name, display_name: item.component.display_name.split("?")[0]},
      )
    }

    let group = grouped.get(id) ?? {}
    grouped = grouped.set(id, group.set(item.version, (group.get(item.version) ?? set.empty()).add(item.repository)))
  }

  var result: List[Split] = []
  for {key: id, value: group} in grouped {
    let component = components.get(id)?
    let entries = uses(component, group)
    var repositories: Set[Str] = set.empty()
    for entry in entries { for name in entry.repositories { repositories = repositories.add(name) } }
    var pin = null
    if component.ecosystem == "github" { if let Ok(value) = pins.get(component.name) { pin = value } }
    var target: Target = Target("", .MostCommon)
    if let value = pin {
      continue when group.len() == 1 and value in group
      target = {version: value, basis: .ApprovedPin}
    } else {
      continue when group.len() < 2 or repositories.len() < 2
      target = targets.get(key(component)) ?? fallback(component, entries)
    }

    let row: Split = Split(component:, target: target.version, basis: target.basis, uses: entries)
    var index = 0
    while index < result.len() {
      let existing = result[index]
      let a = set.from(off_target(existing)).len()
      let b = set.from(off_target(row)).len()
      break when a < b or (a == b and (existing.uses.len() < row.uses.len() or (existing.uses.len() == row.uses.len() and casefold.fold(
        existing.component.name,
      ) > casefold.fold(row.component.name))))
      index += 1
    }

    result = [@result[..index], row, @result[index..]]
  }

  result
}

## Remove split work already covered by upgrading outdated dependencies.
export pure drift(split_rows: List[Split], outdated_rows: List[Outdated]) -> List[Split] {
  var moved: Map[Str, Set[Str]] = {}
  for row in outdated_rows {
    let k = key(row.component)
    var repositories = moved.get(k) ?? set.empty()
    for item in row.uses { for name in item.repositories { repositories = repositories.add(name) } }
    moved = moved.set(k, repositories)
  }

  var result: List[Split] = []
  for row in split_rows {
    if row.basis != .Latest and row.basis != .NewestInUse {
      result += [row]
      continue
    }

    let covered = moved.get(key(row.component)) ?? set.empty()
    let entries: List[VersionUse] = collect {
      for item in row.uses {
        let names = if item.version == row.target {
          item.repositories
        } else {
          [name for name in item.repositories if name not in covered]
        }
        yield {version: item.version, repositories: names} unless names.is_empty()
      }
    }
    let trimmed: Split = Split(component: row.component, target: row.target, basis: row.basis, uses: entries)
    if ! off_target(trimmed).is_empty() { result += [trimmed] }
  }

  result
}

pure advisory_ids(entry: intent.Object) -> List[Str] {
  let raw = entry.get("vulns") ?? null
  guard let items = raw.require(List[Any]) else { return [] }
  let result: List[Str] = collect {
    for item in items {
      if let Ok(record) = item.require(intent.Object) {
        let id = record.get("id") ?? null
        if let Ok(text) = id.require(Str) {
          yield text
        } else if let Ok(number) = id.require(Int) {
          yield f"{number}"
        } else if let Ok(flag) = id.require(Bool) {
          yield if flag { "True" } else { "False" }
        } else if id == null {
          yield "None"
        }
      }
    }
  }
  result |> sort |> collect()
}

## Group advisories, distinguishing direct and transitive repository uses.
export pure vulnerable(
  data: graph.Graph,
  found: List[Declaration],
  enrichment: Map[Str, intent.Object],
) -> List[Vulnerable] {
  var direct: Map[Str, Set[Str]] = {}
  for item in found {
    direct = direct.set(item.instance.purl, (direct.get(item.instance.purl) ?? set.empty()).add(item.repository))
  }

  var everywhere: Map[Str, Set[Str]] = {}
  for {key: id, value: item} in data.instances {
    var repositories = everywhere.get(item.purl) ?? set.empty()
    for name in data.instance_repositories.get(id) ?? set.empty() { repositories = repositories.add(name) }
    everywhere = everywhere.set(item.purl, repositories)
  }

  var rows: Map[Str, Vulnerable] = {}
  var seen: Set[Str] = set.empty()
  for {key: _, value: item} in data.instances {
    guard let version = item.version else { continue }
    continue when item.purl in seen
    seen = seen.add(item.purl)
    let advisories = advisory_ids(enrichment.get(item.purl) ?? {})
    continue when advisories.is_empty()
    guard let component = data.components.get(item.component) else { continue }
    let k = key(component) + "\0" + version
    let old = rows.get(k)
    var declared = direct.get(item.purl) ?? set.empty()
    var locked = everywhere.get(item.purl) ?? set.empty()
    var ids = set.from(advisories)
    var first = component
    var newest = latest(enrichment, item)
    if let Ok(previous) = old {
      first = previous.component
      for name in previous.direct_in { declared = declared.add(name) }
      for name in previous.transitive_in { locked = locked.add(name) }
      for id in previous.advisories { ids = ids.add(id) }
      if previous.latest != null { newest = previous.latest }
    }

    locked = set.from([name for name in locked if name not in declared])
    rows = rows.set(
      k,
      {
        component: first,
        version,
        advisories: ids |> sort |> collect(),
        latest: newest,
        direct_in: ordered(declared),
        transitive_in: ordered(locked),
      },
    )
  }

  var result: List[Vulnerable] = []
  for {key: _, value: row} in rows {
    var index = 0
    while index < result.len() {
      let current = result[index]
      let a = current.direct_in.len()
      let b = row.direct_in.len()
      let c = a + current.transitive_in.len()
      let d = b + row.transitive_in.len()
      break when a < b or (a == b and (c < d or (c == d and casefold.fold(current.component.name) > casefold.fold(
        row.component.name,
      ))))
      index += 1
    }

    result = [@result[..index], row, @result[index..]]
  }

  result
}

pure count(values: Map[Str, Int], name: Str) -> Map[Str, Int] { values.set(name, (values.get(name) ?? 0) + 1) }

pure append_name(values: Map[Str, List[Str]], name: Str, role: Str) -> Map[Str, List[Str]] {
  values.set(name, [@values.get(name) ?? [], role])
}

pure card_before(a: Scorecard, b: Scorecard) -> Bool {
  guard a.vulnerable == b.vulnerable else { return a.vulnerable > b.vulnerable }
  return a.behind > b.behind when a.behind != b.behind
  return a.off_target > b.off_target when a.off_target != b.off_target
  let ac = a.mixed_roles.len() + a.off_preferred.len()
  let bc = b.mixed_roles.len() + b.off_preferred.len()
  return ac > bc when ac != bc
  casefold.fold(a.repository) < casefold.fold(b.repository)
}

## Rank repositories by vulnerabilities, outdated dependencies and alignment work.
export pure scorecards(
  repositories: List[Str],
  outdated_rows: List[Outdated],
  vulnerable_rows: List[Vulnerable],
  split_rows: List[Split],
  role_rows: List[RoleUse],
) -> List[Scorecard] {
  var vulns: Map[Str, Int] = {}
  var behind: Map[Str, Int] = {}
  var targets: Map[Str, Int] = {}
  var mixed: Map[Str, List[Str]] = {}
  var preferred: Map[Str, List[Str]] = {}
  for row in vulnerable_rows { for name in set.from(row.direct_in + row.transitive_in) { vulns = count(vulns, name) } }
  for row in outdated_rows { for item in row.uses { for name in item.repositories { behind = count(behind, name) } } }
  for row in split_rows { for name in set.from(off_target(row)) { targets = count(targets, name) } }
  for row in role_rows {
    for name in overlapping(row) { mixed = append_name(mixed, name, row.role.name) }
    for name in off_preferred(row) { preferred = append_name(preferred, name, row.role.name) }
  }

  var result: List[Scorecard] = []
  for name in repositories {
    let row: Scorecard = Scorecard(
      repository: name,
      vulnerable: vulns.get(name) ?? 0,
      behind: behind.get(name) ?? 0,
      off_target: targets.get(name) ?? 0,
      mixed_roles: mixed.get(name) ?? [] |> sort |> collect(),
      off_preferred: preferred.get(name) ?? [] |> sort |> collect(),
    )
    var index = 0
    while index < result.len() and ! card_before(row, result[index]) { index += 1 }
    result = [@result[..index], row, @result[index..]]
  }

  result
}
