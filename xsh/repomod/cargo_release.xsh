##! Check Cargo registry metadata and plan missing repository fields.

use casefold
use checkout_tree
use finding
use fleet.intent
use which

type Object = Map[Str, Any]

const id = "cargo-release"

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure inherited(value: Any) -> Bool {
  guard let table = value.require(Object) else { return false }
  table.len() == 1 and field(table, "workspace") is true
}

pure ordered(file: Path) -> Str { casefold.fold(f"{file}") }

proc manifest(file: Path) -> Object? {
  return null when (file.kind()? ?? "symlink") == "symlink"
  guard let text = file.read_text() else { return null }
  guard let parsed = toml.decode(text) else { return null }
  if let Ok(data) = parsed.require(Object) { data } else { null }
}

proc inside(root: Path, file: Path) -> Bool {
  guard let base = root.resolve() else { return false }
  guard let resolved = file.resolve() else { return false }
  f"{resolved}" == f"{base}" or f"{resolved}".starts_with(if f"{base}" == "/" { "/" } else { f"{base}/" })
}

proc safe_file(root: Path, directory: Path, relative: Str) -> Path? {
  return null when relative.starts_with("/")
  let file = directory / relative
  let rel = f"{file.relative_to(root)}"
  return null when rel.starts_with("/")
  var current = root
  for part in rel.split("/") {
    current = current / part
    return null when (current.kind()? ?? "symlink") == "symlink"
  }

  if inside(root, file) { file } else { null }
}

proc cargo_paths(root: Path) -> Result[List[Path]] {
  let file = root / "Cargo.toml"
  return Ok([]) when file.kind()? == "symlink"
  guard let data = manifest(file) else { return Ok([]) }
  var files = []
  if field(data, "package") is Object { files += [file] }
  let workspace = object(field(data, "workspace"))
  guard let members = field(workspace, "members").require(List[Any]) else { return Ok(files) }
  for item in members {
    guard let pattern = item.require(Str) else { continue }
    continue when pattern.starts_with("/") or ".." in pattern.split("/")
    let adjusted = [if part == "**" { "*" } else { part } for part in pattern.split("/")].join("/")
    let candidates = checkout_tree.matching(root, root, f"{adjusted}/Cargo.toml")?
    for candidate in candidates {
      continue when candidate.kind()? == "symlink"
      continue unless candidate.kind()? == "file" and inside(root, candidate)
      guard let package = manifest(candidate) else { continue }
      if field(package, "package") is Object and candidate not in files { files += [candidate] }
    }
  }

  Ok(files |> sort-by(ordered) |> collect())
}

pure publishable(package: Object, workspace: Object) -> Bool {
  var value = field(package, "publish")
  if inherited(value) { value = field(workspace, "publish") }
  return false when value is false
  if let Ok(entries) = value.require(List[Any]) { return ! entries.is_empty() }
  true
}

pure origin_matches(repository: Str, value: Str) -> Bool {
  let remote = value.trim()
  var prefix = ""
  var path = ""
  if remote.starts_with("git@github.com:") {
    prefix = "git@github.com:"
    path = remote[prefix.count_chars()..]
  } else if remote.starts_with("ssh://") or remote.starts_with("https://") {
    let start = if remote.starts_with("ssh://") { 6 } else { 8 }
    let rest = remote[start..]
    guard let slash = rest.find("/") else { return false }
    prefix = remote[..start + slash]
    path = rest[slash..]
  } else {
    return false
  }

  var folded = casefold.fold(path)
  if folded.ends_with(".git") and ! path.ends_with(".git") and path.count_chars() >= 4 {
    folded = casefold.fold(path[..path.count_chars() - 4]) + path[path.count_chars() - 4..]
  }

  which.origin_matches(casefold.fold(repository), prefix + folded)
}

pure violation(repository: Str, file: Str?, message: Str, fixable = false) -> finding.Finding {
  finding.finding(repository, id, file, message, "violation", fixable)
}

proc bump_findings(root: Path, repository: Str, policy: Object) -> Result[List[finding.Finding], Error] {
  let scripts = field(policy, "bump_scripts").require(List[Str])?
  let candidates = collect {
    for item in scripts {
      let file = safe_file(root, root, item)
      yield item when file != null and file.kind()? == "file"
    }
  }
  if candidates.is_empty() {
    let command = field(policy, "bump_command").require(Str)?
    return Ok([violation(repository, null, "provide a version-controlled Cargo registry bump procedure: " + command)])
  }

  if candidates.len() > 1 {
    return Ok(
      [
        violation(
          repository,
          null,
          "multiple Cargo release bump scripts make the version procedure ambiguous: " + candidates.join(", "),
        ),
      ],
    )
  }

  let relative = candidates[0]
  let source = (root / relative).read_text()?
  let lines = source.replace("\r\n", with: "\n").replace("\r", with: "\n").split("\n")
  let filtered = casefold.fold([line for line in lines if ! line.trim().starts_with("#")].join("\n"))
  let missing = [
    word
    for word in field(policy, "bump_requirements").require(List[Str])?
    if ! (casefold.fold(word) in filtered)
  ]
  if missing.is_empty() {
    Ok([])
  } else {
    Ok([violation(repository, relative, "release bump procedure is missing " + missing.join(", "))])
  }
}

