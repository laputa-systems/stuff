##! Classify dependency owners and mirror coverage for a selected fleet.
use casefold
use dependency_enrichment as enrich
use dependency_graph as graph
use dependency_model as model

## The owner of a dependency relative to the fleet.
export enum Origin { Yours, ThirdParty, Unknown }

## Availability of the used versions in a mirror.
export enum Mirror {
    Mirrored,
    Partial,
    Missing,
    NotServed,
    Unchecked,
}

## A component's fleet-wide use and ownership.
export type Package = {
  component: model.Component,
  owner: Str?,
  origin: Origin,
  in_repo: Bool,
  direct: Bool,
  repositories: List[Str],
  mirror: Mirror,
  unmirrored_versions: List[Str],
}

## Dependency world for a selected set of repositories.
export type World = {
  packages: List[Package],
  repositories: List[Str],
  owners: Set[Str],
  mirrors: Map[Str, enrich.MirrorCatalog],
}

type MirrorState = {state: Mirror, missing: List[Str]}

pure owner(hostname: Str, pathname: Str) -> Str? {
  var host = casefold.fold(hostname)
  if host.starts_with("www.") { host = host[4..] }
  if host == "ghcr.io" { host = "github.com" }
  if host in ["index.docker.io", "hub.docker.com"] { host = "docker.io" }
  return null when host == ""
  return host when host not in ["github.com", "gitlab.com", "codeberg.org", "bitbucket.org", "git.sr.ht", "docker.io"]
  let name = casefold.fold(rx"^/+|/+$".replace(pathname, with: "").split("/")[0])
  if name == "" { null } else { host + "/" + name }
}

## Return a forge host and owner, or the hostname for other sources.
export pure source_owner(value: Str) -> Str? {
  var text = value.trim()
  if text.starts_with("git+") { text = text[4..] }
  let parts = text.split(":")
  if parts.len() > 1 and parts[0] in ["github", "gitlab", "bitbucket"] and ! parts[1..].join(":").starts_with("//") {
    let host = if parts[0] == "github" {
      "github.com"
    } else if parts[0] == "gitlab" {
      "gitlab.com"
    } else {
      "bitbucket.org"
    }
    return owner(host, parts[1..].join(":"))
  }

  if text.starts_with("git@") {
    let rest = text[4..].split(":")
    return owner(rest[0], rest[1..].join(":"))
  }

  if "://" not in text {
    return owner("github.com", text) when rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(text)
    return null
  }

  let tail = text.split("://")[1..].join("://").replace("\n", with: "").replace("\r", with: "").replace("\t", with: "")
  let authority = tail.split("/")[0].split("?")[0].split("#")[0].split("@")[-1]
  var host = authority.split(":")[0]
  if authority.starts_with("[") {
    return null when model.redact_url(text, drop_query_and_fragment: true) == "[redacted-invalid-url]"
    host = authority[1..].split("]")[0]
  } else if "[" in authority or "]" in authority {
    return null
  }

  let path = tail.split("/")[1..].join("/").split("?")[0].split("#")[0]
  owner(host, path)
}

## Shorten GitHub owners for display.
export pure display_owner(value: Str?) -> Str {
  guard let name = value else { return "unknown" }
  if name.starts_with("github.com/") { name[11..] } else { name }
}

pure ordered(values: List[Str]) -> List[Str] {
  var result = []
  for value in values {
    var index = 0
    while index < result.len() and casefold.fold(result[index]) <= casefold.fold(value) { index += 1 }
    result = [@result[..index], value, @result[index..]]
  }

  result
}

pure number(text: Str) -> Str {
  let stripped = rx"^0+".replace(text, with: "")
  if stripped == "" { "0" } else { stripped }
}

