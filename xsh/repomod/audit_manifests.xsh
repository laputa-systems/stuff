##! Offline manifest, lockfile and source policy readers for dependency audits.
use audit_latest as latest
use casefold
use fleet.intent
use mirror_locks
use ownedpolicy

## A TOML document or its read/parse error.
export type TomlRead = {document: intent.Object?, source: Str?, error: Str?}

## All versions grouped by normalized package identity, or a lock error.
export type Locked = {versions: Map[Str, List[Str]], order: List[Str], error: Str?}

## Direct Python requirements and their manifest.
export type PythonDirect = {specs: List[Str], document: intent.Object?, error: Str?}

## Go requirements and directness.
export type GoRequirements = {versions: Map[Str, Str], direct: Map[Str, Bool], order: List[Str]}

## Normalize Python package names as audit does.
export pure normalize_python(value: Str) -> Str { casefold.fold(rx"[-_.]+".replace(value, with: "-")) }

## Normalize Rust package names as audit does.
export pure normalize_rust(value: Str) -> Str { casefold.fold(value.replace("_", with: "-")) }

## Parse the name of a PEP 508 requirement without validating its full specifier.
export pure pep508_name(spec: Str) -> Str? {
  let value = spec.trim()
  return null when value == "" or value.starts_with("#")
  let direct = value.split(";")[0]
  if "@" in direct and ! rx"^[A-Za-z0-9_.-]+\s*[<>=!~]".matches(direct) {
    let name = direct.split("@")[0].trim()
    return if name == "" { null } else { normalize_python(name) }
  }

  let groups = rx"^\s*([A-Za-z0-9_.-]+)".captures(direct)
  if groups.is_empty() { null } else { normalize_python(groups[1]) }
}

pure unquote(value: Str) -> Str { rx"""^["']+|["']+$""".replace(value.trim(), with: "") }

pure pep_url(spec: Str) -> Str? {
  return null when "@" not in spec
  casefold.fold(unquote(spec.split("@")[1..].join("@").trim().split(";")[0].trim()))
}

## Whether a Python direct requirement points at a local or external source.
export pure pep508_is_filesystem(spec: Str) -> Bool {
  guard let value = pep_url(spec) else { return false }
  ! [prefix for prefix in ["file:", "git+", "./", "../", "/", "ssh:", "http:", "https:"] if value.starts_with(prefix)].is_empty() or "://" in value
}

## Whether a Python direct requirement uses a VCS source.
export pure pep508_is_git_url(spec: Str) -> Bool {
  guard let value = pep_url(spec) else { return false }
  ! [prefix for prefix in ["git+", "hg+", "svn+", "bzr+", "git:"] if value.starts_with(prefix)].is_empty()
}

## Whether a JavaScript specifier names a VCS source.
export pure js_spec_is_git(spec: Str) -> Bool {
  let value = casefold.fold(spec.trim())
  return true unless [prefix for prefix in ["github:", "gitlab:", "bitbucket:", "git+", "git:", "ssh:"] if value.starts_with(
    prefix,
  )].is_empty()
  return false when "://" not in value
  let parts = value.split("://")
  parts[0] in ["git", "ssh"] or parts[1..].join("://").split("?")[0].split("#")[0].ends_with(".git")
}

## Whether a JavaScript specifier points outside the package registry.
export pure js_spec_is_filesystem(spec: Str) -> Bool {
  let value = spec.trim()
  let lowered = casefold.fold(value)
  return true unless [prefix for prefix in [
    "file:",
    "link:",
    "portal:",
    "workspace:",
    "github:",
    "gitlab:",
    "bitbucket:",
    "git+",
    "git:",
    "ssh:",
    "http:",
    "https:",
  ] if lowered.starts_with(prefix)].is_empty()
  value.starts_with(".") or value.starts_with("/") or value.starts_with("~/") or rx"^[A-Za-z]:[\\/]".matches(value)
}

