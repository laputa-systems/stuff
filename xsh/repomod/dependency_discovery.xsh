##! Classify dependency inputs from a committed Git tree.

use git_tree

## A recognized dependency input and its ecosystem and adapter label.
export type DiscoveredInput = {path: Str, ecosystem: Str, label: Str}

## Recognized files, symbolic links, and vendored roots requiring coverage.
export type Discovery = {
  inputs: List[DiscoveredInput],
  symlinks: List[DiscoveredInput],
  vendored_roots: List[Str],
  vendored_unknown: List[Str],
}

type Rule = {ecosystem: Str, label: Str}

pure rule(name: Str) -> Rule? {
  return {ecosystem: "cargo", label: name} when name in ["Cargo.toml", "Cargo.lock"]
  return {ecosystem: "pypi", label: name} when name in ["pyproject.toml", "uv.lock"]
  if name in ["pnpm-lock.yaml", "package-lock.json", "package.json", "yarn.lock", "bun.lock", "bun.lockb"] {
    return {ecosystem: "npm", label: name}
  }

  return {ecosystem: "golang", label: name} when name in ["go.mod", "go.sum", "go.work"]
  if name in ["Package.swift", "Package.resolved"] { return {ecosystem: "swift", label: name} }
  if name in [
    "build.zig.zon",
    "rust-toolchain.toml",
    ".node-version",
    ".python-version",
    ".tool-versions",
    ".nvmrc",
    "CMakeLists.txt",
    "orange.jsonc",
    "wrangler.toml",
    "wrangler.json",
    "wrangler.jsonc",
    "meson.build",
    "conanfile.py",
    "conanfile.txt",
    "vcpkg.json",
    "flake.nix",
    "Makefile",
    "makefile",
    "GNUmakefile",
    "build.gradle",
    "build.gradle.kts",
    "settings.gradle",
    "settings.gradle.kts",
    "pom.xml",
    "Gemfile",
  ] {
    return {ecosystem: "generic", label: name}
  }

  null
}

## Classify a path using the dependency inventory's recognized names.
export pure classify(path: Str) -> DiscoveredInput? {
  let name = path.split("/")[-1]
  if name == ".gitmodules" {
    return null when path != ".gitmodules"
    return {path, ecosystem: "generic", label: ".gitmodules"}
  }

  if let selected = rule(name) { return {path, ecosystem: selected.ecosystem, label: selected.label} }
  if name.starts_with("requirements") and name.ends_with(".txt") {
    return {path, ecosystem: "pypi", label: "requirements*.txt"}
  }

  return {path, ecosystem: "generic", label: "*.pc"} when name.ends_with(".pc")
  if name == "Dockerfile" or name.starts_with("Dockerfile.") or name.ends_with(".Dockerfile") {
    return {path, ecosystem: "docker", label: "Dockerfile"}
  }

  if path.starts_with(".github/workflows/") {
    let workflow = path[18..]
    if ! ("/" in workflow) and (workflow.ends_with(".yml") or workflow.ends_with(".yaml")) {
      return {path, ecosystem: "github", label: ".github/workflows/*.yml"}
    }
  }

  if name.starts_with("wrangler.") and name.ends_with(".jsonc") {
    return {path, ecosystem: "generic", label: "wrangler.*.jsonc"}
  }

  null
}

## Exclude manifests below fixture directories; names are case-sensitive.
export pure without_fixtures(entries: List[git_tree.TreeEntry]) -> List[git_tree.TreeEntry] {
  [entry for entry in entries if [part for part in entry.path.split("/")[..-1] if part in ["fixtures", "testdata"]].is_empty()]
}

pure identity(value: Str) -> Str { value }

pure input_path(value: DiscoveredInput) -> Str { value.path }

## Find all vendor, third_party and third-party path components, including nested roots.
export pure vendored_roots(paths: List[Str]) -> List[Str] {
  var roots: Set[Str] = set.empty()
  for path in paths {
    let parts = path.split("/")[..-1]
    for index, part in parts {
      if part in ["vendor", "third_party", "third-party"] { roots = roots.add(parts[..index + 1].join("/")) }
    }
  }

  roots |> sort-by(identity) |> collect()
}

## Discover recognized inputs and vendored roots without reading checkout content.
export pure discover(entries: List[git_tree.TreeEntry]) -> Discovery {
  var inputs: List[DiscoveredInput] = []
  var symlinks: List[DiscoveredInput] = []
  for entry in entries {
    continue when entry.kind == "gitlink"
    if let found = classify(entry.path) {
      if entry.kind == "symlink" { symlinks += [found] } else { inputs += [found] }
    }
  }

  inputs = inputs |> sort-by(input_path) |> collect()
  symlinks = symlinks |> sort-by(input_path) |> collect()
  let roots = vendored_roots([entry.path for entry in entries if entry.kind != "gitlink"])
  let manifests = [item.path for item in inputs if item.path.split("/")[-1] in ["Cargo.toml", "package.json", "go.mod"]]
  let unknown = [root for root in roots if [name for name in manifests if name.starts_with(root + "/")].is_empty()]
  {inputs, symlinks, vendored_roots: roots, vendored_unknown: unknown}
}