## Normalize PEP 440 spelling as packaging.version.Version renders it.
export pure version_key(ecosystem: Str, value: Str) -> Str {
  return value when ecosystem != "pypi"
  let pattern = rx"^v?(?:([0-9]+)!)?([0-9]+(?:\.[0-9]+)*)(?:[-_.]?(a|b|c|rc|alpha|beta|pre|preview)[-_.]?([0-9]*))?(?:(?:-([0-9]+))|(?:[-_.]?(post|rev|r)[-_.]?([0-9]*)))?(?:[-_.]?(dev)[-_.]?([0-9]*))?(?:\+([a-z0-9]+(?:[-_.][a-z0-9]+)*))?$"
  let groups = pattern.captures(value.trim().lower())
  return value when groups.is_empty()
  var result = ""
  if groups[1] != "" and number(groups[1]) != "0" { result += number(groups[1]) + "!" }
  result += [number(segment) for segment in groups[2].split(".")].join(".")
  if groups[3] != "" {
    let pre = if groups[3] in ["a", "alpha"] { "a" } else if groups[3] in ["b", "beta"] { "b" } else { "rc" }
    result += pre + number(groups[4])
  }

  if groups[5] != "" or groups[6] != "" {
    result += ".post" + number(if groups[5] != "" { groups[5] } else { groups[7] })
  }

  if groups[8] != "" { result += ".dev" + number(groups[9]) }
  if groups[10] != "" {
    let local = rx"[-_]".replace(groups[10], with: ".").split(".")
    result += "+" + [if rx"^[0-9]+$".matches(item) { number(item) } else { item } for item in local].join(".")
  }

  result
}

pure image_owner(name: Str) -> Str? {
  let parts = name.split("/")
  return "docker.io/library" when parts.len() == 1
  if "." in parts[0] or ":" in parts[0] { return owner(parts[0].split(":")[0], parts[1..].join("/")) }
  owner("docker.io", parts[0])
}

pure component_owner(
  component: model.Component,
  instances: List[model.Instance],
  urls: List[Str],
  yours: Set[Str],
) -> Str? {
  for instance in instances {
    if let value = instance.vcs_url { if let found = source_owner(value) { return found } }
    let query = instance.purl.split("?")[1..].join("?").split("&")
    for pair in query {
      let fields = pair.split("=")
      continue unless fields.len() > 1 and (fields[0].percent_decode(plus_as_space: true) ?? "") == "download_url"
      let value = fields[1..].join("=").percent_decode(plus_as_space: true) ?? ""
      if let found = source_owner(value) { return found }
    }
  }

  let name = component.name.split("?")[0]
  return owner("github.com", name) when component.ecosystem == "github"
  if component.ecosystem == "golang" {
    let parts = name.split("/")
    return if parts.len() > 1 { owner(parts[0], parts[1..].join("/")) } else { null }
  }

  return image_owner(name) when component.ecosystem == "docker"
  return "alpinelinux.org" when component.ecosystem == "apk"
  if component.ecosystem == "toolchain" {
    let known: Map[Str, Str] = {
      go: "github.com/golang",
      node: "github.com/nodejs",
      nodejs: "github.com/nodejs",
      pnpm: "github.com/pnpm",
      python: "github.com/python",
      rust: "github.com/rust-lang",
      zig: "github.com/ziglang",
    }
    if let Ok(value) = known.get(name) { return value }
    return null
  }

  let owners: List[Str] = collect { for url in urls { if let value = source_owner(url) { yield value } } }
  for item in owners { return item when "/" in item }
  return owners[0] unless owners.is_empty()
  if component.ecosystem == "npm" and name.starts_with("@") and "/" in name {
    let scope = casefold.fold(name[1..].split("/")[0])
    let gh = "github.com/" + scope
    return if gh in yours { gh } else { "npmjs.com/@" + scope }
  }

  null
}

