##! Count dependency size and removal impact by language, scope and platform.

use audit_catalog as audit
use casefold
use dependency_enrichment as enrich
use dependency_graph as graph
use dependency_model as model
use dependency_world as world
use fleet.intent

## Number of largest packages or dependencies retained per language and variant.
export const TOP_PER_LANGUAGE = 12

## A display language and the source of its package size.
export type Language = {key: Str, label: Str, short: Str, unit: Str, measure: Str, sized: Bool}

## A target platform and its npm platform fields.
export type Platform = {key: Str, label: Str, os: Str?, cpu: Str?, libc: Str?}

## A platform and development-scope selection.
export type Variant = {platform: Str, dev: Bool}

## One grouped package version in a repository.
export type Package = {
  language: Str,
  ecosystem: Str,
  purl: Str,
  name: Str,
  version: Str?,
  bytes: Int?,
  kind: Str?,
  direct: Bool,
  dev_only: Bool,
  platforms: List[Str],
}

## Counts of sized and unsized packages.
export type Total = {bytes: Int, packages: Int, unknown: Int}

## The exclusive and shared impact of removing a direct dependency.
export type Dependency = {repository: Str, package: Package, frees: Map[Str, Total], shared: Map[Str, Total]}

## Lexicographic dependency rank, ordered from greatest impact to least.
export type DependencyRank = {a_bytes: Str, b_packages: Str, c_shared: Str, d_name: Str, e_repository: Str}

type PackageRank = {a_bytes: Str, b_name: Str, c_version: Str}

## Per-variant totals and the retained heaviest packages and dependencies.
export type Repository = {
  repository: Str,
  totals: Map[Str, Map[Str, Total]],
  heaviest: List[Package],
  dependencies: List[Dependency],
}

## Supported dependency language groups.
export const LANGUAGES = [
  Language(
    key: "npm",
    label: "TypeScript/JavaScript",
    short: "TS/JS",
    unit: "unpacked",
    measure: "npm unpacked size, the installed size",
    sized: true,
  ),
  Language(
    key: "cargo",
    label: "Rust",
    short: "Rust",
    unit: "crate archives",
    measure: "crates.io .crate archive, compressed",
    sized: true,
  ),
  Language(
    key: "pypi",
    label: "Python",
    short: "Python",
    unit: "wheel downloads",
    measure: "wheel download (macOS arm64, else Linux, else pure Python) or the sdist when there is no wheel",
    sized: true,
  ),
  Language(key: "go", label: "Go", short: "Go", unit: "", measure: "no size reported", sized: false),
  Language(
    key: "other",
    label: "Other",
    short: "Other",
    unit: "",
    measure: "no size reported (actions, images, system packages, toolchains)",
    sized: false,
  ),
]

## Supported platform selections.
export const PLATFORMS = [
  Platform(key: "darwin-arm64", label: "macOS arm64", os: "darwin", cpu: "arm64", libc: null),
  Platform(key: "linux-x64-musl", label: "Linux x64 (musl)", os: "linux", cpu: "x64", libc: "musl"),
  Platform(key: "linux-arm64-musl", label: "Linux arm64 (musl)", os: "linux", cpu: "arm64", libc: "musl"),
  Platform(key: "all", label: "All platforms (upper bound)", os: null, cpu: null, libc: null),
]

## Default platform.
export const DEFAULT_PLATFORM = "darwin-arm64"

## Default platform and runtime-only selection.
export const DEFAULT_VARIANT = Variant(DEFAULT_PLATFORM, false)

## Key used by totals and impact maps for a platform/scope variant.
export pure variant_key(variant: Variant) -> Str { variant.platform + (if variant.dev { "-dev" } else { "-run" }) }

## Enumerate all platform and development-scope variants.
export pure variants() -> List[Variant] {
  [Variant(platform: platform.key, dev:) for platform in PLATFORMS for dev in [false, true]]
}

## Classify an ecosystem into a display language.
export pure language_key(ecosystem: Str) -> Str {
  if ecosystem == "golang" { "go" } else if ecosystem in ["npm", "cargo", "pypi"] { ecosystem } else { "other" }
}

## Display name of a size kind.
export pure kind_label(kind: Str?) -> Str {
  let name = kind ?? ""
  if name == "crate" { "crate archive" } else if name in ["unpacked", "wheel", "sdist"] { name } else { "" }
}

