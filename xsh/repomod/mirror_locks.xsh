##! Parse mirrorable lockfile packages and explicit publication holds.
use casefold
use dependency_requirements as requirements
use dependency_versions as versions
use fleet.intent
use python_requirements

## Ecosystems supported by the mirror.
export enum Ecosystem { Cargo, Npm, Pypi }

## One locked package identity.
export type Package = {ecosystem: Ecosystem, name: Str, version: Str}

## A lockfile and its verified and unverified registry packages.
export type Lockfile = {
  ecosystem: Ecosystem,
  project: Str,
  path: Path,
  packages: List[Package],
  unverified: List[Package],
}

## One normalized publication hold and its explanation.
export type Hold = {package: Package, reason: Str}

## One registry package name and its published versions.
export type Served = {ecosystem: Ecosystem, name: Str, versions: Set[Str]}

## A Cargo lock's publishable packages and sanitized text when unverified records are removed.
export type CargoCheck = {packages: List[Package], unverified: List[Package], verified_text: Str?}

type Object = Map[Str, Any]

const cargo_source = "registry+https://github.com/rust-lang/crates.io-index"

pure field(value: Object, name: Str) -> Any { intent.field(value, name) }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure python_string(value: Any) -> Str {
  if let Ok(text) = value.require(Str) { return text }
  return "None" when value == null
  return "True" when value is true
  return "False" when value is false
  codec.encode("json", value) ?? ""
}

pure rows(value: Any) -> List[Any] { value.require(List[Any]) ?? [] }

pure ecotext(value: Ecosystem) -> Str {
  match value {
    Cargo => "cargo"
    Npm => "npm"
    Pypi => "pypi"
  }
}

## Render the canonical human-readable package label.
export pure label(item: Package) -> Str {
  let separator = if item.ecosystem == .Pypi { "==" } else { "@" }
  let ecosystem = ecotext(item.ecosystem)
  f"{ecosystem}:{item.name}{separator}{item.version}"
}

pure parse_toml(text: Str) -> Result[Object, Error] { toml.decode(text)?.require() }

pure package_order(item: Package) -> Str { item.name + "\0" + item.version }

pure unique(items: List[Package]) -> List[Package] {
  var found: List[Package] = []
  for item in items { if item not in found { found += [item] } }
  found |> sort-by(package_order) |> collect()
}

## Parse crates.io packages from Cargo.lock.
export pure parse_cargo_lock(text: Str) -> Result[List[Package], Error] {
  let data = parse_toml(text)?
  let found: List[Package] = collect {
    for raw in rows(field(data, "package")) {
      let row = object(raw)
      guard let name = field(row, "name").require(Str) else { continue }
      guard let version = field(row, "version").require(Str) else { continue }
      if field(row, "source") == cargo_source { yield Package(ecosystem: .Cargo, name:, version:) }
    }
  }
  Ok(unique(found))
}

## Parse registry-backed packages from uv.lock.
export pure parse_uv_lock(text: Str) -> Result[List[Package], Error] {
  let data = parse_toml(text)?
  let found: List[Package] = collect {
    for raw in rows(field(data, "package")) {
      let row = object(raw)
      guard let name = field(row, "name").require(Str) else { continue }
      guard let version = field(row, "version").require(Str) else { continue }
      let source = object(field(row, "source"))
      if "registry" in source { yield Package(ecosystem: .Pypi, name: requirements.normalize(name), version:) }
    }
  }
  Ok(unique(found))
}

## Whether a Cargo registry entry is eligible for checksum verification.
export pure cargo_registry(source: Any) -> Bool {
  guard let value = source.require(Str) else { return false }
  value.starts_with("registry+") and ("index.crates.io" in value or value == cargo_source)
}

## Classify Cargo entries and produce the filtered lock text without writing it.
export pure cargo_check(text: Str) -> Result[CargoCheck, Error] {
  let data = parse_toml(text)?
  var unverified: List[Package] = []
  var verified: List[Object] = []
  for raw in rows(field(data, "package")) {
    let row = object(raw)
    continue unless cargo_registry(field(row, "source"))
    if field(row, "checksum") is Str {
      verified += [row]
    } else {
      fail "Cargo registry entry missing name or version" when "name" not in row or "version" not in row
      let name = python_string(field(row, "name"))
      let version = python_string(field(row, "version"))
      unverified += [Package(ecosystem: .Cargo, name:, version:)]
    }
  }

  if unverified.is_empty() {
    return Ok(CargoCheck(packages: parse_cargo_lock(text)?, unverified: [], verified_text: null))
  }

  var content = "version = 4\n"
  for row in verified {
    content += "\n[[package]]\n"
    for name in ["name", "version", "source", "checksum"] {
      fail f"Cargo registry entry missing {name}" when name not in row
      content += f"{name} = " + codec.encode("json", field(row, name))? + "\n"
    }
  }

  Ok(CargoCheck(packages: parse_cargo_lock(content)?, unverified: unique(unverified), verified_text: content))
}

