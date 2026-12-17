##! Discover repository language sources and Cargo workspace manifests.

use casefold
use finding

type Object = Map[Str, Any]

const ignored_parts = [
  ".git",
  ".venv",
  ".work",
  "__pycache__",
  "dist",
  "fixtures",
  "generated",
  "node_modules",
  "target",
  "tests",
  "third_party",
  "vendor",
  "zig-pkg",
]
const unsafe_manifest_parts = [".git", ".work", "node_modules", "vendor", "dist", ".venv", "target"]

## Language tags accepted in the fleet catalog.
export const languages = [
  "c",
  "cpp",
  "go",
  "javascript",
  "python",
  "rust",
  "shell",
  "swift",
  "typescript",
  "xsh",
  "zig",
]

## A parsed Cargo manifest and its nearest workspace.
export type Manifest = {path: Path, document: Object, workspace: Object, workspace_root: Path}

## A Cargo manifest observation that could not be read.
export type Problem = {file: Str, message: Str}

## Parsed Cargo manifests and their observation problems.
export type Manifests = {manifests: List[Manifest], problems: List[Problem]}

pure field(data: Object, key: Str) -> Any { data.get(key) ?? null }

pure path_key(file: Path) -> Str { casefold.fold(f"{file}") }

pure problem_key(item: Problem) -> Str { item.file + "\0" + item.message }

proc ignored(root: Path) -> List[Str] {
  return [] unless (root / ".git").exists() ?? false
  let attempt = try { run.capture --text git -C $root ls-files -z --others --ignored --exclude-standard --directory }
  guard let result = attempt else { return [] }
  return [] unless result.status.ok
  [if item.ends_with("/") { item[..item.count_chars() - 1] } else { item } for item in result.stdout.split("\0") if item != ""]
}

pure ignored_path(relative: Str, paths: List[Str]) -> Bool {
  for item in paths { return true when relative == item or relative.starts_with(f"{item}/") }
  false
}

proc safe(root: Path, file: Path) -> Bool {
  let relative = f"{file.relative_to(root)}"
  return false when relative.starts_with("/") or relative == ".." or relative.starts_with("../")
  var current = root
  for part in relative.split("/") {
    current = current / part
    return false when current.is_symlink() ?? true
  }

  guard let base = root.resolve() else { return false }
  guard let resolved = file.resolve() else { return false }
  f"{resolved}" == f"{base}" or f"{resolved}".starts_with(if f"{base}" == "/" { "/" } else { f"{base}/" })
}

proc scan_manifests(root: Path, directory: Path, name: Str, depth: Int, excluded: List[Str]) -> List[Path] {
  guard let children = fs.children(directory) else { return [] }
  let rows = collect {
    for entry in children {
      let file = entry.path
      let relative = f"{file.relative_to(root)}"
      continue when ignored_path(relative, excluded)
      if file.name() == name and ((file.is_file() ?? false) or (file.is_symlink() ?? false)) {
        yield file
      } else if depth < 4 and file.name() not in ignored_parts and (file.is_dir() ?? false) and ! (file.is_symlink() ?? false) {
        yield @scan_manifests(root, file, name, depth + 1, excluded)
      }
    }
  }
  rows
}

proc manifest_paths(root: Path, name: Str, excluded: List[Str]) -> List[Path] {
  scan_manifests(root, root, name, 0, excluded) |> sort-by(path_key) |> collect()
}

## Find Cargo manifest candidates without following symlinked directories.
export proc cargo_candidates(root: Path) [fs, process, error] -> Result[List[Path], Error] {
  Ok(manifest_paths(root, "Cargo.toml", ignored(root)))
}

pure safe_manifest_parts(relative: Str) -> Bool {
  [part for part in relative.split("/") if part in unsafe_manifest_parts].is_empty()
}

proc read_manifest(root: Path, file: Path) -> Result[Object] {
  fail "Cargo manifest is a symlink and is not followed" when file.is_symlink() ?? false
  fail "unsafe Cargo manifest path" unless (file.is_file() ?? false) and safe_manifest_parts(
    f"{file.relative_to(root)}",
  ) and safe(root, file)
  let text = file.read_text() ?? { fail f"Cargo manifest is unreadable: {.message}" }
  let document = toml.decode(text) ?? { fail f"Cargo manifest is unreadable: {.message}" }
  document.require()
}

