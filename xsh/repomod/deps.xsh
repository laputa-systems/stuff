##! Inspect tracked dependency inventories without regenerating them.

use audit_publications
use audit_registry
use casefold
use command_scan
use dependency_analysis
use dependency_command_policy
use dependency_enrich
use dependency_enrichment
use dependency_graph
use dependency_load
use dependency_loc_view
use dependency_ownership
use dependency_render
use dependency_roles
use dependency_wire
use deps_diff
use deps_why
use fleet.cache
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use jsonout
use mirror_locks
use mirror_plan
use mirror_publish
use ownedpolicy
use python_standard
use registry_policy
use selection
use status
use sync_git

const inventory = "fleet/dependencies/v1"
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

type Inventory = {present: Bool, entries: intent.Object, repositories: intent.Object}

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

type Document = intent.Object

proc document(root: Path, relative: Str, revision: Str?) -> Result[Document?] {
  let file = f"{inventory}/{relative}"
  var source = ""
  if revision == null {
    let entry = fp"{root}/{file}"
    return Ok(null) unless entry.is_file() ?? false
    source = entry.read_text()?
  } else {
    let result = run.capture --text --timeout=120s git -C $root show f"{revision}:./{file}"
    return Ok(null) unless result.status.ok
    source = result.stdout
  }

  let value = codec.decode("json", source)?.require(intent.Object) ?? { |_|
    fail "dependency inventory file is malformed"
  }
  Ok(value)
}

proc load(root: Path, revision: Str?) -> Result[Inventory] {
  guard let index = document(root, "index.json", revision)? else {
    return Ok(Inventory(present: false, entries: {}, repositories: {}))
  }
  fail "cannot read dependency inventory index" unless intent.field(index, "schema") is 1
  let entries = intent.field(index, "repositories").require(intent.Object)?
  var repositories: intent.Object = {}
  for entry in entries {
    fail f"invalid inventory repository: {entry.key}" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(entry.key)
      and [part for part in entry.key.split("/") if part in [".", ".."]].is_empty()
    let row = entry.value.require(intent.Object)?
    let _ = intent.field(row, "inputs_fingerprint").require(Str)?
    let state = intent.field(row, "state").require(Str)?
    fail f"invalid inventory state: {state}" unless state in ["complete", "partial", "failed", "unavailable"]
    let commit = intent.field(row, "commit")
    if commit != null { let _ = commit.require(Str)? }
    if let data = document(root, f"repos/{entry.key}.json", revision)? {
      deps_why.validate(data)
      repositories = repositories.set(entry.key, data)
    } else {
      fail f"dependency inventory file is missing: {root}/{inventory}/repos/{entry.key}.json" when revision == null
    }
  }

  Ok(Inventory(present: true, entries:, repositories:))
}

pure string(row: intent.Object, key: Str) -> Str { intent.field(row, key).require(Str) ?? "" }

pure rows(row: intent.Object, key: Str) -> List[intent.Object] {
  intent.field(row, key).require(List[intent.Object]) ?? []
}

pure distinct(values: List[Str]) -> List[Str] { intent.sorted(set.from(values).to_list()) }

pure subtract(left: List[Str], right: List[Str]) -> List[Str] {
  [key for key in left if ! (key in right)]
}

pure fields(row: intent.Object, keys: List[Str]) -> intent.Object {
  {key: intent.field(row, key) for key in keys}
}

pure issue_key(row: intent.Object) -> Str {
  [string(row, "kind"), string(row, "path"), string(row, "locator"), string(row, "message")].join("\0")
}

pure id(row: intent.Object) -> Str { string(row, "id") }

pure version_key(row: intent.Object) -> Str { string(row, "component") + "\0" + string(row, "version") }

pure version_row(component: Str, record: intent.Object, old: Str?, new: Str?, change: Str) -> intent.Object {
  {component, name: string(record, "name"), ecosystem: string(record, "ecosystem"), old, new, direction: change}
}