## Format bytes in decimal units with at most three significant digits.
export pure format_bytes(value: Int) -> Str {
  guard value >= 1000 else { return f"{value} B" }
  let units = ["B", "kB", "MB", "GB", "TB"]
  var amount = f"{value}" as Float
  var index = 0
  while amount >= 1000.0 and index < 4 {
    amount = amount / 1000.0
    index += 1
  }

  var rounded = if amount < 10.0 {
    f"{(amount * 10.0 + 0.5).floor() ?? 0}" as Float / 10.0
  } else {
    f"{(amount + 0.5).floor() ?? 0}" as Float
  }
  if rounded >= 1000.0 and index < 4 {
    rounded = f"{(rounded / 1000.0 * 10.0 + 0.5).floor() ?? 0}" as Float / 10.0
    index += 1
  }

  f"{rounded.format(precision: if rounded < 10.0 { 1 } else { 0 })} {units[index]}"
}

pure allowed(value: Str?, names: List[Str]?) -> Bool {
  guard let selected = value else { return true }
  guard let entries = names else { return true }
  return true when entries.is_empty()
  var matched = false
  var denied = false
  for name in entries {
    if name.starts_with("!") {
      return false when name[1..] == selected
      denied = true
    } else if name == selected {
      matched = true
    }
  }

  matched or denied
}

## Whether npm's os/cpu/libc filters permit installation on a platform.
export pure npm_allows(platform: Platform, size: audit.PackageSize?) -> Bool {
  guard let found = size else { return true }
  allowed(platform.os, found.os) and allowed(platform.cpu, found.cpu) and (platform.os != "linux" or allowed(
    platform.libc,
    found.libc,
  ))
}

## Whether a package counts in a platform/scope variant.
export pure counts(package: Package, variant: Variant) -> Bool {
  variant.platform in package.platforms and (variant.dev or ! package.dev_only)
}

pure zero() -> Total { Total(bytes: 0, packages: 0, unknown: 0) }

pure summed(packages: List[Package]) -> Total {
  var result = zero()
  for package in packages {
    result.bytes += package.bytes ?? 0
    result.packages += 1
    if package.bytes == null { result.unknown += 1 }
  }

  result
}

## Sum the selected languages in a repository for one variant.
export pure total(
  repository: Repository,
  languages: List[Str],
  variant: Variant = DEFAULT_VARIANT,
) -> Result[Total, Error] {
  let values = repository.totals.get(variant_key(variant))?
  var result = zero()
  for language in languages {
    let item = values.get(language)?
    result.bytes += item.bytes
    result.packages += item.packages
    result.unknown += item.unknown
  }

  Ok(result)
}

pure descending(number: Int) -> Str {
  let value = f"{number}"
  let negative = value.starts_with("-")
  let digits = if negative { value[1..] } else { value }
  let padded = "0000000000000000000"[..19 - digits.count_chars()] + digits
  return "1" + padded when negative
  let complements = "9876543210"
  var result = "0"
  for digit in padded {
    let index = digit.parse_int() ?? 0
    result += complements[index..index + 1]
  }

  result
}

pure package_rank(package: Package) -> PackageRank {
  PackageRank(
    a_bytes: descending(package.bytes ?? 0),
    b_name: casefold.fold(package.name),
    c_version: package.version ?? "",
  )
}

## Sort key for a dependency's exclusive and shared impact in a variant.
export pure dependency_rank(dependency: Dependency, variant: Variant) -> DependencyRank {
  let key = variant_key(variant)
  let free = dependency.frees.get(key) ?? zero()
  let shared = dependency.shared.get(key) ?? zero()
  DependencyRank(
    a_bytes: descending(free.bytes),
    b_packages: descending(free.packages),
    c_shared: descending(shared.bytes),
    d_name: casefold.fold(dependency.package.name),
    e_repository: casefold.fold(dependency.repository),
  )
}

## Whether a direct dependency has a counted exclusive impact in a variant.
export pure dependency_counts(dependency: Dependency, variant: Variant) -> Bool {
  (dependency.frees.get(variant_key(variant)) ?? zero()).packages > 0
}

pure default_rank(dependency: Dependency) -> DependencyRank { dependency_rank(dependency, DEFAULT_VARIANT) }

pure name_rank(name: Str) -> Str { casefold.fold(name) }

pure group_key(item: model.Instance) -> Str {
  item.component + "\0" + (if item.version == null { "0" } else { "1" + item.version })
}

