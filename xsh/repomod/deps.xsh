##! Inspect tracked dependency inventories without regenerating them.

use audit_publications
use audit_registry
use casefold
use command_scan
use compile_cache
use dependency_analysis
use dependency_command_policy
use dependency_convergence as convergence
use dependency_enrich
use dependency_enrichment
use dependency_graph
use dependency_load
use dependency_loc_view
use dependency_model as model
use dependency_ownership
use dependency_render
use dependency_roles
use dependency_store
use deps_diff
use fleet.cache
use fleet.checkout
use fleet.facts
use fleet.github
use fleet.intent
use fleet.views
use fleet_data
use jsonout
use mirror_locks
use mirror_plan
use mirror_publish
use ownedpolicy
use python_standard
use registry_policy
use selection
use status
use stdlib.git

const inventory = p"fleet/dependencies/v1"
const wire_inventory = "data/dependencies/v1"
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

type Snapshot = {
  present: Bool,
  entries: Map[Str, model.IndexEntry],
  repositories: Map[Str, model.RepositoryData],
}

type Change = {
  repository: Str,
  status: Str,
  state: intent.Object,
  commit: intent.Object,
  instances: intent.Object,
  versions: List[intent.Object],
  sources: List[intent.Object],
  issues: intent.Object,
}

proc document(root: Path, file: Path, revision: Str?) -> Result[Str?] {
  guard revision != null else {
    let entry = root / file
    return Ok(null) unless entry.is_file() ?? false
    return Ok(entry.read_text()?)
  }

  let result = run.capture --text --timeout=120s git -C $root show f"{revision}:./{file}"
  Ok(if result.status.ok { result.stdout } else { null })
}

proc load(root: Path, revision: Str?, wanted: Set[Str]? = null) -> Result[Snapshot] {
  guard let index = document(root, inventory / "index.json", revision)? else {
    return Ok(Snapshot(present: false, entries: {}, repositories: {}))
  }
  let entries = dependency_load.parse_index(codec.decode("json", index)?)?
  var repositories: Map[Str, model.RepositoryData] = {}
  for name in entries.keys() {
    continue when wanted != null and name not in wanted
    let file = dependency_store.repository_file(inventory, name)?
    if let text = document(root, file, revision)? {
      repositories = repositories.set(name, dependency_load.parse_repository(codec.decode("json", text)?)?)
    } else {
      fail f"dependency inventory file is missing: {root / file}" when revision == null
    }
  }

  Ok(Snapshot(present: true, entries:, repositories:))
}

pure string(row: intent.Object, key: Str) -> Str { intent.field(row, key).require(Str) ?? "" }

pure rows(row: intent.Object, key: Str) -> List[intent.Object] {
  intent.field(row, key).require(List[intent.Object]) ?? []
}

pure distinct(values: List[Str]) -> List[Str] { intent.sorted(set.from(values).to_list()) }

pure subtract(left: List[Str], right: List[Str]) -> List[Str] {
  [key for key in left if ! (key in right)]
}

pure issue_key(row: model.Issue) -> Str { [row.kind, row.path ?? "", row.locator ?? "", row.message].join("\0") }

pure id(row: model.Instance) -> Str { row.id }

pure version_row(component: model.Component, old: Str?, new: Str?, change: Str) -> intent.Object {
  {component: component.purl, name: component.name, ecosystem: component.ecosystem, old, new, direction: change}
}

pure versions_by_component(instances: List[model.Instance]) -> Map[Str, Set[Str]] {
  var result: Map[Str, Set[Str]] = {}
  for row in instances {
    if let version = row.version {
      result = result.set(row.component, (result.get(row.component) ?? set.empty()).add(version))
    }
  }

  result
}

pure versions(
  before: List[model.Instance],
  after: List[model.Instance],
  components: Map[Str, model.Component],
) -> Result[List[intent.Object]] {
  let earlier = versions_by_component(before)
  let later = versions_by_component(after)
  let result: List[intent.Object] = collect {
    for key in intent.sorted(components.keys()) {
      let component = components[key]
      let old = intent.sorted((earlier.get(key) ?? set.empty()).to_list())
      let new = intent.sorted((later.get(key) ?? set.empty()).to_list())
      let added = subtract(new, old)
      let removed = subtract(old, new)
      if added.len() == 1 and removed.len() == 1 {
        yield version_row(
          component,
          removed[0],
          added[0],
          deps_diff.direction(removed[0], added[0], component.ecosystem)?,
        )
      } else {
        for value in added { yield version_row(component, null, value, "added") }
        for value in removed { yield version_row(component, value, null, "removed") }
      }
    }
  }
  Ok(result)
}

