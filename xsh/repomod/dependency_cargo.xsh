##! Extract dependency inventory from Cargo manifests and lockfiles.

use dependency_model as model

type Object = Map[Str, Any]
type Manifest = {path: Str, directory: Str, document: Object, vendored: Bool}
type Package = {name: Str, version: Str, source: Str?, dependencies: List[Str], path: Str}
type Lock = {path: Str, packages: List[Package]}
type ParsedLock = {lock: Lock?, issues: List[model.Issue]}

pure field(object: Object, name: Str) -> Any { object.get(name) ?? null }
pure table(value: Any) -> Object { value.require(Object) ?? {} }
pure string(value: Any) -> Str? { if let Ok(result) = value.require(Str) { return result }; null }
pure basename(path: Str) -> Str { path.split("/")[-1] }
pure directory(path: Str) -> Str { let parts = path.split("/"); if parts.len() == 1 { "." } else { parts[..-1].join("/") } }
pure path_key(manifest: Manifest) -> Str { manifest.path }
pure sort_key(value: Str) -> Str { value }
pure enables(value: Any, dependency: Str) -> Bool {
  guard let entries = value.require(List[Any]) else { return false }
  for entry in entries { if string(entry) == "dep:" + dependency { return true } }
  false
}

## Cargo consumes only the two canonical manifest and lock names.
export pure matches(path: Str) -> Bool { basename(path) in ["Cargo.toml", "Cargo.lock"] }

pure parse_lock(path: Str, object: Object) -> ParsedLock {
  guard let data = field(object, "package").require(List[Any]) else { return {lock: null, issues: [model.issue("parse_error", "Cargo.lock has no package list", path: path)]} }
  var issues: List[model.Issue] = []
  var packages: List[Package] = []
  for item in data {
    guard let raw = item.require(Object) else { issues += [model.issue("parse_error", "lock package is not a table", path: path)]; continue }
    let name = string(field(raw, "name")) ?? ""
    let version = string(field(raw, "version")) ?? ""
    let source = field(raw, "source")
    let deps = field(raw, "dependencies")
    if name == "" or version == "" or (source != null and ! (source is Str)) or (deps != null and ! (deps is List[Any])) {
      issues += [model.issue("parse_error", "lock package is malformed", path: path)]
      continue
    }
    let values = deps.require(List[Any]) ?? []
    let dependencies = [value.require(Str) ?? "" for value in values if value is Str]
    if values.len() != dependencies.len() { issues += [model.issue("parse_error", f"lock package {name} has non-string dependencies", path: path)] }
    packages += [{name, version, source: string(source), dependencies, path}]
  }
  {lock: {path, packages}, issues}
}

type Declarations = {components: List[model.Component], instances: List[model.Instance], edges: List[model.Edge], issues: List[model.Issue]}

pure declaration(manifest: Manifest, project: Str, section: Str, scope: Str, key: Str, spec: Any) -> Result[Declarations, Error] {
  if ! rx"^[A-Za-z0-9_-]+$".matches(key) { fail "Cargo quoted dependency locators are not implemented" }
  let locator = section + "." + key
  var issues: List[model.Issue] = []
  var object: Object = table(spec)
  if spec is Str { object = object.set("version", spec) }
  if ! (spec is Str) and ! (spec is Object) {
    return Ok({components: [], instances: [], edges: [], issues: [model.issue("parse_error", "dependency declaration is not a string or table", path: manifest.path, locator: locator)]})
  }
  if field(object, "workspace") == true { fail "Cargo workspace dependency inheritance is not implemented" }
  if field(object, "path") != null { fail "Cargo path dependency resolution is not implemented" }
  if field(object, "registry") != null { fail "Cargo named registry declarations are not implemented" }
  let rename = string(field(object, "package")) ?? ""
  let name = if rename == "" { key } else { rename }
  let version_value = field(object, "version")
  let version = string(version_value)
  if version_value != null and version == null { issues += [model.issue("parse_error", "dependency version is not a string", path: manifest.path, locator: locator)] }
  let git = string(field(object, "git")) ?? ""
  let rev = string(field(object, "rev")) ?? ""
  let tag = string(field(object, "tag")) ?? ""
  let branch = string(field(object, "branch")) ?? ""
  let fallback = if rev != "" { rev } else if tag != "" { tag } else if branch != "" { branch } else { null }
  let constraint = if version != null { version } else { fallback }
  if constraint == null and git == "" {
    issues += [model.issue("dynamic_value", "dependency has no version, path, or Git source", path: manifest.path, locator: locator)]
    issues += [model.issue("dynamic_value", f"cannot establish a version for {name}", path: manifest.path, locator: locator)]
  }
  let url = if git == "" { "" } else { model.redact_url(git, drop_query_and_fragment: true) }
  var qualifiers: Map[Str, Str] = {}
  if url != "" { qualifiers = qualifiers.set("vcs_url", url) }
  let component = model.purl("cargo", name, qualifiers: qualifiers)?
  let instance_id = component + "#"
  let source_kind = if manifest.vendored { "vendored" } else if git != "" { "git" } else { "registry" }
  let commit = if git != "" and rx"^[0-9a-f]{40}$".matches(rev) { rev } else { null }
  let instance = model.instance(instance_id, component, component, null, source_kind, vcs_url: if git != "" { url } else { null }, commit: commit)
  let component_row: model.Component = {purl: component, ecosystem: "cargo", name, display_name: name}
  let optional = field(object, "optional") == true
  let features = table(field(manifest.document, "features"))
  let feature_names = [feature for {key: feature, value} in features if enables(value, key)] |> sort-by(sort_key) |> collect()
  let feature = if feature_names.is_empty() { key } else { feature_names[0] }
  let condition = if optional { "feature:" + feature } else { null }
  let resolution = if commit != null { "resolved" } else if constraint != null { "declared_only" } else { "unknown" }
  let edge: model.Edge = {from_id: project, to_id: instance_id, relation: "direct", scope, optional, constraint, resolved_version: null, condition, source_kind, resolution, evidence: [{path: manifest.path, locator}]}
  Ok({components: [component_row], instances: [instance], edges: [edge], issues})
}