## Whether the mirror acquires a package limited to these npm `os` and `cpu` lists.
export pure targeted(raw_os: Any, raw_cpu: Any) -> Bool {
  let values = [raw_os, raw_cpu]
  let platforms = [set.from(["darwin", "linux"]), set.from(["x64", "arm64"])]
  for index, raw in values {
    guard let entries = raw.require(List[Any]) else { continue }
    continue when entries.is_empty()
    var allowed: Set[Str] = set.empty()
    var denied: Set[Str] = set.empty()
    for item in entries {
      guard let value = item.require(Str) else { continue }
      if value.starts_with("!") { denied = denied.add(value[1..]) } else { allowed = allowed.add(value) }
    }

    let served = platforms[index]
    if ! allowed.is_empty() and [item for item in served if item in allowed].is_empty() { return false }
    if allowed.is_empty() and [item for item in served if item not in denied].is_empty() { return false }
  }

  true
}

## Decode the mapping documents in a validated pnpm lock stream.
export pure documents(text: Str) -> Result[List[Object], Error] {
  # Validate the entire YAML stream before decoding each document with the native decoder.
  let _ = yaml.compose(text)?
  var output: List[Object] = []
  var lines = []
  var substantive = false
  for line in text.split("\n") {
    let start = rx"^---(?:\s|#|$)".matches(line)
    let end = rx"^\.\.\.(?:\s|#|$)".matches(line)
    if (start or line.starts_with("%")) and substantive {
      let decoded = yaml.decode(lines.join("\n"))?
      if let Ok(value) = decoded.require(Object) { output += [value] }
      lines = []
      substantive = false
    }

    if ! end { lines += [line] }
    if ! start and ! end and line.trim() != "" and ! line.trim().starts_with("#") and ! line.starts_with("%") {
      substantive = true
    }

    if start {
      let suffix = line[3..].trim()
      if suffix != "" and ! suffix.starts_with("#") { substantive = true }
    }

    if end {
      if substantive {
        let decoded = yaml.decode(lines.join("\n"))?
        if let Ok(value) = decoded.require(Object) { output += [value] }
      }

      lines = []
      substantive = false
    }
  }

  if substantive {
    let decoded = yaml.decode(lines.join("\n"))?
    if let Ok(value) = decoded.require(Object) { output += [value] }
  }

  Ok(output)
}

## Parse mirrorable registry packages from all pnpm YAML documents.
export pure parse_pnpm_lock(text: Str, registries: List[Str]) -> Result[List[Package], Error] {
  let docs = documents(text) ?? { fail "pnpm-lock.yaml is not valid YAML: " + .message }
  var packages: Object = {}
  for document in docs {
    for entry in object(field(document, "packages")) { packages = packages.set(entry.key, entry.value) }
  }

  let found: List[Package] = collect {
    for entry in packages {
      guard let row = entry.value.require(Object) else { continue }
      let parts = entry.key.split("@")
      continue when parts.len() < 2
      let name = parts[..parts.len() - 1].join("@")
      continue when name == ""
      var version = parts[-1]
      guard let resolution = field(row, "resolution").require(Object) else { continue }
      continue unless "integrity" in resolution
      let tarball = field(resolution, "tarball")
      if tarball != null {
        guard let url = tarball.require(Str) else { continue }
        continue when [prefix for prefix in registries if url.starts_with(prefix)].is_empty()
      }

      continue unless targeted(field(row, "os"), field(row, "cpu"))
      if "://" in version { if let Ok(value) = field(row, "version").require(Str) { version = value } }
      yield Package(ecosystem: .Npm, name:, version:)
    }
  }
  Ok(unique(found))
}

