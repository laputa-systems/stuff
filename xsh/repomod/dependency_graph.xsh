##! Build a source-aware dependency graph and classify first-party dependencies.

use casefold
use dependency_load as load
use dependency_model as model
use scalar

## One repository's dependency edge.
export type RepositoryEdge = {repository: Str, edge: model.Edge}

## Graph indices retain repository scope for projects and incoming edges.
export type Graph = {
  repositories: Map[Str, model.RepositoryData],
  projects: Map[Str, Map[Str, model.Project]],
  instances: Map[Str, model.Instance],
  instance_repositories: Map[Str, Set[Str]],
  components: Map[Str, model.Component],
  edges: List[RepositoryEdge],
  incoming: Map[Str, Map[Str, List[model.Edge]]],
  tags: Map[Str, List[Str]],
  first_party_names: Map[Str, Set[Str]],
  native: Set[Str],
  catalogued: Set[Str],
}

## Normalize ecosystem names as the inventory does.
export pure normalize_name(ecosystem: Str, name: Str) -> Str {
  return casefold.fold(name.replace("_", with: "-")) when ecosystem == "cargo"
  return rx"[-_.]+".replace(name, with: "-").lower() when ecosystem == "pypi"
  return casefold.fold(name) when ecosystem in ["npm", "github"]
  name
}

## Group instances by the component they are versions of, keeping their order.
export pure by_component(instances: List[model.Instance]) -> Map[Str, List[model.Instance]] {
  var result: Map[Str, List[model.Instance]] = {}
  for item in instances { result = result.set(item.component, [@result.get(item.component) ?? [], item]) }
  result
}

## Describe an instance using its component display name and version.
export pure label(graph: Graph, node: Str) -> Str {
  guard let item = graph.instances.get(node) else { return node }
  let name = if let Ok(component) = graph.components.get(item.component) {
    component.display_name
  } else {
    item.component
  }
  if let version = item.version { name + "@" + version } else { name }
}

pure registry(value: Str) -> Str {
  let first = if value.starts_with("sparse+") { value[7..] } else { value }
  let second = if first.starts_with("registry+") { first[9..] } else { first }
  rx"/+$".replace(second, with: "")
}

pure github_repo(value: Str) -> Str? {
  let cleaned = value.trim()
  var remainder = ""
  if cleaned.starts_with("git@github.com:") {
    remainder = cleaned[15..]
  } else if cleaned.starts_with("ssh://") or cleaned.starts_with("https://") or cleaned.starts_with("http://") {
    let normalized = cleaned.replace("\t", with: "").replace("\r", with: "").replace("\n", with: "")
    let tail = normalized.split("://")[1..].join("://")
    let pieces = tail.split("/")
    let host = pieces[0].split("@")[-1].split(":")[0]
    return null unless casefold.fold(host) == "github.com"
    remainder = rx"^/+".replace(pieces[1..].join("/").split("?")[0].split("#")[0], with: "")
  } else {
    return null
  }

  if remainder.ends_with(".git") { remainder = remainder[..remainder.count_chars() - 4] }
  if remainder.ends_with("/") { remainder = remainder[..remainder.count_chars() - 1] }
  let parts = remainder.split("/")
  if parts.len() != 2 or parts[0] == "" or parts[1] == "" { null } else { remainder }
}

## Classify an instance using source metadata, repository tags and catalog membership.
export pure is_first_party(graph: Graph, instance: model.Instance) -> Bool {
  return true when instance.first_party
  if let url = instance.vcs_url {
    if let repo = github_repo(url) { return true when casefold.fold(repo) in graph.catalogued }
  }

  guard let component = graph.components.get(instance.component) else { return false }
  return false unless instance.source_kind == "registry"
  if component.ecosystem == "cargo" {
    if let url = instance.repository_url { return true when registry(url) in graph.native }
  }

  normalize_name(component.ecosystem, component.name) in (graph.first_party_names.get(component.ecosystem) ?? set.empty())
}

## Classify an edge by its target instance.
export pure is_first_party_edge(graph: Graph, edge: model.Edge) -> Bool {
  if let Ok(instance) = graph.instances.get(edge.to_id) { is_first_party(graph, instance) } else { false }
}

pure hex4(number: Int) -> Str {
  let digits = "0123456789abcdef"
  let a = number / 4096 % 16
  let b = number / 256 % 16
  let c = number / 16 % 16
  let d = number % 16
  digits[a..a + 1] + digits[b..b + 1] + digits[c..c + 1] + digits[d..d + 1]
}

pure ascii_json(value: Str) -> Str {
  return value unless rx"[^\x00-\x7e]".matches(value)
  var result = ""
  for char in value {
    let code = scalar.codepoint(char)
    if code < 127 {
      result += char
    } else if code <= 65535 {
      result += "\\u" + hex4(code)
    } else {
      let scalar_value = code - 65536
      result += "\\u" + hex4(55296 + scalar_value / 1024) + "\\u" + hex4(56320 + scalar_value % 1024)
    }
  }

  result
}

pure identity(repository: Str, item: model.Instance) -> Result[Str, Error] {
  let local = item.source_kind in ["path", "workspace", "vendored"]
  let values: List[Any] = [
    item.source_kind,
    if local { repository } else { null },
    if item.source_kind != "registry" { item.repository_url } else { null },
    item.vcs_url,
    item.commit,
    item.first_party,
  ]
  Ok(ascii_json(codec.encode("json", values)?))
}

