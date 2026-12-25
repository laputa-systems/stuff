##! Check npm release ownership and prepare source-preserving lockfile repairs.

use casefold
use checkout_tree
use finding
use fleet.intent
use jsonout

const id = "npm-release"

type Package = {path: Path, relative: Str, data: intent.Object}

type Workspaces = {packages: List[Package], problems: List[finding.Finding]}

pure violation(repository: Str, file: Str?, message: Str, fixable = false) -> finding.Finding {
  finding.finding(repository, id, file, message, fixable:)
}

proc document(file: Path) -> intent.Object? {
  guard let source = file.read_text() else { return null }
  guard let parsed = codec.decode("json", source) else { return null }
  guard let result = parsed.require(intent.Object) else { return null }
  result
}

pure patterns(data: intent.Object) -> List[Str]? {
  var raw = intent.field(data, "workspaces")
  return [] when "workspaces" not in data
  if let Ok(object) = raw.require(intent.Object) { raw = intent.field(object, "packages") }
  guard let values = raw.require(List[Str]) else { return null }
  let result = collect {
    for value in values {
      let normalized = if value.starts_with("./") { value[2..] } else { value }
      let actual = if normalized.starts_with("!") { normalized[1..] } else { normalized }
      return null when actual == "" or actual.starts_with("/") or ".." in actual.split("/")
      yield normalized
    }
  }
  result
}

pure glob_regex(pattern: Str) -> Str {
  let chars = [ch for ch in pattern]
  var result = "^"
  var i = 0
  while i < chars.len() {
    let ch = chars[i]
    if ch == "*" {
      result += ".*"
    } else if ch == "?" {
      result += "."
    } else if ch == "[" {
      var end = i + 1
      while end < chars.len() and chars[end] != "]" { end += 1 }
      if end < chars.len() {
        var group = chars[i + 1..end].join("")
        if group.starts_with("!") { group = "^" + group[1..] }
        result += "[" + group + "]"
        i = end
      } else {
        result += "\\["
      }
    } else {
      if ch in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { result += "\\" }
      result += ch
    }

    i += 1
  }

  result + "$"
}

pure excluded(values: List[Str], relative: Str) -> Result[Bool] {
  for pattern in values {
    continue unless pattern.starts_with("!")
    guard let expression = regex.compile(glob_regex(pattern[1..])) else { continue }
    return Ok(true) when expression.matches(relative)
  }

  Ok(false)
}

# Python lockfile checks count booleans as integers.
pure lock_format(data: intent.Object) -> Result[Int] {
  let value = intent.field(data, "lockfileVersion")
  if let Ok(flag) = value.require(Bool) {
    return Ok(if flag { 1 } else { 0 })
  }

  value.require()
}

pure package_key(item: Package) -> Str { casefold.fold(item.relative) }

type Scan = {directory: Path, next: Int, ancestors: List[Str]}

proc workspace_directories(root: Path, pattern: Str) -> Result[List[Path]] {
  let segments = [part for part in pattern.split("/") if part != ""]
  guard let canonical = root.resolve() else { return Ok([]) }
  let boundary = f"{canonical}"
  var pending: List[Scan] = [{directory: root, next: 0, ancestors: [boundary]}]
  var found = []
  while ! pending.is_empty() {
    let current = pending[-1]
    pending = pending[..pending.len() - 1]
    if current.next == segments.len() {
      found += [current.directory]
      continue
    }

    let segment = segments[current.next]
    let scan_root = current.directory.resolve() ?? current.directory
    if segment == "**" {
      pending += [{directory: current.directory, next: current.next + 1, ancestors: current.ancestors}]
      for child in checkout_tree.matching(root, scan_root, "*")? {
        let local = current.directory / child.name()
        if let Ok(info) = fs.stat(local, follow_symlinks: true) {
          continue unless info.kind == "dir"
          guard let resolved = local.resolve() else { continue }
          let destination = f"{resolved}"
          continue unless destination.starts_with(boundary + "/")
          continue when destination in current.ancestors
          pending += [{directory: local, next: current.next, ancestors: [@current.ancestors, destination]}]
        }
      }
    } else if segment == "." {
      pending += [{directory: current.directory, next: current.next + 1, ancestors: current.ancestors}]
    } else {
      for child in checkout_tree.matching(root, scan_root, segment)? {
        let local = current.directory / child.name()
        if let Ok(info) = fs.stat(local, follow_symlinks: true) {
          continue unless info.kind == "dir"
          guard let resolved = local.resolve() else { continue }
          let destination = f"{resolved}"
          continue unless destination.starts_with(boundary + "/")
          continue when destination in current.ancestors
          pending += [{directory: local, next: current.next + 1, ancestors: [@current.ancestors, destination]}]
        }
      }
    }
  }

  Ok(found)
}

