##! Inspect dependency lockfiles and effective registry configuration.

use finding
use fleet.intent
use registry_report

type Object = Map[Str, Any]

## An npm configuration assignment.
export type Entry = {key: Str, value: Str}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(data: Any) -> Object { data.require(Object) ?? {} }

pure text(data: Any) -> Str {
  if let Ok(value) = data.require(Str) { return value }
  return "None" when data == null
  codec.encode("json", data) ?? "None"
}

pure relative(root: Path, file: Path) -> Str { f"{file.relative_to(root)}" }

pure chain(root: Path, directory: Path) -> List[Path] {
  var result = [directory]
  var current = directory
  while current != root {
    current = current.parent()
    result += [current]
  }

  result
}

pure outside(root: Path, directory: Path, target: Str) -> Bool {
  return true when target.starts_with("/") or rx"^[A-Za-z]:".matches(target)
  let joined = f"{fp"{directory}/{target}".normalize()}"
  let base = f"{root.normalize()}"
  joined != base and ! joined.starts_with(if base == "/" { "/" } else { base + "/" })
}

proc read_toml(file: Path) -> Result[Object] { toml.decode(file.read_text()?)?.require() }

## Parse active npmrc assignments.
export pure npm_entries(source: Str) -> List[Entry] {
  collect {
    for line in source.split("\n") {
      let stripped = line.trim()
      continue when stripped == "" or stripped.starts_with("#") or stripped.starts_with(";") or ! ("=" in stripped)
      let parts = stripped.split("=")
      yield Entry(key: parts[0].trim(), value: parts[1..].join("=").trim())
    }
  }
}

type CargoSource = {registry: Str?, replacement: Str?, directory: Str?, local_registry: Str?, git: Str?}

pure optional_text(table: Object, key: Str) -> Result[Str?, Error] {
  return Ok(null) when key not in table
  guard let value = field(table, key).require(Str) else { fail f"{key} must be a string" }
  Ok(value)
}

pure nearest(near: Str?, far: Str?) -> Str? { if near == null { far } else { near } }

pure cargo_sources(document: Object) -> Result[Map[CargoSource], Error] {
  let declared = intent.object_at(document, "source")?
  var sources: Map[CargoSource] = {}
  for name in declared.keys() {
    let table = intent.object_at(declared, name)?
    sources = sources.set(name, CargoSource(registry: optional_text(table, "registry")?, replacement: optional_text(table, "replace-with")?, directory: optional_text(table, "directory")?, local_registry: optional_text(table, "local-registry")?, git: optional_text(table, "git")?))
  }

  Ok(sources)
}

pure local_vendored(document: Object) -> Result[Bool, Error] {
  let declared = intent.object_at(document, "source")?
  let crates = intent.object_at(declared, "crates-io")?
  let vendored = intent.object_at(declared, "vendored")?
  Ok(field(crates, "replace-with") == "vendored" and vendored.keys() == ["directory"] and field(vendored, "directory") == "vendor")
}

# The registry Cargo uses in place of crates.io, or null when it replaces it with nothing, a loop or a source that is not a registry.
pure replacement_registry(sources: Map[CargoSource]) -> Str? {
  let undeclared = CargoSource(registry: null, replacement: null, directory: null, local_registry: null, git: null)
  var names = ["crates-io"]
  while let next = (sources.get(names[-1]) ?? undeclared).replacement {
    return null when next in names
    names += [next]
  }
  return null when names.len() == 1
  (sources.get(names[-1]) ?? undeclared).registry
}