## Read TOML with a captured diagnostic instead of throwing on file or syntax errors.
export proc read_toml(file: Path) [fs, error] -> Result[TomlRead, Error] {
  guard let source = file.read_text() else { |problem|
    return Ok({document: null, source: null, error: problem.message})
  }
  guard let decoded = codec.decode("toml", source) else { |problem|
    return Ok({document: null, source, error: problem.message})
  }
  guard let document = decoded.require(intent.Object) else { |problem|
    return Ok({document: null, source, error: problem.message})
  }
  Ok({document, source, error: null})
}

## Read every Cargo or uv lock version in source order.
export proc read_locked(file: Path, ecosystem: Str) [fs, error] -> Result[Locked, Error] {
  if ! (file.is_file() ?? false) or (file.is_symlink() ?? false) { return Ok({versions: {}, order: [], error: null}) }
  let loaded = read_toml(file)?
  guard let document = loaded.document else { return Ok({versions: {}, order: [], error: loaded.error}) }
  let packages = intent.field(document, "package").require(List[Any]) ?? []
  var versions: Map[Str, List[Str]] = {}
  let order: List[Str] = collect {
    for package in packages {
      guard let item = package.require(intent.Object) else { continue }
      guard let name = intent.field(item, "name").require(Str) else { continue }
      guard let version = intent.field(item, "version").require(Str) else { continue }
      let key = if ecosystem == "cargo" { normalize_rust(name) } else { normalize_python(name) }
      yield key when key not in versions
      versions = versions.set(key, [@versions.get(key) ?? [], version])
    }
  }
  Ok({versions, order, error: null})
}

## Pick the first recorded version for each package.
export pure first_versions(locked: Locked) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  for {key, value} in locked.versions { if ! value.is_empty() { result = result.set(key, value[0]) } }
  result
}

pure strings(value: Any) -> List[Str] {
  guard let raw = value.require(List[Any]) else { return [] }
  collect { for item in raw { if let Ok(text) = item.require(Str) { yield text } } }
}

## Load direct dependencies from pyproject.toml in declaration order.
export proc python_direct(root: Path) [fs, error] -> Result[PythonDirect, Error] {
  let manifest = root / "pyproject.toml"
  if ! (manifest.is_file() ?? false) or (manifest.is_symlink() ?? false) {
    return Ok({specs: [], document: null, error: null})
  }

  let loaded = read_toml(manifest)?
  guard let document = loaded.document else { return Ok({specs: [], document: null, error: loaded.error}) }
  let specs: List[Str] = collect {
    if let Ok(project) = intent.field(document, "project").require(intent.Object) {
      yield @strings(intent.field(project, "dependencies"))
      if let Ok(optional) = intent.field(project, "optional-dependencies").require(intent.Object) {
        if ! optional.is_empty() {
          let order = toml.declared_keys(loaded.source ?? "", path: ["project", "optional-dependencies"])?
          for key in order { yield @strings(intent.field(optional, key)) }
        }
      }
    }

    if let Ok(groups) = intent.field(document, "dependency-groups").require(intent.Object) {
      if ! groups.is_empty() {
        let order = toml.declared_keys(loaded.source ?? "", path: ["dependency-groups"])?
        for key in order { yield @strings(intent.field(groups, key)) }
      }
    }
  }
  Ok({specs, document, error: null})
}

## Read direct package.json dependency sections; malformed files yield no entries.
export proc js_direct(root: Path) [fs, error] -> Result[Map[Str, Str], Error] {
  let file = root / "package.json"
  return Ok({}) when ! (file.is_file() ?? false) or (file.is_symlink() ?? false)
  guard let source = file.read_text() else { return Ok({}) }
  guard let decoded = codec.decode("json", source) else { return Ok({}) }
  guard let document = decoded.require(intent.Object) else { return Ok({}) }
  var result: Map[Str, Str] = {}
  for section in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
    if let Ok(deps) = intent.field(document, section).require(intent.Object) {
      for {key, value} in deps { if let Ok(spec) = value.require(Str) { result = result.set(key, spec) } }
    }
  }

  Ok(result)
}

pure path_name(value: Path) -> Str { value.name() }