proc rust_manifests_with(root: Path, excluded: List[Str]) -> Result[Manifests] {
  let candidates = manifest_paths(root, "Cargo.toml", excluded)
  var documents: Map[Str, Object] = {}
  var problems: List[Problem] = []
  for file in candidates {
    let relative = f"{file.relative_to(root)}"
    if file.is_symlink() ?? false {
      problems += [{file: relative, message: "Cargo manifest is a symlink and is not followed"}]
      continue
    }

    continue unless (file.is_file() ?? false) and safe_manifest_parts(relative) and safe(root, file)
    let parsed = read_manifest(root, file)
    if let Ok(data) = parsed {
      documents = documents.set(f"{file}", data)
    } else if let Err(problem) = parsed {
      problems += [{file: relative, message: problem.message}]
    }
  }

  var workspaces: Map[Str, Object] = {}
  for item in documents {
    if field(item.value, "workspace") is Object { workspaces = workspaces.set(item.key, item.value) }
  }

  for item in workspaces {
    let workspace = field(item.value, "workspace").require(Object)?
    let raw = field(workspace, "members")
    if raw != null and ! (raw is List[Any]) {
      problems += [{file: f"{fp"{item.key}".relative_to(root)}", message: "workspace.members must be an array"}]
      continue
    }

    let members = raw.require(List[Any]) ?? []
    for entry in members {
      guard let pattern = entry.require(Str) else {
        problems += [
          {file: f"{fp"{item.key}".relative_to(root)}", message: "workspace.members contains a non-string path"},
        ]
        continue
      }
      let adjusted = [if part == "**" { "*" } else { part } for part in pattern.split("/")].join("/")
      let directory = fp"{item.key}".parent()
      let files = if adjusted.starts_with("/") {
        p"/".glob(f"{adjusted[1..]}/Cargo.toml") ?? []
      } else {
        directory.glob(f"{adjusted}/Cargo.toml") ?? []
      }
      for file in files {
        let relative = f"{file.relative_to(root)}"
        continue when f"{file}" in documents
        continue unless (file.is_file() ?? false) and safe_manifest_parts(relative) and safe(root, file)
        let parsed = read_manifest(root, file)
        if let Ok(data) = parsed {
          documents = documents.set(f"{file}", data)
        } else if let Err(problem) = parsed {
          problems += [{file: relative, message: problem.message}]
        }
      }
    }
  }

  let names = documents.keys() |> sort-by(name_key) |> collect()
  let rows: List[Manifest] = collect {
    for name in names {
      let file = fp"{name}"
      var selected = ""
      for workspace in workspaces {
        let base = fp"{workspace.key}".parent()
        if (file == fp"{workspace.key}" or name.starts_with(f"{base}/")) and workspace.key.count_chars() > selected.count_chars() {
          selected = workspace.key
        }
      }

      let document = documents.get(name)?
      let workspace = if selected == "" { document } else { workspaces.get(selected)? }
      let workspace_root = if selected == "" { file.parent() } else { fp"{selected}".parent() }
      yield {path: file, document, workspace, workspace_root}
    }
  }
  Ok({manifests: rows, problems: problems |> sort-by(problem_key) |> collect()})
}

pure name_key(name: Str) -> Str { casefold.fold(name) }

## Read Cargo manifests and associate each with its nearest discovered workspace.
export proc rust_manifests(root: Path) [fs, process, error] -> Result[Manifests, Error] {
  rust_manifests_with(root, ignored(root))
}

pure glob_escape(value: Str) -> Str {
  let pieces = collect {
    for character in value {
      if character == "*" {
        yield "[*]"
      } else if character == "?" {
        yield "[?]"
      } else if character == "[" {
        yield "[[]"
      } else {
        yield character
      }
    }
  }
  pieces.join("")
}

pure variants(pattern: Str) -> List[Str] {
  var rows = [""]
  for part in pattern.split("/") {
    let next = collect {
      for prefix in rows {
        let separator = if prefix == "" { "" } else { "/" }
        yield prefix + separator + part
        if part.starts_with("*") or part.starts_with("?") {
          yield prefix + separator + "." + part
        }
      }
    }
    rows = next
  }

  rows
}

proc source_present(root: Path, patterns: List[Str], suffixes: List[Str], excluded: List[Str], hidden = true) -> Bool {
  for pattern in patterns {
    let patterns_to_scan = if hidden { variants(pattern) } else { [pattern] }
    for expression in patterns_to_scan {
      for candidate in root.glob(expression) ?? [] {
        let name = candidate.name()
        continue when ! (candidate.is_file() ?? false) or (candidate.is_symlink() ?? false)
        let extension = casefold.fold(candidate.ext())
        continue when extension == "" or f".{extension}" not in suffixes
        continue when name.ends_with("_test.go") or name == "build.rs"
        let relative = f"{candidate.relative_to(root)}"
        continue when ! [part for part in relative.split("/") if part in ignored_parts].is_empty() or ignored_path(
          relative,
          excluded,
        )
        return true when safe(root, candidate)
      }
    }
  }

  false
}

