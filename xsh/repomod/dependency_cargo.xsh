##! Extract dependency inventory from Cargo manifests and lockfiles.

use casefold
use dependency_model as model

type Object = Map[Str, Any]

type Manifest = {path: Str, directory: Str, document: Object, text: Str, vendored: Bool}

type Package = {name: Str, version: Str, source: Str?, dependencies: List[Str], path: Str}

type Lock = {path: Str, packages: List[Package]}

type ParsedLock = {lock: Lock?, issues: List[model.Issue]}

pure field(object: Object, name: Str) -> Any { object.get(name) ?? null }

pure table(value: Any) -> Object { value.require(Object) ?? {} }

pure string(value: Any) -> Str? {
  if let Ok(result) = value.require(Str) { return result }
  null
}

pure basename(path: Str) -> Str { path.split("/")[-1] }

pure directory(path: Str) -> Str {
  let parts = path.split("/")
  if parts.len() == 1 { "." } else { parts[..-1].join("/") }
}

pure path_key(manifest: Manifest) -> Str { manifest.path }

pure sort_key(value: Str) -> Str { value }

pure enables(value: Any, dependency: Str) -> Bool {
  guard let entries = value.require(List[Any]) else { return false }
  for entry in entries { return true when string(entry) == "dep:" + dependency }
  false
}

pure relative_path(base: Str, child: Str) -> Str {
  let original = if child.starts_with("/") { child } else if base == "." { child } else { base + "/" + child }
  var parts = []
  for part in original.split("/") {
    continue when part == "" or part == "."
    if part == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..-1]
    } else if part == ".." {
      parts += [part]
    } else {
      parts += [part]
    }
  }

  let prefix = if original.starts_with("/") { "/" } else { "" }
  let value = prefix + parts.join("/")
  if value == "" { "." } else { value }
}

pure glob_regex(pattern: Str) -> Str {
  let chars = [character for character in pattern]
  var output = "^"
  var index = 0
  while index < chars.len() {
    let character = chars[index]
    if character == "*" {
      if index + 1 < chars.len() and chars[index + 1] == "*" {
        if index + 2 < chars.len() and chars[index + 2] == "/" {
          output += "(?:.*/)?"
          index += 2
        } else {
          output += ".*"
          index += 1
        }
      } else {
        output += "[^/]*"
      }
    } else if character == "?" {
      output += "[^/]"
    } else if character == "[" {
      var end = index + 1
      while end < chars.len() and chars[end] != "]" { end += 1 }
      if end < chars.len() {
        var group = chars[index + 1..end].join("")
        if group.starts_with("!") { group = "^" + group[1..] }
        output += "[" + group + "]"
        index = end
      } else {
        output += "\\["
      }
    } else {
      if character in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { output += "\\" }
      output += character
    }

    index += 1
  }

  output + "$"
}

pure workspace_root(manifest: Manifest, manifests: List[Manifest]) -> Manifest? {
  var result: Manifest? = null
  for candidate in manifests {
    continue unless field(candidate.document, "workspace") is Object
    let root = candidate.directory
    continue unless root == manifest.directory or root == "." or manifest.directory.starts_with(root + "/")
    if let previous = result { continue when previous.directory.count_chars() >= root.count_chars() }
    result = candidate
  }

  if let found = result {
    return found when found.directory == manifest.directory
    let relative = if found.directory == "." {
      manifest.directory
    } else {
      manifest.directory[found.directory.count_chars() + 1..]
    }
    let patterns = field(table(field(found.document, "workspace")), "exclude").require(List[Any]) ?? []
    let parts = relative.split("/")
    for item in patterns {
      guard let pattern = item.require(Str) else { continue }
      let cleaned = rx"/+$".replace(pattern, with: "")
      let expression = regex.compile(glob_regex(cleaned))
      guard let compiled = expression else { continue }
      for index in range(parts.len()) { return null when compiled.matches(parts[..index + 1].join("/")) }
    }

    return found
  }

  null
}