pure validate_specifier(value: Str) -> Result[Unit, Error] {
  for piece in value.split(",") {
    let item = piece.trim()
    continue when item == ""
    let groups = rx"^(===|~=|==|!=|<=|>=|<|>)\s*([^\s,]+)$".captures(item)
    fail f"requires-python {value} is not a valid specifier set" when groups.is_empty() or ! versions.valid_specifier(
      groups[1],
      groups[2],
    )
  }

  Ok(())
}

## Read and validate the top-level uv.lock Python specifier, if present.
export pure uv_lock_requires_python(text: Str) -> Result[Str?, Error] {
  let data = parse_toml(text)?
  let raw = field(data, "requires-python")
  return Ok(null) when raw == null
  guard let value = raw.require(Str) else { fail "requires-python must be a string" }
  validate_specifier(value)
  Ok(value)
}

## Whether any patch release of the fleet's CPython minor is admitted by the supplied specifier.
export pure admits_fleet_python(specifier: Str) -> Result[Bool, Error] {
  validate_specifier(specifier)
  for patch in range(100) { return Ok(true) when versions.satisfies(f"{python_requirements.floor}.{patch}", specifier) }
  Ok(false)
}

## Normalize an identity for comparison with served packages and holds.
export pure package_key(item: Package) -> Package {
  let name = if item.ecosystem == .Pypi {
    requirements.normalize(item.name)
  } else if item.ecosystem == .Cargo {
    casefold.fold(item.name.replace("_", with: "-"))
  } else {
    casefold.fold(item.name)
  }
  let version = if item.ecosystem == .Pypi { versions.canonical(item.version) ?? item.version } else { item.version }
  Package(ecosystem: item.ecosystem, name:, version:)
}

## Parse and validate a mirror hold policy, rejecting duplicate normalized keys.
export pure parse_holds(text: Str, source: Str) -> Result[List[Hold], Error] {
  let document = parse_toml(text) ?? { fail f"cannot read mirror holds at {source}: " + .message }
  var found: List[Hold] = []
  for entry in document {
    let ecosystem: Ecosystem = if entry.key == "cargo" {
      .Cargo
    } else if entry.key == "npm" {
      .Npm
    } else if entry.key == "pypi" {
      .Pypi
    } else {
      fail f"{source}: [[{entry.key}]] is not a list of holds for a mirrored ecosystem"
    }
    guard let items = entry.value.require(List[Any]) else {
      fail f"{source}: [[{entry.key}]] is not a list of holds for a mirrored ecosystem"
    }
    for raw in items {
      guard let row = raw.require(Object) else {
        fail f"{source}: each [[{entry.key}]] hold needs exactly a name, a version and a reason"
      }
      fail f"{source}: each [[{entry.key}]] hold needs exactly a name, a version and a reason" when set.from(row.keys()) != set.from(
        ["name", "version", "reason"],
      )
      let name = field(row, "name").require(Str) ?? ""
      let version = field(row, "version").require(Str) ?? ""
      let reason = field(row, "reason").require(Str) ?? ""
      fail f"{source}: each [[{entry.key}]] hold needs exactly a name, a version and a reason" when name.trim() == "" or version.trim() == "" or reason.trim() == ""
      let normalized = package_key(Package(ecosystem:, name:, version:))
      fail f"{source}: {entry.key} {name} {version} is held twice" when ! [value for value in found if value.package == normalized].is_empty()
      found += [Hold(package: normalized, reason:)]
    }
  }

  Ok(found)
}

## Test a package against already-normalized served entries.
export pure is_served(item: Package, served: List[Served]) -> Bool {
  let key = package_key(item)
  ! [row for row in served if row.ecosystem == key.ecosystem and row.name == key.name and key.version in row.versions].is_empty()
}

## Read an explicit holds file and validate it, reporting its path on failure.
export proc read_holds(path: Path) [fs, error] -> Result[List[Hold], Error] {
  let source = path.read_text() ?? { fail f"cannot read mirror holds at {path}: " + .message }
  parse_holds(source, f"{path}")
}

## Normalize one registry catalog's package names and versions for served lookups.
export pure normalize_served(ecosystem: Ecosystem, catalog: Map[Str, List[Str]]) -> List[Served] {
  var grouped: Map[Str, Set[Str]] = {}
  for entry in catalog {
    for version in entry.value {
      let item = package_key(Package(ecosystem:, name: entry.key, version:))
      grouped = grouped.set(item.name, (grouped.get(item.name) ?? set.empty()).add(item.version))
    }
  }

  [Served(ecosystem:, name: entry.key, versions: entry.value) for entry in grouped]
}