pure versions(
  before: List[intent.Object],
  after: List[intent.Object],
  components: intent.Object,
) -> Result[List[intent.Object]] {
  var result = []
  for component in intent.sorted(components.keys()) {
    let record = intent.object_at(components, component)?
    let ecosystem = string(record, "ecosystem")
    let old = distinct(
      [
        string(row, "version")
        for row in before
        if string(row, "component") == component and intent.field(row, "version") != null
      ],
    )
    let new = distinct(
      [
        string(row, "version")
        for row in after
        if string(row, "component") == component and intent.field(row, "version") != null
      ],
    )
    let added = subtract(new, old)
    let removed = subtract(old, new)
    if added.len() == 1 and removed.len() == 1 {
      result = [
        @result,
        version_row(component, record, removed[0], added[0], deps_diff.direction(removed[0], added[0], ecosystem)?),
      ]
    } else {
      result = result + [version_row(component, record, null, value, "added") for value in added]
        + [version_row(component, record, value, null, "removed") for value in removed]
    }
  }

  Ok(result)
}

pure by_version(values: List[intent.Object]) -> intent.Object {
  var result: intent.Object = {}
  let sorted_values = values |> sort-by(id) |> collect()
  for row in sorted_values {
    let key = version_key(row)
    if ! (key in result) { result = result.set(key, row) }
  }

  result
}

pure url(row: intent.Object) -> Str? {
  for key in ["registry_url", "vcs_url", "repository_url"] {
    let value = string(row, key)
    return value when value != ""
  }

  null
}

pure sources(
  before: List[intent.Object],
  after: List[intent.Object],
  components: intent.Object,
) -> Result[List[intent.Object]] {
  let old = by_version(before)
  let new = by_version(after)
  let keys = ["source_kind", "registry_url", "repository_url", "vcs_url", "commit"]
  var changes: List[intent.Object] = []
  for key in intent.sorted(old.keys()) {
    continue unless key in new
    let a = intent.object_at(old, key)?
    let b = intent.object_at(new, key)?
    let component = string(a, "component")
    if component in components and fields(a, keys) != fields(b, keys) {
      changes = [
        @changes,
        {
          component,
          version: intent.field(a, "version"),
          old: string(a, "source_kind"),
          new: string(b, "source_kind"),
          old_url: url(a),
          new_url: url(b),
        },
      ]
    }
  }

  Ok(changes)
}

pure difference(a: List[intent.Object], b: List[intent.Object], issues: Bool) -> List[intent.Object] {
  if issues {
    let other = set.from([issue_key(row) for row in b])
    let keyed = {[issue_key(row)]: row for row in a}
    return [row.value for row in keyed if ! (row.key in other)] |> sort-by(issue_key) |> collect()
  }

  let other = set.from([id(row) for row in b])
  let keyed = {[id(row)]: row for row in a}
  [row.value for row in keyed if ! (row.key in other)] |> sort-by(id) |> collect()
}