pure by_version(values: List[model.Instance]) -> Map[Str, model.Instance] {
  var result: Map[Str, model.Instance] = {}
  let sorted_values = values |> sort-by(id) |> collect()
  for row in sorted_values {
    let key = row.component + "\0" + (row.version ?? "")
    if key not in result { result = result.set(key, row) }
  }

  result
}

type Source = {kind: Str, registry_url: Str?, repository_url: Str?, vcs_url: Str?, commit: Str?}

pure source_of(row: model.Instance) -> Source {
  {
    kind: row.source_kind,
    registry_url: row.registry_url,
    repository_url: row.repository_url,
    vcs_url: row.vcs_url,
    commit: row.commit,
  }
}

pure url(row: model.Instance) -> Str? {
  for value in [row.registry_url, row.vcs_url, row.repository_url] { return value when (value ?? "") != "" }
  null
}

pure sources(
  before: List[model.Instance],
  after: List[model.Instance],
  components: Map[Str, model.Component],
) -> List[intent.Object] {
  let old = by_version(before)
  let new = by_version(after)
  let changes: List[intent.Object] = collect {
    for key in intent.sorted(old.keys()) {
      let a = old[key]
      guard let b = new.get(key) else { continue }
      if a.component in components and source_of(a) != source_of(b) {
        yield {
          component: a.component,
          version: a.version,
          old: a.source_kind,
          new: b.source_kind,
          old_url: url(a),
          new_url: url(b),
        }
      }
    }
  }
  changes
}

pure only_instances(instances: List[model.Instance], other: List[model.Instance]) -> List[model.Instance] {
  let known = set.from([row.id for row in other])
  let keyed = {[row.id]: row for row in instances if row.id not in known}
  [row.value for row in keyed] |> sort-by(id) |> collect()
}

pure only_issues(issues: List[model.Issue], other: List[model.Issue]) -> List[model.Issue] {
  let known = set.from([issue_key(row) for row in other])
  let keyed = {[issue_key(row)]: row for row in issues if issue_key(row) not in known}
  [row.value for row in keyed] |> sort-by(issue_key) |> collect()
}

pure instance_fields(row: model.Instance) -> intent.Object {
  {id: row.id, purl: row.purl, component: row.component, version: row.version, source_kind: row.source_kind}
}

pure issue_fields(row: model.Issue) -> intent.Object {
  {kind: row.kind, path: row.path, locator: row.locator, message: row.message}
}

pure compare(name: Str, old: Snapshot, new: Snapshot) -> Result[Change?] {
  let a = old.entries.get(name) ?? null
  let b = new.entries.get(name) ?? null
  let before = old.repositories.get(name) ?? null
  let after = new.repositories.get(name) ?? null
  return Ok(null) when a == b and before == after
  let status = if a == null { "added" } else if b == null { "removed" } else { "changed" }
  let state: intent.Object = {old: a?.state, new: b?.state}
  let commit: intent.Object = {old: a?.commit, new: b?.commit}
  let left = before?.instances ?? []
  let right = after?.instances ?? []
  let left_issues = before?.issues ?? []
  let right_issues = after?.issues ?? []
  var added = right
  var removed = left
  var introduced = right_issues
  var resolved = left_issues
  var changes: List[intent.Object] = []
  var changed_sources: List[intent.Object] = []
  if status == "changed" {
    return Ok(null) when before == null and after == null
    added = only_instances(right, left)
    removed = only_instances(left, right)
    introduced = only_issues(right_issues, left_issues)
    resolved = only_issues(left_issues, right_issues)
    let components = {[row.purl]: row for row in (after?.components ?? []) + (before?.components ?? [])}
    changes = versions(left, right, components)?
    changed_sources = sources(left, right, components)
    return Ok(null) when added.is_empty() and removed.is_empty() and introduced.is_empty() and resolved.is_empty()
      and changes.is_empty() and changed_sources.is_empty() and a?.state == b?.state and a?.commit == b?.commit
  }

  Ok(
    Change(
      repository: name,
      status:,
      state:,
      commit:,
      instances: {
        added: [instance_fields(row) for row in added],
        removed: [instance_fields(row) for row in removed],
      },
      versions: changes,
      sources: changed_sources,
      issues: {new: [issue_fields(row) for row in introduced], resolved: [issue_fields(row) for row in resolved]},
    ),
  )
}

pure metric(value: Int, unit: Str, denominator: Str) -> intent.Object { {value, unit, denominator} }