proc workspaces(root: Path, repository: Str, values: List[Str]) -> Result[Workspaces] {
  var packages: Map[Str, Package] = {}
  var problems = []
  let resolved_root = root.resolve()?
  for pattern in values {
    continue when pattern.starts_with("!")
    for directory in workspace_directories(root, pattern)? {
      let file = directory / "package.json"
      continue unless (file.is_file() ?? false) or (file.is_symlink() ?? false)
      let relative = f"{file.relative_to(root)}"
      let parent = f"{file.dirname().relative_to(root)}"
      continue when excluded(values, parent)
      if file.is_symlink() ?? false {
        problems += [violation(repository, relative, "workspace package manifest is a symlink")]
        continue
      }

      continue unless file.is_file() ?? false
      guard let resolved = file.resolve() else {
        problems += [violation(repository, relative, "cannot resolve workspace package manifest")]
        continue
      }
      continue unless f"{resolved}".starts_with(f"{resolved_root}/")
      guard let data = document(file) else {
        problems += [violation(repository, relative, "workspace package manifest is invalid JSON")]
        continue
      }
      if intent.field(data, "private") != true { packages = packages.set(relative, {path: file, relative, data}) }
    }
  }

  let ordered = packages.values() |> sort-by(package_key) |> collect()
  Ok({packages: ordered, problems})
}

proc present_names(root: Path, policy: intent.Object) -> Result[List[Str]] {
  let names = intent.field(policy, "lockfiles").require(List[Str])?
  Ok([name for name in names if (fp"{root}/{name}".is_file() ?? false) or (fp"{root}/{name}".is_symlink() ?? false)])
}

## Check npm package metadata and the selected lockfile.
export proc check(
  root: Path,
  repository: Str,
  policy: intent.Object,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = root / "package.json"
  if file.is_symlink() ?? false {
    return Ok([violation(repository, "package.json", "package manifest is a symlink and cannot be repaired safely")])
  }

  guard let package = document(file) else {
    return Ok([violation(repository, "package.json", "npm tag requires readable package metadata")])
  }
  guard let values = patterns(package) else {
    return Ok(
      [violation(repository, "package.json", "workspaces must be an array of repository-relative package globs")],
    )
  }
  let workspace = workspaces(root, repository, values)?
  return Ok(workspace.problems) unless workspace.problems.is_empty()
  let private = intent.field(package, "private") == true
  return Ok([]) when private and workspace.packages.is_empty()
  var public = workspace.packages
  if ! private { public = [{path: file, relative: "package.json", data: package}, @public] }
  var findings = []
  for item in public {
    let version = intent.field(item.data, "version").require(Str) ?? ""
    if version == "" {
      findings += [violation(repository, item.relative, "declare one authoritative version for the public package")]
    }
  }

  return Ok(findings) unless findings.is_empty()
  let version = intent.field(package, "version").require(Str) ?? ""
  let present = present_names(root, policy)?
  if present.len() > 1 {
    let sorted = intent.sorted(present)
    return Ok(
      [violation(repository, "package.json", "multiple package manager lockfiles are present: " + sorted.join(", "))],
    )
  }

  return Ok([violation(repository, null, "commit one lockfile for the package manager used to publish")]) when present.is_empty()
  let name = present[0]
  let manager = if name in ["package-lock.json", "npm-shrinkwrap.json"] {
    "npm"
  } else if name == "pnpm-lock.yaml" {
    "pnpm"
  } else if name == "yarn.lock" {
    "yarn"
  } else {
    "bun"
  }
  if let Ok(selected) = intent.field(package, "packageManager").require(Str) {
    if selected.split("@")[0] != manager {
      findings += [
        violation(repository, "package.json", f"packageManager selects {selected}, but {name} belongs to {manager}"),
      ]
    }
  }

  if name in ["package-lock.json", "npm-shrinkwrap.json"] {
    let lock_file = root / name
    if lock_file.is_symlink() ?? false {
      findings += [violation(repository, name, "lockfile is a symlink and cannot be repaired safely")]
      return Ok(findings)
    }

    let data = document(lock_file) ?? {}
    let packages = intent.field(data, "packages").require(intent.Object) ?? {}
    let root_package = intent.field(packages, "").require(intent.Object)
    let top_version = intent.field(data, "version")
    let root_version = if let Ok(row) = root_package { intent.field(row, "version") } else { null }
    let lock_version = lock_format(data)
    if ! workspace.packages.is_empty() and lock_version is Ok(1) {
      findings += [
        violation(repository, name, "npm lockfile v1 cannot verify workspace package versions; regenerate it with npm"),
      ]
    }

    if lock_version is Err(_) {
      findings += [violation(repository, name, "lockfile package metadata is unreadable or incomplete")]
    } else if lock_version is Ok(1) {
      if ! private and (top_version != version or (root_package is Ok(_) and root_version != version)) {
        findings += [violation(repository, name, f"lockfile versions must match package.json ({version})", true)]
      }
    } else if root_package is Err(_) {
      findings += [violation(repository, name, "lockfile root package metadata is missing; regenerate it with npm")]
    } else if ! private and root_version.require(Str) is Err(_) {
      findings += [violation(repository, name, "lockfile root version is missing; regenerate it with npm")]
    } else if ! private and (top_version != version or root_version != version) {
      findings += [violation(repository, name, f"lockfile versions must match package.json ({version})", true)]
    }

    if lock_version is Ok(_) and ! (lock_version is Ok(1)) {
      for item in workspace.packages {
        let relative = f"{item.path.dirname().relative_to(root)}"
        let locked = intent.field(packages, relative).require(intent.Object)
        if let Ok(row) = locked {
          if intent.field(row, "version") != intent.field(item.data, "version") {
            findings += [violation(repository, name, f"lockfile version for {relative} must match its package.json")]
          }
        } else {
          findings += [violation(repository, name, f"lockfile has no entry for public workspace package {relative}")]
        }
      }
    }
  } else if name == "bun.lockb" {
    findings += [violation(repository, name, "binary lockfile version metadata cannot be checked without the Bun CLI")]
  }

  Ok(findings)
}