pure compare(name: Str, old: Inventory, new: Inventory) -> Result[Change?] {
  let a = intent.object_at(old.entries, name)?
  let b = intent.object_at(new.entries, name)?
  let before = intent.object_at(old.repositories, name)?
  let after = intent.object_at(new.repositories, name)?
  let status = if a.is_empty() { "added" } else if b.is_empty() { "removed" } else { "changed" }
  let state: intent.Object = {old: intent.field(a, "state"), new: intent.field(b, "state")}
  let commit: intent.Object = {old: intent.field(a, "commit"), new: intent.field(b, "commit")}
  let left = rows(before, "instances")
  let right = rows(after, "instances")
  let left_issues = rows(before, "issues")
  let right_issues = rows(after, "issues")
  var added = right
  var removed = left
  var introduced = right_issues
  var resolved = left_issues
  var changes: List[intent.Object] = []
  var changed_sources: List[intent.Object] = []
  if status == "changed" {
    return Ok(null) when before.is_empty() and after.is_empty()
    added = difference(right, left, false)
    removed = difference(left, right, false)
    introduced = difference(right_issues, left_issues, true)
    resolved = difference(left_issues, right_issues, true)
    let components: intent.Object = {
      [string(row, "purl")]: row
      for row in rows(after, "components") + rows(before, "components")
    }
    changes = versions(left, right, components)?
    changed_sources = sources(left, right, components)?
    return Ok(null) when added.is_empty() and removed.is_empty() and introduced.is_empty() and resolved.is_empty()
      and changes.is_empty() and changed_sources.is_empty() and intent.field(state, "old") == intent.field(state, "new")
      and intent.field(commit, "old") == intent.field(commit, "new")
  }

  let instance_keys = ["id", "purl", "component", "version", "source_kind"]
  let issue_keys = ["kind", "path", "locator", "message"]
  Ok(
    Change(
      repository: name,
      status:,
      state:,
      commit:,
      instances: {
        added: [fields(row, instance_keys) for row in added],
        removed: [fields(row, instance_keys) for row in removed],
      },
      versions: changes,
      sources: changed_sources,
      issues: {new: [fields(row, issue_keys) for row in introduced], resolved: [fields(row, issue_keys) for row in resolved]},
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
  guard let sha = sync_git.git(root, ["rev-parse", "--verify", "--end-of-options", f"{revision}^{{commit}}"]) else {
    fail f"unknown revision: {revision}"
  }
  Ok(sha.trim())
}

type Query = {text: Str, ecosystem: Str?, name: Str, version: Str?}

type Walk = {nodes: List[Str], edges: List[intent.Object]}

type WhyPath = {
  repository: Str,
  project: Str,
  target: Str,
  nodes: List[Str],
  labels: List[Str],
  edges: List[intent.Object],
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

pure matches_query(query: Query, row: intent.Object, component: intent.Object) -> Bool {
  let ecosystem = string(component, "ecosystem")
  let name = normalized(ecosystem, query.name)
  ! component.is_empty() and (query.ecosystem == null or query.ecosystem == ecosystem)
    and (query.version == null or intent.field(row, "version") == query.version)
    and name in [
      normalized(ecosystem, string(component, "name")),
      normalized(ecosystem, string(component, "display_name")),
    ]
}

pure identity(name: Str, row: intent.Object) -> Result[Str] {
  let kind = string(row, "source_kind")
  let owner = if kind in ["path", "workspace", "vendored"] { name } else { null }
  let repository = if kind == "registry" { null } else { intent.field(row, "repository_url").require(Str?)? }
  let first = if intent.field(row, "first_party").require(Bool) { "true" } else { "false" }
  Ok(
    "[" + [
      jsonout.string(kind),
      jsonout.optional(owner),
      jsonout.optional(repository),
      jsonout.optional(intent.field(row, "vcs_url").require()?),
      jsonout.optional(intent.field(row, "commit").require()?),
      first,
    ].join(",") + "]",
  )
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
  outgoing: Map[Str, List[intent.Object]],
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
        let target = string(edge, "to")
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

pure explain(loaded: Inventory, names: List[Str], query: Query, cap: Int) -> Result[Explanation] {
  var components: intent.Object = {}
  var identities: Map[Str, Set[Str]] = {}
  for entry in loaded.repositories {
    let data = entry.value.require(intent.Object)?
    for row in rows(data, "components") { components = components.set(string(row, "purl"), row) }
    for row in rows(data, "instances") {
      let key = id(row)
      let existing = identities.get(key) ?? set.from([])
      identities = identities.set(key, set.from([@existing.to_list(), identity(entry.key, row)?]))
    }
  }

  var paths: List[WhyPath] = []
  var matched = []
  var truncated = false
  for name in distinct(names) {
    let data = intent.object_at(loaded.repositories, name)?
    var aliases: Map[Str, Str] = {}
    var labels: Map[Str, Str] = {}
    var matching = []
    for row in rows(data, "instances") {
      let original = id(row)
      var key = original
      if (identities.get(original) ?? set.from([])).len() > 1 {
        key = original + ":" + hash.sha256(bytes.from_text(identity(name, row)?)).hex()
      }

      aliases = aliases.set(original, key)
      let component_id = string(row, "component")
      let component = intent.object_at(components, component_id)?
      let label = intent.field(component, "display_name").require(Str) ?? component_id
      let version = intent.field(row, "version").require(Str)
      labels = labels.set(key, if let Ok(value) = version { f"{label}@{value}" } else { label })
      if matches_query(query, row, component) { matching = [@matching, key] }
    }

    continue when matching.is_empty()
    matched = matched + matching
    var outgoing: Map[Str, List[intent.Object]] = {}
    for row in rows(data, "edges") {
      let origin = string(row, "from")
      let destination = string(row, "to")
      let source = aliases.get(origin) ?? origin
      let edge = fields(row, ["scope", "relation", "constraint", "condition", "resolution"]).set("from", source)
        .set("to", aliases.get(destination) ?? destination)
        .set("evidence", [fields(item, ["path", "locator"]) for item in rows(row, "evidence")])
      let existing = outgoing.get(source) ?? []
      outgoing = outgoing.set(source, [@existing, edge])
    }

    for project in distinct([id(row) for row in rows(data, "projects")]) {
      let found = paths_from(name, project, set.from(matching), labels, outgoing, cap)
      paths = paths + found.paths
      truncated = truncated or found.truncated
    }
  }

  Ok(Explanation(matched: distinct(matched), paths: paths |> sort-by(path_key) |> collect(), truncated:))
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
        let constraint = string(edge, "constraint")
        let suffix = if constraint == "" { "" } else { f", constraint={constraint}" }
        print f"        {row.labels.join(" -> ")} [{string(edge, "scope")}, {string(edge, "resolution")}{suffix}]"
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
  let result = explain(loaded, names, query, cap)?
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

pure current_snapshot(loaded: dependency_load.Inventory) -> Result[Inventory, Error] {
  let entries = dependency_wire.index_dict(loaded.entries, dependency_wire.PARSER_VERSION)
  let repositories: intent.Object = {row.key: dependency_wire.repository_dict(row.value) for row in loaded.repositories}
  Ok(Inventory(present: true, entries: intent.object_at(entries, "repositories")?, repositories:))
}

## Compare only the visible repositories before counting changes for dashboard pages.
export proc dashboard_diff(
  root: Path,
  visible_inventory: dependency_load.Inventory,
  previous: dependency_load.Inventory?,
) -> Result[intent.Object?, Error] {
  let current = current_snapshot(visible_inventory)?
  let old = if previous != null {
    current_snapshot(previous)?
  } else {
    guard let revision = revision_oid(root, "HEAD~1") else { return Ok(null) }
    guard let base = load(root, revision) else { return Ok(null) }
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
  Ok(result)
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
  let names = set.from(visible(selected, filters)?)
  let hidden = set.from([name for name in selected if name not in names])
  let excluded = set.from([name for name in loaded.repositories.keys() if name not in names])
  let allowed = dependency_load.excluding(loaded, excluded)
  let policy = registry_policy.current()?
  var tags: Map[Str, List[Str]] = {}
  for name in names { tags = tags.set(name, intent.field(metadata.get(name)?, "tags").require()?) }
  let graph = dependency_graph.build_graph(allowed, tags, set.from([policy.cargo_native]))?
  let after_visibility = time.monotonic()?
  let details = if with_status { dashboard_status(data, graph.repositories.keys())? } else { null }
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
  )?
  let shown = if directory.starts_with(base) { f"{directory.strip_prefix(base)?}" } else { f"{directory}" }
  Ok(
    RenderReport(
      pages: built.pages.len(),
      bytes: built.bytes,
      shown:,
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
  let selected = selection.repositories(metadata, filters)?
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