## Report missing Cargo source replacement across the ancestor chain. Cargo merges the files and prefers the nearest one, key by key.
export proc cargo_config(
  root: Path,
  repository: Str,
  directory: Path,
  ignored: List[Str],
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let files = [candidate / ".cargo/config.toml" for candidate in chain(root, directory) if (candidate / ".cargo/config.toml").kind()? == "file"]
  var unreadable = []
  var sources: Map[CargoSource] = {}
  var local_fixture = false
  for file in files {
    guard let document = read_toml(file) else { |problem|
      unreadable += [f"{relative(root, file)} is unreadable: {problem.message}"]
      continue
    }
    guard let declared = cargo_sources(document) else { |problem|
      unreadable += [f"{relative(root, file)} is unreadable: {problem.message}"]
      continue
    }
    if file == directory / ".cargo/config.toml" { local_fixture = local_vendored(document)? }

    for {key: name, value: far} in declared {
      let near = sources.get(name) ?? far
      sources = sources.set(name, CargoSource(registry: nearest(near.registry, far.registry), replacement: nearest(near.replacement, far.replacement), directory: nearest(near.directory, far.directory), local_registry: nearest(near.local_registry, far.local_registry), git: nearest(near.git, far.git)))
    }
  }
  return Ok([]) when unreadable.is_empty() and replacement_registry(sources) == policy.cargo_source
  if unreadable.is_empty() and local_fixture and "registry-sources:vendored:" + relative(root, directory) in ignored {
    let effective = sources.get("crates-io") ?? null
    let target = sources.get("vendored") ?? null
    if effective != null and target != null {
      return Ok([]) when effective.replacement == "vendored" and effective.registry == null and effective.directory == null and effective.local_registry == null and effective.git == null and target.replacement == null and target.registry == null and target.directory == "vendor" and target.local_registry == null and target.git == null
    }
  }
  let detail = if files.is_empty() {
    "no .cargo/config.toml found"
  } else if ! unreadable.is_empty() {
    unreadable.join("; ")
  } else {
    f"{[relative(root, file) for file in files].join(" merged with ")} does not replace crates-io with {policy.cargo_source}"
  }
  let message = detail + f"; set [source.crates-io] replace-with = \"stuff\" and [source.stuff] registry = \"{policy.cargo_source}\""
  Ok([registry_report.row(repository, relative(root, directory / ".cargo/config.toml"), message, fixable: true)])
}

## Inspect Cargo lock source IDs and approved git exceptions.
export proc cargo_lock(
  root: Path,
  repository: Str,
  ignored: List[Str],
  lock: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = relative(root, lock)
  let doc = read_toml(lock) ?? { fail f"cannot read {file}: {.message}" }
  let packages = field(doc, "package").require(List[Object]) ?? []
  var rows = []
  var other: Map[Str, List[Str]] = {}
  for package in packages {
    let source = field(package, "source")
    let name = text(field(package, "name"))
    continue when source == null
    let value = text(source)
    continue when value in [
      "registry+https://github.com/rust-lang/crates.io-index",
      "sparse+https://index.crates.io/",
      policy.cargo_source,
      policy.cargo_native,
    ]
    if value.starts_with("git+") {
      rows += registry_report.git_source(repository, ignored, file, "cargo", name, value.split("#")[0])
    } else {
      other = other.set(value, [@other.get(value) ?? [], name])
    }
  }

  for entry in other {
    rows += [
      registry_report.unapproved(
        repository,
        file,
        "cargo",
        entry.key,
        entry.value,
        "crates.io (replaced by stuff)",
        "remove the alternate registry or move the crates to stuff",
      ),
    ]
  }

  Ok(rows)
}

## Inspect effective npm configuration and workspace overrides.
export proc npm_config(
  root: Path,
  repository: Str,
  directory: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  var satisfied = false
  let rows = collect {
    for candidate in chain(root, directory) {
      let npmrc = candidate / ".npmrc"
      if npmrc.kind()? == "file" {
        for entry in npm_entries(npmrc.read_text()?) {
          if entry.key == "registry" and entry.value in [policy.npm_registry, @policy.npm_allowed] {
            satisfied = true
          } else if entry.key == "registry" or entry.key.ends_with(":registry") {
            yield registry_report.row(
              repository,
              relative(root, npmrc),
              f"{entry.key}={entry.value} is not the stuff registry; keep only registry={policy.npm_registry}",
            )
          }
        }
      }

      let workspace = candidate / "pnpm-workspace.yaml"
      if workspace.kind()? == "file" {
        for line in workspace.read_text()?.split("\n") {
          if rx"(?u)^(?:registry|registries)\s*:".matches(line) {
            yield registry_report.row(
              repository,
              relative(root, workspace),
              f"pnpm-workspace.yaml overrides the registry; remove it and set registry={policy.npm_registry} in .npmrc",
            )
          }
        }
      }
    }

    if ! satisfied {
      yield registry_report.row(
        repository,
        relative(root, directory / ".npmrc"),
        f"no .npmrc sets the stuff registry; add registry={policy.npm_registry}",
        fixable: true,
      )
    }
  }
  Ok(rows)
}

pure git_url(url: Str) -> Bool {
  url.starts_with("git+") or url.starts_with("git:") or url.starts_with("github:") or rx"^https://(?:codeload\.)?github\.com/".matches(
    url,
  )
}