pure summary(changes: List[Change]) -> intent.Object {
  var counts: Map[Str, Int] = {}
  for change in changes {
    for item in change.versions {
      let key = string(item, "direction")
      counts = counts.set(key, (counts.get(key) ?? 0) + 1)
    }

    for pair in [
      ["instances_added", "added"],
      ["instances_removed", "removed"],
      ["issues_new", "new"],
      ["issues_resolved", "resolved"],
    ] {
      let key = pair[0]
      let size = rows(change.instances, pair[1]).len() + rows(change.issues, pair[1]).len()
      counts = counts.set(key, (counts.get(key) ?? 0) + size)
    }

    counts = counts.set("sources_changed", (counts.get("sources_changed") ?? 0) + change.sources.len())
  }

  {
    repositories: metric(changes.len(), "repositories", "selected repositories"),
    instances_added: metric(counts.get("instances_added") ?? 0, "instances", "all instances"),
    instances_removed: metric(counts.get("instances_removed") ?? 0, "instances", "all instances"),
    versions_upgraded: metric(counts.get("upgrade") ?? 0, "version changes", "all version changes"),
    versions_downgraded: metric(counts.get("downgrade") ?? 0, "version changes", "all version changes"),
    versions_changed: metric(counts.get("changed") ?? 0, "version changes", "all version changes"),
    versions_added: metric(counts.get("added") ?? 0, "version changes", "all version changes"),
    versions_removed: metric(counts.get("removed") ?? 0, "version changes", "all version changes"),
    sources_changed: metric(counts.get("sources_changed") ?? 0, "sources", "all instances"),
    issues_new: metric(counts.get("issues_new") ?? 0, "issues", "all coverage issues"),
    issues_resolved: metric(counts.get("issues_resolved") ?? 0, "issues", "all coverage issues"),
  }
}

proc render(changes: List[Change], baseline: Bool) {
  if ! baseline { print "no baseline" } else if changes.is_empty() { print "no changes" }
  for change in changes {
    var header = f"{change.repository} ({change.status})"
    if change.status == "changed" {
      header = header + f": {intent.field(change.commit, "old").require(Str) ?? "?"} -> {intent.field(change.commit, "new").require(Str) ?? "?"}"
      if intent.field(change.state, "old") != intent.field(change.state, "new") {
        header = header + f", {string(change.state, "old")} -> {string(change.state, "new")}"
      }
    }

    print $header
    for item in rows(change.instances, "added") { print f"    + {string(item, "purl")}" }
    for item in rows(change.instances, "removed") { print f"    - {string(item, "purl")}" }
    for item in change.versions {
      let name = string(item, "name")
      let kind = string(item, "direction")
      if kind == "added" {
        print f"    + {name}@{string(item, "new")}"
      } else if kind == "removed" {
        print f"    - {name}@{string(item, "old")}"
      } else {
        print f"    ~ {name}: {string(item, "old")} -> {string(item, "new")} ({kind})"
      }
    }

    for item in change.sources {
      print f"    source ~ {string(item, "component")} {string(item, "version")}: {string(item, "old")} -> {string(item, "new")}"
    }

    for item in rows(change.issues, "new") {
      print ("    " + f"+ issue {string(item, "kind")} {string(item, "path")}".trim())
    }

    for item in rows(change.issues, "resolved") {
      print ("    " + f"- issue {string(item, "kind")} {string(item, "path")}".trim())
    }
  }
}

pure folded(value: Str) -> Str { value.lower() }

## Compare tracked inventory data at two revisions or against the working tree.
export proc run_diff(
  root: Path,
  base: Str,
  target: Str?,
  machine: Bool,
) [fs, process, error, io] -> Result[Unit, Error] {
  let base_oid = revision_oid(root, base)?
  var target_oid = null
  if target != null { target_oid = revision_oid(root, target)? }
  let old = load(root, base_oid)?
  var changes: List[Change] = []
  if old.present {
    let new = load(root, target_oid)?
    let names = distinct(old.entries.keys() + new.entries.keys()) |> sort-by(folded) |> collect()
    for name in names {
      if let change = compare(name, old, new)? { changes = [@changes, change] }
    }
  }

  if machine {
    let reply: intent.Object = {
      baseline: old.present,
      from: base,
      to: target ?? "working tree",
      inventory: wire_inventory,
      summary: summary(changes),
      repositories: changes,
    }
    print (codec.encode("json", reply)?)
  } else {
    render(changes, old.present)
  }

  Ok()
}

proc revision_oid(root: Path, revision: Str) -> Result[Str] {
  guard let sha = git.commit_id(root, revision) else { fail f"unknown revision: {revision}" }
  Ok(sha)
}

type Query = {text: Str, ecosystem: Str?, name: Str, version: Str?}

type Hop = {
  scope: Str,
  relation: Str,
  constraint: Str?,
  condition: Str?,
  resolution: Str,
  from: Str,
  to: Str,
  evidence: List[model.Evidence],
}

