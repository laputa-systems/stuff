##! Cargo manifest auditing, workspace inheritance and requirement matching.
use audit_manifests as common
use casefold
use checkout_tree
use fnmatch

type Object = Map[Str, Any]

## A Cargo dependency declaration, including its original location and source properties.
export type RustDependency = {
  name: Str,
  manifest: Str,
  has_path: Bool,
  has_git: Bool,
  has_version: Bool,
  path_value: Str?,
  git_value: Str?,
  version_req: Str?,
  registry: Str?,
}

## Collected dependencies and per-manifest parse problems.
export type Direct = {dependencies: List[RustDependency], problems: List[Str]}

type Version = {major: Str, minor: Str, patch: Str}

type Resolved = {spec: Any, directory: Path}

pure py_trim(value: Str) -> Str { rx"(?u)^[\s\x1c-\x1f]+|[\s\x1c-\x1f]+$".replace(value, with: "") }

pure number(value: Str) -> Str {
  let trimmed = rx"^0+".replace(value, with: "")
  if trimmed == "" { "0" } else { trimmed }
}

pure ver(value: Str) -> Version {
  var cleaned = py_trim(value)
  if cleaned.starts_with("v") { cleaned = cleaned[1..] }
  if cleaned.starts_with("V") { cleaned = cleaned[1..] }
  cleaned = cleaned.split("+")[0].split("-")[0]
  var values = []
  for piece in cleaned.split(".") {
    let matched = rx"^([0-9]+)".captures(piece)
    break when matched.is_empty()
    values += [number(matched[1])]
    break when values.len() == 3
  }

  while values.len() < 3 { values += ["0"] }
  Version(major: values[0], minor: values[1], patch: values[2])
}

pure num_cmp(left: Str, right: Str) -> Int {
  return if left.count_chars() < right.count_chars() { -1 } else { 1 } when left.count_chars() != right.count_chars()
  if left == right { 0 } else if left < right { -1 } else { 1 }
}

## Compare Cargo versions using the same components as requirement checks.
export pure compare_versions(left: Str, right: Str) -> Int { cmp(ver(left), ver(right)) }

pure cmp(a: Version, b: Version) -> Int {
  for pair in [[a.major, b.major], [a.minor, b.minor], [a.patch, b.patch]] {
    let result = num_cmp(pair[0], pair[1])
    return result when result != 0
  }

  0
}

pure increment(value: Str) -> Str {
  let digits = "0123456789"
  var carry = true
  var out = ""
  for index in range(value.count_chars()) {
    let pos = value.count_chars() - 1 - index
    let digit = value[pos..pos + 1]
    if carry {
      if digit == "9" {
        out = "0" + out
      } else {
        let n = digit.parse_int() ?? 0
        out = digits[n + 1..n + 2] + out
        carry = false
      }
    } else {
      out = digit + out
    }
  }

  if carry { "1" + out } else { out }
}

pure upper(base: Version) -> Version {
  if base.major != "0" {
    Version(major: increment(base.major), minor: "0", patch: "0")
  } else if base.minor != "0" {
    Version(major: "0", minor: increment(base.minor), patch: "0")
  } else {
    Version(major: "0", minor: "0", patch: increment(base.patch))
  }
}

## Test a Cargo version against the audit's permissive requirement interpretation.
export pure req_satisfies(req: Str?, version: Str) -> Bool {
  guard let raw = req else { return true }
  let text = py_trim(raw)
  return true when text == "" or text == "*"
  let candidate = ver(version)
  for option in text.split("||") {
    continue when py_trim(option) == ""
    var satisfied = true
    for raw_part in option.split(",") {
      let part = py_trim(raw_part)
      continue when part == "" or part == "*"
      var operator = "^"
      var remainder = part
      for prefix in ["===", "==", ">=", "<=", "!=", "~=", "~", "^", "=", ">", "<"] {
        if part.starts_with(prefix) {
          operator = if prefix == "===" { "=" } else { prefix }
          remainder = py_trim(part[prefix.count_chars()..])
          break
        }
      }

      continue when remainder == "" or remainder == "*"
      let baseline = ver(remainder)
      let order = cmp(candidate, baseline)
      let matches = if operator == "=" {
        order == 0
      } else if operator == "!=" {
        order != 0
      } else if operator == ">" {
        order > 0
      } else if operator == ">=" {
        order >= 0
      } else if operator == "<" {
        order < 0
      } else if operator == "<=" {
        order <= 0
      } else {
        order >= 0 and cmp(candidate, upper(baseline)) < 0
      }
      if ! matches {
        satisfied = false
        break
      }
    }

    return true when satisfied
  }

  false
}

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure optional_text(value: Any) -> Str? { if let Ok(text) = value.require(Str) { text } else { null } }

