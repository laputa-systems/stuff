##! Extract JavaScript dependency graphs from npm and pnpm locks.

use dependency_model

type Object = Map[Str, Any]

type Ref = {
  name: Str,
  version: Str?,
  context: Str,
  source: Str,
  source_key: Str,
  ecosystem: Str,
  registry: Str?,
  repository: Str?,
  vcs: Str?,
  commit: Str?,
  first_party: Bool,
  qualifiers: Map[Str, Str],
}

type Draft = {
  source: Str,
  source_ref: Ref?,
  target: Ref,
  relation: Str,
  scope: Str,
  optional: Bool,
  constraint: Str?,
  resolution: Str,
  evidence: dependency_model.Evidence,
}

type Work = {
  projects: List[dependency_model.Project],
  refs: List[Ref],
  edges: List[Draft],
  issues: List[dependency_model.Issue],
}

## Match supported and recognized unsupported JavaScript lock files.
export pure matches(path: Str) -> Bool {
  path.split("/")[-1] in ["pnpm-lock.yaml", "package-lock.json", "yarn.lock", "bun.lock", "bun.lockb"]
}

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure string(raw: Any) -> Str? {
  let value = raw.require(Str) ?? ""
  if value == "" { null } else { value }
}

pure sorted_keys(row: Object) -> List[Str] { row.keys() |> sort |> collect() }

pure basename(path: Str) -> Str { path.split("/")[-1] }

pure dirname(path: Str) -> Str {
  let pieces = path.split("/")
  if pieces.len() == 1 { "." } else { pieces[..pieces.len() - 1].join("/") }
}

pure normalize(base: Str, path: Str) -> Str {
  let joined = if path.starts_with("/") { path } else { base + "/" + path }
  var result = []
  for part in joined.split("/") {
    continue when part == "" or part == "."
    if part == ".." and ! result.is_empty() and result[-1] != ".." {
      result = result[..result.len() - 1]
    } else {
      result = [@result, part]
    }
  }

  let value = result.join("/")
  if joined.starts_with("/") { "/" + value } else if value == "" { "." } else { value }
}

pure inside(path: Str) -> Bool { path != ".." and ! path.starts_with("../") and ! path.starts_with("/") }

pure loc_key(value: Str) -> Str {
  if value != "" and rx"(?u)^[\w.\-@]+$".matches(value) {
    value
  } else {
    "'" + value.replace("\\", with: "\\\\").replace("'", with: "\\'") + "'"
  }
}

pure blank() -> Work { Work(projects: [], refs: [], edges: [], issues: []) }

pure make_ref(
  name: Str,
  version: Str?,
  source: Str,
  key: Str,
  vendored: Bool,
  ecosystem = "npm",
  context = "",
  registry: Str? = null,
  repository: Str? = null,
  vcs: Str? = null,
  commit: Str? = null,
  first_party = false,
  qualifiers: Map[Str, Str] = {},
) -> Ref {
  if vendored {
    Ref(
      name:,
      version:,
      context:,
      source: "vendored",
      source_key: "npm:vendored:" + name,
      ecosystem:,
      registry: null,
      repository: null,
      vcs: null,
      commit: null,
      first_party: false,
      qualifiers:,
    )
  } else {
    Ref(
      name:,
      version:,
      context:,
      source:,
      source_key: key,
      ecosystem:,
      registry:,
      repository:,
      vcs:,
      commit:,
      first_party:,
      qualifiers:,
    )
  }
}