pure package_key(item: Package) -> Str {
  item.purl + "\0" + (if item.version == null { "0" } else { "1" + item.version })
}

pure is_dev(scope: Str) -> Bool { scope in ["dev", "test", "build", "ci"] }

pure reach(edges: List[model.Edge], projects: Set[Str], by_id: Map[Str, model.Instance], dev: Bool) -> Set[Str] {
  var following: Map[Str, List[Str]] = {}
  var pending = []
  for edge in edges {
    continue when edge.to_id not in by_id
    if edge.from_id in projects {
      if is_dev(edge.scope) == dev { pending += [edge.to_id] }
    } else if edge.from_id in by_id {
      following = following.set(edge.from_id, [@following.get(edge.from_id) ?? [], edge.to_id])
    }
  }

  var reached = set.from(pending)
  while ! pending.is_empty() {
    let current = pending[-1]
    pending = pending[..pending.len() - 1]
    for target in following.get(current) ?? [] {
      if target not in reached {
        reached = reached.add(target)
        pending += [target]
      }
    }
  }

  reached
}

pure closure(root: Str, children: Map[Str, Set[Str]]) -> Set[Str] {
  var found = set.from([root])
  var pending = [root]
  while ! pending.is_empty() {
    let current = pending[-1]
    pending = pending[..pending.len() - 1]
    for target in children.get(current) ?? set.empty() {
      if target not in found {
        found = found.add(target)
        pending += [target]
      }
    }
  }

  found
}

pure dependencies(
  repository: Str,
  edges: List[model.Edge],
  by_id: Map[Str, model.Instance],
  direct: Set[Str],
  packages: Map[Str, Package],
) -> Result[List[Dependency], Error] {
  var children: Map[Str, Set[Str]] = {}
  for edge in edges {
    if edge.from_id in by_id and edge.to_id in by_id {
      let parent = group_key(by_id.get(edge.from_id)?)
      let target = group_key(by_id.get(edge.to_id)?)
      children = children.set(parent, (children.get(parent) ?? set.empty()).add(target))
    }
  }

  var roots: Set[Str] = set.empty()
  for id in direct { roots = roots.add(group_key(by_id.get(id)?)) }
  var reached: Map[Str, Set[Str]] = {}
  for root in roots {
    var found = closure(root, children)
    for other in roots { if other != root { found = found.remove(other) } }
    reached = reached.set(root, found)
  }

  var free_maps: Map[Str, Map[Str, Total]] = {}
  var shared_maps: Map[Str, Map[Str, Total]] = {}
  for root in roots {
    if root in packages {
      free_maps = free_maps.set(root, {})
      shared_maps = shared_maps.set(root, {})
    }
  }

  for variant in variants() {
    var held: Map[Str, List[Str]] = {}
    var holders: Map[Str, Int] = {}
    for root in roots {
      continue when root in packages and ! counts(packages.get(root)?, variant)
      let members = collect {
        for member in reached.get(root)? {
          if member in packages and counts(packages.get(member)?, variant) {
            yield member
            holders = holders.set(member, (holders.get(member) ?? 0) + 1)
          }
        }
      }
      held = held.set(root, members)
    }

    let key = variant_key(variant)
    for root in roots {
      continue when root not in packages
      let members = held.get(root) ?? []
      let exclusive = [packages.get(member)? for member in members if (holders.get(member) ?? 0) == 1]
      let shared = [packages.get(member)? for member in members if (holders.get(member) ?? 0) > 1]
      free_maps = free_maps.set(root, free_maps.get(root)?.set(key, summed(exclusive)))
      shared_maps = shared_maps.set(root, shared_maps.get(root)?.set(key, summed(shared)))
    }
  }

  var rows = [
    Dependency(repository:, package: packages.get(root)?, frees: free_maps.get(root)?, shared: shared_maps.get(root)?)
    for root in roots
    if root in packages
  ]
  var kept: Map[Str, Dependency] = {}
  for variant in variants() {
    for language in LANGUAGES {
      let selected = [
        dep
        for dep in rows
        if dep.package.language == language.key and (dep.frees.get(variant_key(variant)) ?? zero()).packages > 0
      ]
      let ranked = selected |> sort-by { |dep| dependency_rank(dep, variant) } |> collect()
      let count = if ranked.len() < TOP_PER_LANGUAGE { ranked.len() } else { TOP_PER_LANGUAGE }
      for dep in ranked[..count] { kept = kept.set(package_key(dep.package), dep) }
    }
  }

  Ok([entry.value for entry in kept] |> sort-by(default_rank) |> collect())
}