pure shallow(directories: List[Str], suffixes: List[Str], base: Str) -> List[Str] {
  let prefix = if base == "" { "" } else { base + "/" }
  var patterns = [f"{prefix}*.{suffix}" for suffix in suffixes]
  for directory in directories {
    for depth in ["*", "*/*", "*/*/*"] {
      for suffix in suffixes { patterns += [f"{prefix}{directory}/{depth}.{suffix}"] }
    }
  }

  patterns
}

proc bases(root: Path, manifest: Str, excluded: List[Str]) -> List[Str] {
  let rows = collect {
    for file in manifest_paths(root, manifest, excluded) {
      continue when (file.is_symlink() ?? false) or ! safe(root, file)
      let base = f"{file.parent().relative_to(root)}"
      yield if base == "." { "" } else { base }
    }
  }
  rows
}

pure package_base(base: Str) -> Bool {
  [part for part in base.split("/") if part in [
    ".git",
    ".work",
    "node_modules",
    "vendor",
    "dist",
    "build",
    ".venv",
    "zig-pkg",
  ]].is_empty()
}

## Package manifests used by the JavaScript project check.
export proc packages(root: Path) [fs, process, error] -> Result[List[Path], Error] {
  Ok(
    [
      if base == "" { root / "package.json" } else { root / base / "package.json" }
      for base in bases(root, "package.json", ignored(root))
      if package_base(base)
    ],
  )
}

## Include managed layouts for an explicitly tagged Python project.
export proc python_project(root: Path) [fs, process, error] -> Result[Bool, Error] {
  Ok(python_present(root, true, ignored(root)))
}

proc python_present(root: Path, managed: Bool, excluded: List[Str]) -> Bool {
  var patterns = ["*.py", "build/*.py", "buildsys/*.py"]
  if managed {
    patterns += [
      "src/*.py",
      "src/*/*.py",
      "src/*/*/*.py",
      "python/*.py",
      "python/*/*.py",
      "scripts/*.py",
      "scripts/*/*.py",
      "tools/*.py",
      "tools/*/*.py",
      ".github/scripts/*.py",
      ".github/scripts/*/*.py",
      "packages/*/src/*.py",
      "packages/*/src/*/*.py",
    ]
  }

  let manifest = root / "pyproject.toml"
  if (manifest.is_file() ?? false) and ! (manifest.is_symlink() ?? false) {
    let text = manifest.read_text() ?? ""
    if let Ok(value) = toml.decode(text) {
      if let Ok(data) = value.require(Object) {
        let project = field(data, "project").require(Object) ?? {}
        let name = field(project, "name").require(Str) ?? ""
        let tool = field(data, "tool").require(Object) ?? {}
        let uv = field(tool, "uv").require(Object) ?? {}
        let backend = field(uv, "build-backend").require(Object) ?? {}
        let module_root = field(backend, "module-root").require(Str) ?? "src"
        let module_name = field(backend, "module-name").require(Str) ?? name.replace("-", with: "_")
          .replace(".", with: "_")
        let valid_root = "module-root" not in backend or field(backend, "module-root") is Str
        let valid_name = "module-name" not in backend or field(backend, "module-name") is Str
        if name != "" and module_name != "" and valid_root and valid_name {
          let parts = [part for part in module_root.split("/") if part != ""]
          let base = [@parts, module_name].join("/")
          patterns += [f"{glob_escape(base)}/*.py"]
        }
      }
    }
  }

  source_present(root, patterns, [".py"], excluded, hidden: false)
}