pure source_ref(name: Str, version: Str?, resolved: Str?, registry: Str?, vendored: Bool) -> Ref {
  guard resolved != null else { return make_ref(name, version, "registry", "npm:public", vendored, registry:) }
  if resolved.starts_with("git+") or resolved.starts_with("git://") or resolved.starts_with("github:") {
    let raw = if resolved.starts_with("git+") { resolved[4..] } else { resolved }
    let chunks = raw.split("#")
    let fragment = if chunks.len() > 1 { chunks[1] } else { "" }
    let commit = if rx"^[0-9a-f]{40}$".matches(fragment) { fragment } else { null }
    let url = dependency_model.redact_url(chunks[0], drop_query_and_fragment: true)
    let suffix = commit ?? ""
    let qualifiers: Map[Str, Str] = {vcs_url: url}
    return make_ref(name, version, "git", f"npm:git:{url}:{suffix}", vendored, vcs: url, commit:, qualifiers:)
  }

  if resolved.starts_with("file:") or resolved.starts_with("./") or resolved.starts_with("../") {
    return make_ref(name, version, "path", "npm:path:" + resolved, vendored)
  }

  if ! resolved.starts_with("http://") and ! resolved.starts_with("https://") {
    return make_ref(name, version, "registry", "npm:public", vendored, registry:)
  }

  if registry != null and resolved.starts_with(rx"/+$".replace(registry, with: "")) {
    return make_ref(name, version, "registry", "npm:public", vendored, registry:)
  }

  if resolved.starts_with("https://registry.npmjs.org/") {
    return make_ref(name, version, "registry", "npm:public", vendored, registry: "https://registry.npmjs.org/")
  }

  let clean = dependency_model.redact_url(resolved, drop_query_and_fragment: true)
  let match_origin = rx"^[a-zA-Z][a-zA-Z0-9+.-]*://[^/]+".find(clean)
  let origin = if match_origin.is_empty() { clean } else { match_origin[0].text + "/" }
  let qualifiers: Map[Str, Str] = {repository_url: origin}
  make_ref(
    name,
    version,
    "registry",
    "npm:registry:" + origin,
    vendored,
    registry: origin,
    repository: origin,
    qualifiers:,
  )
}

pure name_for(path: Str, row: Object) -> Str? {
  if let name = string(field(row, "name")) { return name }
  return null when path == ""
  let pieces = path.split("/")
  var last = -1
  for index, part in pieces { if part == "node_modules" { last = index } }
  if last >= 0 {
    return null when last + 1 >= pieces.len()
    if pieces[last + 1].starts_with("@") and last + 2 < pieces.len() {
      return pieces[last + 1] + "/" + pieces[last + 2]
    }

    return pieces[last + 1]
  }

  pieces[-1]
}

pure npm_edges(
  work: Work,
  entry: Object,
  refs: Map[Str, Ref],
  base: Str,
  source: Str,
  source_node: Ref?,
  relative: Str,
  path: Str,
  registry: Str?,
  vendored: Bool,
  nodes: List[YamlNode],
  entry_key: Str,
) -> Work {
  var output = work
  for section in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
    let scope = if section == "devDependencies" {
      "dev"
    } else if section == "optionalDependencies" {
      "optional"
    } else if section == "peerDependencies" {
      "peer"
    } else {
      "runtime"
    }
    let optional = section == "optionalDependencies"
    let table = object(field(entry, section))
    let names = if nodes.is_empty() { sorted_keys(table) } else { yaml_keys(nodes, ["packages", entry_key, section]) }
    for name in names {
      let raw = field(table, name)
      guard let constraint = raw.require(Str) else { continue }
      var parent = base
      var target: Ref? = null
      while true {
        let candidate = if parent in ["", "."] { f"node_modules/{name}" } else { f"{parent}/node_modules/{name}" }
        if let Ok(found) = refs.get(candidate) {
          target = found
          break
        }

        break when parent in ["", "."]
        parent = dirname(parent)
      }

      let locator = relative + "." + section + "." + loc_key(name)
      let resolution = if target == null { "declared_only" } else { "resolved" }
      if target == null {
        if scope != "peer" and ! optional {
          output.issues = [
            @output.issues,
            dependency_model.issue(
              "parse_error",
              f"package {name} does not resolve from {if base == "" { "." } else { base }}",
              path,
              locator,
            ),
          ]
        }

        target = make_ref(name, null, "registry", "npm:public", vendored, registry:)
      }

      let found = target ?? make_ref(name, null, "registry", "npm:public", vendored, registry:)
      output.refs = [@output.refs, found]
      output.edges = [
        @output.edges,
        Draft(
          source:,
          source_ref: source_node,
          target: found,
          relation: if source_node == null {
            "direct"
          } else {
            "transitive"
          },
          scope:,
          optional:,
          constraint:,
          resolution:,
          evidence: dependency_model.Evidence(path:, locator:),
        ),
      ]
    }
  }

  output
}

