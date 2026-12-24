##! Offline dependency-policy findings across managed ecosystems.
use audit_cargo as cargo
use audit_manifests as manifests
use casefold
use dependency_roles as roles
use finding
use fleet.intent

const ignored_dirs = [
  ".git",
  ".work",
  ".venv",
  "__pycache__",
  "build",
  "dist",
  "fixtures",
  "node_modules",
  "target",
  "vendor",
]

pure normalize(name: Str) -> Str { casefold.fold(name.replace("_", with: "-")) }

pure source_ignored(name: Str, ignored: List[Str]) -> Bool {
  "registry-sources:git:" + name in ignored or "registry-sources:path:" + name in ignored
}

pure banned_ignored(ignored: List[Str], mode: Str) -> Set[Str] {
  let pattern = if mode == "direct" {
    rx"^audit-banned:direct:([A-Za-z0-9_.+-]+)$"
  } else {
    rx"^audit-banned:transitive:([A-Za-z0-9_.+-]+)$"
  }
  var names: Set[Str] = set.empty()
  for entry in ignored {
    let capture = pattern.captures(entry)
    if ! capture.is_empty() { names = names.add(normalize(capture[1])) }
  }

  names
}

pure banned_message(repository: Str, name: Str, version: Str?, policy: List[roles.Role]) -> Str? {
  let normalized = normalize(name)
  let ban = roles.find_ban(policy, "cargo", name)
  let bloated = normalized == "dotenv" or normalized.starts_with("dotenv-") or normalized == "url" or normalized.starts_with(
    "url-",
  )
  if let matched = ban {
    return null when repository in matched.role.exceptions
    let detail = if let ver = version { name + " " + ver } else { name }
    return f"remove {detail}; use {matched.replacement} instead"
  }

  return null unless bloated
  if let ver = version { f"remove bloated transitive {name} {ver}" } else { f"remove bloated dependency {name}" }
}

pure problem(repository: Str, rule: Str, file: Str, message: Str, warning = false) -> finding.Finding {
  let base = finding.finding(repository, rule, file, message)
  if warning { {...base, severity: "warning"} } else { base }
}

proc has_ecosystem(root: Path, tags: List[Str], manifest: Str, names: List[Str]) [fs] -> Bool {
  for item in names { return true when item in tags }
  (root / manifest).is_file() ?? false
}

# Match os.walk's requirements.txt traversal, skipping symlinked and ignored directories.
proc python_requirements(directory: Path, root: Path) [fs, error] -> Result[List[Str], Error] {
  let entries = (directory.glob("*") ?? []) + (directory.glob(".*") ?? [])
  let result: List[Str] = collect {
    for item in entries {
      continue when item.name() in [".", ".."] or (item.is_symlink() ?? false)
      if item.is_dir() ?? false {
        continue when item.name() in ignored_dirs
        yield @python_requirements(item, root)?
      } else if item.name() == "requirements.txt" {
        let relative = item.strip_prefix(root) ?? { |_| continue }
        yield f"{relative}"
      }
    }
  }
  Ok(result |> sort |> collect())
}