## Extract Cargo inputs with caller-provided source and native registry URLs.
export pure extract(inputs: List[model.InputContent], source: Str?, native: Str?) -> Result[model.AdapterResult, Error] {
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
      manifests += [{path: input.path, directory: directory(input.path), document: object, vendored: input.vendored}]
    }
  }
  if ! locks.is_empty() { fail "Cargo lock resolution is not implemented" }
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  for manifest in manifests {
    if field(manifest.document, "workspace") is Object { fail "Cargo workspace resolution is not implemented" }
  }
  for manifest in (manifests |> sort-by(path_key) |> collect()) {
    let package_value = field(manifest.document, "package")
    continue unless package_value is Object
    let package = table(package_value)
    let name = string(field(package, "name"))
    if name == null or name == "" { issues += [model.issue("parse_error", "package name is missing or not a string", path: manifest.path)]; continue }
    if ! table(field(manifest.document, "target")).is_empty() { fail "Cargo target dependencies are not implemented" }
    let version = field(package, "version")
    if version != null and ! (version is Str) {
      issues += [model.issue("parse_error", "package version is not a string", path: manifest.path)]
    } else if version == "" {
      issues += [model.issue("parse_error", "package version is not a string", path: manifest.path)]
    }
    if field(table(field(package, "metadata")), "cargo-fuzz") == true { fail "Cargo fuzz coverage semantics are not implemented" }
    for {key: _, value} in table(field(manifest.document, "features")) {
      if ! (value is List[Any]) { issues += [model.issue("dynamic_value", "feature is not a list of strings", path: manifest.path)] }
    }
    let project = manifest.directory + ":cargo"
    projects += [{id: project, ecosystem: "cargo", directory: manifest.directory}]
    var pending: List[model.Issue] = []
    var count = 0
    for selected in [{name: "dependencies", scope: "runtime"}, {name: "dev-dependencies", scope: "dev"}, {name: "build-dependencies", scope: "build"}] {
      for {key, value} in table(field(manifest.document, selected.name)) {
        let result = declaration(manifest, project, selected.name, selected.scope, key, value)?
        for component in result.components { if [item for item in components if item.purl == component.purl].is_empty() { components += [component] } }
        for instance in result.instances {
          let existing = [item for item in instances if item.id == instance.id]
          if ! existing.is_empty() and (existing[0].source_kind != instance.source_kind or existing[0].commit != instance.commit) { fail "Cargo source context disambiguation is not implemented" }
          if existing.is_empty() { instances += [instance] }
        }
        edges += result.edges
        pending += result.issues
        count += result.edges.len()
      }
    }
    if count > 0 {
      let lock_path = if manifest.directory == "." { "Cargo.lock" } else { manifest.directory + "/Cargo.lock" }
      if [issue for issue in issues if issue.kind == "missing_lock" and issue.path == lock_path].is_empty() { issues += [model.issue("missing_lock", "no lockfile at " + lock_path, path: lock_path)] }
    }
    issues += pending
  }
  Ok(model.adapter_result(projects: projects, components: components, instances: instances, edges: edges, issues: issues))
}