pure path_key(value: Path) -> Str { f"{value}" }

pure normalized(value: Str) -> Str {
  let absolute = value.starts_with("/")
  var segments = []
  for item in value.split("/") {
    continue when item == "" or item == "."
    if item == ".." {
      if ! segments.is_empty() and segments[-1] != ".." {
        segments = segments[..segments.len() - 1]
      } else if ! absolute {
        segments += [item]
      }
    } else {
      segments += [item]
    }
  }

  let body = segments.join("/")
  if absolute { "/" + body } else if body == "" { "." } else { body }
}

pure join_path(base: Str, value: Str) -> Str {
  normalized(if value.starts_with("/") { value } else { base + "/" + value })
}

pure inside(value: Str, base: Str) -> Bool {
  if base == "." {
    ! value.starts_with("/") and value != ".." and ! value.starts_with("../")
  } else {
    value == base or value.starts_with(if base == "/" { "/" } else { base + "/" })
  }
}

pure relative_path(target: Str, base: Str) -> Str {
  let goal = [part for part in normalized(target).split("/") if part != "" and part != "."]
  let start = [part for part in normalized(base).split("/") if part != "" and part != "."]
  var shared = 0
  while shared < goal.len() and shared < start.len() and goal[shared] == start[shared] { shared += 1 }
  let prefix = [".." for _ in range(start.len() - shared)]
  let result = [@prefix, @goal[shared..]].join("/")
  if result == "" { "." } else { result }
}

proc safe_relative(root: Path, candidate: Path) -> Bool {
  let relative = f"{candidate.relative_to(root)}"
  return false when relative.starts_with("/") or relative == ".." or relative.starts_with("../")
  var cursor = root
  for piece in relative.split("/") {
    cursor = cursor / piece
    return false when cursor.is_symlink() ?? true
  }

  guard let base = root.resolve() else { return false }
  guard let resolved = candidate.resolve() else { return false }
  f"{resolved}" == f"{base}" or f"{resolved}".starts_with(if f"{base}" == "/" { "/" } else { f"{base}/" })
}

pure patterns(pattern: Str) -> List[Str] {
  var result = [""]
  for part in pattern.split("/") {
    let next = collect {
      for prefix in result {
        let separator = if prefix == "" { "" } else { "/" }
        yield prefix + separator + part
        yield prefix + separator + "." + part when part.starts_with("*")
        yield prefix + separator + "." + part[1..] when part.starts_with("?")
        if part.starts_with("[") {
          if let close = part.find("]") {
            let head = part[..close + 1]
            if let Ok(expression) = regex.compile(fnmatch.glob_regex(head)) {
              yield prefix + separator + "." + part[close + 1..] when expression.matches(".")
            }
          }
        }
      }
    }
    result = next
  }

  result
}

proc expand(root: Path, base: Path, pattern: Str) -> Result[List[Path]] {
  var rows: Set[Str] = set.empty()
  for value in patterns(pattern) {
    for candidate in checkout_tree.matching(root, base, value)? { rows = rows.add(f"{candidate}") }
  }

  Ok([fp"{value}" for value in rows])
}