pure npm(input: dependency_model.InputContent, registry: Str?) -> Work {
  var work = blank()
  let decoded = codec.decode("json", input.text) ?? {
    work.issues = [dependency_model.issue("parse_error", f"invalid JSON: {.message}", input.path)]
    return work
  }
  guard let document = decoded.require(Object) else {
    work.issues = [dependency_model.issue("parse_error", "package-lock is not an object", input.path)]
    return work
  }
  let version = field(document, "lockfileVersion")
  if ! (version is 3) {
    let shown = if version == null { "None" } else { codec.encode("json", version) ?? "None" }
    work.issues = [
      dependency_model.issue("unsupported_format", f"unsupported package-lock version {shown}", input.path),
    ]
    return work
  }

  guard let packages = field(document, "packages").require(Object) else {
    work.issues = [dependency_model.issue("parse_error", "package-lock has no packages", input.path)]
    return work
  }
  var entries: Map[Str, Object] = {}
  for {key: name, value: raw} in packages {
    if let Ok(entry) = raw.require(Object) { entries = entries.set(name, entry) }
  }

  let composed = yaml.compose(input.text) ?? []
  let nodes = if composed.is_empty() { [] } else { composed[0] }
  let base = dirname(input.path)
  var refs: Map[Str, Ref] = {}
  for name in (entries.keys() |> sort |> collect()) {
    continue when name == ""
    let entry = entries.get(name) ?? {}
    guard let package = name_for(name, entry) else { continue }
    var version_value = string(field(entry, "version"))
    let resolved = string(field(entry, "resolved"))
    var node = source_ref(package, version_value, resolved, registry, input.vendored)
    if field(entry, "link") is true {
      let target = normalize(base, resolved ?? name)
      if version_value == null and resolved != null {
        version_value = string(field(entries.get(resolved) ?? {}, "version"))
      }

      let local = inside(target)
      node = make_ref(
        package,
        version_value,
        if local {
          "workspace"
        } else {
          "path"
        },
        "npm:path:" + target,
        input.vendored,
        ecosystem: "local",
        first_party: local,
      )
    } else {
      node = source_ref(package, version_value, resolved, registry, input.vendored)
    }

    refs = refs.set(name, node)
    work.refs = [@work.refs, node]
  }

  let root = entries.get("") ?? {}
  let project_id = f"{base}:npm"
  work.projects = [dependency_model.Project(id: project_id, ecosystem: "npm", directory: base)]
  work = npm_edges(
    work,
    root,
    refs,
    base,
    project_id,
    null,
    "packages['']",
    input.path,
    registry,
    input.vendored,
    nodes,
    "",
  )
  for name in (entries.keys() |> sort |> collect()) {
    continue when name == "" or "node_modules" in name.split("/") or ! inside(name)
    let entry = entries.get(name) ?? {}
    continue when name_for(name, entry) == null
    let directory = normalize(base, name)
    let project = f"{directory}:npm"
    work.projects = [@work.projects, dependency_model.Project(id: project, ecosystem: "npm", directory:)]
    work = npm_edges(
      work,
      entry,
      refs,
      name,
      project,
      null,
      "packages[" + loc_key(name) + "]",
      input.path,
      registry,
      input.vendored,
      nodes,
      name,
    )
  }

  for name in (entries.keys() |> sort |> collect()) {
    continue unless "node_modules" in name.split("/")
    guard let node = refs.get(name) else { continue }
    let entry = entries.get(name) ?? {}
    work = npm_edges(
      work,
      entry,
      refs,
      name,
      "",
      node,
      "packages[" + loc_key(name) + "]",
      input.path,
      registry,
      input.vendored,
      nodes,
      name,
    )
  }

  work
}

pure purl(ref: Ref, with_version: Bool) -> Result[Str] {
  dependency_model.purl(
    ref.ecosystem,
    ref.name,
    if with_version {
      ref.version
    } else {
      null
    },
    qualifiers: ref.qualifiers,
  )
}