proc python_findings(
  root: Path,
  repository: Str,
  ignored: List[Str],
) [fs, error] -> Result[List[finding.Finding], Error] {
  var result: List[finding.Finding] = []
  let lock = root / "uv.lock"
  if ! (lock.is_file() ?? false) or (lock.is_symlink() ?? false) {
    result += [problem(repository, "audit-lock", "uv.lock", "uv.lock is required")]
  }

  let found = python_requirements(root, root)?
  for relative in found { result += [problem(repository, "audit-banned", relative, "remove requirements.txt")] }
  let top = root.glob("requirements*.txt") ?? [] |> sort |> collect()
  for candidate in top {
    continue when (candidate.is_symlink() ?? false) or ! (candidate.is_file() ?? false)
    let relative = f"{candidate.strip_prefix(root)?}"
    if relative not in found { result += [problem(repository, "audit-banned", relative, "remove requirements file")] }
  }

  let data = manifests.python_direct(root)?
  var seen: Set[Str] = set.empty()
  for spec in data.specs {
    continue unless manifests.pep508_is_filesystem(spec) and spec not in seen
    seen = seen.add(spec)
    let name = manifests.pep508_name(spec) ?? spec.trim()
    continue when source_ignored(name, ignored)
    let parts = spec.split("@")
    let mechanism = if parts.len() > 1 {
      rx"""^["']+|["']+$""".replace(parts[1..].join("@").trim().split(";")[0].trim(), with: "")
    } else {
      ""
    }
    let message = f"dependency '{name}' uses {mechanism}; depend on the registry version instead"
    result += [
      problem(repository, "audit-registry", "pyproject.toml", message, warning: manifests.pep508_is_git_url(spec)),
    ]
  }

  if let document = data.document {
    let tool = (document.get("tool") ?? null).require(intent.Object) ?? {}
    let uv = (tool.get("uv") ?? null).require(intent.Object) ?? {}
    let sources = (uv.get("sources") ?? null).require(intent.Object) ?? {}
    let names = sources.keys() |> sort |> collect()
    for name in names {
      let raw = sources.get(name) ?? null
      guard let value = raw.require(intent.Object) else { continue }
      continue unless "path" in value or "git" in value
      continue when source_ignored(name, ignored)
      let kind = if "path" in value { "filesystem" } else { "git" }
      let target = if "path" in value { value.get("path") ?? null } else { value.get("git") ?? null }
      let detail = if let Ok(text) = target.require(Str) { f" \"{text}\"" } else { "" }
      let message = f"dependency '{name}' uses {kind} source{detail}; depend on the registry version instead"
      result += [problem(repository, "audit-registry", "pyproject.toml", message, warning: kind == "git")]
    }
  }

  Ok(result)
}

pure rust_order(item: cargo.RustDependency) -> Str { casefold.fold(item.name) }

proc rust_findings(
  root: Path,
  repository: Str,
  ignored: List[Str],
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  var result: List[finding.Finding] = []
  let gathered = cargo.direct(root)?
  let direct = gathered.dependencies
  let sorted = direct |> sort-by(rust_order) |> collect()
  for dependency in sorted {
    continue when source_ignored(dependency.name, ignored)
    if dependency.has_path and ! dependency.has_version {
      continue when cargo.relative_crate(root, dependency.manifest, dependency.path_value)
      let detail = if let target = dependency.path_value { f" \"{target}\"" } else { "" }
      let message = f"dependency '{dependency.name}' uses path{detail}; depend on the registry version instead"
      result += [problem(repository, "audit-registry", dependency.manifest, message)]
    } else if dependency.has_git {
      let detail = if let target = dependency.git_value { f" \"{target}\"" } else { "" }
      let message = f"dependency '{dependency.name}' uses git{detail}; depend on the registry version instead"
      result += [problem(repository, "audit-registry", dependency.manifest, message, warning: true)]
    }
  }

  let locked = manifests.first_versions(manifests.read_locked(root / "Cargo.lock", "cargo")?)
  let local = cargo.local_package_names(root)?
  let direct_ignored = banned_ignored(ignored, "direct")
  let transitive_ignored = banned_ignored(ignored, "transitive")
  var seen: Set[Str] = set.empty()
  return Ok(result) when direct.is_empty() and locked.is_empty()
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = roles.load_roles(catalog.parent() / "dependency-roles.toml")?
  for dependency in direct {
    continue when dependency.has_path and ! dependency.has_version
    if dependency.has_path and cargo.relative_crate(root, dependency.manifest, dependency.path_value) { continue }
    let normalized = normalize(dependency.name)
    if normalized in direct_ignored {
      seen = seen.add(normalized)
      continue
    }

    if normalized not in seen {
      if let message = banned_message(repository, dependency.name, null, policy) {
        seen = seen.add(normalized)
        result += [problem(repository, "audit-banned", dependency.manifest, message)]
      }
    }
  }

  let names = locked.keys() |> sort |> collect()
  for name in names {
    continue when name in local or name in transitive_ignored or name in seen
    let version = locked.get(name) ?? ""
    if let message = banned_message(repository, name, version, policy) {
      seen = seen.add(name)
      result += [problem(repository, "audit-banned", "Cargo.lock", message)]
    }
  }

  Ok(result)
}

