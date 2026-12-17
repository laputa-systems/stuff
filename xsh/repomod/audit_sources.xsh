##! Discover configured dependency registries and non-registry packages.
use audit_cargo as cargo
use audit_latest as latest
use audit_manifests as manifests
use audit_registry as registry
use casefold
use fleet.intent

type Object = Map[Str, Any]

## Names excluded from registry lookup, grouped by ecosystem.
export type Names = Map[Str, Set[Str]]

## Per-package or npm-scope registry overrides, grouped by ecosystem.
export type Registries = Map[Str, Map[Str, Str]]

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure field(value: Object, key: Str) -> Any { intent.field(value, key) }

pure add(names: Names, ecosystem: Str, name: Str) -> Names {
  let values = names.get(ecosystem) ?? set.from([])
  names.set(ecosystem, values.add(name))
}

## Find local, git, and fleet-managed tools that should not use registry upgrades.
export proc non_registry_names(root: Path, approved: Map[Str, Str]) [fs, error] -> Result[Names, Error] {
  var skipped: Names = {}
  let python = manifests.python_direct(root)?
  for spec in python.specs {
    if manifests.pep508_is_filesystem(spec) {
      if let name = manifests.pep508_name(spec) { skipped = add(skipped, "pypi", name) }
    }
  }

  if let parsed = python.document {
    let tool = object(field(parsed, "tool"))
    let uv = object(field(tool, "uv"))
    let sources = object(field(uv, "sources"))
    for {key, value} in sources {
      if let Ok(source) = value.require(Object) {
        if "path" in source or "git" in source { skipped = add(skipped, "pypi", manifests.normalize_python(key)) }
      }
    }
  }

  if ! python.specs.is_empty() { for name in approved.keys() { skipped = add(skipped, "pypi", name) } }
  let direct = cargo.direct(root)?
  for dependency in direct.dependencies {
    if dependency.has_git or (dependency.has_path and ! dependency.has_version) {
      skipped = add(skipped, "crates", manifests.normalize_rust(dependency.name))
    }
  }

  for name in cargo.local_package_names(root)? { skipped = add(skipped, "crates", name) }
  for project in manifests.js_project_roots(root)? {
    for {key, value} in manifests.js_direct(project)? {
      if manifests.js_spec_is_filesystem(value) { skipped = add(skipped, "npm", casefold.fold(key)) }
    }
  }

  Ok(skipped)
}

proc document(file: Path) -> Result[Object, Error] {
  return Ok({}) unless file.is_file() ?? false
  Ok((manifests.read_toml(file)?).document ?? {})
}

## Read the configured crates.io replacement, if any.
export proc configured_cargo_source(root: Path) [fs, error] -> Result[Str?, Error] {
  let doc = document(root / ".cargo/config.toml")?
  let sources = object(field(doc, "source"))
  let crates = object(field(sources, "crates-io"))
  guard let replacement = field(crates, "replace-with").require(Str) else { return Ok(null) }
  let target = object(field(sources, replacement))
  if let Ok(value) = field(target, "registry").require(Str) { return Ok(value) }
  Ok(null)
}

## Read the first nonempty default npm registry line.
export proc configured_npm_registry(root: Path) [fs, error] -> Result[Str?, Error] {
  let file = root / ".npmrc"
  return Ok(null) unless file.is_file() ?? false
  guard let contents = file.read_text() else { return Ok(null) }
  for line in contents.split("\n") {
    let value = line.trim()
    continue when value == "" or value.starts_with("#") or value.starts_with(";") or "=" not in value
    let parts = value.split("=")
    if parts[0].trim() == "registry" and parts[1..].join("=").trim() != "" { return Ok(parts[1..].join("=").trim()) }
  }

  Ok(null)
}

## Read the first default uv index, preferring uv.toml over pyproject.toml.
export proc configured_python_index(root: Path) [fs, error] -> Result[Str?, Error] {
  for file in [root / "uv.toml", root / "pyproject.toml"] {
    let doc = document(file)?
    let section = if file.name() == "uv.toml" { doc } else { object(field(object(field(doc, "tool")), "uv")) }
    let indices = field(section, "index").require(List[Any]) ?? []
    for item in indices {
      let entry = object(item)
      if field(entry, "default").require(Bool) ?? false {
        if let Ok(url) = field(entry, "url").require(Str) { return Ok(url) }
      }
    }
  }

  Ok(null)
}

## Read all configured global registries, returning null when none are configured.
export proc configured_sources(root: Path) [fs, error] -> Result[registry.RegistrySources?, Error] {
  let cargo_source = configured_cargo_source(root)?
  let npm_source = configured_npm_registry(root)?
  let python_source = configured_python_index(root)?
  return Ok(null) when cargo_source == null and npm_source == null and python_source == null
  Ok(registry.RegistrySources(cargo: cargo_source, npm: npm_source, python: python_source))
}

## Find npm scope and Cargo package registry overrides.
export proc dependency_registries(root: Path) [fs, error] -> Result[Registries, Error] {
  var npm: Map[Str, Str] = {}
  let file = root / ".npmrc"
  if file.is_file() ?? false {
    let contents = file.read_text()?
    for line in contents.split("\n") {
      let parts = line.trim().split("=")
      continue when parts.len() < 2
      let key = parts[0]
      let value = parts[1..].join("=").trim()
      if key.starts_with("@") and key.ends_with(":registry") and value != "" {
        npm = npm.set(casefold.fold(key[..key.byte_len() - 9]), value)
      }
    }
  }

  let doc = document(root / ".cargo/config.toml")?
  let named = object(field(doc, "registries"))
  var crates: Map[Str, Str] = {}
  let direct = cargo.direct(root)?
  for dependency in direct.dependencies {
    if let name = dependency.registry {
      let entry = object(field(named, name))
      guard let index = field(entry, "index").require(Str) else {
        fail f"Cargo registry '{name}' has no configured index"
      }
      crates = crates.set(manifests.normalize_rust(dependency.name), index)
    }
  }

  var result: Registries = {}
  if ! npm.is_empty() { result = result.set("npm", npm) }
  if ! crates.is_empty() { result = result.set("crates", crates) }
  Ok(result)
}

## Apply a package override without changing unrelated ecosystem sources.
export pure sources_for_dependency(
  item: latest.LockedDependency,
  sources: registry.RegistrySources?,
  registries: Registries,
) -> registry.RegistrySources? {
  let key = if item.ecosystem == "npm" {
    casefold.fold(item.name.split("/")[0])
  } else {
    manifests.normalize_rust(item.name)
  }
  let values = registries.get(item.ecosystem) ?? {}
  guard let source = values.get(key) else { return sources }
  let current = sources ?? registry.RegistrySources(cargo: null, npm: null, python: null)
  if item.ecosystem == "npm" { {...current, npm: source} } else { {...current, cargo: source} }
}