pure draft_key(ref: Ref) -> Result[Str] { Ok(purl(ref, true)? + "\0" + ref.source_key + "\0" + ref.context) }

pure assemble(work: Work) -> Result[dependency_model.AdapterResult] {
  var drafts: Map[Str, Ref] = {}
  var order = []
  for ref in work.refs {
    let key = draft_key(ref)?
    if key not in drafts {
      drafts = drafts.set(key, ref)
      order = [@order, key]
    }
  }

  let sorted = order |> sort |> collect()
  var seen: Map[Str, Str] = {}
  var ids: Map[Str, Str] = {}
  for key in sorted {
    let ref = drafts.get(key)?
    let url = purl(ref, true)?
    let duplicate = url + "\0" + ref.context
    var context = ref.context
    if duplicate in seen and seen.get(duplicate)? != ref.source_key {
      let digest = bytes.from_text(url + "\0" + ref.source_key + "\0" + ref.context).sha256().hex()
      context = digest[..16]
    }

    seen = seen.set(duplicate, ref.source_key)
    ids = ids.set(key, url + "#" + context)
  }

  var components: List[dependency_model.Component] = []
  var component_ids = []
  var instances: List[dependency_model.Instance] = []
  for key in order {
    let ref = drafts.get(key)?
    let base = purl(ref, false)?
    let url = purl(ref, true)?
    let identifier = ids.get(key)?
    let context = identifier[url.count_chars() + 1..]
    if base not in component_ids {
      component_ids = [@component_ids, base]
      components = [
        @components,
        dependency_model.Component(purl: base, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name),
      ]
    }

    instances = [
      @instances,
      dependency_model.instance(
        identifier,
        url,
        base,
        ref.version,
        ref.source,
        context:,
        registry_url: ref.registry,
        repository_url: ref.repository,
        vcs_url: ref.vcs,
        commit: ref.commit,
        first_party: ref.first_party,
      ),
    ]
  }

  var edges: List[dependency_model.Edge] = []
  for draft in work.edges {
    let source = if let node = draft.source_ref { ids.get(draft_key(node)?)? } else { draft.source }
    let target = ids.get(draft_key(draft.target)?)?
    let constraint = if let text = draft.constraint { dependency_model.redact_urls(text) } else { null }
    let proof = dependency_model.Evidence(
      path: draft.evidence.path,
      locator: dependency_model.redact_urls(draft.evidence.locator),
    )
    edges = [
      @edges,
      dependency_model.Edge(
        from_id: source,
        to_id: target,
        relation: draft.relation,
        scope: draft.scope,
        optional: draft.optional,
        constraint:,
        resolved_version: draft.target.version,
        condition: null,
        source_kind: draft.target.source,
        resolution: draft.resolution,
        evidence: [
          proof,
        ],
      ),
    ]
  }

  var projects: List[dependency_model.Project] = []
  var project_ids = []
  for project in work.projects {
    if project.id not in project_ids {
      projects = [@projects, project]
      project_ids = [@project_ids, project.id]
    }
  }

  var issues: List[dependency_model.Issue] = []
  for issue in work.issues {
    let locator = if let text = issue.locator { dependency_model.redact_urls(text) } else { null }
    issues = [
      @issues,
      dependency_model.Issue(
        kind: issue.kind,
        message: dependency_model.redact_urls(issue.message),
        path: issue.path,
        locator:,
      ),
    ]
  }

  Ok(dependency_model.adapter_result(projects:, components:, instances:, edges:, issues:))
}

type Split = {name: Str, version: Str?, context: Str}

type Dep = {name: Str, specifier: Str?, value: Str?}

type Importer = {directory: Str, section: Str, dep: Dep}

type YamlRead = {value: Any, remaining: Int}