type Walk = {nodes: List[Str], edges: List[Hop]}

type WhyPath = {
  repository: Str,
  project: Str,
  target: Str,
  nodes: List[Str],
  labels: List[Str],
  edges: List[Hop],
}

type Walks = {paths: List[WhyPath], truncated: Bool}

type Explanation = {matched: List[Str], paths: List[WhyPath], truncated: Bool}

pure parse_query(text: Str) -> Result[Query] {
  var name = text.trim()
  fail "package is empty" when name == ""
  var ecosystem = null
  let parts = name.split(":")
  if parts.len() > 1 and parts[0] in ecosystems and parts[1..].join(":") != "" {
    ecosystem = parts[0]
    name = parts[1..].join(":")
  }

  var version = null
  let scoped = name.starts_with("@")
  let segments = name.split("@")
  if (scoped and segments.len() > 2) or (! scoped and segments.len() > 1) {
    let index = if scoped { 2 } else { segments.len() - 1 }
    let suffix = segments[index..].join("@")
    if suffix != "" { version = suffix }
    name = segments[..index].join("@")
  }

  Ok(Query(text:, ecosystem:, name:, version:))
}

pure normalized(ecosystem: Str, name: Str) -> Str {
  return rx"_".replace(casefold.fold(name), with: "-") when ecosystem == "cargo"
  return rx"[-_.]+".replace(name.lower(), with: "-") when ecosystem == "pypi"
  return casefold.fold(name) when ecosystem in ["npm", "github"]
  name
}

pure matches_query(query: Query, version: Str?, component: model.Component?) -> Bool {
  guard let found = component else { return false }
  (query.ecosystem == null or query.ecosystem == found.ecosystem) and (query.version == null or version == query.version)
    and normalized(found.ecosystem, query.name) in [
      normalized(found.ecosystem, found.name),
      normalized(found.ecosystem, found.display_name),
    ]
}

pure identity(name: Str, row: model.Instance) -> Str {
  let owner = if row.source_kind in ["path", "workspace", "vendored"] { name } else { null }
  let repository = if row.source_kind == "registry" { null } else { row.repository_url }
  "[" + [
    jsonout.string(row.source_kind),
    jsonout.optional(owner),
    jsonout.optional(repository),
    jsonout.optional(row.vcs_url),
    jsonout.optional(row.commit),
    if row.first_party { "true" } else { "false" },
  ].join(",") + "]"
}

pure walk_key(row: Walk) -> Str { row.nodes.join("\0") }

pure path_key(row: WhyPath) -> Str {
  let length = f"0000000000{row.nodes.len()}"
  length[length.count_chars() - 10..] + row.nodes.join("\0")
}

pure paths_from(
  name: Str,
  project: Str,
  targets: Set[Str],
  labels: Map[Str, Str],
  outgoing: Map[Str, List[Hop]],
  cap: Int,
) -> Walks {
  var frontier = [Walk(nodes: [project], edges: [])]
  var paths: List[WhyPath] = []
  var explored = 0
  var truncated = false
  while ! frontier.is_empty() {
    var upcoming: List[Walk] = []
    let ordered = frontier |> sort-by(walk_key) |> collect()
    for row in ordered {
      let adjacent = outgoing.get(row.nodes[-1]) ?? []
      for edge in adjacent {
        let target = edge.to
        continue when target in row.nodes
        let nodes = [@row.nodes, target]
        let edges = [@row.edges, edge]
        if target in targets {
          if paths.len() < cap {
            paths = [
              @paths,
              WhyPath(
                repository: name,
                project:,
                target:,
                nodes:,
                labels: [
                  labels.get(node) ?? node
                  for node in nodes
                ],
                edges:,
              ),
            ]
          } else {
            truncated = true
          }
        } else {
          explored = explored + 1
          return Walks(paths:, truncated: true) when explored > 200000
          upcoming = [@upcoming, Walk(nodes:, edges:)]
        }
      }
    }

    frontier = upcoming
  }

  Walks(paths:, truncated:)
}

