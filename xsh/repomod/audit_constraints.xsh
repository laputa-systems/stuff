##! Cargo compiler floors, release pin conflicts and Python upgrade constraints.
use audit_cargo as cargo
use audit_manifests as manifests
use ownedpolicy

type Object = Map[Str, Any]

## A package's compiler floor and its directly declared crates.
export type RustVersion = {version: Str, crates: Set[Str]}

## The controlling compiler floor and the scope described in diagnostics.
export type Lowest = {version: Str, scope: Str}

pure field(row: Object, name: Str) -> Any { row.get(name) ?? null }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure py_trim(value: Str) -> Str { rx"(?u)^[\s\x1c-\x1f]+|[\s\x1c-\x1f]+$".replace(value, with: "") }

pure number(value: Str) -> Str {
  let result = rx"^0+".replace(value, with: "")
  if result == "" { "0" } else { result }
}

pure version_key(version: Str) -> List[Str] {
  var cleaned = py_trim(version)
  if cleaned.starts_with("v") { cleaned = cleaned[1..] }
  if cleaned.starts_with("V") { cleaned = cleaned[1..] }
  cleaned = cleaned.split("+")[0].split("-")[0]
  let parts: List[Str] = collect {
    for piece in cleaned.split(".") {
      let matched = rx"^([0-9]+)".captures(piece)
      break when matched.is_empty()
      yield number(matched[1])
    }
  }
  if parts.is_empty() { ["0"] } else { parts }
}

pure number_compare(left: Str, right: Str) -> Int {
  return if left.count_chars() < right.count_chars() { -1 } else { 1 } when left.count_chars() != right.count_chars()
  if left == right { 0 } else if left < right { -1 } else { 1 }
}

pure compare(left: List[Str], right: List[Str]) -> Int {
  let width = if left.len() > right.len() { left.len() } else { right.len() }
  for index in range(width) {
    let a = if index < left.len() { left[index] } else { "0" }
    let b = if index < right.len() { right[index] } else { "0" }
    let result = number_compare(a, b)
    return result when result != 0
  }

  0
}

pure starts_version(candidate: List[Str], prefix: List[Str]) -> Bool {
  candidate.len() >= prefix.len() and candidate[..prefix.len()] == prefix
}

## Resolve the first available version requirement for each direct Cargo dependency.
export pure rust_version_reqs(dependencies: List[cargo.RustDependency]) -> Map[Str, Str?] {
  var result: Map[Str, Str?] = {}
  for dependency in dependencies {
    let name = manifests.normalize_rust(dependency.name)
    if name not in result or ((result.get(name) ?? null) == null and dependency.version_req != null) {
      result = result.set(name, dependency.version_req)
    }
  }

  result
}

## Extract declared Python specifier text, retaining multiple requirements for a name.
export pure python_specifiers(specs: List[Str]) -> Map[Str, List[Str]] {
  let pattern = rx"(?u)^[\s\x1c-\x1f]*[A-Za-z0-9_.-]+[\s\x1c-\x1f]*(?:\[[^\]]*\])?[\s\x1c-\x1f]*\(?[\s\x1c-\x1f]*([^;()]*?)[\s\x1c-\x1f]*\)?[\s\x1c-\x1f]*(?:;.*)?$"
  var result: Map[Str, List[Str]] = {}
  for spec in specs {
    guard let name = manifests.pep508_name(py_trim(spec)) else { continue }
    let matches = pattern.captures(spec)
    continue when matches.is_empty() or matches[1] == ""
    result = result.set(name, [@result.get(name) ?? [], matches[1]])
  }

  result
}

## Test a Python upgrade against the legacy audit's numeric specifier semantics.
export pure specifier_admits(specifier: Str, version: Str) -> Result[Bool, Error] {
  let candidate = version_key(version)
  let pattern = rx"(?u)^[\s\x1c-\x1f]*(===|==|!=|~=|<=|>=|<|>)[\s\x1c-\x1f]*([0-9A-Za-z.*+!_-]+)[\s\x1c-\x1f]*$"
  for clause in specifier.split(",") {
    let matches = pattern.captures(clause)
    if matches.is_empty() { fail "unsupported Python version specifier " + ownedpolicy.repr(py_trim(clause)) }
    let operator = matches[1]
    let target = matches[2]
    if target.ends_with(".*") {
      let prefix = version_key(target[..target.count_chars() - 2])
      return Ok(false) when starts_version(candidate, prefix) != (operator == "==")
      continue
    }

    let floor = version_key(target)
    let ordering = compare(candidate, floor)
    let admitted = if operator in ["==", "==="] {
      ordering == 0
    } else if operator == "!=" {
      ordering != 0
    } else if operator == "<" {
      ordering < 0
    } else if operator == "<=" {
      ordering <= 0
    } else if operator == ">" {
      ordering > 0
    } else if operator == ">=" {
      ordering >= 0
    } else {
      ordering >= 0 and starts_version(candidate, if floor.len() > 1 { floor[..floor.len() - 1] } else { floor })
    }
    return Ok(false) unless admitted
  }

  Ok(true)
}