pure yaml_value(nodes: List[YamlNode], index: Int, visited: List[Int], budget: Int) -> Result[YamlRead] {
  fail "YAML expansion exceeds the node limit" when budget <= 0
  fail "YAML nesting exceeds the depth limit" when visited.len() >= 256
  fail "recursive YAML alias" when index in visited
  let node = nodes[index]
  var remaining = budget - 1
  return Ok(YamlRead(value: node.text, remaining:)) when node.kind == "scalar"
  if node.kind == "sequence" {
    var result: List[Any] = []
    for item in node.items {
      let child = yaml_value(nodes, item, [@visited, index], remaining)?
      remaining = child.remaining
      result = [@result, child.value]
    }

    return Ok(YamlRead(value: result, remaining:))
  }

  var result: Object = {}
  for item in node.entries {
    let key = nodes[item.key].text
    fail f"duplicate key {key}" when key in result
    let child = yaml_value(nodes, item.value, [@visited, index], remaining)?
    remaining = child.remaining
    result = result.set(key, child.value)
  }

  Ok(YamlRead(value: result, remaining:))
}

pure yaml_keys(nodes: List[YamlNode], path: List[Str]) -> List[Str] {
  var index = 0
  for component in path {
    guard nodes[index].kind == "mapping" else { return [] }
    var next = -1
    for entry in nodes[index].entries {
      if nodes[entry.key].text == component {
        next = entry.value
        break
      }
    }

    return [] when next < 0
    index = next
  }

  return [] when nodes[index].kind != "mapping"
  [nodes[entry.key].text for entry in nodes[index].entries]
}

pure split_key(value: Str) -> Split {
  let chunks = value.split("(")
  let base = chunks[0]
  let context = if chunks.len() > 1 { "(" + chunks[1..].join("(") } else { "" }
  let pieces = base.split("@")
  return Split(name: base, version: null, context:) when pieces.len() < 2
  let name = pieces[..pieces.len() - 1].join("@")
  return Split(name: base, version: null, context:) when name == ""
  Split(name:, version: pieces[-1], context:)
}

pure resolve_pnpm(dep: Dep, refs: Map[Str, Ref], base: Str, vendored: Bool) -> Ref? {
  let specifier = dep.specifier ?? ""
  let version = dep.value ?? ""
  var local = null
  for item in [specifier, version] {
    if local == null and (item.starts_with("link:") or item.starts_with("file:")) { local = item[5..] }
  }

  if local != null {
    let target = normalize(base, local)
    let owned = inside(target)
    return make_ref(
      dep.name,
      null,
      if owned {
        "workspace"
      } else {
        "path"
      },
      "npm:path:" + target,
      vendored,
      ecosystem: "local",
      first_party: owned,
    )
  }

  if specifier.starts_with("workspace:") {
    let target = normalize(base, "")
    return make_ref(
      dep.name,
      null,
      "workspace",
      "npm:path:" + target,
      vendored,
      ecosystem: "local",
      first_party: inside(target),
    )
  }

  if version.starts_with("http://") or version.starts_with("https://") {
    let url = dependency_model.redact_url(version, drop_query_and_fragment: true)
    let qualifiers: Map[Str, Str] = {download_url: url}
    return make_ref(dep.name, null, "url", "npm:url:" + url, vendored, qualifiers:)
  }

  if version.starts_with("git+") or version.starts_with("git://") or specifier.starts_with("git+") or specifier.starts_with(
    "git://",
  ) or specifier.starts_with("github:") {
    let raw = if version == "" { specifier } else { version }
    let cleaned = if raw.starts_with("git+") { raw[4..] } else { raw }
    let chunks = cleaned.split("#")
    let fragment = if chunks.len() > 1 { chunks[1] } else { "" }
    let commit = if rx"^[0-9a-f]{40}$".matches(fragment) { fragment } else { null }
    let url = dependency_model.redact_url(chunks[0], drop_query_and_fragment: true)
    let suffix = commit ?? ""
    let qualifiers: Map[Str, Str] = {vcs_url: url}
    return make_ref(dep.name, null, "git", f"npm:git:{url}:{suffix}", vendored, vcs: url, commit:, qualifiers:)
  }

  let key = if split_key(version).version != null { version } else { f"{dep.name}@{version}" }
  if let Ok(found) = refs.get(key) { return found }
  let split = split_key(key)
  if let found_version = split.version {
    if let Ok(found) = refs.get(f"{split.name}@{found_version}") { return found }
  }

  null
}