## Locate the root and immediate child JavaScript projects without following links.
export proc js_project_roots(root: Path) [fs, error] -> Result[List[Path], Error] {
  var result = []
  let main = root / "package.json"
  if (main.is_file() ?? false) and ! (main.is_symlink() ?? false) { result += [root] }
  guard let entries = fs.children(root) else { return Ok(result) }
  let children = [item.path for item in entries] |> sort-by(path_name) |> collect()
  for child in children {
    continue when (child.is_symlink() ?? false) or ! (child.is_dir() ?? false) or child.name() in [
      ".git",
      ".work",
      ".venv",
      "__pycache__",
      "node_modules",
      "target",
      "dist",
      "build",
      "vendor",
    ]
    let file = child / "package.json"
    if (file.is_file() ?? false) and ! (file.is_symlink() ?? false) { result += [child] }
  }

  Ok(result)
}

proc local_candidate(root: Path, project: Path, target: Str) [fs, error] -> Result[Bool, Error] {
  return Ok(false) when rx"^[A-Za-z]:[\\/]".matches(target)
  let candidate = if target.starts_with("/") { fp"{target}" } else { project / target }
  let normalized = candidate.normalize()
  let base = root.normalize()
  return Ok(false) when normalized.strip_prefix(base) is Err(_)
  guard let resolved_base = base.resolve() else { return Ok(false) }
  guard let resolved = normalized.resolve() else { return Ok(false) }
  return Ok(false) when resolved.strip_prefix(resolved_base) is Err(_)
  return Ok(true) when resolved.is_file() ?? false
  let manifest = normalized / "package.json"
  Ok((manifest.is_file() ?? false) and ! (manifest.is_symlink() ?? false))
}

## Recognize an in-repository JavaScript path or a workspace selector.
export proc is_relative_js_dependency(root: Path, project: Path, spec: Str) [fs, error] -> Result[Bool, Error] {
  let value = spec.trim()
  let lowered = casefold.fold(value)
  for prefix in ["workspace:", "portal:", "link:"] {
    if lowered.starts_with(prefix) {
      let target = value[prefix.count_chars()..].trim()
      if target == "" or target == "*" or target.starts_with("^") or target.starts_with("~") { return Ok(true) }
      if target.starts_with("./") or target.starts_with("../") or target.starts_with("/") or target.starts_with("~/") {
        return local_candidate(root, project, target)
      }

      return Ok(false) when rx"^[A-Za-z]:[\\/]".matches(target)
      return Ok(true)
    }
  }

  if lowered.starts_with("file:") { return local_candidate(root, project, value[5..].trim()) }
  if value.starts_with(".") or value.starts_with("/") or value.starts_with("~/") or rx"^[A-Za-z]:[\\/]".matches(value) {
    return local_candidate(root, project, value)
  }

  Ok(false)
}

proc text_if_regular(file: Path) [fs, error] -> Result[Str?, Error] {
  return Ok(null) when ! (file.is_file() ?? false) or (file.is_symlink() ?? false)
  if let Ok(text) = file.read_text() { Ok(text) } else { Ok(null) }
}

pure merged_keys(nodes: List[YamlNode], id: Int, visited: Set[Int]) -> List[Str] {
  return [] when id in visited or nodes[id].kind != "mapping"
  let seen = visited.add(id)
  var keys = []
  for entry in nodes[id].entries {
    let key = nodes[entry.key]
    continue unless key.kind == "scalar" and key.style == "plain" and key.text == "<<"
    let value = nodes[entry.value]
    if value.kind == "mapping" {
      for name in merged_keys(nodes, entry.value, seen) { if name not in keys { keys += [name] } }
    } else if value.kind == "sequence" {
      var index = value.items.len()
      while index > 0 {
        index -= 1
        for name in merged_keys(nodes, value.items[index], seen) { if name not in keys { keys += [name] } }
      }
    }
  }

  for entry in nodes[id].entries {
    let key = nodes[entry.key]
    continue when key.kind != "scalar" or (key.style == "plain" and key.text == "<<")
    if key.text not in keys { keys += [key.text] }
  }

  keys
}