proc js_findings(root: Path, repository: Str, ignored: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  var result: List[finding.Finding] = []
  let projects = manifests.js_project_roots(root)?
  for project in projects {
    let dependencies = manifests.js_direct(project)?
    let relative = f"{(project / "package.json").strip_prefix(root)?}"
    let names = dependencies.keys() |> sort |> collect()
    for name in names {
      let value = dependencies.get(name) ?? ""
      continue unless manifests.js_spec_is_filesystem(value)
      continue when source_ignored(name, ignored)
      continue when manifests.is_relative_js_dependency(root, project, value)
      let spec = value.trim()
      let message = f"dependency '{name}' uses \"{spec}\"; depend on the registry version instead"
      result += [problem(repository, "audit-registry", relative, message, warning: manifests.js_spec_is_git(spec))]
    }

    let file = project / "package.json"
    if let Ok(text) = file.read_text() {
      if let Ok(value) = codec.decode("json", text) {
        if let Ok(document) = value.require(intent.Object) {
          if let Ok(manager) = (document.get("packageManager") ?? null).require(Str) {
            if casefold.fold(manager.split("@")[0].trim()) == "yarn" {
              result += [
                problem(
                  repository,
                  "audit-banned",
                  relative,
                  f"remove yarn packageManager {manager}; pnpm is the package manager",
                ),
              ]
            }
          }
        }
      }
    }

    let lock = project / "pnpm-lock.yaml"
    if ! (lock.is_file() ?? false) {
      result += [problem(repository, "audit-lock", f"{lock.strip_prefix(root)?}", "pnpm-lock.yaml is required")]
    }
  }

  var seen: Set[Str] = set.empty()
  for directory in [root, @projects] {
    for artifact in ["yarn.lock", ".yarnrc", ".yarnrc.yml", ".yarnrc.yaml"] {
      let candidate = directory / artifact
      continue when (candidate.is_symlink() ?? false) or ! (candidate.is_file() ?? false)
      let relative = f"{candidate.strip_prefix(root)?}"
      continue when relative in seen
      seen = seen.add(relative)
      result += [problem(repository, "audit-banned", relative, f"remove {artifact}; pnpm is the only package manager")]
    }

    let yarn = directory / ".yarn"
    if (yarn.is_dir() ?? false) and ! (yarn.is_symlink() ?? false) {
      let relative = f"{yarn.strip_prefix(root)?}"
      if relative not in seen {
        seen = seen.add(relative)
        result += [problem(repository, "audit-banned", relative, "remove .yarn/; pnpm is the only package manager")]
      }
    }
  }

  Ok(result)
}

## Check a single offline audit rule; collection problems are supplied separately.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  rule_id: Str,
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when rule_id == "audit-banned" and "fork" in tags
  let result: List[finding.Finding] = collect {
    if has_ecosystem(root, tags, "pyproject.toml", ["python"]) { yield @python_findings(root, repository, ignored)? }
    if has_ecosystem(root, tags, "Cargo.toml", ["rust"]) { yield @rust_findings(root, repository, ignored)? }
    if has_ecosystem(root, tags, "package.json", ["typescript", "javascript"]) {
      yield @js_findings(root, repository, ignored)?
    }

    if has_ecosystem(root, tags, "go.mod", ["go"]) {
      for line in manifests.go_replace_filesystem(root)? {
        yield problem(repository, "audit-registry", "go.mod", f"remove filesystem replace {line}")
      }
    }
  }
  Ok([row for row in result if row.rule == rule_id])
}