pure explain(loaded: Snapshot, names: List[Str], query: Query, cap: Int) -> Explanation {
  var components: Map[Str, model.Component] = {}
  var identities: Map[Str, Set[Str]] = {}
  for entry in loaded.repositories {
    for row in entry.value.components { components = components.set(row.purl, row) }
    for row in entry.value.instances {
      identities = identities.set(row.id, (identities.get(row.id) ?? set.empty()).add(identity(entry.key, row)))
    }
  }

  var paths: List[WhyPath] = []
  var matched = []
  var truncated = false
  for name in distinct(names) {
    guard let data = loaded.repositories.get(name) else { continue }
    var aliases: Map[Str, Str] = {}
    var labels: Map[Str, Str] = {}
    let matching = collect {
      for row in data.instances {
        var key = row.id
        if (identities.get(row.id) ?? set.empty()).len() > 1 {
          key = row.id + ":" + hash.sha256(bytes.from_text(identity(name, row))).hex()
        }

        aliases = aliases.set(row.id, key)
        let component = components.get(row.component) ?? null
        let label = component?.display_name ?? row.component
        labels = labels.set(key, if let version = row.version { f"{label}@{version}" } else { label })
        yield key when matches_query(query, row.version, component)
      }
    }

    continue when matching.is_empty()
    matched = matched + matching
    var outgoing: Map[Str, List[Hop]] = {}
    for row in data.edges {
      let from = aliases.get(row.from_id) ?? row.from_id
      let hop = Hop(
        scope: row.scope,
        relation: row.relation,
        constraint: row.constraint,
        condition: row.condition,
        resolution: row.resolution,
        from:,
        to: aliases.get(row.to_id) ?? row.to_id,
        evidence: row.evidence,
      )
      outgoing = outgoing.set(from, [@outgoing.get(from) ?? [], hop])
    }

    for project in distinct([row.id for row in data.projects]) {
      let found = paths_from(name, project, set.from(matching), labels, outgoing, cap)
      paths = paths + found.paths
      truncated = truncated or found.truncated
    }
  }

  Explanation(matched: distinct(matched), paths: paths |> sort-by(path_key) |> collect(), truncated:)
}

proc render_why(query: Query, result: Explanation) {
  if result.matched.is_empty() {
    print f"no matching package: {query.text}"
    return
  }

  print f"{query.text}: {result.matched.len()} instance(s), {result.paths.len()} path(s)"
  for name in distinct([row.repository for row in result.paths]) {
    print $name
    let paths = [row for row in result.paths if row.repository == name]
    for project in distinct([row.project for row in paths]) {
      print f"    {project}"
      for row in paths {
        continue unless row.project == project
        let edge = row.edges[-1]
        let constraint = edge.constraint ?? ""
        let suffix = if constraint == "" { "" } else { f", constraint={constraint}" }
        print f"        {row.labels.join(" -> ")} [{edge.scope}, {edge.resolution}{suffix}]"
      }
    }
  }

  if result.truncated { print "    truncated: path limit reached" }
}

## Explain paths from catalogued projects to matching package instances.
export proc run_why(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  package: Str,
  cap: Int,
  machine: Bool,
) [fs, net, process, env, error, io] -> Result[Int, Error] {
  fail "max-paths must be at least one" when cap < 1
  let query = parse_query(package)?
  let candidates = selection.repositories(views.inventory(data)?, filters)?
  let loaded = load(root, null)?
  fail f"dependency inventory not found: {root}/{inventory}/index.json" unless loaded.present
  let available = [name for name in candidates if name in loaded.repositories]
  let names = visible(available, filters)?
  let result = explain(loaded, names, query, cap)
  if machine {
    print (codec.encode(
      "json",
      {package: query, matched: result.matched, paths: result.paths, truncated: result.truncated},
    )?)
  } else {
    render_why(query, result)
  }

  Ok(if result.paths.is_empty() { 1 } else { 0 })
}

proc visible(available: List[Str], filters: selection.Filters) -> Result[List[Str], Error] {
  var names = available
  if ! filters.include_private and filters.repos.is_empty() {
    let metadata = github.metadata(available, github.client())?
    names = []
    for name in available {
      let row = intent.object_at(metadata, name)?
      let private = intent.field(row, "private")
      fail f"visibility unavailable for {name}" when private == null
      if private is false { names = [@names, name] }
    }
  }

  Ok(names)
}

proc build_graph(root: Path, metadata: Map[Str, intent.Object], native: Str) -> Result[dependency_graph.Graph, Error] {
  let loaded = dependency_load.load_inventory(root / inventory)?
  var tags: Map[Str, List[Str]] = {}
  for {key, value} in metadata {
    tags = tags.set(key, intent.field(value, "tags").require()?)
  }

  dependency_graph.build_graph(loaded, tags, set.from([native]))
}

## Classify packages and commands in the selected dependency inventory.
export proc run_ownership(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  machine: Bool,
) [fs, net, process, env, error, io] -> Result[Int, Error] {
  let metadata = views.inventory(data)?
  let selected = selection.repositories(metadata, filters)?
  let graph = build_graph(root, metadata, registry_policy.current()?.cargo_native)?
  let names = visible(selected, filters)?
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = catalog.parent() / "policy"
  let source = (policy / "owned-substitutes.toml").read_text()?
  let owned = dependency_command_policy.owned_commands(ownedpolicy.load(policy / "owned-tools.toml")?)
  let baseline = command_scan.policy()?.baseline
  let value = dependency_ownership.ownership(graph, source, owned, baseline, names)?
  if machine {
    print (codec.encode("json", value)?)
  } else {
    for line in dependency_ownership.ownership_text(value) { print $line }
  }

  Ok(0)
}