## Read all package and snapshot versions from a pnpm YAML stream.
export proc pnpm_all(root: Path) [fs, error] -> Result[Locked, Error] {
  let file = root / "pnpm-lock.yaml"
  if ! (file.is_file() ?? false) or (file.is_symlink() ?? false) { return Ok({versions: {}, order: [], error: null}) }
  guard let source = file.read_text() else { |problem| return Ok({versions: {}, order: [], error: problem.message}) }
  guard let trees = yaml.compose(source) else { |problem| return Ok({versions: {}, order: [], error: problem.message}) }
  if trees.is_empty() { return Ok({versions: {}, order: [], error: "lockfile must contain mappings"}) }
  for nodes in trees {
    if nodes.is_empty() or nodes[0].kind != "mapping" {
      return Ok({versions: {}, order: [], error: "lockfile must contain mappings"})
    }
  }

  guard let documents = mirror_locks.documents(source) else { |problem|
    return Ok({versions: {}, order: [], error: problem.message})
  }
  if documents.len() != trees.len() { return Ok({versions: {}, order: [], error: "lockfile must contain mappings"}) }
  var versions: Map[Str, List[Str]] = {}
  var order = []
  for index in range(documents.len()) {
    let document = documents[index]
    let nodes = trees[index]
    for section in ["packages", "snapshots"] {
      let raw = document.get(section) ?? {}
      guard let entries = raw.require(intent.Object) else {
        return Ok({versions: {}, order: [], error: f"{section} must be a mapping"})
      }
      var ordered_keys = []
      for pair in nodes[0].entries {
        if nodes[pair.key].kind == "scalar" and nodes[pair.key].text == section and nodes[pair.value].kind == "mapping" {
          for key in merged_keys(nodes, pair.value, set.empty()) {
            if key in entries and key not in ordered_keys { ordered_keys += [key] }
          }
        }
      }

      for {key, value: _} in entries { if key not in ordered_keys { ordered_keys += [key] } }
      for key in ordered_keys {
        let pieces = key.split("(")[0].split("@")
        continue when pieces.len() < 2
        let name = pieces[..-1].join("@")
        let version = pieces[-1]
        continue when name == "" or ! rx"(?u)^[0-9][^()\s]*$".matches(version)
        let existing = versions.get(name) ?? []
        if name not in versions { order += [name] }
        if version not in existing { versions = versions.set(name, [@existing, version]) }
      }
    }
  }

  Ok({versions, order, error: null})
}

## Read versions from pnpm importer sections, falling back to package entries.
export proc pnpm_locked(root: Path) [fs, error] -> Result[Map[Str, Str], Error] {
  guard let source = text_if_regular(root / "pnpm-lock.yaml")? else { return Ok({}) }
  var locked: Map[Str, Str] = {}
  var in_importers = false
  var active = false
  var current = null
  for line in source.split("\n") {
    if line == "importers:" {
      in_importers = true
      active = false
      current = null
      continue
    }

    if line in ["packages:", "snapshots:", "settings:"] {
      in_importers = false
      active = false
      current = null
      continue
    }

    continue unless in_importers
    let section = rx"^    ([^ :]+):\s*$".captures(line)
    if ! section.is_empty() {
      active = section[1] in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"]
      current = null
      continue
    }

    let package = rx"^      (.+):\s*$".captures(line)
    if ! package.is_empty() and active {
      current = unquote(package[1])
      continue
    }

    let version = rx"^        version:\s*(.+?)\s*$".captures(line)
    if ! version.is_empty() and current != null and active {
      let base = unquote(version[1]).split("(")[0].split(")")[0].trim()
      let full = rx"(?u)^(\d+\.\d+\.\d+[^()\s]*)".captures(base)
      let simple = rx"(?u)^(\d+\.[0-9]+(?:\.[0-9]+)?)".captures(base)
      if current not in locked {
        if ! full.is_empty() {
          locked = locked.set(current, full[1])
        } else if ! simple.is_empty() {
          locked = locked.set(current, simple[1])
        }
      }
    }
  }

  return Ok(locked) unless locked.is_empty()
  Ok(first_versions(pnpm_all(root)?))
}

type WorkspacePolicy = {minimum_age: Int?, exempt: List[Str]}

pure parse_minutes(value: Str, setting: Str) -> Result[Int, Error] {
  let text = unquote(value)
  fail f"{setting} must be a whole number of minutes, got {ownedpolicy.repr(value)}" unless rx"^[0-9]+$".matches(text)
  text.parse_int()
}