pure repository_row(name: Str, packages: List[Package], deps: List[Dependency]) -> Repository {
  var totals: Map[Str, Map[Str, Total]] = {}
  var chosen: Map[Str, Package] = {}
  for variant in variants() {
    var languages: Map[Str, Total] = {}
    for language in LANGUAGES {
      let members = [package for package in packages if package.language == language.key and counts(package, variant)]
      let sized = [package for package in members if package.bytes != null] |> sort-by(package_rank) |> collect()
      languages = languages.set(language.key, summed(members))
      let count = if sized.len() < TOP_PER_LANGUAGE { sized.len() } else { TOP_PER_LANGUAGE }
      for package in sized[..count] { chosen = chosen.set(package_key(package), package) }
    }

    totals = totals.set(variant_key(variant), languages)
  }

  Repository(
    repository: name,
    totals:,
    heaviest: [entry.value for entry in chosen] |> sort-by(package_rank) |> collect(),
    dependencies: deps,
  )
}

## Calculate per-repository package totals and direct-dependency removal impacts.
export pure build(
  source: graph.Graph,
  repositories: List[Str],
  results: Map[Str, intent.Object],
  value: world.World,
) -> Result[List[Repository], Error] {
  let yours = set.from([item.component.purl for item in value.packages if item.origin == .Yours])
  let names = set.from(repositories).to_list() |> sort-by(name_rank) |> collect()
  var rows = []
  for name in names {
    let data = source.repositories.get(name)?
    let projects = set.from([item.id for item in data.projects])
    let by_id = {item.id: item for item in data.instances}
    let direct = set.from(
      [
        edge.to_id
        for edge in data.edges
        if edge.relation == "direct" and edge.from_id in projects and edge.to_id in by_id
      ],
    )
    let runtime = reach(data.edges, projects, by_id, false)
    let development = reach(data.edges, projects, by_id, true)
    var incoming: Map[Str, List[Bool]] = {}
    for edge in data.edges { incoming = incoming.set(edge.to_id, [@incoming.get(edge.to_id) ?? [], edge.optional]) }
    let components = {component.purl: component for component in data.components}
    var groups: Map[Str, List[model.Instance]] = {}
    let order = collect {
      for item in data.instances {
        continue when item.component not in components or item.component in yours
        let key = group_key(item)
        yield key when key not in groups
        groups = groups.set(key, [@groups.get(key) ?? [], item])
      }
    }
    var packages: Map[Str, Package] = {}
    for key in order {
      let members = groups.get(key)?
      let component = components.get(members[0].component)?
      let found: List[audit.PackageSize] = collect {
        for item in members {
          let cached: intent.Object? = if let Ok(entry) = results.get(item.purl) { entry } else { null }
          if let size = enrich.cached_size(cached) { yield size }
        }
      }
      let sized = [size for size in found if size.bytes != null]
      let described = [size for size in found if size.os != null]
      let selected: audit.PackageSize? = if ! sized.is_empty() {
        sized[0]
      } else if ! described.is_empty() {
        described[0]
      } else {
        null
      }
      let optionals = [
        flag
        for item in members
        for flag in incoming.get(item.id) ?? []
      ]
      let optional_only = ! optionals.is_empty() and [flag for flag in optionals if ! flag].is_empty()
      let platform_keys = [
        platform.key
        for platform in PLATFORMS
        if platform.key == "all" or ! optional_only or npm_allows(platform, selected)
      ]
      let package = Package(
        language: language_key(component.ecosystem),
        ecosystem: component.ecosystem,
        purl: component.purl,
        name: component.display_name,
        version: members[0].version,
        bytes: if sized.is_empty() {
          null
        } else {
          sized[0].bytes
        },
        kind: if sized.is_empty() {
          null
        } else {
          sized[0].kind
        },
        direct: ! [item for item in members if item.id in direct].is_empty(),
        dev_only: [item for item in members if item.id in runtime].is_empty() and ! [item for item in members if item.id in development].is_empty(),
        platforms: platform_keys,
      )
      packages = packages.set(key, package)
    }

    let impacts = dependencies(name, data.edges, by_id, direct, packages)?
    rows += [repository_row(name, [packages.get(key)? for key in order], impacts)]
  }

  Ok(rows)
}