pure approved_npm(url: Str, policy: registry_report.Policy) -> Bool {
  let accepted = [value for value in [policy.npm_registry, @policy.npm_allowed] if url.starts_with(value)]
  return false when accepted.is_empty()
  let after = url.split("://")
  let path = if after.len() > 1 {
    after[1..].join("://").split("/")[1..].join("/").split("?")[0].split("#")[0]
  } else {
    ""
  }
  let decoded = path.percent_decode() ?? ".."
  [part for part in decoded.split("/") if part in [".", ".."]].is_empty()
}

pure package_name(key: Str) -> Str {
  var name = key.trim()
  while name.starts_with("'") or name.starts_with("\"") { name = name[1..] }
  while name.ends_with("'") or name.ends_with("\"") { name = name[..-1] }
  while name.starts_with("/") { name = name[1..] }
  name = name.split("(")[0]
  let parts = name.split("@")
  if parts.len() > 1 and parts[..parts.len() - 1].join("@") != "" { parts[..parts.len() - 1].join("@") } else { name }
}

pure host(url: Str) -> Str { if "://" in url { url.split("/")[2] } else { url } }

pure strip_quotes(value: Str) -> Str { rx"""^['"]+|['"]+$""".replace(value, with: "") }

## Inspect pnpm lockfile tarballs, git dependencies and local links.
export proc pnpm_lock(
  root: Path,
  repository: Str,
  ignored: List[Str],
  lock: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = relative(root, lock)
  var other: Map[Str, List[Str]] = {}
  var section = ""
  var importer = ""
  var package = ""
  let source = lock.read_text()?.replace("\r\n", with: "\n").replace("\r", with: "\n")
  let rows = collect {
    for line in source.split("\n") {
      if line != "" and ! line.starts_with(" ") {
        section = if line.ends_with(":") { line[..-1] } else { line }
        continue
      }

      let key = rx"(?u)^  (\S.*):\s*$"
      if key.matches(line) and section == "importers" {
        importer = strip_quotes(key.captures(line)[1])
      } else if key.matches(line) and section in ["packages", "snapshots"] {
        package = package_name(key.captures(line)[1])
      }

      let links = rx"(?u)\b(?:version|specifier): (?:link|file):(\S+)"
      for found in links.find(line) {
        let target = strip_quotes(links.captures(found.text)[1])
        if outside(root, lock.parent() / importer, target) {
          yield registry_report.row(
            repository,
            file,
            f"importer {if importer == "" { "." } else { importer }} links {target} outside the repository; depend on a published stuff package instead",
          )
        }
      }

      let tarball = rx"(?u)\btarball: ([^,}\s]+)"
      if ! tarball.matches(line) {
        if section == "packages" and rx"(?u)\btype: git\b|\brepo: ".matches(line) {
          yield @registry_report.git_source(repository, ignored, file, "npm", package, "a git repository")
        }

        continue
      }

      let url = strip_quotes(tarball.captures(line)[1])
      continue when url.starts_with("file:") or approved_npm(url, policy)
      if git_url(url) {
        yield @registry_report.git_source(repository, ignored, file, "npm", package, url)
      } else {
        let name = host(url)
        other = other.set(name, [@other.get(name) ?? [], package])
      }
    }

    for entry in other {
      let names = set.from(entry.value).to_list() |> sort |> collect()
      yield registry_report.unapproved(
        repository,
        file,
        "npm",
        entry.key,
        names,
        policy.npm_registry,
        f"set registry={policy.npm_registry} in .npmrc and reinstall",
      )
    }
  }
  Ok(rows)
}

pure platform_skipped(entry: Object) -> Bool {
  return false unless field(entry, "optional") is true
  for key in ["os", "cpu"] {
    let raw = field(entry, key)
    guard let list = raw.require(List[Any]) else { continue }
    continue when list.is_empty()
    var acceptable = true
    var any_mirrored = false
    let platforms = if key == "os" { ["darwin", "linux"] } else { ["arm64", "x64"] }
    for item in list {
      guard let value = item.require(Str) else {
        acceptable = false
        break
      }
      if value.starts_with("!") {
        acceptable = false
        break
      }

      if value in platforms { any_mirrored = true }
    }

    return true when acceptable and ! any_mirrored
  }

  false
}