pure locator_key(value: Str) -> Str {
  return value when rx"^[A-Za-z0-9_-]+$".matches(value)
  return "'" + value + "'" unless "'" in value
  "\"" + value.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\""
}

## Cargo consumes only the two canonical manifest and lock names.
export pure matches(path: Str) -> Bool { basename(path) in ["Cargo.toml", "Cargo.lock"] }

pure parse_lock(path: Str, object: Object) -> ParsedLock {
  guard let data = field(object, "package").require(List[Any]) else {
    if object.get("package") is Err(_) and (field(object, "version").require(Int) ?? 0) > 0 {
      return {lock: {path, packages: []}, issues: []}
    }
    return {lock: null, issues: [model.issue("parse_error", "Cargo.lock has no package list", path:)]}
  }
  var issues: List[model.Issue] = []
  var packages: List[Package] = []
  for item in data {
    guard let raw = item.require(Object) else {
      issues += [model.issue("parse_error", "lock package is not a table", path:)]
      continue
    }
    let name = string(field(raw, "name")) ?? ""
    let version = string(field(raw, "version")) ?? ""
    let source = field(raw, "source")
    let deps = field(raw, "dependencies")
    if name == "" or version == "" or (source != null and ! (source is Str)) or (deps != null and ! (deps is List[Any])) {
      issues += [model.issue("parse_error", "lock package is malformed", path:)]
      continue
    }

    let values = deps.require(List[Any]) ?? []
    let dependencies = [value.require(Str) ?? "" for value in values if value is Str]
    if values.len() != dependencies.len() {
      issues += [model.issue("parse_error", f"lock package {name} has non-string dependencies", path:)]
    }

    packages += [{name, version, source: string(source), dependencies, path}]
  }

  {lock: {path, packages}, issues}
}

type Section = {name: Str, scope: Str, target: Str?, values: Object, keys: List[Str]}

type Declarations = {
  components: List[model.Component],
  instances: List[model.Instance],
  edges: List[model.Edge],
  issues: List[model.Issue],
  source_key: Str?,
}