pure pnpm(input: dependency_model.InputContent, registry: Str?) -> Work {
  var work = blank()
  let documents = yaml.compose(input.text) ?? {
    work.issues = [dependency_model.issue("parse_error", f"invalid YAML: {.message}", input.path)]
    return work
  }
  var decoded: List[Object] = []
  for nodes in documents {
    continue when nodes.is_empty() or nodes[0].kind != "mapping"
    let parsed = yaml_value(nodes, 0, [], 1000000) ?? {
      work.issues = [dependency_model.issue("parse_error", f"invalid YAML: {.message}", input.path)]
      return work
    }
    if let Ok(row) = parsed.value.require(Object) { decoded = [@decoded, row] }
  }

  if decoded.is_empty() {
    work.issues = [dependency_model.issue("parse_error", "pnpm lock is empty", input.path)]
    return work
  }

  let lock_version = field(decoded[-1], "lockfileVersion")
  if lock_version == null {
    work.issues = [dependency_model.issue("parse_error", "pnpm lock has no lockfileVersion", input.path)]
    return work
  }

  let label = lock_version.require(Str) ?? ""
  if ! label.starts_with("9") {
    work.issues = [
      dependency_model.issue("unsupported_format", f"unsupported pnpm lockfileVersion {label}", input.path),
    ]
    return work
  }

  var packages: Object = {}
  var snapshots: Object = {}
  var snapshot_orders: Map[Str, List[Str]] = {}
  var importers: List[Importer] = []
  var directories = []
  var document_index = 0
  for nodes in documents {
    continue when nodes.is_empty() or nodes[0].kind != "mapping"
    let document = decoded[document_index]
    document_index = document_index + 1
    for {key, value: raw} in object(field(document, "packages")) {
      if raw is Object { packages = packages.set(key, raw) }
    }

    for {key, value: raw} in object(field(document, "snapshots")) {
      if raw is Object {
        snapshots = snapshots.set(key, raw)
        for section in ["dependencies", "optionalDependencies"] {
          snapshot_orders = snapshot_orders.set(key + "\0" + section, yaml_keys(nodes, ["snapshots", key, section]))
        }
      }
    }

    let importer_table = object(field(document, "importers"))
    for directory in yaml_keys(nodes, ["importers"]) {
      guard let entry = field(importer_table, directory).require(Object) else { continue }
      if directory not in directories { directories = [@directories, directory] }
      for section in [
        "dependencies",
        "devDependencies",
        "optionalDependencies",
        "peerDependencies",
        "packageManagerDependencies",
        "configDependencies",
      ] {
        let entries = object(field(entry, section))
        for name in yaml_keys(nodes, ["importers", directory, section]) {
          let spec = field(entries, name)
          let table = object(spec)
          let specifier = if spec is Str { string(spec) } else { string(field(table, "specifier")) }
          let selected = if spec is Str { string(spec) } else { string(field(table, "version")) }
          importers = [@importers, Importer(directory:, section:, dep: Dep(name:, specifier:, value: selected))]
        }
      }
    }
  }

  let base = dirname(input.path)
  var refs: Map[Str, Ref] = {}
  var node_keys = sorted_keys(snapshots)
  for key in sorted_keys(packages) { if key not in node_keys { node_keys = [@node_keys, key] } }
  node_keys = node_keys |> sort |> collect()
  for key in node_keys {
    let split = split_key(key)
    guard let version = split.version else {
      work.issues = [
        @work.issues,
        dependency_model.issue("parse_error", f"pnpm package key is malformed: {key}", input.path),
      ]
      continue
    }
    let package = object(field(packages, f"{split.name}@{version}"))
    let resolution = object(field(package, "resolution"))
    let tarball = string(field(resolution, "tarball"))
    var node = make_ref(
      split.name,
      version,
      "registry",
      "npm:public",
      input.vendored,
      context: split.context,
      registry:,
    )
    if tarball != null {
      let url = dependency_model.redact_url(tarball, drop_query_and_fragment: true)
      let qualifiers: Map[Str, Str] = {download_url: url}
      node = make_ref(split.name, version, "url", "npm:url:" + url, input.vendored, context: split.context, qualifiers:)
    }

    refs = refs.set(key, node)
    work.refs = [@work.refs, node]
  }

  for directory in (directories |> sort |> collect()) {
    let project_dir = normalize(base, directory)
    let project_id = f"{project_dir}:npm"
    work.projects = [@work.projects, dependency_model.Project(id: project_id, ecosystem: "npm", directory: project_dir)]
    var section_order = []
    for item in importers {
      if item.directory == directory and item.section not in section_order {
        section_order = [@section_order, item.section]
      }
    }

    for section_name in section_order {
      for item in importers {
        continue unless item.directory == directory and item.section == section_name
        let scope = if item.section == "devDependencies" {
          "dev"
        } else if item.section == "optionalDependencies" {
          "optional"
        } else if item.section == "peerDependencies" {
          "peer"
        } else if item.section in ["packageManagerDependencies", "configDependencies"] {
          "toolchain"
        } else {
          "runtime"
        }
        let target = resolve_pnpm(item.dep, refs, project_dir, input.vendored)
        if target == null {
          let raw = item.dep.value ?? ""
          if raw != "" {
            let name = item.dep.name
            work.issues = [
              @work.issues,
              dependency_model.issue("parse_error", f"pnpm dependency {name} does not resolve: '{raw}'", input.path),
            ]
          }

          continue
        }

        let found = target
        let locator = "importers[" + loc_key(directory) + "]." + item.section + "." + loc_key(item.dep.name)
        work.refs = [@work.refs, found]
        work.edges = [
          @work.edges,
          Draft(
            source: project_id,
            source_ref: null,
            target: found,
            relation: "direct",
            scope:,
            optional: scope == "optional",
            constraint: if item.dep.specifier != null {
              item.dep.specifier
            } else {
              item.dep.value
            },
            resolution: "resolved",
            evidence: dependency_model.Evidence(path: input.path, locator:),
          ),
        ]
      }
    }
  }

  for key in sorted_keys(snapshots) {
    guard let node = refs.get(key) else { continue }
    let entry = object(field(snapshots, key))
    for section in ["dependencies", "optionalDependencies"] {
      let table = object(field(entry, section))
      let names = snapshot_orders.get(key + "\0" + section) ?? []
      for name in names {
        let raw = field(table, name)
        guard let version = raw.require(Str) else { continue }
        let dep = Dep(name:, specifier: null, value: version)
        let target = resolve_pnpm(dep, refs, base, input.vendored)
        if target == null {
          if version != "" {
            work.issues = [
              @work.issues,
              dependency_model.issue("parse_error", f"pnpm dependency {name} does not resolve: '{version}'", input.path),
            ]
          }

          continue
        }

        let locator = "snapshots[" + loc_key(key) + "]." + section + "." + loc_key(name)
        work.refs = [@work.refs, target]
        work.edges = [
          @work.edges,
          Draft(
            source: "",
            source_ref: node,
            target:,
            relation: "transitive",
            scope: if section == "dependencies" {
              "runtime"
            } else {
              "optional"
            },
            optional: section == "optionalDependencies",
            constraint: null,
            resolution: "resolved",
            evidence: dependency_model.Evidence(path: input.path, locator:),
          ),
        ]
      }
    }
  }

  work
}

## Extract a normalized graph from supplied lockfile contents.
export pure extract(
  inputs: List[dependency_model.InputContent],
  registry: Str?,
) -> Result[dependency_model.AdapterResult, Error] {
  let origin = if let value = registry {
    dependency_model.redact_url(value, drop_query_and_fragment: true)
  } else {
    null
  }
  var combined = blank()
  for input in inputs {
    let name = basename(input.path)
    if name in ["yarn.lock", "bun.lock", "bun.lockb"] {
      combined.issues = [
        @combined.issues,
        dependency_model.issue("unsupported_format", f"no parser for {name}", input.path),
      ]
      continue
    }

    let work = if name == "package-lock.json" { npm(input, origin) } else { pnpm(input, origin) }
    combined.projects = combined.projects + work.projects
    combined.refs = combined.refs + work.refs
    combined.edges = combined.edges + work.edges
    combined.issues = combined.issues + work.issues
  }

  assemble(combined)
}
