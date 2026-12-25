##! Analyze dependency inventory composition, risk, and freshness.

use casefold
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_insights as insights
use dependency_model as model
use dependency_roles as roles
use fleet.intent

type Object = Map[Str, Any]

const ecosystems = [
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
const scope_names = [
  "runtime",
  "dev",
  "build",
  "test",
  "optional",
  "peer",
  "ci",
  "toolchain",
  "image",
  "system",
  "service",
]

pure metric(value: Int, unit: Str, denominator: Str) -> Object { {value, unit, denominator} }

pure field(row: Object, key: Str) -> Any { intent.field(row, key) }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure name_key(value: Str) -> Str { casefold.fold(value) }

pure node_component(graph_data: graph.Graph, node: Str) -> model.Component? {
  guard let instance = graph_data.instances.get(node) else { return null }
  if let Ok(component) = graph_data.components.get(instance.component) { component } else { null }
}

pure counted(counts: Map[Str, Int], key: Str) -> Map[Str, Int] { counts.set(key, (counts.get(key) ?? 0) + 1) }

pure build_composition(
  data: List[model.RepositoryData],
  instances: Map[Str, model.Instance],
  edges: List[graph.RepositoryEdge],
  graph_data: graph.Graph,
) -> Object {
  let node_ecosystems = {
    key: graph_data.components[value.component].ecosystem
    for {key, value} in graph_data.instances
    if value.component in graph_data.components
  }
  var components: Set[Str] = set.empty()
  var versions: Set[Str] = set.empty()
  for entry in instances {
    if entry.key in node_ecosystems { components = components.add(entry.value.component) }
    if let version = entry.value.version { versions = versions.add(entry.value.component + "\0" + version) }
  }

  var names: Map[Str, Int] = {}
  for component in components { names = counted(names, graph_data.components[component].ecosystem) }
  var project_count = 0
  var instance_count = 0
  var projects: Map[Str, Int] = {}
  var occurrences: Map[Str, Int] = {}
  var name_versions: Map[Str, Set[Str]] = {}
  for repo in data {
    project_count = project_count + repo.projects.len()
    instance_count = instance_count + repo.instances.len()
    for project in repo.projects { projects = counted(projects, project.ecosystem) }
    for instance in repo.instances {
      guard let ecosystem = node_ecosystems.get(instance.id) else { continue }
      occurrences = counted(occurrences, ecosystem)
      if let version = instance.version {
        name_versions = name_versions.set(
          ecosystem,
          (name_versions.get(ecosystem) ?? set.empty()).add(instance.component + "\0" + version),
        )
      }
    }
  }

  var direct = 0
  var transitive = 0
  var targets: Map[Str, Int] = {}
  for row in edges {
    if row.edge.relation == "direct" { direct = direct + 1 }
    if row.edge.relation == "transitive" { transitive = transitive + 1 }
    if let Ok(ecosystem) = node_ecosystems.get(row.edge.to_id) { targets = counted(targets, ecosystem) }
  }

  var per_ecosystem: Object = {}
  for ecosystem in ecosystems {
    continue unless ecosystem in names or ecosystem in occurrences or ecosystem in projects
    let details: Object = {
      projects: metric(projects.get(ecosystem) ?? 0, "projects", "all projects"),
      package_names: metric(names.get(ecosystem) ?? 0, "package names", "all package names"),
      name_versions: metric(
        (name_versions.get(ecosystem) ?? set.empty()).len(),
        "name@version",
        "all name@version pairs",
      ),
      instances: metric(occurrences.get(ecosystem) ?? 0, "instances", "all instances"),
      edges: metric(targets.get(ecosystem) ?? 0, "edges", "all edges"),
    }
    per_ecosystem = per_ecosystem.set(ecosystem, details)
  }

  {
    repositories: metric(data.len(), "repositories", "selected repositories"),
    projects: metric(project_count, "projects", "selected repositories"),
    package_names: metric(components.len(), "package names", "selected repositories"),
    name_versions: metric(versions.len(), "name@version", "selected repositories"),
    instances: metric(instance_count, "instances", "selected repositories"),
    direct_edges: metric(direct, "edges", "all edges"),
    transitive_edges: metric(transitive, "edges", "all edges"),
    ecosystems: per_ecosystem,
  }
}

pure freshness(data: List[model.RepositoryData], cache: enrichment.Enrichment, now: Float) -> Object {
  var total = 0
  var checked = 0
  var stale = 0
  var not_checked = 0
  var vulnerable = 0
  for repo in data {
    let components: Map[Str, model.Component] = {item.purl: item for item in repo.components}
    for instance in repo.instances {
      total = total + 1
      let component = components.get(instance.component)
      if let Ok(found) = component {
        if found.ecosystem in ["cargo", "pypi", "npm", "golang"] and instance.version != null {
          let raw = cache.results.get(instance.purl)
          if let Ok(entry) = raw {
            if let Ok(vulns) = field(entry, "vulns").require(List[Any]) {
              if enrichment.is_fresh(entry, now) {
                checked = checked + 1
                if ! vulns.is_empty() { vulnerable = vulnerable + 1 }
              } else {
                stale = stale + 1
              }

              continue
            }
          }
        }
      }

      not_checked = not_checked + 1
    }
  }

  {
    available: cache.fetched_at != null,
    fetched_at: cache.fetched_at,
    total: metric(total, "instances", "all instances"),
    checked: metric(checked, "instances", "all instances"),
    stale: metric(stale, "instances", "all instances"),
    not_checked: metric(not_checked, "instances", "all instances"),
    vulnerable: metric(vulnerable, "instances", "checked instances"),
  }
}

pure scopes(edges: List[graph.RepositoryEdge]) -> Object {
  var by_scope: Object = {}
  for scope in scope_names {
    let total = [row for row in edges if row.edge.scope == scope].len()
    if total > 0 { by_scope = by_scope.set(scope, metric(total, "edges", "all edges")) }
  }

  {edges: metric(edges.len(), "edges", "all edges"), by_scope}
}

type Concentration = {component: Str, name: Str, ecosystem: Str, direct: Int, total: Int}

type ConcentrationOrder = {direct: Int, total: Int, name: Str}

pure concentration_order(row: Concentration) -> ConcentrationOrder {
  ConcentrationOrder(direct: 0 - row.direct, total: 0 - row.total, name: casefold.fold(row.component))
}

pure build_concentration(
  graph_data: graph.Graph,
  names: List[Str],
  instances: Map[Str, model.Instance],
  edges: List[graph.RepositoryEdge],
  top: Int,
) -> Object {
  var direct: Map[Str, Set[Str]] = {}
  var all: Map[Str, Set[Str]] = {}
  for row in edges {
    guard let instance = instances.get(row.edge.to_id) else { continue }
    continue unless instance.component in graph_data.components
    all = all.set(instance.component, (all.get(instance.component) ?? set.empty()).add(row.repository))
    if row.edge.relation == "direct" {
      direct = direct.set(instance.component, (direct.get(instance.component) ?? set.empty()).add(row.repository))
    }
  }

  var rows: List[Concentration] = []
  for entry in all {
    let component = graph_data.components.get(entry.key) ?? model.Component(
      purl: "",
      ecosystem: "",
      name: "",
      display_name: "",
    )
    rows = [
      @rows,
      Concentration(
        component: entry.key,
        name: component.name,
        ecosystem: component.ecosystem,
        direct: (direct.get(entry.key) ?? set.empty()).len(),
        total: entry.value.len(),
      ),
    ]
  }

  rows = rows |> sort-by(concentration_order) |> collect()
  var output: List[Object] = []
  for row in rows {
    output = [
      @output,
      {
        component: row.component,
        name: row.name,
        ecosystem: row.ecosystem,
        direct_repositories: metric(row.direct, "repositories", "selected repositories"),
        all_repositories: metric(row.total, "repositories", "selected repositories"),
        transitive_only_repositories: metric(row.total - row.direct, "repositories", "selected repositories"),
      },
    ]
  }

  {
    package_names: metric(rows.len(), "package names", "selected repositories"),
    repositories: metric(names.len(), "repositories", "selected repositories"),
    top,
    rows: output,
  }
}

pure build_divergence(
  graph_data: graph.Graph,
  instances: Map[Str, model.Instance],
  edges: List[graph.RepositoryEdge],
) -> Object {
  var versions: Map[Str, Set[Str]] = {}
  var sources: Map[Str, Set[Str]] = {}
  var repositories: Map[Str, Set[Str]] = {}
  var within_map: Map[Str, Set[Str]] = {}
  var consumers: Map[Str, Set[Str]] = {}
  for entry in instances {
    let item = entry.value
    guard let version = item.version else { continue }
    continue unless item.component in graph_data.components
    let key = item.component + "\0" + version
    versions = versions.set(item.component, (versions.get(item.component) ?? set.empty()).add(version))
    sources = sources.set(key, (sources.get(key) ?? set.empty()).add(item.source_kind))
    for repository in graph_data.instance_repositories.get(item.id) ?? set.empty() {
      repositories = repositories.set(key, (repositories.get(key) ?? set.empty()).add(repository))
      let owner = repository + "\0" + item.component
      within_map = within_map.set(owner, (within_map.get(owner) ?? set.empty()).add(version))
    }
  }

  for row in edges {
    if let Ok(item) = instances.get(row.edge.to_id) {
      consumers = consumers.set(item.component, (consumers.get(item.component) ?? set.empty()).add(row.repository))
    }
  }

  var fleet: List[Object] = []
  for component in (versions.keys() |> sort |> collect()) {
    let found = versions.get(component) ?? set.empty()
    continue when found.len() < 2
    var versions_rows: List[Object] = []
    for version in (found.to_list() |> sort |> collect()) {
      let key = component + "\0" + version
      versions_rows = [
        @versions_rows,
        {
          version,
          sources: (sources.get(key) ?? set.empty()).to_list() |> sort |> collect(),
          repositories: (repositories.get(key) ?? set.empty()).to_list() |> sort |> collect(),
        },
      ]
    }

    fleet = [
      @fleet,
      {
        component,
        versions: versions_rows,
        consumers: metric((consumers.get(component) ?? set.empty()).len(), "repositories", "selected repositories"),
      },
    ]
  }

  var repo_rows: List[Object] = []
  for key in (within_map.keys() |> sort |> collect()) {
    let found = within_map.get(key) ?? set.empty()
    continue when found.len() < 2
    let pieces = key.split("\0")
    repo_rows = [
      @repo_rows,
      {repository: pieces[0], component: pieces[1], versions: found.to_list() |> sort |> collect()},
    ]
  }

  {
    fleet: metric(fleet.len(), "package names", "selected package names"),
    within_repository: metric(repo_rows.len(), "repository packages", "selected repositories"),
    packages: fleet,
    repositories: repo_rows,
  }
}

type Location = {repository: Str, path: Str, purl: Str}

type LocationOrder = {folded: Str, repository: Str, path: Str, purl: Str}

pure location_order(row: Location) -> LocationOrder { LocationOrder(folded: casefold.fold(row.repository), ...row) }

pure locations(
  ids: List[Str],
  graph_data: graph.Graph,
  group: Set[Str],
  incoming: Map[Str, List[graph.RepositoryEdge]],
) -> List[Location] {
  var result: List[Location] = []
  for id in ids {
    guard let instance = graph_data.instances.get(id) else { continue }
    let memberships = graph_data.instance_repositories.get(id) ?? set.empty()
    var found: List[Location] = []
    for row in incoming.get(id) ?? [] {
      continue unless row.repository in memberships
      for proof in row.edge.evidence {
        found = [@found, Location(repository: row.repository, path: proof.path, purl: instance.purl)]
      }
    }

    if found.is_empty() {
      for repository in memberships {
        if repository in group { found = [@found, Location(repository:, path: "", purl: instance.purl)] }
      }
    }

    for entry in found { if entry not in result { result = [@result, entry] } }
  }

  result |> sort-by(location_order) |> collect()
}

pure risk(
  graph_data: graph.Graph,
  group: Set[Str],
  instances: Map[Str, model.Instance],
  edges: List[graph.RepositoryEdge],
  ignored: Map[Str, List[Str]],
) -> Object {
  var issues: List[model.Issue] = []
  var missing: List[Object] = []
  for name in (group.to_list() |> sort-by(name_key) |> collect()) {
    let repo = graph_data.repositories.get(name) ?? model.repository_data(name, [], [], "")
    let ignored_rules = ignored.get(casefold.fold(name)) ?? []
    for issue in repo.issues {
      var skip = false
      if issue.kind == "missing_lock" {
        if let path = issue.path {
          let pieces = path.split("/")
          let directory = if pieces.len() == 1 { "." } else { pieces[..pieces.len() - 1].join("/") }
          skip = "rust-project:lockfile:" + directory in ignored_rules
        }
      }

      continue when skip
      issues = [@issues, issue]
      if issue.kind == "missing_lock" {
        missing = [@missing, {repository: name, path: issue.path, message: issue.message}]
      }
    }
  }

  var incoming: Map[Str, List[graph.RepositoryEdge]] = {}
  for row in edges {
    if row.repository in group {
      incoming = incoming.set(row.edge.to_id, [@incoming.get(row.edge.to_id) ?? [], row])
    }
  }

  var git = []
  var actions = []
  var images = []
  var artifacts = []
  var vendored = []
  for entry in instances {
    let instance = entry.value
    let members = graph_data.instance_repositories.get(entry.key) ?? set.empty()
    continue when [name for name in members if name in group].is_empty()
    let component = node_component(graph_data, entry.key)
    if instance.source_kind == "git" and (component == null or component.ecosystem != "github") {
      git = [@git, entry.key]
    }

    if instance.source_kind == "vendored" { vendored = [@vendored, entry.key] }
    continue when component == null
    let resolved = [row for row in incoming.get(entry.key) ?? [] if row.edge.resolution == "resolved"]
    if component.ecosystem == "github" {
      if resolved.is_empty() {
        actions = [@actions, entry.key]
      }
    } else if component.ecosystem == "docker" {
      if "digest=" not in instance.purl { images = [@images, entry.key] }
    } else if instance.source_kind == "url" and component.ecosystem == "artifact" {
      if resolved.is_empty() {
        artifacts = [@artifacts, entry.key]
      }
    }
  }

  var gaps: Map[Str, Int] = {}
  var errors: Map[Str, Int] = {}
  for issue in issues {
    if model.severity(issue.kind) == "gap" {
      gaps = gaps.set(issue.kind, (gaps.get(issue.kind) ?? 0) + 1)
    } else {
      errors = errors.set(issue.kind, (errors.get(issue.kind) ?? 0) + 1)
    }
  }

  let details: Object = {
    git_sources: git,
    unpinned_actions: actions,
    floating_images: images,
    missing_locks: missing,
    unpinned_artifacts: artifacts,
    vendored,
  }
  let rows: Object = {
    git_sources: locations(git, graph_data, group, incoming),
    unpinned_actions: locations(actions, graph_data, group, incoming),
    floating_images: locations(images, graph_data, group, incoming),
    unpinned_artifacts: locations(artifacts, graph_data, group, incoming),
  }
  {
    git_sources: metric(git.len(), "instances", "all instances"),
    unpinned_actions: metric(actions.len(), "instances", "GitHub Actions instances"),
    floating_images: metric(images.len(), "instances", "container image instances"),
    missing_locks: metric(missing.len(), "issues", "all coverage issues"),
    unpinned_artifacts: metric(artifacts.len(), "instances", "download artifact instances"),
    vendored: metric(vendored.len(), "instances", "all instances"),
    coverage_gaps: gaps,
    coverage_errors: errors,
    issues: metric(issues.len(), "issues", "selected repositories"),
    details,
    locations: rows,
  }
}

pure first_party(
  graph_data: graph.Graph,
  instances: Map[Str, model.Instance],
  edges: List[graph.RepositoryEdge],
) -> Object {
  var linked = 0
  var packages: Map[Str, Set[Str]] = {}
  for row in edges {
    continue unless graph.is_first_party_edge(graph_data, row.edge)
    linked = linked + 1
    guard let instance = instances.get(row.edge.to_id) else { continue }
    continue unless instance.component in graph_data.components
    packages = packages.set(instance.component, (packages.get(instance.component) ?? set.empty()).add(row.repository))
  }

  var rows: List[Object] = []
  for key in (packages.keys() |> sort |> collect()) {
    let component = graph_data.components.get(key) ?? model.Component(
      purl: "",
      ecosystem: "",
      name: "",
      display_name: "",
    )
    rows = [
      @rows,
      {
        component: key,
        name: component.name,
        ecosystem: component.ecosystem,
        repositories: (packages.get(key) ?? set.empty()).to_list() |> sort |> collect(),
      },
    ]
  }

  {
    edges: metric(linked, "edges", "all edges"),
    package_names: metric(rows.len(), "package names", "selected package names"),
    packages: rows,
  }
}

pure role_report(graph_data: graph.Graph, names: List[Str], policy: List[roles.Role]) -> Object {
  let found = [
    entry
    for entry in insights.owned(graph_data, insights.declarations(graph_data))
    if entry.repository in names
  ]
  var rows: List[Object] = []
  var repositories: Set[Str] = set.empty()
  for usage in insights.role_uses(policy, found) {
    for repository in insights.overlapping(usage) {
      let entries = usage.packages.get(repository) ?? {}
      var packages = []
      for item in entries { packages = packages + item.value }
      packages = packages |> sort |> collect()
      rows = [@rows, {repository, role: usage.role.name, packages}]
      repositories = repositories.add(repository)
    }
  }

  {repositories: metric(repositories.len(), "repositories", "selected repositories"), rows}
}

## Analyze selected repositories using supplied enrichment, policy and time.
export pure report(
  graph_data: graph.Graph,
  selected: List[Str]?,
  top: Int,
  cache: enrichment.Enrichment,
  now: Float,
  policy: List[roles.Role],
  ignored: Map[Str, List[Str]],
) -> Result[Object, Error] {
  let filter = if selected == null { null } else { set.from([casefold.fold(name) for name in selected]) }
  let names = [name for name in graph_data.repositories.keys() if filter == null or casefold.fold(name) in filter]
    |> sort-by(name_key)
    |> collect()
  let selected_names = set.from([casefold.fold(name) for name in names])
  let data = [graph_data.repositories.get(name)? for name in names]
  var instances: Map[Str, model.Instance] = {}
  for entry in graph_data.instances {
    let members = graph_data.instance_repositories.get(entry.key) ?? set.empty()
    if ! [name for name in members if casefold.fold(name) in selected_names].is_empty() {
      instances = instances.set(entry.key, entry.value)
    }
  }

  let edges = [row for row in graph_data.edges if casefold.fold(row.repository) in selected_names]
  let fork = set.from([name for name in names if "fork" in (graph_data.tags.get(name) ?? [])])
  let fleet = set.from([name for name in names if name not in fork])
  let result: Object = {
    repositories: names,
    composition: build_composition(data, instances, edges, graph_data),
    concentration: build_concentration(graph_data, names, instances, edges, top),
    divergence: build_divergence(graph_data, instances, edges),
    source_risk: risk(graph_data, fleet, instances, edges, ignored),
    source_risk_forks: risk(graph_data, fork, instances, edges, ignored),
    scopes: scopes(edges),
    first_party: first_party(graph_data, instances, edges),
    roles: role_report(graph_data, names, policy),
    freshness: freshness(data, cache, now),
  }
  Ok(result)
}

pure count(value: Any) -> Int { field(object(value), "value").require(Int) ?? 0 }

pure text_value(value: Any) -> Str {
  guard value != null else { return "" }
  if let Ok(text) = value.require(Str) { return text }
  codec.encode("json", value) ?? ""
}

pure table_list(value: Any) -> List[Object] {
  let entries = value.require(List[Any]) ?? []
  [object(item) for item in entries]
}

pure metric_lines(values: Object, keys: List[Str], prefix: Str) -> List[Str] {
  var lines = []
  for key in keys {
    let item = object(field(values, key))
    continue unless "value" in item
    let amount = count(item)
    let unit = text_value(field(item, "unit"))
    let denominator = text_value(field(item, "denominator"))
    lines = [@lines, f"{prefix}{key}: {amount} {unit} (denominator: {denominator})"]
  }

  lines
}

type MissingOrder = {folded: Str, repository: Str, path: Str}

pure missing_order(row: Object) -> MissingOrder {
  let repository = text_value(field(row, "repository"))
  MissingOrder(folded: casefold.fold(repository), repository:, path: text_value(field(row, "path")))
}

pure risk_lines(value: Object) -> List[Str] {
  let keys = [
    "git_sources",
    "unpinned_actions",
    "floating_images",
    "missing_locks",
    "unpinned_artifacts",
    "vendored",
    "issues",
  ]
  let location_rows = object(field(value, "locations"))
  let details = object(field(value, "details"))
  var lines = []
  for key in keys {
    lines = lines + metric_lines(value, [key], "  ")
    if key == "missing_locks" {
      for row in (table_list(field(details, key)) |> sort-by(missing_order) |> collect()) {
        let repository = text_value(field(row, "repository"))
        let path = text_value(field(row, "path"))
        let message = if path == "" { text_value(field(row, "message")) } else { path }
        lines = [@lines, f"    {repository} {message}"]
      }
    } else if key in ["git_sources", "unpinned_actions", "floating_images", "unpinned_artifacts"] {
      for row in table_list(field(location_rows, key)) {
        let repository = text_value(field(row, "repository"))
        let path = text_value(field(row, "path"))
        let purl = text_value(field(row, "purl"))
        let middle = if path == "" { "" } else { " " + path }
        lines = [@lines, f"    {repository}{middle} {purl}"]
      }
    }
  }

  lines
}

## Render a report in the native command's human-readable format.
export proc report_text(value: Object) [time, error] -> Result[List[Str], Error] {
  var lines = ["composition"]
  let composition = object(field(value, "composition"))
  lines = lines + metric_lines(
    composition,
    ["repositories", "projects", "package_names", "name_versions", "instances", "direct_edges", "transitive_edges"],
    "  ",
  )
  let ecosystem_rows = object(field(composition, "ecosystems"))
  for name in ecosystems {
    continue unless name in ecosystem_rows
    lines = [@lines, f"  {name}"]
    lines = lines + metric_lines(
      object(field(ecosystem_rows, name)),
      ["projects", "package_names", "name_versions", "instances", "edges"],
      "    ",
    )
  }

  let concentration = object(field(value, "concentration"))
  let top = field(concentration, "top").require(Int) ?? 0
  let packages = count(field(concentration, "package_names"))
  lines = [@lines, "", f"concentration (top {top} of {packages} package names)"]
  let rows = table_list(field(concentration, "rows"))
  let limit = if top < 0 {
    if rows.len() + top < 0 { 0 } else { rows.len() + top }
  } else if top < rows.len() {
    top
  } else {
    rows.len()
  }
  for row in rows[..limit] {
    let name = text_value(field(row, "name"))
    let ecosystem = text_value(field(row, "ecosystem"))
    let direct = count(field(row, "direct_repositories"))
    let all = count(field(row, "all_repositories"))
    let denominator = text_value(field(object(field(row, "all_repositories")), "denominator"))
    lines = [@lines, f"  {name} ({ecosystem}) {direct} direct, {all} total of {denominator}"]
  }

  let divergence = object(field(value, "divergence"))
  let fleet = count(field(divergence, "fleet"))
  let local = count(field(divergence, "within_repository"))
  lines = [@lines, "", f"divergence: {fleet} package names across the fleet, {local} within one repository"]
  let divergent = table_list(field(divergence, "packages"))
  let cap = if divergent.len() < 20 { divergent.len() } else { 20 }
  for row in divergent[..cap] {
    let component = text_value(field(row, "component"))
    let versions = [text_value(field(item, "version")) for item in table_list(field(row, "versions"))]
    lines = [@lines, f"  {component}: {versions.join(", ")}"]
  }

  lines = [@lines, "", "source risk", @risk_lines(object(field(value, "source_risk")))]
  lines = [@lines, "", "source risk in forks", @risk_lines(object(field(value, "source_risk_forks")))]
  lines = [
    @lines,
    "",
    "scopes",
    @metric_lines(object(field(object(field(value, "scopes")), "by_scope")), scope_names, "  "),
  ]
  let first = object(field(value, "first_party"))
  let edge_count = count(field(first, "edges"))
  let package_count = count(field(first, "package_names"))
  lines = [
    @lines,
    "",
    f"first-party links: {edge_count} edges, {package_count} package names",
    "",
    "curated-role overlap",
  ]
  let role_rows = table_list(field(object(field(value, "roles")), "rows"))
  if role_rows.is_empty() {
    lines = [@lines, "  none"]
  } else {
    for row in role_rows {
      let repository = text_value(field(row, "repository"))
      let role = text_value(field(row, "role"))
      let names = field(row, "packages").require(List[Str]) ?? []
      lines = [@lines, f"  {repository} [{role}]: {names.join(", ")}"]
    }
  }

  let fresh = object(field(value, "freshness"))
  lines = [@lines, ""]
  if field(fresh, "available") is true {
    let fetched = field(fresh, "fetched_at").require(Float) ?? 0.0
    let seconds = fetched.floor() ?? 0
    let stamp = time.format(seconds * 1000000000, "%Y-%m-%dT%H:%M:%SZ", utc: true)?
    let checked = count(field(fresh, "checked"))
    let stale = count(field(fresh, "stale"))
    let unchecked = count(field(fresh, "not_checked"))
    let vulnerable = count(field(fresh, "vulnerable"))
    let total = count(field(fresh, "total"))
    lines = [
      @lines,
      f"freshness: {checked} checked, {stale} stale, {unchecked} not checked, {vulnerable} vulnerable of {total} instances (fetched_at {stamp})",
    ]
  } else {
    lines = [@lines, "freshness: not checked (run repomod deps enrich)"]
  }

  Ok(lines)
}