pure declaration(
  manifest: Manifest,
  project: Str,
  section: Str,
  scope: Str,
  target: Str?,
  key: Str,
  spec: Any,
  root: Manifest?,
  manifests: List[Manifest],
) -> Result[Declarations, Error] {
  let prefix = if let target_name = target { "target." + locator_key(target_name) + "." } else { "" }
  let locator = prefix + section + "." + locator_key(key)
  var issues: List[model.Issue] = []
  var object: Object = table(spec)
  if spec is Str { object = object.set("version", spec) }
  if ! (spec is Str) and ! (spec is Object) {
    return Ok(
      {
        components: [],
        instances: [],
        edges: [],
        issues: [
          model.issue("parse_error", "dependency declaration is not a string or table", path: manifest.path, locator:),
        ],
        source_key: null,
      },
    )
  }

  var unresolved = false
  if field(object, "workspace") == true {
    let workspace = if let value = root { table(field(value.document, "workspace")) } else { {} }
    let inherited = field(table(field(workspace, "dependencies")), key)
    var merged = table(inherited)
    if inherited is Str { merged = merged.set("version", inherited) }
    if ! (inherited is Str) and ! (inherited is Object) {
      issues += [
        model.issue("dynamic_value", f"workspace dependency {key} is not declared", path: manifest.path, locator:),
      ]
      unresolved = true
    }

    for item in ["features", "optional", "default-features"] {
      if item in object { merged = merged.set(item, field(object, item)) }
    }

    object = merged
  }

  let registry = field(object, "registry")
  if registry != null {
    let registry_name = string(registry) ?? ""
    issues += [
      model.issue(
        "dynamic_value",
        f"named registry '{registry_name}' cannot be resolved statically",
        path: manifest.path,
        locator:,
      ),
    ]
  }

  let rename = string(field(object, "package")) ?? ""
  let name = if rename == "" { key } else { rename }
  let version_value = field(object, "version")
  let version = string(version_value)
  if version_value != null and version == null {
    issues += [model.issue("parse_error", "dependency version is not a string", path: manifest.path, locator:)]
  }

  let git = string(field(object, "git")) ?? ""
  let rev = string(field(object, "rev")) ?? ""
  let tag = string(field(object, "tag")) ?? ""
  let branch = string(field(object, "branch")) ?? ""
  let fallback = if rev != "" { rev } else if tag != "" { tag } else if branch != "" { branch } else { null }
  let constraint = if version != null { version } else { fallback }
  let dependency_path = string(field(object, "path"))
  if version == null and field(object, "path") == null and field(object, "git") == null and ! unresolved {
    issues += [
      model.issue("dynamic_value", "dependency has no version, path, or Git source", path: manifest.path, locator:),
    ]
  }

  if constraint == null and git == "" and dependency_path == null and ! unresolved {
    issues += [model.issue("dynamic_value", f"cannot establish a version for {name}", path: manifest.path, locator:)]
  }

  let url = if git == "" { "" } else { model.redact_url(git, drop_query_and_fragment: true) }
  var qualifiers: Map[Str, Str] = {}
  if url != "" and dependency_path == null { qualifiers = qualifiers.set("vcs_url", url) }
  let ecosystem = if dependency_path != null { "local" } else { "cargo" }
  let component = model.purl(ecosystem, name, qualifiers:)?
  let target_path = if let child = dependency_path { relative_path(manifest.directory, child) } else { "" }
  let targets = [item for item in manifests if item.directory == target_path]
  let target_manifest = if targets.is_empty() { null } else { targets[0] }
  let target_workspace = if let selected = target_manifest { workspace_root(selected, manifests) } else { null }
  let source_kind = if manifest.vendored {
    "vendored"
  } else if dependency_path != null {
    if target_workspace != null { "workspace" } else { "path" }
  } else if git != "" {
    "git"
  } else {
    "registry"
  }
  let commit = if dependency_path == null and git != "" and rx"^[0-9a-f]{40}$".matches(rev) { rev } else { null }
  let target_version = if let selected = target_manifest { manifest_version(selected, manifests) } else { null }
  let version_selected = if dependency_path != null { target_version } else { null }
  let qualified = model.purl(ecosystem, name, version: version_selected, qualifiers:)?
  let instance = model.instance(
    qualified + "#",
    qualified,
    component,
    version_selected,
    source_kind,
    vcs_url: if dependency_path == null and git != "" {
      url
    } else {
      null
    },
    commit:,
    first_party: dependency_path != null,
  )
  let component_row: model.Component = model.Component(purl: component, ecosystem:, name:, display_name: name)
  let optional = field(object, "optional") == true
  let features = table(field(manifest.document, "features"))
  let feature_names = [feature for {key: feature, value} in features if enables(value, key)]
    |> sort-by(sort_key)
    |> collect()
  let feature = if feature_names.is_empty() { key } else { feature_names[0] }
  let conditions: List[Str] = collect {
    if let value = target { yield value }
    yield "feature:" + feature when optional
  }
  let condition = if conditions.is_empty() { null } else { conditions.join("; ") }
  let resolution = if commit != null or dependency_path != null {
    "resolved"
  } else if constraint != null {
    "declared_only"
  } else {
    "unknown"
  }
  let edge: model.Edge = model.Edge(
    from_id: project,
    to_id: instance.id,
    relation: "direct",
    scope:,
    optional:,
    constraint:,
    resolved_version: version_selected,
    condition:,
    source_kind:,
    resolution:,
    evidence: [{path: manifest.path, locator}],
  )
  let source_key = if manifest.vendored {
    "vendored:" + normalize(name)
  } else if dependency_path != null {
    source_kind + ":" + target_path
  } else if git != "" {
    "git:" + url + ":" + (commit ?? "")
  } else {
    "registry:public"
  }
  Ok({components: [component_row], instances: [instance], edges: [edge], issues, source_key})
}