## Summarize selected graph records using cached enrichment and catalog lock exemptions.
export proc run_report(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  machine: Bool,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let metadata = views.inventory(data)?
  let selected = selection.repositories(metadata, filters)?
  let graph = build_graph(root, metadata, registry_policy.current()?.cargo_native)?
  let names = visible(selected, filters)?
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let roles = dependency_roles.load_roles(catalog.parent() / "dependency-roles.toml")?
  let enrichment = dependency_enrichment.load_cache(cache.file("deps-enrichment.json"))?
  var ignored: Map[Str, List[Str]] = {}
  for {key, value} in metadata {
    let overrides = intent.object_at(value, "overrides")?
    ignored = ignored.set(casefold.fold(key), intent.field(overrides, "ignore").require(List[Str]) ?? [])
  }

  let now = f"{time.now()}" as Float / 1000.0
  let report = dependency_analysis.report(graph, names, 20, enrichment, now, roles, ignored)?
  if machine {
    print (codec.encode("json", report)?)
  } else {
    for line in dependency_analysis.report_text(report)? { print $line }
  }

  Ok(0)
}

## Update the shared enrichment cache for all catalogued repositories.
export proc run_enrich(
  root: Path,
  data: intent.Object,
  offline: Bool,
  refresh: Bool,
  machine: Bool,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let metadata = views.inventory(data)?
  let policy = registry_policy.current()?
  let graph = build_graph(root, metadata, policy.cargo_native)?
  let registries = audit_registry.RegistrySources(
    cargo: policy.cargo_source,
    npm: policy.npm_registry,
    python: policy.python_index,
  )
  let now = f"{time.now()}" as Float / 1000.0
  let selected = [entry.key for entry in metadata]
  let outcome = dependency_enrich.enrich(
    graph,
    selected,
    offline,
    refresh,
    cache.file("deps-enrichment.json"),
    now,
    registries,
    audit_publications.Pacer(0),
    null,
  )?
  let value = outcome.report
  if machine {
    print (codec.encode("json", dependency_enrichment.report_document(value))?)
  } else {
    print dependency_enrichment.summary_text(value)
  }

  Ok(dependency_enrichment.exit_status(value))
}

pure snapshot(loaded: dependency_load.Inventory) -> Snapshot {
  {present: true, entries: loaded.entries, repositories: loaded.repositories}
}

## Inventory gaps and new provider choices need different remediation.
export type Regressions = {missing: List[Str], lost: List[Str], added: List[convergence.Choice], unreviewed: List[Str]}

## Apply the invoking checker's role policy to both inventories.
export proc convergence_regressions(root: Path, base: Str, policy_root: Path) -> Result[Regressions, Error] {
  let revision = revision_oid(root, base)?
  let current = dependency_load.load_inventory(root / inventory)?
  let names = [entry.key for entry in current.repositories if "fork" not in entry.value.tags] |> sort |> collect()
  let old = load(root, revision, set.from(names))?
  fail "baseline has no dependency inventory" unless old.present
  let prior = [name for name in names if name in old.repositories]
  let policy = dependency_roles.load_roles(policy_root / "fleet/dependency-roles.toml")?
  let before = convergence.debt(policy, convergence.scan(policy, old.repositories, prior))
  let after = convergence.debt(policy, convergence.scan(policy, current.repositories, names))
  let missing = [name for name in names if name in old.entries and name not in old.repositories]
  let lost = [name for name in prior if old.repositories[name].issues.is_empty() and ! current.repositories[name].issues.is_empty()]
  let cache = p"fleet/policy/compile-cache.toml"
  dependency_store.refuse_symlinks(root / cache)
  let previous = document(root, cache, revision)?
  let updated = document(root, cache, null)?
  fail "compile-cache policy disappeared" when previous != null and updated == null
  let unreviewed = compile_cache.unreviewed_changes(previous ?? "version = 1", updated ?? "version = 1")?
  Ok(Regressions(missing:, lost:, added: [item for item in after if item not in before], unreviewed:))
}