pure mirror_state(
  component: model.Component,
  instances: List[model.Instance],
  local: Bool,
  mirrors: Map[Str, enrich.MirrorCatalog],
) -> MirrorState {
  let ecosystem = component.ecosystem
  if local or ecosystem not in ["cargo", "npm", "pypi"] { return {state: .NotServed, missing: []} }
  guard let catalog = mirrors.get(ecosystem) else { return {state: .Unchecked, missing: []} }
  var versions: Set[Str] = set.empty()
  for item in instances { if let value = item.version { versions = versions.add(value) } }
  let used = versions |> sort |> collect()
  var catalog_versions = null
  for {key: name, value: listed} in catalog.packages {
    if graph.normalize_name(ecosystem, name) == graph.normalize_name(ecosystem, component.name) {
      catalog_versions = listed
    }
  }

  guard let served = catalog_versions else { return {state: .Missing, missing: used} }
  let keys = [version_key(ecosystem, value) for value in served]
  let missing = [value for value in used if version_key(ecosystem, value) not in keys]
  {state: if missing.is_empty() { .Mirrored } else { .Partial }, missing}
}

## Build a classified world from the selected repositories and cached sources.
export pure build(
  data: graph.Graph,
  repositories: List[Str],
  sources: Map[Str, List[Str]],
  mirrors: Map[Str, enrich.MirrorCatalog],
) -> Result[World, Error] {
  let selected = ordered(set.from(repositories) |> collect())
  var yours: Set[Str] = set.empty()
  for name in data.catalogued { yours = yours.add("github.com/" + casefold.fold(name.split("/")[0])) }
  var reach: Map[Str, Set[Str]] = {}
  var instances: Map[Str, List[model.Instance]] = {}
  var local: Map[Str, Set[Str]] = {}
  var published: Set[Str] = set.empty()
  var direct: Set[Str] = set.empty()
  for repo in selected {
    let snapshot = data.repositories.get(repo)?
    let projects = set.from([p.id for p in snapshot.projects])
    var by_id: Map[Str, model.Instance] = {}
    for item in snapshot.instances {
      reach = reach.set(item.component, (reach.get(item.component) ?? set.empty()).add(repo))
      instances = instances.set(item.component, (instances.get(item.component) ?? []) + [item])
      if item.first_party or item.source_kind in ["workspace", "path"] {
        local = local.set(item.component, (local.get(item.component) ?? set.empty()).add(repo))
      } else if graph.is_first_party(data, item) {
        published = published.add(item.component)
      }

      by_id = by_id.set(item.id, item)
    }

    for edge in snapshot.edges {
      if edge.relation == "direct" and edge.from_id in projects {
        if let Ok(item) = by_id.get(edge.to_id) { direct = direct.add(item.component) }
      }
    }
  }

  var packages: List[Package] = []
  for {key: purl, value: found} in reach {
    guard let component = data.components.get(purl) else { continue }
    let in_repo = purl in local
    let owner_name = if in_repo {
      "github.com/" + casefold.fold(ordered(local[purl] |> collect())[0].split("/")[0])
    } else {
      component_owner(component, instances[purl], sources.get(purl) ?? [], yours)
    }
    let origin: Origin = if in_repo or purl in published or (owner_name != null and owner_name in yours) {
      .Yours
    } else if owner_name != null {
      .ThirdParty
    } else {
      .Unknown
    }
    let coverage = mirror_state(component, instances[purl], in_repo, mirrors)
    let package = Package(
      component:,
      owner: owner_name,
      origin:,
      in_repo:,
      direct: purl in direct,
      repositories: ordered(found |> collect()),
      mirror: coverage.state,
      unmirrored_versions: coverage.missing,
    )
    var index = 0
    while index < packages.len() and (packages[index].repositories.len() > package.repositories.len() or (packages[index].repositories.len() == package.repositories.len() and casefold.fold(
      packages[index].component.purl,
    ) <= casefold.fold(package.component.purl))) { index += 1 }

    packages = packages[..index] + [package] + packages[index..]
  }

  Ok({packages, repositories: selected, owners: yours, mirrors})
}