pure workspace_policy(source: Str) -> Result[WorkspacePolicy, Error] {
  var age = null
  var exempt = []
  var in_exempt = false
  for line in source.lines() {
    if in_exempt {
      let item = rx"(?u)^\s+-\s+(.+?)\s*$".captures(line)
      if ! item.is_empty() {
        exempt += [unquote(item[1])]
        continue
      }

      continue when line.trim() == "" or line.trim().starts_with("#")
      in_exempt = false
    }

    let match_age = rx"(?u)^minimumReleaseAge:\s*(.*?)\s*(?:#.*)?$".captures(line)
    if ! match_age.is_empty() {
      age = parse_minutes(match_age[1], "minimumReleaseAge")?
    } else if rx"(?u)^minimumReleaseAgeExclude:\s*$".matches(line) {
      in_exempt = true
    }
  }

  Ok({minimum_age: age, exempt})
}

pure npmrc_minimum_age(source: Str) -> Result[Int?, Error] {
  for line in source.lines() {
    let found = rx"(?u)^\s*minimum-release-age\s*=\s*(.*?)\s*$".captures(line)
    return Ok(parse_minutes(found[1], "minimum-release-age")?) unless found.is_empty()
  }

  Ok(null)
}

## Resolve pnpm workspace and npmrc release-age policy with project precedence.
export proc js_release_policy(root: Path, project: Path) [fs, error] -> Result[latest.ReleasePolicy, Error] {
  let directories = if project == root { [project] } else { [project, root] }
  var workspace_age = null
  var exemptions = []
  for directory in directories {
    if let source = text_if_regular(directory / "pnpm-workspace.yaml")? {
      let policy = workspace_policy(source)?
      workspace_age = policy.minimum_age
      exemptions = policy.exempt
      break
    }
  }

  var npmrc_age = null
  for directory in directories {
    if let source = text_if_regular(directory / ".npmrc")? {
      npmrc_age = npmrc_minimum_age(source)?
      break when npmrc_age != null
    }
  }

  Ok({minimum_age_minutes: workspace_age ?? npmrc_age ?? 1440, exempt: exemptions})
}

## Parse go.mod requirements and their directness in first declaration order.
export proc go_requirements(root: Path) [fs, error] -> Result[GoRequirements, Error] {
  guard let source = text_if_regular(root / "go.mod")? else { return Ok({versions: {}, direct: {}, order: []}) }
  var versions: Map[Str, Str] = {}
  var direct: Map[Str, Bool] = {}
  var in_require = false
  let order: List[Str] = collect {
    for line in source.lines() {
      let code = line.split("//")[0].trim()
      continue when code == ""
      if code.starts_with("require (") {
        in_require = true
        continue
      }

      if in_require and code == ")" {
        in_require = false
        continue
      }

      let match_line = rx"(?u)^require\s+(\S+)\s+(\S+)".captures(code)
      var name = ""
      var version = ""
      if ! match_line.is_empty() {
        name = match_line[1]
        version = match_line[2]
      } else if in_require {
        let parts = rx"(?u)\s+".replace(code, with: " ").split(" ")
        if parts.len() >= 2 {
          name = parts[0]
          version = parts[1]
        }
      }

      if name != "" {
        yield name when name not in versions
        versions = versions.set(name, version)
        direct = direct.set(name, "// indirect" not in line)
      }
    }
  }
  Ok({versions, direct, order})
}

## Return go.mod lines that replace dependencies with filesystem paths.
export proc go_replace_filesystem(root: Path) [fs, error] -> Result[List[Str], Error] {
  guard let source = text_if_regular(root / "go.mod")? else { return Ok([]) }
  let result: List[Str] = collect {
    for line in source.lines() {
      let code = line.split("//")[0]
      continue when "=>" not in code
      let rest = code.split("=>")[1..].join("=>").trim()
      continue when rest == ""
      let parts = rx"(?u)\s+".replace(rest, with: " ").split(" ")
      let candidate = unquote(parts[0])
      if candidate.starts_with("./") or candidate.starts_with("../") or candidate.starts_with("/") or candidate in [
        ".",
        "..",
      ] {
        yield line.trim()
      }
    }
  }
  Ok(result)
}