type Draft = {item: model.Instance, component: model.Component, source_key: Str}

type DraftResult = {draft: Draft, issues: List[model.Issue]}

type Pending = {edge: model.Edge, key: Str}

type Reference = {name: Str, version: Str?, source: Str?}

pure normalize(name: Str) -> Str { casefold.fold(name.replace("_", with: "-")) }

pure draft_key(draft: Draft) -> Str { draft.item.purl + "\0" + draft.source_key }

pure manifest_version(manifest: Manifest, manifests: List[Manifest]) -> Str? {
  let data = table(field(manifest.document, "package"))
  let raw = field(data, "version")
  return "0.0.0" when raw == null
  if field(table(raw), "workspace") == true {
    let root = workspace_root(manifest, manifests)
    let workspace = if let value = root { table(field(value.document, "workspace")) } else { {} }
    let inherited = string(field(table(field(workspace, "package")), "version"))
    return if inherited == "" { null } else { inherited }
  }

  let result = string(raw)
  if result == "" { null } else { result }
}

pure matching_manifest(package: Package, manifests: List[Manifest]) -> Manifest? {
  var found: Manifest? = null
  for manifest in manifests {
    let data = table(field(manifest.document, "package"))
    let name = string(field(data, "name")) ?? ""
    let version = manifest_version(manifest, manifests)
    if normalize(name) == normalize(package.name) and version == package.version { found = manifest }
  }

  found
}

pure lock_draft(package: Package, manifests: List[Manifest], source: Str?) -> Result[DraftResult, Error] {
  var qualifiers: Map[Str, Str] = {}
  var issues: List[model.Issue] = []
  var kind = "registry"
  var ecosystem = "cargo"
  var url = null
  var commit = null
  var registry_url = null
  var repository_url = null
  var vcs_url = null
  var first_party = false
  var source_key = package.source ?? ""
  if let origin = package.source {
    if origin.starts_with("registry+") or origin.starts_with("sparse+") {
      let raw = origin[origin.split("+")[0].count_chars() + 1..]
      let clean = model.redact_url(raw, drop_query_and_fragment: true)
      url = clean
      let normalized_url = rx"/+$".replace(clean, with: "")
      let mirror = source ?? ""
      let mirror_raw = if mirror.starts_with("registry+") {
        mirror[9..]
      } else if mirror.starts_with("sparse+") {
        mirror[7..]
      } else {
        mirror
      }
      let public = normalized_url in ["https://github.com/rust-lang/crates.io-index", "https://index.crates.io"] or (mirror_raw != "" and normalized_url == rx"/+$".replace(
        mirror_raw,
        with: "",
      ))
      if ! public {
        qualifiers = qualifiers.set("repository_url", clean)
        repository_url = clean
      }

      registry_url = clean
    } else if origin.starts_with("git+") {
      kind = "git"
      let raw = origin[4..]
      let pieces = raw.split("#")
      let fragment = if pieces.len() > 1 { pieces[1..].join("#") } else { "" }
      if rx"^[0-9a-f]{40}$".matches(fragment) { commit = fragment }
      let clean = model.redact_url(pieces[0].split("?")[0], drop_query_and_fragment: true)
      url = clean
      vcs_url = clean
      qualifiers = qualifiers.set("vcs_url", clean)
    } else {
      issues += [model.issue("dynamic_value", "unsupported lock source: " + origin, path: package.path)]
      let clean = model.redact_url(origin, drop_query_and_fragment: true)
      url = clean
      registry_url = clean
      repository_url = clean
      qualifiers = qualifiers.set("repository_url", clean)
    }
  } else {
    let manifest = matching_manifest(package, manifests)
    let dir = if let value = manifest { value.directory } else { "lock:" + normalize(package.name) }
    kind = if let value = manifest {
      if workspace_root(value, manifests) != null { "workspace" } else { "path" }
    } else {
      "path"
    }
    ecosystem = "local"
    first_party = true
    source_key = kind + ":" + dir
  }

  let _ = url
  let component_purl = model.purl(ecosystem, package.name, qualifiers:)?
  let purl = model.purl(ecosystem, package.name, version: package.version, qualifiers:)?
  let component: model.Component = model.Component(
    purl: component_purl,
    ecosystem:,
    name: package.name,
    display_name: package.name,
  )
  let item = model.instance(
    purl + "#",
    purl,
    component_purl,
    package.version,
    kind,
    registry_url:,
    repository_url:,
    vcs_url:,
    commit:,
    first_party:,
  )
  Ok({draft: {item, component, source_key}, issues})
}