pure copy_instance(item: model.Instance, id: Str) -> model.Instance {
  model.instance(
    id,
    item.purl,
    item.component,
    item.version,
    item.source_kind,
    context: item.context,
    registry_url: item.registry_url,
    repository_url: item.repository_url,
    vcs_url: item.vcs_url,
    commit: item.commit,
    first_party: item.first_party,
  )
}

pure copy_edge(item: model.Edge, ids: Map[Str, Str]) -> model.Edge {
  {
    from_id: ids.get(item.from_id) ?? item.from_id,
    to_id: ids.get(item.to_id) ?? item.to_id,
    relation: item.relation,
    scope: item.scope,
    optional: item.optional,
    constraint: item.constraint,
    resolved_version: item.resolved_version,
    condition: item.condition,
    source_kind: item.source_kind,
    resolution: item.resolution,
    evidence: item.evidence,
  }
}

pure scope_repositories(repositories: Map[Str, model.RepositoryData]) -> Result[Map[Str, model.RepositoryData], Error] {
  var seen: Map[Str, Set[Str]] = {}
  for {key: name, value: data} in repositories {
    for item in data.instances {
      seen = seen.set(item.id, (seen.get(item.id) ?? set.empty()).add(identity(name, item)?))
    }
  }

  var result: Map[Str, model.RepositoryData] = {}
  for {key: name, value: data} in repositories {
    var ids: Map[Str, Str] = {}
    for item in data.instances {
      let identities = seen.get(item.id) ?? set.empty()
      let id = if identities.len() > 1 {
        item.id + ":" + bytes.from_text(identity(name, item)?).sha256().hex()
      } else {
        item.id
      }
      ids = ids.set(item.id, id)
    }

    let instances = [copy_instance(item, ids.get(item.id)?) for item in data.instances]
    let edges = [copy_edge(item, ids) for item in data.edges]
    result = result.set(
      name,
      {
        repository: data.repository,
        tags: data.tags,
        inputs: data.inputs,
        inputs_fingerprint: data.inputs_fingerprint,
        projects: data.projects,
        components: data.components,
        instances,
        edges,
        issues: data.issues,
        schema: data.schema,
      },
    )
  }

  Ok(result)
}

## Build the graph using caller-provided catalog tags and native registry identities.
export pure build_graph(
  inventory: load.Inventory,
  catalog_tags: Map[Str, List[Str]],
  native: Set[Str],
) -> Result[Graph, Error] {
  let repositories = scope_repositories(inventory.repositories)?
  var projects: Map[Str, Map[Str, model.Project]] = {}
  var instances: Map[Str, model.Instance] = {}
  var instance_repositories: Map[Str, Set[Str]] = {}
  var components: Map[Str, model.Component] = {}
  var edges: List[RepositoryEdge] = []
  var incoming: Map[Str, Map[Str, List[model.Edge]]] = {}
  var tags: Map[Str, List[Str]] = {}
  var names: Map[Str, Set[Str]] = {}
  let ecosystems = [
    "cargo",
    "pypi",
    "npm",
    "golang",
    "swift",
    "github",
    "docker",
    "apk",
    "generic",
    "local",
    "toolchain",
    "system",
    "service",
    "artifact",
    "git",
    "command",
  ]
  for ecosystem in ecosystems { names = names.set(ecosystem, set.empty()) }
  for {key: name, value: data} in repositories {
    var repo_projects: Map[Str, model.Project] = {}
    for item in data.projects { repo_projects = repo_projects.set(item.id, item) }
    projects = projects.set(name, repo_projects)
    for item in data.components { components = components.set(item.purl, item) }
    for item in data.instances {
      if item.id not in instances { instances = instances.set(item.id, item) }
      instance_repositories = instance_repositories.set(
        item.id,
        (instance_repositories.get(item.id) ?? set.empty()).add(name),
      )
    }

    var repo_incoming: Map[Str, List[model.Edge]] = {}
    for item in data.edges {
      edges += [{repository: name, edge: item}]
      repo_incoming = repo_incoming.set(item.to_id, [@repo_incoming.get(item.to_id) ?? [], item])
    }

    incoming = incoming.set(name, repo_incoming)
  }

  var folded_catalog: Map[Str, List[Str]] = {}
  for {key, value} in catalog_tags { folded_catalog = folded_catalog.set(casefold.fold(key), value) }
  var catalogued: Set[Str] = set.empty()
  for {key, value: _} in inventory.repositories { catalogued = catalogued.add(key) }
  for {key, value: _} in folded_catalog { catalogued = catalogued.add(key) }
  for {key: name, value: data} in repositories {
    let effective = folded_catalog.get(casefold.fold(name)) ?? data.tags
    tags = tags.set(name, effective)
    for item in data.instances {
      continue unless item.source_kind in ["path", "workspace"]
      let component_name = if let Ok(component) = components.get(item.component) {
        component.name
      } else {
        item.component
      }
      if "crates-io" in effective {
        names = names.set("cargo", (names.get("cargo") ?? set.empty()).add(normalize_name("cargo", component_name)))
      }

      if "pypi" in effective {
        names = names.set("pypi", (names.get("pypi") ?? set.empty()).add(normalize_name("pypi", component_name)))
      }
    }
  }

  Ok({
    repositories,
    projects,
    instances,
    instance_repositories,
    components,
    edges,
    incoming,
    tags,
    first_party_names: names,
    native: set.from([registry(item) for item in native]),
    catalogued,
  })
}