type Span = {start: Int, end: Int}

pure string_end(chars: List[Str], start: Int) -> Int? {
  var escaped = false
  var index = start + 1
  while index < chars.len() {
    let ch = chars[index]
    if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { return index }
    index += 1
  }

  null
}

pure whitespace(ch: Str) -> Bool { rx"(?u)^\s$".matches(ch) }

pure value_span(source: Str, wanted: Str) -> Span? {
  let chars = [ch for ch in source]
  var depth = 0
  var index = 0
  while index < chars.len() {
    let ch = chars[index]
    if ch == "\"" {
      guard let end = string_end(chars, index) else { return null }
      if depth == 1 {
        let encoded = chars[index..end + 1].join("")
        let key = if let Ok(value) = codec.decode("json", encoded) { value.require(Str) ?? "" } else { "" }
        var cursor = end + 1
        while cursor < chars.len() and whitespace(chars[cursor]) { cursor += 1 }
        if key == wanted and cursor < chars.len() and chars[cursor] == ":" {
          cursor += 1
          while cursor < chars.len() and whitespace(chars[cursor]) { cursor += 1 }
          if cursor < chars.len() and chars[cursor] == "\"" {
            guard let finish = string_end(chars, cursor) else { return null }
            return {start: cursor, end: finish + 1}
          }
        }
      }

      index = end + 1
      continue
    }

    if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1 }
    index += 1
  }

  null
}

pure object_end(chars: List[Str], start: Int) -> Int? {
  var depth = 0
  var index = start
  while index < chars.len() {
    let ch = chars[index]
    if ch == "\"" {
      guard let end = string_end(chars, index) else { return null }
      index = end + 1
      continue
    }

    if ch == "{" {
      depth += 1
    } else if ch == "}" {
      depth -= 1
      return index when depth == 0
    }

    index += 1
  }

  null
}

pure replace_span(source: Str, span: Span, replacement: Str) -> Str {
  let chars = [ch for ch in source]
  chars[..span.start].join("") + replacement + chars[span.end..].join("")
}

## Return a lockfile edit without changing the checkout.
export proc plan(root: Path, policy: intent.Object) [fs, error] -> Result[Map[Str, Str], Error] {
  let package_path = root / "package.json"
  return Ok({}) when package_path.is_symlink() ?? false
  guard let package = document(package_path) else { return Ok({}) }
  let present = present_names(root, policy)?
  return Ok({}) unless present.len() == 1 and present[0] in ["package-lock.json", "npm-shrinkwrap.json"]
  let name = present[0]
  let file = root / name
  return Ok({}) when file.is_symlink() ?? false
  guard let lock = document(file) else { return Ok({}) }
  guard let version = intent.field(package, "version").require(Str) else { return Ok({}) }
  return Ok({}) when intent.field(lock, "version").require(Str) is Err(_)
  let legacy = lock_format(lock) is Ok(1)
  if ! legacy {
    guard let packages = intent.field(lock, "packages").require(intent.Object) else { return Ok({}) }
    return Ok({}) when intent.field(packages, "").require(intent.Object) is Err(_)
  }

  let source = file.read_text()?
  guard let top = value_span(source, "version") else { return Ok({}) }
  let value = jsonout.string(version)
  var updated = replace_span(source, top, value)
  let pattern = rx""""packages"\s*:\s*\{\s*""\s*:\s*\{"""
  let matches = pattern.find(updated)
  if ! matches.is_empty() {
    let prefix = updated.split(matches[0].text)[0] + matches[0].text
    let start = prefix.count_chars() - 1
    let chars = [ch for ch in updated]
    guard let end = object_end(chars, start) else { return Ok({}) }
    let object_text = chars[start..end + 1].join("")
    guard let entry = value_span(object_text, "version") else { return Ok({}) }
    let replacement = replace_span(object_text, entry, value)
    updated = chars[..start].join("") + replacement + chars[end + 1..].join("")
  } else if ! legacy {
    return Ok({})
  }

  if updated == source { Ok({}) } else { Ok({[name]: updated}) }
}