## Inspect npm package-lock entries, including optional platform and local-link semantics.
export proc package_lock(
  root: Path,
  repository: Str,
  ignored: List[Str],
  lock: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = relative(root, lock)
  let source = lock.read_text() ?? { fail f"cannot read {file}: {.message}" }
  let data = json.decode(source) ?? { fail f"cannot read {file}: {.message}" }
  let doc = object(data)
  guard let packages = field(doc, "packages").require(Object) else { fail f"{file} predates lockfileVersion 2" }
  var other: Map[Str, List[Str]] = {}
  let rows = collect {
    for entry in packages {
      continue when entry.key == "" or ! (entry.value is Object)
      let package = object(entry.value)
      let raw_name = field(package, "name")
      let name = if raw_name == null or raw_name == "" { entry.key.split("node_modules/")[-1] } else { text(raw_name) }
      guard let resolved = field(package, "resolved").require(Str) else { continue }
      if field(package, "link") is true {
        if resolved != "" and outside(root, lock.parent(), resolved) {
          yield @registry_report.outside(
            repository,
            ignored,
            file,
            name,
            f"{name} links {resolved} outside the repository",
          )
        }

        continue
      }

      continue when resolved.starts_with("file:") or approved_npm(resolved, policy) or platform_skipped(package)
      if git_url(resolved) {
        yield @registry_report.git_source(repository, ignored, file, "npm", name, resolved)
      } else {
        let name_host = host(resolved)
        other = other.set(name_host, [@other.get(name_host) ?? [], name])
      }
    }

    for entry in other {
      let names = set.from(entry.value).to_list() |> sort |> collect()
      yield registry_report.unapproved(
        repository,
        file,
        "npm",
        entry.key,
        names,
        policy.npm_registry,
        f"set registry={policy.npm_registry} in .npmrc and reinstall",
      )
    }
  }
  Ok(rows)
}

pure index_satisfied(raw: Any, policy: registry_report.Policy) -> Bool {
  guard let indexes = raw.require(List[Any]) else { return false }
  for entry in indexes {
    let index = object(entry)
    return true when field(index, "default") is true and field(index, "url") == policy.python_index
  }

  false
}

## Inspect inherited uv default-index configuration.
export proc python_config(
  root: Path,
  repository: Str,
  directory: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  for candidate in chain(root, directory) {
    let uv = candidate / "uv.toml"
    let project = candidate / "pyproject.toml"
    if uv.kind()? == "file" {
      if let Ok(data) = read_toml(uv) { return Ok([]) when index_satisfied(field(data, "index"), policy) }
    }

    if project.kind()? == "file" {
      if let Ok(data) = read_toml(project) {
        let tool = object(field(data, "tool"))
        let config = object(field(tool, "uv"))
        return Ok([]) when index_satisfied(field(config, "index"), policy)
      }
    }
  }

  let filename = if (directory / "uv.toml").kind()? == "file" { "uv.toml" } else { "pyproject.toml" }
  let message = f"no default index points at stuff; add [[tool.uv.index]] url = \"{policy.python_index}\" default = true (or [[index]] in uv.toml)"
  Ok(
    [registry_report.row(repository, relative(root, directory / filename), message, fixable: filename == "pyproject.toml")],
  )
}

## Inspect uv lock registry, git, and local-path sources.
export proc uv_lock(
  root: Path,
  repository: Str,
  ignored: List[Str],
  lock: Path,
  policy: registry_report.Policy,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = relative(root, lock)
  let doc = read_toml(lock) ?? { fail f"cannot read {file}: {.message}" }
  let packages = field(doc, "package").require(List[Object]) ?? []
  var rows = []
  var other: Map[Str, List[Str]] = {}
  for package in packages {
    guard let source = field(package, "source").require(Object) else { continue }
    let name = text(field(package, "name"))
    if "registry" in source {
      let registry = text(field(source, "registry"))
      if registry != policy.python_index { other = other.set(registry, [@other.get(registry) ?? [], name]) }
    } else if "git" in source {
      rows += registry_report.git_source(
        repository,
        ignored,
        file,
        "python",
        name,
        text(field(source, "git")).split("#")[0],
      )
    } else if ! [kind for kind in ["editable", "virtual", "directory", "path"] if kind in source].is_empty() {
      let kind = [kind for kind in ["editable", "virtual", "directory", "path"] if kind in source][0]
      let target = text(field(source, kind))
      if outside(root, lock.parent(), target) {
        rows += registry_report.outside(
          repository,
          ignored,
          file,
          name,
          f"python package {name} resolves from {target} outside the repository",
        )
      }
    } else {
      let key = (source.keys() |> sort |> collect()).join(", ")
      other = other.set(key, [@other.get(key) ?? [], name])
    }
  }

  for entry in other {
    rows += [
      registry_report.unapproved(
        repository,
        file,
        "python",
        entry.key,
        entry.value,
        policy.python_index,
        f"set the default index to {policy.python_index} and run uv lock",
        fixable: true,
      ),
    ]
  }

  Ok(rows)
}