## Find shallow Cargo manifests and their declared workspace members without following symlinks.
export proc manifests(root: Path) [fs, error] -> Result[List[Path], Error] {
  var found: Set[Str] = set.empty()
  for pattern in ["Cargo.toml", "*/Cargo.toml", "crates/*/Cargo.toml", "packages/*/Cargo.toml"] {
    for candidate in expand(root, root, pattern)? {
      if (candidate.is_file() ?? false) and ! (candidate.is_symlink() ?? false) and safe_relative(root, candidate) {
        found = found.add(f"{candidate}")
      }
    }
  }

  let initial = [fp"{value}" for value in found] |> sort-by(path_key) |> collect()
  for manifest in initial {
    let decoded = common.read_toml(manifest)?
    guard let doc = decoded.document else { continue }
    let workspace = object(field(doc, "workspace"))
    let members = field(workspace, "members").require(List[Any]) ?? []
    for item in members {
      guard let member = item.require(Str) else { continue }
      fail "workspace member glob must be relative" when member.starts_with("/")
      let directory = normalized(member)
      let pattern = if directory in ["", "."] { "Cargo.toml" } else { directory + "/Cargo.toml" }
      for candidate in expand(root, manifest.parent(), pattern)? {
        if f"{candidate}" not in found and (candidate.is_file() ?? false) and ! (candidate.is_symlink() ?? false) and safe_relative(
          root,
          candidate,
        ) {
          found = found.add(f"{candidate}")
        }
      }
    }
  }

  Ok([fp"{value}" for value in found] |> sort-by(path_key) |> collect())
}

## Test whether a dependency path resolves lexically to the root package itself.
export proc self_dependency(root: Path, manifest: Str, path_value: Str?) [fs, error] -> Result[Bool, Error] {
  guard let target = path_value else { return Ok(false) }
  let root_manifest = root / "Cargo.toml"
  return Ok(false) when ! (root_manifest.is_file() ?? false) or (root_manifest.is_symlink() ?? false)
  let data = common.read_toml(root_manifest)?
  guard let doc = data.document else { return Ok(false) }
  return Ok(false) unless field(doc, "package") is Object
  let parent = (root / manifest).parent()
  Ok(join_path(f"{parent}", target) == normalized(f"{root}"))
}

## Test whether a dependency path refers to a crate within the checkout.
export proc relative_crate(root: Path, manifest: Str, path_value: Str?) [fs, error] -> Result[Bool, Error] {
  guard let target = path_value else { return Ok(false) }
  let parent = (root / manifest).parent()
  let resolved = join_path(f"{parent}", target)
  let base = normalized(f"{root}")
  return Ok(false) unless inside(resolved, base)
  return self_dependency(root, manifest, path_value) when resolved == base
  let candidate = fp"{resolved}" / "Cargo.toml"
  Ok((candidate.is_file() ?? false) and ! (candidate.is_symlink() ?? false))
}

## Collect normalized names of local packages in discovered manifests.
export proc local_package_names(root: Path) [fs, error] -> Result[Set[Str], Error] {
  var result: Set[Str] = set.empty()
  for manifest in manifests(root)? {
    let parsed = common.read_toml(manifest)?
    guard let doc = parsed.document else { continue }
    let package = object(field(doc, "package"))
    let name = field(package, "name").require(Str) ?? ""
    if name != "" { result = result.add(common.normalize_rust(name)) }
  }

  Ok(result)
}

type Document = {file: Path, source: Str, document: Object}

type Workspace = {directory: Path, dependencies: Object}

pure ordered(source: Str, path: List[Str], table: Object) -> List[Str] {
  toml.declared_keys(source, path:) ?? table.keys()
}

pure resolve_dependency(workspaces: Map[Str, Workspace], root: Path, directory: Path, name: Str) -> Resolved? {
  var current = normalized(f"{directory}")
  let stop = normalized(f"{root}")
  while true {
    if let Ok(workspace) = workspaces.get(current) {
      let value = field(workspace.dependencies, name)
      if value is Str or value is Object { return Resolved(spec: value, directory: workspace.directory) }
    }

    break when current == stop or ! inside(current, stop)
    let parent = f"{fp"{current}".parent()}"
    break when parent == current
    current = normalized(parent)
  }

  null
}