## Inspect publishable Cargo packages and their release bump procedure.
export proc check(
  root: Path,
  repository: Str,
  policy: intent.Object,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let workspace_root = manifest(root / "Cargo.toml") ?? {}
  let workspace = object(field(object(field(workspace_root, "workspace")), "package"))
  let required = field(policy, "required_fields").require(List[Str])?
  let versions = field(policy, "version_fields").require(List[Str])?
  var found = false
  let rows = collect {
    for file in cargo_paths(root)? {
      let relative = f"{file.relative_to(root)}"
      let package = object(field(manifest(file) ?? {}, "package"))
      continue unless publishable(package, workspace)
      found = true
      if "name" in required and ! (field(package, "name") is Str) {
        yield violation(repository, relative, "declare the published package name")
      }

      let version = field(package, "version")
      let version_inherited = inherited(version)
      let version_source = if version_inherited { "workspace.package.version" } else { "package.version" }
      if version_source not in versions {
        yield violation(repository, relative, f"{version_source} is not an approved version source")
      } else if version_inherited and "version" not in workspace {
        yield violation(repository, relative, "version.workspace = true has no workspace version")
      } else if ! version_inherited and "version" in required and (version.require(Str) ?? "") == "" {
        yield violation(repository, relative, "set a package version or explicit workspace inheritance")
      }

      let license = field(package, "license")
      let license_inherited = inherited(license)
      if license_inherited and "license" in required and "license" not in workspace and "license-file" not in workspace {
        yield violation(repository, relative, "license.workspace = true has no workspace license")
      } else if ! license_inherited and "license" in required and (license.require(Str) ?? "") == "" and (field(
        package,
        "license-file",
      ).require(Str) ?? "") == "" {
        yield violation(repository, relative, "declare the crate license explicitly")
      }

      let repo_value = field(package, "repository")
      let repo_inherited = inherited(repo_value)
      if repo_inherited and "repository" in required and "repository" not in workspace {
        yield violation(repository, relative, "repository.workspace = true has no workspace repository")
      } else if "repository" in required {
        let value = (if repo_inherited { field(workspace, "repository") } else { repo_value }).require(Str) ?? ""
        if value == "" {
          yield violation(repository, relative, "repository metadata is missing", ! repo_inherited)
        } else if ! origin_matches(repository, value) {
          yield violation(
            repository,
            relative,
            f"repository metadata points outside {repository}; review the published package origin",
          )
        }
      }

      if "readme" in required {
        let value = field(package, "readme")
        var readme = null
        if inherited(value) {
          if let Ok(name) = field(workspace, "readme").require(Str) { readme = safe_file(root, root, name) }
        } else if let Ok(name) = value.require(Str) {
          readme = safe_file(root, file.parent(), name)
        } else {
          readme = safe_file(root, file.parent(), "README.md")
        }

        if readme == null or readme.kind()? != "file" {
          yield violation(repository, relative, "declare an existing package README or add the Cargo default README.md")
        }
      }
    }

    yield @bump_findings(root, repository, policy)? when found
  }
  Ok(rows)
}

pure set_repository(source: Str, repository: Str) -> Str {
  let normalized = source.replace("\r\n", with: "\n").replace("\r", with: "\n")
  let parts = normalized.split("\n")
  let lines = collect {
    for index, part in parts {
      if index + 1 < parts.len() { yield part + "\n" } else if part != "" { yield part }
    }
  }
  let sections = [index for index in range(lines.len()) if lines[index].trim() == "[package]"]
  let assignment = f"repository = \"https://github.com/{repository}\"\n"
  if sections.is_empty() { return rx"(?u)\s+$".replace(normalized, with: "") + "\n\n[package]\n" + assignment }
  let section = sections[0]
  var end = lines.len()
  for index in range(section + 1, lines.len()) {
    if lines[index].trim().starts_with("[") {
      end = index
      break
    }
  }

  for line in lines[section + 1..end] { return normalized when line.trim().starts_with("repository ") }
  [@lines[..end], assignment, @lines[end..]].join("")
}

## Plan repository metadata additions without writing the checkout.
export proc plan(root: Path, repository: Str) [fs, error] -> Result[Map[Str, Str], Error] {
  let root_doc = manifest(root / "Cargo.toml") ?? {}
  let workspace = object(field(object(field(root_doc, "workspace")), "package"))
  var changes: Map[Str, Str] = {}
  for file in cargo_paths(root)? {
    let package = object(field(manifest(file) ?? {}, "package"))
    continue unless publishable(package, workspace)
    continue when "repository" in package
    let source = file.read_text()?
    let updated = set_repository(source, repository)
    if updated != source { changes = changes.set(f"{file.relative_to(root)}", updated) }
  }

  Ok(changes)
}