## Compare only the visible repositories before counting changes for dashboard pages.
export proc dashboard_diff(
  root: Path,
  visible_inventory: dependency_load.Inventory,
  previous: dependency_load.Inventory?,
) -> Result[dependency_render.Delta?, Error] {
  let current = snapshot(visible_inventory)
  let old = if previous != null {
    snapshot(previous)
  } else {
    guard let revision = revision_oid(root, "HEAD~1") else { return Ok(null) }
    guard let base = load(root, revision, set.from(visible_inventory.repositories.keys())) else { return Ok(null) }
    base
  }
  let changed: List[Change] = collect {
    if old.present {
      let names = current.repositories.keys() |> sort-by(folded) |> collect()
      for name in names {
        if let change = compare(name, old, current)? { yield change }
      }
    }
  }
  let result: intent.Object = {
    baseline: old.present,
    summary: summary(changed),
    repositories: changed,
    from: if previous == null { "HEAD~1" } else { "previous snapshot" },
    to: if previous == null { "working tree" } else { "preview" },
  }
  Ok(dependency_render.Delta(changes: result, previous: old.repositories))
}

proc dashboard_status(data: intent.Object, names: List[Str]) -> Result[Map[Str, List[status.StatusItem]], Error] {
  return Ok({}) when names.is_empty()
  let filters = selection.Filters(repos: names, owners: [], tags: [], rules: [], include_private: true)
  let report = status.collect(data, status.Options(filters:, offline: false, refresh: false, checkout_override: null))?
  var observed: Map[Str, List[status.StatusItem]] = {}
  for row in report.rows {
    let name = intent.field(row, "repository").require(Str)?
    observed = observed.set(name, status.dashboard_items(row))
  }

  Ok(observed)
}

type Audience = {shown: Set[Str], remotes: intent.Object}

# Fleet pages reach beyond the selected inventory, so every catalogued name needs a visibility answer.
# A name GitHub doesn't confirm as public stays hidden.
proc audience(
  metadata: Map[Str, intent.Object],
  selected: List[Str],
  filters: selection.Filters,
) -> Result[Audience, Error] {
  return Ok(Audience(set.from(selected), {})) unless filters.repos.is_empty()
  return Ok(Audience(set.from(metadata.keys()), {})) when filters.include_private
  let asked = [name for {key: name, value: row} in metadata if name in selected or "management_exclusion" not in row]
  let fetched = github.metadata(asked, github.client())?
  let at = facts.timestamp(time.now() * 1000000)?
  let remotes: intent.Object = {entry.key: entry.value.require(intent.Object)?.set("observed_at", at).set("age_seconds", 0) for entry in fetched}
  var shown: Set[Str] = set.empty()
  for name in asked {
    let private = intent.field(intent.object_at(remotes, name)?, "private")
    fail f"visibility unavailable for {name}" when private == null and name in selected
    if private is false { shown = shown.add(name) }
  }

  Ok(Audience(shown:, remotes:))
}

# Without live observations the snapshot carries intent alone, and nothing is reported as ready.
type PortfolioSnapshot = {response: intent.Object, metadata: intent.Object}

proc portfolio_snapshot(
  root: Path,
  data: intent.Object,
  remotes: intent.Object,
  observe: Bool,
) -> Result[PortfolioSnapshot, Error] {
  let request: intent.Object = {views: ["repositories", "campaigns"], freshness: "cached"}
  let accepted = views.normalize_snapshot(request, views.inventory(data)?)?
  let now = time.now() * 1000000
  let known: intent.Object = if observe {
    facts.collect(data, accepted, root / "fleet", now)?
  } else {
    {metadata: remotes}
  }
  Ok(PortfolioSnapshot(
    response: views.project(data, intent.intent_revision(data)?, known, accepted, facts.timestamp(now)?)?,
    metadata: intent.object_at(known, "metadata")?,
  ))
}

## Dashboard output and monotonic phase boundaries in nanoseconds.
export type RenderReport = {pages: Int, bytes: Int, shown: Str, loaded: Int, visible: Int, observed: Int, finished: Int}