pure reference(value: Str) -> Reference? {
  guard rx"(?u)^\S+(?: \S+(?: \(.+\))?)?$".matches(value) else { return null }
  let parts = value.split(" ")
  let version = if parts.len() > 1 { parts[1] } else { null }
  let source = if parts.len() > 2 {
    let full = parts[2..].join(" ")
    full[1..full.count_chars() - 1]
  } else {
    null
  }
  {name: parts[0], version, source}
}

pure resolve_reference(lock: Lock, ref: Reference) -> Package? {
  for package in lock.packages {
    continue when normalize(package.name) != normalize(ref.name)
    continue when ref.version != null and package.version != ref.version
    continue when ref.source != null and package.source != ref.source
    return package
  }

  null
}

pure draft_for(package: Package, drafts: List[Draft]) -> Draft? {
  var fallback: Draft? = null
  for draft in drafts {
    continue when normalize(draft.component.name) != normalize(package.name) or draft.item.version != package.version
    if let source = package.source {
      return draft when draft.source_key == source
    } else if draft.component.ecosystem == "local" {
      return draft when draft.item.source_kind == "workspace"
      if let current = fallback {
        if draft.source_key < current.source_key { fallback = draft }
      } else {
        fallback = draft
      }
    }
  }

  fallback
}

pure source_score(package: Package, kind: Str) -> Int {
  return if package.source == null { 0 } else { 1 } when kind in ["path", "workspace"]
  return if (package.source ?? "").starts_with("git+") { 0 } else { 1 } when kind == "git"
  if let source = package.source { guard source.starts_with("git+") else { return 0 } }
  1
}

pure match_package(lock: Lock, own: Package, wanted: Str, kind: Str) -> Package? {
  for item in own.dependencies {
    if let ref = reference(item) {
      continue unless normalize(ref.name) == normalize(wanted)
      if let found = resolve_reference(lock, ref) { return found }
    }
  }

  var best: Package? = null
  for package in lock.packages {
    continue when normalize(package.name) != normalize(wanted)
    if let current = best {
      let score = source_score(package, kind)
      let old_score = source_score(current, kind)
      let ordering = (package.source ?? "") + "\0" + package.version
      let old_ordering = (current.source ?? "") + "\0" + current.version
      continue when score > old_score or (score == old_score and ordering >= old_ordering)
    }

    best = package
  }

  best
}

pure instance_id(draft: Draft, drafts: List[Draft]) -> Str {
  let count = [item for item in drafts if item.item.purl == draft.item.purl].len()
  let context = if count > 1 { bytes.from_text(draft_key(draft)).sha256().hex()[..16] } else { "" }
  draft.item.purl + "#" + context
}

pure edge_target(
  edge: model.Edge,
  target: Str,
  version: Str?,
  kind: Str,
  resolution: Str,
  evidence: List[model.Evidence],
) -> model.Edge {
  {
    from_id: edge.from_id,
    to_id: target,
    relation: edge.relation,
    scope: edge.scope,
    optional: edge.optional,
    constraint: edge.constraint,
    resolved_version: version,
    condition: edge.condition,
    source_kind: kind,
    resolution,
    evidence,
  }
}