pure dependency(name: Str, spec: Any, relative: Str, resolved: Resolved?, manifest_dir: Path) -> RustDependency? {
  if let Ok(version) = spec.require(Str) {
    return RustDependency(
      name:,
      manifest: relative,
      has_path: false,
      has_git: false,
      has_version: true,
      path_value: null,
      git_value: null,
      version_req: version,
      registry: null,
    )
  }

  guard let row = spec.require(Object) else { return null }
  var inherited: Object = {}
  var source_dir = null
  if field(row, "workspace") is true {
    if let value = resolved {
      if let Ok(version) = value.spec.require(Str) {
        return RustDependency(
          name:,
          manifest: relative,
          has_path: false,
          has_git: false,
          has_version: true,
          path_value: null,
          git_value: null,
          version_req: version,
          registry: null,
        )
      }

      inherited = value.spec.require(Object) ?? {}
      source_dir = value.directory
    }
  }

  let real = if source_dir != null {
    field(inherited, "package").require(Str) ?? name
  } else {
    field(row, "package").require(Str) ?? name
  }
  let raw_path = if "path" in row { field(row, "path") } else { field(inherited, "path") }
  let raw_git = if "git" in row { field(row, "git") } else { field(inherited, "git") }
  let raw_version = if "version" in row { field(row, "version") } else { field(inherited, "version") }
  var path_value = optional_text(raw_path)
  if let directory = source_dir {
    if let value = path_value {
      if ! value.starts_with("/") { path_value = relative_path(join_path(f"{directory}", value), f"{manifest_dir}") }
    }
  }

  let registry_value = if source_dir != null { field(inherited, "registry") } else { field(row, "registry") }
  RustDependency(
    name: real,
    manifest: relative,
    has_path: "path" in row or "path" in inherited,
    has_git: "git" in row or "git" in inherited,
    has_version: "version" in row or "version" in inherited,
    path_value:,
    git_value: optional_text(raw_git),
    version_req: optional_text(raw_version),
    registry: optional_text(registry_value),
  )
}

pure parse_table(
  source: Str,
  table: Object,
  path: List[Str],
  relative: Str,
  manifest_dir: Path,
  root: Path,
  workspaces: Map[Str, Workspace],
) -> List[RustDependency] {
  collect {
    for name in ordered(source, path, table) {
      continue when name == "package"
      let spec = field(table, name)
      let selected = resolve_dependency(workspaces, root, manifest_dir, name)
      if let item = dependency(name, spec, relative, selected, manifest_dir) { yield item }
    }
  }
}

pure dependencies(doc: Document, root: Path, workspaces: Map[Str, Workspace]) -> List[RustDependency] {
  let relative = f"{doc.file.relative_to(root)}"
  let manifest_dir = doc.file.parent()
  var result = []
  for name in ["dependencies", "dev-dependencies", "build-dependencies"] {
    if let Ok(table) = field(doc.document, name).require(Object) {
      result += parse_table(doc.source, table, [name], relative, manifest_dir, root, workspaces)
    }
  }

  let targets = object(field(doc.document, "target"))
  for target in ordered(doc.source, ["target"], targets) {
    let target_table = object(field(targets, target))
    for name in ["dependencies", "dev-dependencies", "build-dependencies"] {
      if let Ok(table) = field(target_table, name).require(Object) {
        result += parse_table(doc.source, table, ["target", target, name], relative, manifest_dir, root, workspaces)
      }
    }
  }

  result
}

## Read declared direct Cargo dependencies and per-manifest observation failures.
export proc direct(root: Path) [fs, error] -> Result[Direct, Error] {
  let paths = manifests(root)?
  var problems = []
  var workspaces: Map[Str, Workspace] = {}
  let docs: List[Document] = collect {
    for file in paths {
      let parsed = common.read_toml(file)?
      guard let doc = parsed.document else {
        problems += [f"{file.relative_to(root)}: {parsed.error ?? "unknown error"}"]
        continue
      }
      guard let source = parsed.source else {
        problems += [f"{file.relative_to(root)}: missing source text"]
        continue
      }
      yield Document(file:, source:, document: doc)
      let workspace = object(field(doc, "workspace"))
      if let Ok(table) = field(workspace, "dependencies").require(Object) {
        workspaces = workspaces.set(
          normalized(f"{file.parent()}"),
          Workspace(file.parent(), table),
        )
      }
    }
  }
  let found = collect {
    for doc in docs { yield @dependencies(doc, root, workspaces) }
  }
  Ok(Direct(dependencies: found, problems:))
}