pure declared_crates(document: Object) -> Set[Str] {
  var sections = [document]
  let targets = object(field(document, "target"))
  for item in targets { if let Ok(row) = item.value.require(Object) { sections += [row] } }
  var result: Set[Str] = set.empty()
  for section in sections {
    for name in ["dependencies", "dev-dependencies", "build-dependencies"] {
      let dependencies = object(field(section, name))
      for item in dependencies {
        let spec = object(item.value)
        let actual = field(spec, "package").require(Str) ?? item.key
        result = result.add(manifests.normalize_rust(actual))
      }
    }
  }

  result
}

type Member = {package: Object, crates: Set[Str]}

## Read each package's Cargo compiler floor and direct dependency names.
export proc rust_versions(root: Path) [fs, error] -> Result[List[RustVersion], Error] {
  var workspace_version = null
  let members: List[Member] = collect {
    for file in cargo.manifests(root)? {
      let parsed = manifests.read_toml(file)?
      guard let document = parsed.document else { continue }
      let workspace = object(field(document, "workspace"))
      let shared = object(field(workspace, "package"))
      if let Ok(value) = field(shared, "rust-version").require(Str) { workspace_version = value }
      if let Ok(package) = field(document, "package").require(Object) {
        yield Member(package:, crates: declared_crates(document))
      }
    }
  }
  let result: List[RustVersion] = collect {
    for member in members {
      let raw = field(member.package, "rust-version")
      if let Ok(version) = raw.require(Str) {
        yield RustVersion(version:, crates: member.crates)
      } else if let Ok(table) = raw.require(Object) {
        if field(table, "workspace") is true {
          if let version = workspace_version { yield RustVersion(version:, crates: member.crates) }
        }
      }
    }
  }
  Ok(result)
}

## Find the lowest applicable Rust floor and diagnostic scope for a crate.
export pure lowest_rust_version(versions: List[RustVersion], crate: Str) -> Lowest? {
  let key = manifests.normalize_rust(crate)
  let users = [row.version for row in versions if key in row.crates]
  let scope = if users.is_empty() { "the workspace" } else { "the crates that use it" }
  let candidates = if users.is_empty() { [row.version for row in versions] } else { users }
  return null when candidates.is_empty()
  var lowest = candidates[0]
  for candidate in candidates[1..] { if cargo.compare_versions(candidate, lowest) < 0 { lowest = candidate } }
  Lowest(version: lowest, scope:)
}

## Explain when a crate release exceeds the applicable Rust floor.
export pure msrv_conflict(required: Str?, lowest: Lowest?) -> Str? {
  guard let requirement = required else { return null }
  guard let current = lowest else { return null }
  return null unless cargo.compare_versions(requirement, current.version) > 0
  f"it needs Rust {requirement} but the lowest rust-version of {current.scope} is {current.version}"
}

pure exact_version(requirement: Str) -> Str? {
  let value = py_trim(requirement)
  if value.starts_with("=") and ! value.starts_with("==") { py_trim(value[1..]) } else { null }
}

## Explain the first conflict between release requirements and directly pinned crates.
export pure pin_conflict(requirements: List[List[Any]], rust_reqs: Map[Str, Str?]) -> Result[Str?, Error] {
  for pair in requirements {
    fail "invalid Cargo release requirement" unless pair.len() == 2
    let crate = pair[0].require(Str)?
    let requirement = pair[1].require(Str)?
    let direct = rust_reqs.get(manifests.normalize_rust(crate)) ?? null
    guard let pinned_req = direct else { continue }
    let required_exact = exact_version(requirement)
    let pinned = exact_version(pinned_req)
    let first = if let exact = required_exact { ! cargo.req_satisfies(pinned_req, exact) } else { false }
    let second = if let exact = pinned { ! cargo.req_satisfies(requirement, exact) } else { false }
    if first or second { return Ok(f"it requires {crate} {requirement} but the repository pins {crate} {pinned_req}") }
  }

  Ok(null)
}