## Discover language sources, optionally considering nested package manifests.
export proc sources(root: Path, nested_manifests = true) [fs, process, error] -> Result[Set[Str], Error] {
  let excluded = ignored(root)
  let rust = rust_manifests_with(root, excluded)?
  var observed: Set[Str] = set.empty()
  var managed: Set[Str] = set.empty()
  var js_bases = bases(root, "package.json", excluded) + bases(root, "tsconfig.json", excluded)
  js_bases = [base for base in js_bases if (nested_manifests or base == "") and package_base(base)]
  let go_bases = if nested_manifests {
    bases(root, "go.mod", excluded)
  } else if ((root / "go.mod").is_file() ?? false) and ! ((root / "go.mod").is_symlink() ?? false) {
    [""]
  } else {
    []
  }
  if ! js_bases.is_empty() {
    managed = managed.add("javascript")
    var typescript = []
    let javascript = collect {
      for base in js_bases {
        yield @shallow(["src", "web", "app", "packages", "extensions", "ts"], ["js", "jsx", "mjs", "cjs"], base)
        typescript += shallow(["src", "web", "app", "packages", "extensions", "ts"], ["ts", "tsx", "mts", "cts"], base)
      }
    }
    if source_present(root, javascript, [".js", ".jsx", ".mjs", ".cjs"], excluded) {
      observed = observed.add("javascript")
    }

    if source_present(root, typescript, [".ts", ".tsx", ".mts", ".cts"], excluded) {
      observed = observed.add("typescript")
    }
  }

  let rust_patterns = collect {
    for manifest in rust.manifests {
      continue when ! nested_manifests and manifest.workspace_root != root
      managed = managed.add("rust")
      let base = f"{manifest.path.parent().relative_to(root)}"
      let prefix = if base == "." { "" } else { base + "/" }
      for pattern in ["*.rs", "src/*.rs", "src/*/*.rs", "src/bin/*.rs", "src/bin/*/*.rs"] { yield prefix + pattern }
    }
  }
  if source_present(root, rust_patterns, [".rs"], excluded) { observed = observed.add("rust") }
  if ! go_bases.is_empty() { managed = managed.add("go") }
  let go_patterns = collect {
    for base in go_bases {
      let prefix = if base == "" { "" } else { glob_escape(base) + "/" }
      for pattern in ["*.go", "cmd/*/*.go", "cmd/*/*/*.go", "internal/*/*.go", "pkg/*/*.go"] { yield prefix + pattern }
    }
  }
  if source_present(root, go_patterns, [".go"], excluded) { observed = observed.add("go") }
  for row in [["swift", "Package.swift"], ["zig", "build.zig"], ["python", "pyproject.toml"]] {
    let file = root / row[1]
    if (file.is_file() ?? false) and ! (file.is_symlink() ?? false) { managed = managed.add(row[0]) }
  }

  if python_present(root, "python" in managed or managed.is_empty(), excluded) { observed = observed.add("python") }
  if "swift" in managed and source_present(root, ["Sources/*/*.swift", "Sources/*/*/*.swift"], [".swift"], excluded) {
    observed = observed.add("swift")
  }

  var native = false
  for name in ["CMakeLists.txt", "Makefile", "meson.build"] {
    let file = root / name
    if (file.is_file() ?? false) and ! (file.is_symlink() ?? false) { native = true }
  }

  if native and managed.is_empty() {
    if source_present(root, ["src/*.c", "src/*/*.c", "lib/*.c", "*.c"], [".c"], excluded) {
      observed = observed.add("c")
    }

    if source_present(
      root,
      [
        "src/*.cc",
        "src/*.cpp",
        "src/*.cxx",
        "src/*/*.cc",
        "src/*/*.cpp",
        "src/*/*.cxx",
        "include/*.hh",
        "include/*.hpp",
        "include/*.hxx",
        "lib/*.cc",
        "lib/*.cpp",
        "*.cc",
        "*.cpp",
        "*.cxx",
      ],
      [".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx"],
      excluded,
    ) {
      observed = observed.add("cpp")
    }
  }

  if ("zig" in managed or (native and managed.is_empty())) and source_present(
    root,
    ["*.zig", "src/*.zig", "src/*/*.zig"],
    [".zig"],
    excluded,
  ) {
    observed = observed.add("zig")
  }

  if managed.is_empty() and source_present(
    root,
    ["*.sh", "*.bash", "scripts/*.sh", "scripts/*/*.sh", "bin/*.sh", "src/*.sh"],
    [".bash", ".sh"],
    excluded,
  ) {
    observed = observed.add("shell")
  }

  if source_present(root, ["*.xsh", "*/*.xsh", "*/*/*.xsh", "*/*/*/*.xsh"], [".xsh"], excluded) {
    observed = observed.add("xsh")
  }

  Ok(observed)
}

pure label(language: Str) -> Str {
  let names: Map[Str, Str] = {
    c: "C",
    cpp: "C++",
    go: "Go",
    javascript: "JavaScript",
    python: "Python",
    rust: "Rust",
    shell: "shell",
    swift: "Swift",
    typescript: "TypeScript",
    xsh: "XSH",
    zig: "Zig",
  }
  names.get(language) ?? language
}

pure warning(repository: Str, message: Str) -> finding.Finding {
  finding.Finding(
    repository:,
    rule: "language-tags",
    file: null,
    message:,
    severity: "warning",
    fixable: false,
    kind: "violation",
    line: null,
    column: null,
    code: null,
  )
}

## Compare detected languages with catalog tags.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let detected = sources(root, nested_manifests: "fork" not in tags)?
  var rows = [
    warning(repository, f"{label(language)} source is present but the catalog has no {language} tag")
    for language in languages
    if language in detected and language not in tags
  ]
  for language in languages {
    if language in tags and language not in detected {
      rows += [warning(repository, f"{label(language)} tag is present but no matching source was detected")]
    }
  }

  Ok(rows)
}