## Extract Cargo inputs with caller-provided source and native registry URLs.
export pure extract(
  inputs: List[model.InputContent],
  source: Str?,
  native: Str?,
) -> Result[model.AdapterResult, Error] {
  let _ = source
  let _ = native
  var manifests: List[Manifest] = []
  var locks: List[Lock] = []
  var issues: List[model.Issue] = []
  for input in inputs {
    let parsed = toml.decode(input.text)
    if let Err(problem) = parsed {
      issues += [model.issue("parse_error", "invalid TOML: " + problem.message, path: input.path)]
      continue
    }

    let object = table(parsed?)
    if basename(input.path) == "Cargo.lock" {
      let result = parse_lock(input.path, object)
      issues += result.issues
      if let found = result.lock { locks += [found] }
    } else {
      manifests += [
        {
          path: input.path,
          directory: directory(input.path),
          document: object,
          text: input.text,
          vendored: input.vendored,
        },
      ]
    }
  }

  var projects: List[model.Project] = []
  var drafts: List[Draft] = []
  var edges: List[Pending] = []
  var source_issues: List[model.Issue] = []
  var validation_issues: List[model.Issue] = []
  var plan_issues: List[model.Issue] = []
  for lock in locks {
    for package in lock.packages {
      let value = lock_draft(package, manifests, source)?
      if [draft for draft in drafts if draft_key(draft) == draft_key(value.draft)].is_empty() {
        drafts += [value.draft]
      }

      source_issues += value.issues
    }
  }

  for manifest in (manifests |> sort-by(path_key) |> collect()) {
    let package_value = field(manifest.document, "package")
    continue unless package_value is Object
    let package = table(package_value)
    let name = string(field(package, "name"))
    if name == null or name == "" {
      validation_issues += [model.issue("parse_error", "package name is missing or not a string", path: manifest.path)]
      continue
    }

    let root = workspace_root(manifest, manifests)
    let raw_version = field(package, "version")
    let workspace = if let value = root { table(field(value.document, "workspace")) } else { {} }
    var version_value: Any = raw_version
    if raw_version == null {
      version_value = "0.0.0"
    } else if field(table(raw_version), "workspace") == true {
      version_value = field(table(field(workspace, "package")), "version")
    }

    if version_value != null and ! (version_value is Str) {
      validation_issues += [model.issue("parse_error", "package version is not a string", path: manifest.path)]
    } else if version_value == "" {
      validation_issues += [model.issue("parse_error", "package version is not a string", path: manifest.path)]
    }

    let version = string(version_value)
    let fuzz = field(table(field(package, "metadata")), "cargo-fuzz") == true
    let features = table(field(manifest.document, "features"))
    let feature_issues: List[model.Issue] = collect {
      for key in toml.declared_keys(manifest.text, path: ["features"]) ?? [] {
        if ! (field(features, key) is List[Any]) {
          yield model.issue("dynamic_value", "feature is not a list of strings", path: manifest.path)
        }
      }
    }
    let project = manifest.directory + ":cargo"
    projects += [{id: project, ecosystem: "cargo", directory: manifest.directory}]
    let lock_root = if let value = root { value.directory } else { manifest.directory }
    let lock_path = if lock_root == "." { "Cargo.lock" } else { lock_root + "/Cargo.lock" }
    let lock_options = [item for item in locks if item.path == lock_path]
    var chosen: Lock? = if lock_options.is_empty() { null } else { lock_options[0] }
    var consuming = false
    if chosen == null and version != null {
      let paths = [item.path for item in locks] |> sort-by(sort_key) |> collect()
      for lock_name in paths {
        let candidates = [item for item in locks if item.path == lock_name]
        let candidate = candidates[0]
        if ! [item for item in candidate.packages if item.source == null and normalize(item.name) == normalize(name) and item.version == version].is_empty() {
          chosen = candidate
          consuming = true
          break
        }
      }
    }

    var own: Package? = null
    if let selected = chosen {
      for item in selected.packages {
        if item.source == null and normalize(item.name) == normalize(name) and item.version == version {
          own = item
          break
        }
      }
    }

    let names = [
      {name: "dependencies", scope: "runtime"},
      {name: "dev-dependencies", scope: "dev"},
      {name: "build-dependencies", scope: "build"},
    ]
    let sections: List[Section] = collect {
      for selected in names {
        let data = field(manifest.document, selected.name)
        if data is Object {
          yield {
            name: selected.name,
            scope: selected.scope,
            target: null,
            values: table(data),
            keys: toml.declared_keys(manifest.text, path: [selected.name]) ?? [],
          }
        }
      }

      for target in toml.declared_keys(manifest.text, path: ["target"]) ?? [] {
        let target_table = table(field(table(field(manifest.document, "target")), target))
        for selected in names {
          let data = field(target_table, selected.name)
          if data is Object {
            yield {
              name: selected.name,
              scope: selected.scope,
              target,
              values: table(data),
              keys: toml.declared_keys(manifest.text, path: ["target", target, selected.name]) ?? [],
            }
          }
        }
      }
    }
    var pending: List[model.Issue] = []
    var unresolved_issues: List[model.Issue] = []
    var mismatches: List[model.Issue] = []
    var count = 0
    for selected in sections {
      for key in selected.keys {
        let value = field(selected.values, key)
        let result = declaration(
          manifest,
          project,
          selected.name,
          selected.scope,
          selected.target,
          key,
          value,
          root,
          manifests,
        )?
        pending += [item for item in result.issues if ! item.message.starts_with("cannot establish a version for ")]
        if chosen == null {
          unresolved_issues += [
            item
            for item in result.issues
            if item.message.starts_with("cannot establish a version for ")
          ]
        }

        continue when result.edges.is_empty()
        count += 1
        let edge = result.edges[0]
        let declared = result.instances[0]
        let component = result.components[0]
        var matched: Package? = null
        if let current_lock = chosen {
          if let own_package = own {
            matched = match_package(
              current_lock,
              own_package,
              component.name,
              if component.ecosystem == "local" {
                "path"
              } else if declared.vcs_url != null {
                "git"
              } else {
                "registry"
              },
            )
          }
        }

        var selected_draft: Draft? = null
        var evidence = edge.evidence
        var resolution = edge.resolution
        if let package_match = matched {
          selected_draft = draft_for(package_match, drafts)
          resolution = if edge.condition == null { "resolved" } else { "conditional" }
          if let own_package = own {
            if let current_lock = chosen {
              for index, item in own_package.dependencies {
                if let ref = reference(item) {
                  if let target = resolve_reference(current_lock, ref) {
                    if target == package_match {
                      evidence += [
                        {
                          path: current_lock.path,
                          locator: f"package[name={own_package.name},version={own_package.version}].dependencies[{index}]",
                        },
                      ]
                      break
                    }
                  }
                }
              }
            }
          }
        } else if chosen != null and ! consuming {
          resolution = "unknown"
          if own != null {
            let current_lock = chosen
            let kind = if fuzz { "missing_lock" } else { "lock_mismatch" }
            mismatches += [
              model.issue(
                kind,
                f"{component.name} is not resolved in {current_lock.path}",
                path: manifest.path,
                locator: edge.evidence[0].locator,
              ),
            ]
          }
        }

        if selected_draft == null {
          let source_key = result.source_key ?? "registry:public"
          let draft: Draft = Draft(item: declared, component:, source_key:)
          if [item for item in drafts if draft_key(item) == draft_key(draft)].is_empty() { drafts += [draft] }
          selected_draft = draft
        }

        guard let draft = selected_draft else { fail "missing Cargo draft" }
        let kind = if manifest.vendored { "vendored" } else { draft.item.source_kind }
        let completed = edge_target(edge, "", draft.item.version, kind, resolution, evidence)
        edges += [{edge: completed, key: draft_key(draft)}]
      }
    }

    validation_issues += pending
    validation_issues += feature_issues
    if count > 0 and chosen == null and ! fuzz {
      if [issue for issue in plan_issues if issue.kind == "missing_lock" and issue.path == lock_path].is_empty() {
        plan_issues += [model.issue("missing_lock", "no lockfile at " + lock_path, path: lock_path)]
      }
    }

    if count > 0 and chosen != null and own == null {
      if ! rx"^[A-Za-z0-9_-]+$".matches(name) {
        plan_issues += [
          model.issue("dynamic_value", f"package name {name} is a template placeholder", path: manifest.path),
        ]
      } else {
        let current_lock = chosen
        let version_text = version ?? "None"
        let kind = if fuzz { "missing_lock" } else { "lock_mismatch" }
        plan_issues += [
          model.issue(kind, f"{current_lock.path} has no package entry for {name} {version_text}", path: manifest.path),
        ]
      }
    }

    plan_issues += unresolved_issues
    plan_issues += mismatches
  }

  for manifest in manifests { issues += [item for item in validation_issues if item.path == manifest.path] }
  issues += plan_issues
  issues += source_issues
  for lock in locks {
    for package in lock.packages {
      continue when package.source == null
      guard let origin = draft_for(package, drafts) else { fail "lock origin missing from Cargo drafts" }
      for index, item in package.dependencies {
        let ref = reference(item)
        let target = if let parsed = ref { resolve_reference(lock, parsed) } else { null }
        let locator = f"package[name={package.name},version={package.version}].dependencies[{index}]"
        if target == null {
          issues += [
            model.issue(
              "parse_error",
              f"lock dependency '{item}' does not resolve in {lock.path}",
              path: lock.path,
              locator:,
            ),
          ]
          continue
        }

        guard let resolved = draft_for(target, drafts) else { fail "lock target missing from Cargo drafts" }
        let edge: model.Edge = model.Edge(
          from_id: draft_key(origin),
          to_id: "",
          relation: "transitive",
          scope: "runtime",
          optional: false,
          constraint: null,
          resolved_version: resolved.item.version,
          condition: null,
          source_kind: resolved.item.source_kind,
          resolution: "resolved",
          evidence: [{path: lock.path, locator}],
        )
        edges += [{edge, key: draft_key(resolved)}]
      }
    }
  }

  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  for draft in drafts {
    if [item for item in components if item.purl == draft.component.purl].is_empty() { components += [draft.component] }
    let id = instance_id(draft, drafts)
    let item = draft.item
    let context = id[item.purl.count_chars() + 1..]
    instances += [
      model.instance(
        id,
        item.purl,
        item.component,
        item.version,
        item.source_kind,
        context:,
        registry_url: item.registry_url,
        repository_url: item.repository_url,
        vcs_url: item.vcs_url,
        commit: item.commit,
        first_party: item.first_party,
      ),
    ]
  }

  let output: List[model.Edge] = collect {
    for pending in edges {
      let candidates = [item for item in drafts if draft_key(item) == pending.key]
      let target = instance_id(candidates[0], drafts)
      let edge = pending.edge
      var origin = edge.from_id
      if edge.relation == "transitive" {
        let origins = [item for item in drafts if draft_key(item) == origin]
        origin = instance_id(origins[0], drafts)
      }

      yield {
        from_id: origin,
        to_id: target,
        relation: edge.relation,
        scope: edge.scope,
        optional: edge.optional,
        constraint: edge.constraint,
        resolved_version: edge.resolved_version,
        condition: edge.condition,
        source_kind: edge.source_kind,
        resolution: edge.resolution,
        evidence: edge.evidence,
      }
    }
  }
  var deduplicated: List[model.Issue] = []
  for issue in issues {
    if issue.kind == "missing_lock" and ! [item for item in deduplicated if item.kind == issue.kind and item.path == issue.path].is_empty() {
      continue
    }

    deduplicated += [issue]
  }

  Ok(model.adapter_result(projects:, components:, instances:, edges: output, issues: deduplicated))
}