## Limit changes and status queries to the same visible repositories as the rendered pages.
export proc render_dashboard(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  output: Str,
  with_status: Bool,
) [fs, net, process, env, time, error] -> Result[RenderReport, Error] {
  let metadata = views.inventory(data)?
  let selected = selection.repositories(metadata, filters)?
  let loaded = dependency_load.load_inventory(root / inventory)?
  let after_load = time.monotonic()?
  let public = audience(metadata, selected, filters)?
  let shown = public.shown
  let names = set.from([name for name in selected if name in shown])
  let hidden = set.from([name for name in selected if name not in names])
  let excluded = set.from([name for name in loaded.repositories.keys() if name not in names])
  let allowed = dependency_load.excluding(loaded, excluded)
  let policy = registry_policy.current()?
  var tags: Map[Str, List[Str]] = {}
  for name in names { tags = tags.set(name, intent.field(metadata.get(name)?, "tags").require()?) }
  let graph = dependency_graph.build_graph(allowed, tags, set.from([policy.cargo_native]))?
  let after_visibility = time.monotonic()?
  let details = if with_status { dashboard_status(data, graph.repositories.keys())? } else { null }
  let intended = portfolio_snapshot(root, data, public.remotes, with_status)?
  let authority = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}".parent().parent()
  let fleet = fleet_data.load(
    authority,
    root / inventory,
    intended.response,
    intended.metadata,
    shown,
    with_status,
    graph.repositories,
    null,
  )?
  let after_status = time.monotonic()?
  let changes = dashboard_diff(root, allowed, null)?
  let enrichment = dependency_enrichment.load_cache(cache.file("deps-enrichment.json"))?
  let counts = dependency_loc_view.load(root / "fleet/loc/v1")?
  let lines = dependency_loc_view.Data(
    [
      row
      for row in counts.repositories
      if row.name in names or row.name in hidden
    ],
    counts.version,
    counts.span,
    counts.missing,
  )
  let now = f"{time.now()}" as Float / 1000.0
  let base = path.absolute(root)?.normalize()
  let directory = if output.starts_with("~/") {
    fp"{e"HOME"?}/{output[2..]}"
  } else if output.starts_with("/") {
    fp"{output}"
  } else {
    base / output
  }
  let built = dependency_render.render(
    p".",
    directory,
    allowed,
    graph,
    enrichment,
    lines,
    now,
    changes,
    details,
    hidden,
    fleet,
  )?
  let written = if directory.starts_with(base) { f"{directory.strip_prefix(base)?}" } else { f"{directory}" }
  Ok(
    RenderReport(
      pages: built.pages.len(),
      bytes: built.bytes,
      shown: written,
      loaded: after_load,
      visible: after_visibility,
      observed: after_status,
      finished: time.monotonic()?,
    ),
  )
}

## Report the output of a dashboard command.
export proc run_render(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  output: Str,
  with_status: Bool,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let built = render_dashboard(root, data, filters, output, with_status)?
  print f"wrote {built.pages} pages to {built.shown} ({built.bytes} bytes)"
  Ok(0)
}

## Mirror eligible public checkouts. Keep the scratch locks alive through publication.
export proc run_mirror(
  data: intent.Object,
  filters: selection.Filters,
  dry_run: Bool,
  workers: Int,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  fail "workers must be positive" when workers < 1
  let metadata = views.inventory(data)?
  let selected = selection.tiered(metadata, selection.repositories(metadata, filters)?, .Maintenance, ! filters.repos.is_empty())?
  let remotes = github.metadata(selected, github.client())?
  mirror_selected(data, metadata, selected, remotes, dry_run, workers, "")
}

## Publish only the selected public checkouts, keeping temporary locks until reporting completes.
export proc mirror_selected(
  data: intent.Object,
  metadata: Map[Str, intent.Object],
  selected: List[Str],
  remotes: intent.Object,
  dry_run: Bool,
  workers: Int,
  prefix: Str,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let repositories: List[mirror_plan.Repository] = collect {
    for name in selected {
      let remote = intent.object_at(remotes, name)?
      guard let private = intent.field(remote, "private").require(Bool) else {
        fail f"visibility unavailable for {name}"
      }
      let item = metadata.get(name)?
      let tags = intent.field(item, "tags").require(List[Str])?
      let ignored = intent.field(intent.object_at(item, "overrides")?, "ignore").require(List[Str]) ?? []
      yield mirror_plan.Repository(name:, root: checkout.location(data, name)?, private:, tags:, ignored:)
    }
  }
  let policy = registry_policy.current()?
  let holds = mirror_locks.read_holds(p"fleet/policy/mirror-holds.toml")?
  let served = mirror_publish.read_served(policy)?
  let temp = fs.tempdir()?
  defer { temp.close() }
  let plan = mirror_plan.plan(
    mirror_plan.eligible(repositories),
    policy,
    served,
    temp.host_path()?,
    workers,
    holds,
    python_standard.approved()?,
    null,
  )?
  print ([prefix + line for line in mirror_plan.summary(plan)].join("\n"))
  io.flush_stdout()
  let report = mirror_publish.report(plan, policy, dry_run, cache.file("audit.json"), progress: true)?
  if ! report.published.is_empty() { print f"published {report.published.len()} versions to stuff" }
  for item in report.unserved { io.write_stderr("not served after publishing: " + mirror_locks.label(item) + "\n") }
  Ok(if report.failures.is_empty() and report.unserved.is_empty() { 0 } else { 1 })
}
