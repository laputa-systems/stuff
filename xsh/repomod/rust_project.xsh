##! Check Cargo project metadata, lockfiles and Rust tool configuration.

use finding
use fleet.intent
use language_sources

const id = "rust-project"
const lock_ignore = "rust-project:lockfile:"

pure row(repository: Str, file: Str?, message: Str) -> finding.Finding {
  finding.finding(repository, id, file, message)
}

pure inherited(value: Any) -> Bool {
  guard let data = value.require(intent.Object) else { return false }
  data.keys().len() == 1 and intent.field(data, "workspace") is true
}

proc weak_resolve(path: Path) -> Path? {
  let text = f"{path}"
  guard let cwd = fs.cwd() else { return null }
  let absolute = if text.starts_with("/") { text } else { f"{cwd / path}" }
  var current = p"/"
  var parts = absolute.split("/")
  var links = 0
  while ! parts.is_empty() {
    let part = parts[0]
    parts = parts[1..]
    continue when part in ["", "."]
    if part == ".." {
      current = current.parent()
      continue
    }

    let next = current / part
    if next.is_symlink() ?? false {
      links += 1
      return null when links > 40
      guard let target = next.readlink() else { return null }
      let link_text = f"{target}"
      if link_text.starts_with("/") { current = p"/" }
      parts = link_text.split("/") + parts
    } else {
      current = next
    }
  }

  current.normalize()
}

proc binary(path: Path, document: intent.Object) -> Result[Bool] {
  let root = path.parent()
  return Ok(true) when (root / "src" / "main.rs").is_file() ?? false
  let bin = root / "src" / "bin"
  if ! (bin.is_symlink() ?? false) and (bin.is_dir() ?? false) {
    for child in fs.children(bin)? {
      let entry = child.path
      if (entry.is_file() ?? false) and ! (entry.is_symlink() ?? false) and entry.ext() == "rs" { return Ok(true) }
    }
  }

  let targets = intent.field(document, "bin").require(List[Any]) ?? []
  for target in targets {
    guard let entry = target.require(intent.Object) else { continue }
    guard let name = intent.field(entry, "path").require(Str) else { continue }
    let candidate = if name.starts_with("/") { fp"{name}" } else { root / name }
    let resolved = weak_resolve(candidate)
    let src = weak_resolve(root / "src")
    if resolved != null and src != null {
      let base = f"{src}"
      let target_path = f"{resolved}"
      if target_path == base or target_path.starts_with(if base == "/" { "/" } else { base + "/" }) { return Ok(true) }
    }
  }

  Ok(false)
}

proc toml_problem(file: Path) -> Str? {
  guard let text = file.read_text() else { |problem| return problem.message }
  if let Err(problem) = toml.decode(text) { return problem.message }
  null
}

proc tool_configs(root: Path, repository: Str) -> List[finding.Finding] {
  collect {
    for name in ["rustfmt.toml", ".rustfmt.toml", "clippy.toml", ".clippy.toml"] {
      let file = root / name
      let linked = file.is_symlink() ?? false
      continue unless linked or (file.exists() ?? false)
      if linked {
        yield row(repository, name, "Rust tool configuration is a symlink")
        continue
      }

      if let problem = toml_problem(file) {
        yield row(repository, name, f"Rust tool configuration is invalid TOML: {problem}")
      }
    }
  }
}

## Check manifest inheritance and workspace lockfiles for Rust projects.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let result = language_sources.rust_manifests(root)?
  var findings = [row(repository, problem.file, problem.message) for problem in result.problems]
  if result.manifests.is_empty() {
    if "rust" in tags { findings += [row(repository, null, "rust language tag has no Cargo.toml")] }
    return Ok(findings)
  }

  var lock_roots: Set[Str] = set.empty()
  for manifest in result.manifests {
    guard let package = intent.field(manifest.document, "package").require(intent.Object) else { continue }
    let workspace = intent.object_at(manifest.workspace, "workspace") ?? {}
    let workspace_package = intent.object_at(workspace, "package") ?? {}
    let workspace_lints = intent.field(workspace, "lints")
    let relative = f"{manifest.path.relative_to(root)}"
    let edition = intent.field(package, "edition")
    if inherited(edition) {
      let value = intent.field(workspace_package, "edition")
      if ! (value is Str) and ! (value is Int) and ! (value is Bool) {
        findings += [row(repository, relative, "edition.workspace = true has no workspace edition")]
      }
    } else if edition == null {
      findings += [row(repository, relative, "declare package.edition or inherit workspace.package.edition")]
    }

    for field in ["rust-version", "license", "repository", "readme", "version", "publish"] {
      if inherited(intent.field(package, field)) and ! (field in workspace_package) {
        findings += [row(repository, relative, f"{field}.workspace = true has no workspace.package.{field}")]
      }
    }

    let lints = intent.field(manifest.document, "lints").require(intent.Object) ?? {}
    if intent.field(lints, "workspace") is true and ! (workspace_lints is intent.Object) {
      findings += [row(repository, relative, "lints.workspace = true has no workspace.lints")]
    }

    if binary(manifest.path, manifest.document) { lock_roots = lock_roots.add(f"{manifest.workspace_root}") }
  }

  let roots = lock_roots.add(f"{root}").to_list() |> sort |> collect()
  for base in roots {
    let directory = fp"{base}"
    let file = directory / "Cargo.lock"
    let name = f"{file.relative_to(root)}"
    let relative = f"{directory.relative_to(root)}"
    if file.is_symlink() ?? false {
      findings += [row(repository, name, "Cargo.lock is a symlink and is not followed")]
    } else if file.is_file() ?? false {
      if let problem = toml_problem(file) {
        findings += [row(repository, name, f"Cargo.lock is invalid TOML: {problem}")]
      }
    } else if base in lock_roots and ! (f"{lock_ignore}{relative}" in ignored) {
      findings += [row(repository, name, "commit Cargo.lock for the Rust executable")]
    }
  }

  Ok(findings + tool_configs(root, repository))
}
