##! Check TypeScript package authority, runtime and script policy.

use casefold
use finding
use fleet.intent
use language_sources
use typescript_config
use typescript_scripts

const id = "typescript-stack"
const ignored = [
  ".git",
  ".venv",
  ".work",
  "__pycache__",
  "build",
  "dist",
  "fixtures",
  "generated",
  "node_modules",
  "target",
  "test",
  "tests",
  "third_party",
  "vendor",
  "zig-pkg",
]
const lock_ignored = [
  ".git",
  ".work",
  "build",
  "dist",
  "fixtures",
  "generated",
  "node_modules",
  "test",
  "tests",
  "third_party",
  "vendor",
]
const locks = [
  "package-lock.json",
  "npm-shrinkwrap.json",
  "yarn.lock",
  "bun.lock",
  "bun.lockb",
  "deno.lock",
  "pnpm-lock.yaml",
]
const stable = rx"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
const version_token = rx"(?i)^(?:>=|>|=|\^|~)?v?([0-9]+)(?:\.(?:[0-9]+|x|\*))?(?:\.(?:[0-9]+|x|\*))?(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"
const range_token = rx"(?i)^(>=|>|<=|<|=|\^|~)?v?(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*|x|\*))?(?:\.(0|[1-9][0-9]*|x|\*))?(?:-[0-9A-Za-z.-]+)?$"
const package_manager = rx"^pnpm@(v?(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?:\+[0-9A-Za-z./+=-]+)?$"

type Package = {file: Path, data: intent.Object}

type Pins = {node: Str, pnpm: Str}

type Scan = {directory: Path, depth: Int}

type Frontend = {repositories: List[Str], packages: Map[Str, Str]}

pure row(repository: Str, file: Str?, message: Str, fixable = false, kind = "violation") -> finding.Finding {
  finding.finding(repository, id, file, message, kind:, fixable:)
}

pure key(file: Path) -> Str { casefold.fold(f"{file}") }

pure locked(name: Str) -> Bool { name in locks or name.starts_with("bun.lock") }

pure relative(root: Path, file: Path) -> Str { f"{file.relative_to(root)}" }

pure normal_version(version: Str) -> Str { if version.starts_with("v") { version[1..] } else { version } }

pure deps(package: intent.Object) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  for field_name in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
    let values = intent.field(package, field_name).require(intent.Object) ?? {}
    for item in values { if let Ok(value) = item.value.require(Str) { result = result.set(item.key, value) } }
  }

  result
}

## Require every disjunction branch to have an adequate major-version floor.
export pure minimum(specifier: Str, floor: Int) -> Bool {
  var value = specifier.trim()
  if value.starts_with("npm:") and "@" in value { value = value.split("@")[-1] }
  if value.starts_with("workspace:") { value = value[10..] }
  for branch in value.split("||") {
    var lower = []
    var upper = []
    for original in branch.words() {
      var token = original
      if token.starts_with("<") {
        token = token[1..]
        if token.starts_with("=") { token = token[1..] }
        let found = version_token.captures(token)
        if ! found.is_empty() { upper += [found[1].parse_uint() ?? 9223372036854775807] }
        continue
      }

      continue when token.starts_with("!")
      let found = version_token.captures(token)
      if ! found.is_empty() { lower += [found[1].parse_uint() ?? 9223372036854775807] }
    }

    return false when lower.is_empty() or ! [n for n in lower if n < floor].is_empty() or ! [n for n in upper if n < floor].is_empty()
  }

  true
}

pure next_patch(value: Str) -> Str {
  var prefix = value
  while prefix.ends_with("9") { prefix = prefix[..-1] }
  let zeros = value[prefix.count_chars()..].replace("9", with: "0")
  return "1" + zeros when prefix.is_empty()
  f"{prefix[..-1]}{prefix[-1..] as Int + 1}{zeros}"
}

pure compare(left: List[Str], right: List[Str]) -> Int {
  for index in range(3) {
    let a = left[index]
    let b = right[index]
    continue when a == b
    return if a.count_chars() == b.count_chars() {
      if a < b { -1 } else { 1 }
    } else {
      a.count_chars() - b.count_chars()
    }
  }

  0
}

## Require each version-range branch to stay at or above a stable version.
export pure floor(specifier: Str, required: Str) -> Bool {
  let target = required.split(".")
  for branch in specifier.trim().split("||") {
    var sufficient = false
    for token in branch.words() {
      let parts = range_token.captures(token)
      continue when parts.is_empty()
      let operator = parts[1]
      let minor = if parts[3] in ["", "x", "X", "*"] { "0" } else { parts[3] }
      let patch = if parts[4] in ["", "x", "X", "*"] { "0" } else { parts[4] }
      let order = compare([parts[2], minor, if operator == ">" { next_patch(patch) } else { patch }], target)
      if operator in ["<", "<="] {
        return false when order < 0 or (order == 0 and operator == "<")
      } else if order >= 0 {
        sufficient = true
      }
    }

    return false unless sufficient
  }

  true
}

proc pins(directory: Path) -> Result[Pins] {
  let file = directory / "typescript-tools.toml"
  fail f"approved TypeScript tool pins are a symlink: {file}" when file.is_symlink() ?? false
  let content = file.read_text() ?? { fail f"cannot read approved TypeScript tool pins at {file}: {.message}" }
  let parsed = codec.decode("toml", content) ?? {
    fail f"cannot read approved TypeScript tool pins at {file}: {.message}"
  }
  let data = parsed.require(intent.Object)?
  fail "typescript-tools.toml must contain exactly [node] and [pnpm] tables" unless data.len() == 2 and "node" in data and "pnpm" in data
  let versions = collect {
    for name in ["node", "pnpm"] {
      let message = f"typescript-tools.toml [{name}] must contain one exact stable version"
      guard let table = intent.field(data, name).require(intent.Object) else { fail message }
      fail message unless table.len() == 1 and "version" in table
      guard let value = intent.field(table, "version").require(Str) else { fail message }
      fail message unless stable.matches(value)
      yield normal_version(value)
    }
  }
  Ok({node: versions[0], pnpm: versions[1]})
}

## Select only tools managed centrally for this repository.
export proc frontend_versions(repository: Str) [fs, error] -> Result[Map[Str, Str], Error] {
  let policy = frontend_policy(p"fleet/policy")?
  if repository in policy.repositories { Ok(policy.packages) } else { Ok({}) }
}

proc frontend_policy(directory: Path) -> Result[Frontend] {
  let file = directory / "frontend-toolchain.toml"
  fail "cannot read frontend toolchain policy: frontend toolchain policy must not be a symlink" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read frontend toolchain policy: {.message}" }
  let parsed = codec.decode("toml", source) ?? { fail f"cannot read frontend toolchain policy: {.message}" }
  let data = parsed.require(intent.Object)?
  let message = "cannot read frontend toolchain policy: frontend toolchain policy requires repositories and exact package versions"
  fail message unless data.len() == 2 and "repositories" in data and "packages" in data
  guard let repositories = intent.field(data, "repositories").require(List[Str]) else { fail message }
  guard let raw = intent.field(data, "packages").require(intent.Object) else { fail message }
  fail message when raw.is_empty()
  var packages: Map[Str, Str] = {}
  for item in raw {
    guard let value = item.value.require(Str) else {
      fail "cannot read frontend toolchain policy: frontend toolchain policy requires exact package versions"
    }
    fail "cannot read frontend toolchain policy: frontend toolchain policy requires exact package versions" unless rx"(?u)^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$".matches(
      value,
    )
    packages = packages.set(item.key, value)
  }

  Ok({repositories, packages})
}

proc manifest_paths(root: Path) -> Result[List[Path]] {
  var result = language_sources.packages(root)?
  var pending: List[Scan] = [{directory: root, depth: 0}]
  while ! pending.is_empty() {
    let item = pending[-1]
    pending = pending[..pending.len() - 1]
    guard let children = fs.children(item.directory) else { continue }
    for child in children {
      let file = child.path
      if file.name() == "package.json" and (file.is_symlink() ?? false) {
        let name = relative(root, file)
        var excluded = false
        if (root / ".git").exists() ?? false {
          let status = run.capture --text git -C $root check-ignore -q -- $name
          excluded = status.status.ok
        }

        if ! excluded { result += [file] }
      } else if item.depth < 4 and file.name() not in ignored and (file.is_dir() ?? false) and ! (file.is_symlink() ?? false) {
        pending += [{directory: file, depth: item.depth + 1}]
      }
    }
  }

  Ok(
    [file for file in result if [part for part in relative(root, file).split("/") if part in ignored].is_empty()]
      |> sort-by(key)
      |> collect(),
  )
}

proc is_typescript(root: Path, package: Package) -> Bool {
  let versions = deps(package.data)
  let directory = package.file.parent()
  return true when "typescript" in versions or "tsrs" in versions
  let config = directory / "tsconfig.json"
  return true when ! (config.is_symlink() ?? false) and (config.is_file() ?? false)
  for name in ["src", "app", "web", "client"] {
    let base = directory / name
    continue when (base.is_symlink() ?? false) or ! (base.is_dir() ?? false)
    for pattern in ["*.ts", "*.tsx", "*/*.ts", "*/*.tsx"] {
      for file in base.glob(pattern) ?? [] {
        return true when typescript_config.safe(root, file) and (file.is_file() ?? false)
      }
    }
  }

  directory == root and ! ((root / "pnpm-workspace.yaml").is_file() ?? false)
}

proc is_frontend(root: Path, package: intent.Object) -> Bool {
  let versions = deps(package)
  if ! [name for name in ["react", "react-dom", "solid-js", "@solidjs/web", "vite-plugin-solid"] if name in versions].is_empty() {
    return true
  }

  for name in ["src/main.tsx", "src/index.tsx", "app/entry-client.tsx", "web/main.tsx", "client/main.tsx"] {
    let file = root / name
    return true when typescript_config.safe(root, file) and (file.is_file() ?? false)
  }

  for name in ["src", "app", "web", "client"] {
    let base = root / name
    continue when (base.is_symlink() ?? false) or ! (base.is_dir() ?? false)
    for pattern in ["*.tsx", "*/*.tsx"] {
      for file in base.glob(pattern) ?? [] {
        return true when typescript_config.safe(root, file) and (file.is_file() ?? false)
      }
    }
  }

  false
}

proc lock_paths(directory: Path) -> Result[List[Path]] {
  var pending = [directory]
  var files = []
  while ! pending.is_empty() {
    let current = pending[-1]
    pending = pending[..pending.len() - 1]
    for child in fs.children(current)? {
      let file = child.path
      if (file.is_dir() ?? false) and ! (file.is_symlink() ?? false) {
        if file.name() not in lock_ignored { pending += [file] }
      } else if locked(file.name()) and ((file.is_file() ?? false) or (file.is_symlink() ?? false)) {
        files += [file]
      }
    }
  }

  Ok(files |> sort-by(key) |> collect())
}

# A manifest beside its own pnpm-workspace.yaml is a separate pnpm project.
proc workspace_root(directory: Path) -> Bool {
  ((directory / "package.json").is_file() ?? false) and ((directory / "pnpm-workspace.yaml").is_file() ?? false)
}

proc authority(root: Path, package: Package, repository: Str, approved: Pins) -> Result[List[finding.Finding]] {
  let directory = package.file.parent()
  let file = relative(root, package.file)
  var rows = []
  let manager = intent.field(package.data, "packageManager").require(Str) ?? ""
  let captures = package_manager.captures(manager)
  if captures.is_empty() {
    rows += [row(repository, file, "declare a pinned pnpm release in packageManager")]
  } else if normal_version(captures[1]) != approved.pnpm {
    rows += [row(repository, file, f"pnpm packageManager pin {manager} is stale; use pnpm@{approved.pnpm}")]
  }

  let pnpm = directory / "pnpm-lock.yaml"
  if pnpm.is_symlink() ?? false {
    rows += [row(repository, relative(root, pnpm), "pnpm-lock.yaml is a symlink and is not followed")]
  } else if ! (pnpm.is_file() ?? false) {
    rows += [row(repository, file, "commit pnpm-lock.yaml as the package lockfile")]
  }

  let found = lock_paths(directory)?
  for item in found {
    continue unless item.parent() == directory and item.name() != "pnpm-lock.yaml"
    rows += [
      row(repository, relative(root, item), f"remove {item.name()}; pnpm-lock.yaml is the only package lock authority"),
    ]
  }

  for item in found {
    continue when item.parent() == directory or (item.name() == "pnpm-lock.yaml" and workspace_root(item.parent()))
    rows += [
      row(
        repository,
        relative(root, item),
        f"remove nested lockfile {item.name()}; keep one pnpm package lock authority",
      ),
    ]
  }

  for name in ["deno.json", "deno.jsonc", "deno.lock"] {
    let entry = directory / name
    if (entry.is_file() ?? false) or (entry.is_symlink() ?? false) {
      rows += [row(repository, relative(root, entry), f"remove legacy Deno configuration {name}")]
    }
  }

  Ok(rows)
}

pure exact_pin(repository: Str, file: Str, label: Str, actual: Str, expected: Str) -> finding.Finding? {
  let value = actual.trim()
  return row(repository, file, f"{label} pin must be an exact stable version") unless stable.matches(value)
  return row(repository, file, f"{label} pin {value} is stale; use {expected}") when normal_version(value) != expected
  null
}

proc pin_files(root: Path, directory: Path, repository: Str, approved: Pins) -> List[finding.Finding] {
  var rows = []
  for name in [".node-version", ".nvmrc", ".tool-versions", "mise.toml"] {
    let file = directory / name
    let path = relative(root, file)
    if file.is_symlink() ?? false {
      rows += [row(repository, path, f"{name} is a symlink and is not followed")]
      continue
    }

    continue unless file.exists() ?? false
    if name != "mise.toml" and ! (file.is_file() ?? false) {
      rows += [row(repository, path, f"{name} must be a regular version pin file")]
      continue
    }

    guard let content = file.read_text() else { |problem|
      let message = if name == "mise.toml" {
        f"mise.toml is invalid: {problem.message}"
      } else {
        f"cannot read {name}: {problem.message}"
      }
      rows += [row(repository, path, message, kind: "operational")]
      continue
    }
    if name in [".node-version", ".nvmrc"] {
      if let item = exact_pin(repository, path, "Node.js", content, approved.node) { rows += [item] }
    } else if name == ".tool-versions" {
      for line in content.split("\n") {
        let fields = line.split("#")[0].words()
        continue when fields.len() < 2 or fields[0] not in ["node", "nodejs", "pnpm"]
        let node = fields[0] in ["node", "nodejs"]
        for value in fields[1..] {
          if let item = exact_pin(
            repository,
            path,
            if node {
              "Node.js"
            } else {
              "pnpm"
            },
            value,
            if node {
              approved.node
            } else {
              approved.pnpm
            },
          ) {
            rows += [item]
          }
        }
      }
    } else {
      guard let parsed = codec.decode("toml", content) else { |problem|
        rows += [row(repository, path, f"mise.toml is invalid: {problem.message}", kind: "operational")]
        continue
      }
      let data = parsed.require(intent.Object) ?? {}
      let tools = intent.field(data, "tools").require(intent.Object) ?? {}
      for tool_name in ["node", "pnpm"] {
        continue unless tool_name in tools
        let node = tool_name == "node"
        let value = intent.field(tools, tool_name).require(Str) ?? ""
        if let item = exact_pin(
          repository,
          path,
          if node {
            "Node.js"
          } else {
            "pnpm"
          },
          value,
          if node {
            approved.node
          } else {
            approved.pnpm
          },
        ) {
          rows += [item]
        }
      }
    }
  }

  rows
}

pure app_findings(repository: Str, file: Str, package: intent.Object, frontend: Bool) -> List[finding.Finding] {
  let versions = deps(package)
  let rows = collect {
    if "effect" not in versions {
      yield row(repository, file, "declare effect as a package dependency")
    } else {
      let version = versions["effect"]
      if ! minimum(version, 4) {
        yield row(repository, file, f"effect dependency {version} must have a lower bound of 4")
      }
    }

    if frontend {
      for pair in [["vite", "8"], ["solid-js", "2"], ["@solidjs/web", "2"]] {
        let name = pair[0]
        let minimum_version = pair[1] as Int
        if name not in versions {
          yield row(repository, file, f"frontend apps must use {name} >= {minimum_version}")
        } else {
          let version = versions[name]
          if ! minimum(version, minimum_version) {
            yield row(repository, file, f"{name} dependency {version} must have a lower bound of {minimum_version}")
          }
        }
      }

      if "@solidjs/vite-plugin" not in versions {
        yield row(repository, file, "frontend apps must use @solidjs/vite-plugin")
      }

      for name in ["@solidjs/start", "vite-plugin-solid", "next", "react", "react-dom"] {
        if name in versions { yield row(repository, file, f"remove obsolete frontend dependency {name}") }
      }
    }
  }
  rows
}

pure compiler(package: intent.Object) -> Str? {
  let versions = deps(package)
  return versions["typescript"] when "typescript" in versions
  return null unless "tsrs" in versions
  let value = versions["tsrs"]
  let parts = rx"^(?:0\.[0-9]+\.[0-9]+-ts)?([1-9][0-9]*\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?)$".captures(value)
  if parts.is_empty() { "invalid tsrs version" } else { parts[1] }
}

pure script_findings(repository: Str, file: Str, package: intent.Object) -> Result[List[finding.Finding]] {
  let versions = deps(package)
  let scripts = intent.field(package, "scripts").require(intent.Object) ?? {}
  var rows = []
  for pair in [["oxlint", "1.92.0"], ["tsrs", "0.23.0"]] {
    let name = pair[0]
    let label = pair[1]
    if name not in versions {
      rows += [row(repository, file, f"declare {name} >= {label} as a package dependency")]
    } else {
      let value = versions[name]
      if ! floor(value, label) {
        rows += [row(repository, file, f"{name} dependency {value} must have a lower bound of {label}")]
      }
    }
  }

  if "oxlint-tsgolint" in versions {
    rows += [row(repository, file, "remove oxlint-tsgolint; Oxlint loads tsrs-lint from tsrs")]
  }

  if intent.field(package, "type") != "module" {
    rows += [row(repository, file, "set package.json type to module for Node ESM")]
  }

  let lint = intent.field(scripts, "lint").require(Str) ?? ""
  if ! ("oxlint" in lint) { rows += [row(repository, file, "define a lint script that runs Oxlint")] }
  let typecheck = intent.field(scripts, "typecheck").require(Str) ?? ""
  if ! typescript_scripts.typecheck(typecheck) {
    rows += [row(repository, file, "define typecheck with tsrs --noEmit as the authoritative type check")]
  }

  let expanded = typescript_scripts.expanded(scripts)?
  if expanded == null {
    rows += [row(repository, file, "make the check script run lint and type checking")]
  } else if ! typescript_scripts.check_command(expanded) {
    rows += [row(repository, file, "make the check script run lint and type checking")]
  }

  if let Ok(test) = intent.field(scripts, "test").require(Str) {
    let node = rx"(?u)^node\s".matches(test.trim())
    if "vitest" in versions {
      let value = versions["vitest"]
      if ! minimum(value, 5) {
        rows += [row(repository, file, f"Vitest dependency {value} must have a lower bound of 5")]
      }
    }

    if ! node {
      if "vitest" not in versions {
        rows += [row(repository, file, "use Vitest 5 or Node for the package test script")]
      }

      if ! ("vitest" in test) { rows += [row(repository, file, "run the package test script with Vitest or Node")] }
    }

    if expanded == null {
      rows += [row(repository, file, "make the check script run tests")]
    } else if ! ("test" in expanded) {
      rows += [row(repository, file, "make the check script run tests")]
    }
  }

  Ok(rows)
}

pure forbidden_findings(repository: Str, file: Str, package: intent.Object) -> Result[List[finding.Finding]] {
  let scripts = intent.field(package, "scripts").require(intent.Object) ?? {}
  let rows = collect {
    for item in scripts {
      guard let command = item.value.require(Str) else { continue }
      for pair in typescript_scripts.forbidden(command)? {
        let name = pair[0]
        let fixable = pair[1] == "yes"
        let message = if fixable {
          f"script {item.key} invokes npm; invoke package scripts through pnpm"
        } else {
          f"script {item.key} invokes forbidden runtime or package manager {name}"
        }
        yield row(repository, file, message, fixable)
      }
    }
  }
  Ok(rows)
}

## Check the TypeScript stack against fleet policy without mutating the repository.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  policy_root = p"fleet/policy",
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) unless "typescript" in tags
  let paths = manifest_paths(root)?
  return Ok([row(repository, null, "TypeScript tag requires a pnpm-managed package.json")]) when paths.is_empty()
  var packages: List[Package] = []
  var findings: List[finding.Finding] = []
  for file in paths {
    let name = relative(root, file)
    if file.is_symlink() ?? false {
      findings += [row(repository, name, "package manifest is a symlink and is not followed")]
      continue
    }

    guard let data = typescript_config.read(file) else { |problem|
      findings += [row(repository, name, f"package manifest is invalid JSON: {problem.message}", kind: "operational")]
      continue
    }
    packages += [{file, data}]
  }

  return Ok(findings) when packages.is_empty()
  guard let approved = pins(policy_root) else { |problem|
    return Ok(findings + [row(repository, "typescript-tools.toml", problem.message, kind: "operational")])
  }
  let root_file = root / "package.json"
  let root_packages = [item for item in packages if item.file == root_file]
  let roots = if root_packages.is_empty() { packages } else { root_packages }
  for package in roots { findings += authority(root, package, repository, approved)? }
  let frontend = frontend_policy(policy_root)
  if let Err(problem) = frontend {
    findings += [row(repository, "frontend-toolchain.toml", problem.message, kind: "operational")]
  } else if let Ok(policy) = frontend {
    if repository in policy.repositories {
      for package in packages {
        let file = relative(root, package.file)
        for field in ["dependencies", "devDependencies", "optionalDependencies"] {
          let versions = intent.field(package.data, field).require(intent.Object) ?? {}
          for item in policy.packages {
            continue unless item.key in versions
            let value = intent.field(versions, item.key).require(Str) ?? ""
            if value != item.value {
              findings += [
                row(
                  repository,
                  file,
                  f"pin {item.key} to {item.value} from fleet/policy/frontend-toolchain.toml; found {value}",
                ),
              ]
            }
          }
        }
      }
    }
  }

  if root_packages.is_empty() {
    for package in roots {
      continue when workspace_root(package.file.parent()) and ! is_typescript(root, package)
      let file = relative(root, package.file)
      if let version = compiler(package.data) {
        if ! minimum(version, 7) {
          findings += [
            row(repository, file, f"TypeScript dependency {version} must have a lower bound of 7.0.0 or newer"),
          ]
        }
      } else {
        findings += [row(repository, file, "declare TypeScript >=7 in package.json dependencies")]
      }
    }
  } else {
    var found = false
    for package in packages {
      if let version = compiler(package.data) {
        found = true
        if ! minimum(version, 7) {
          findings += [
            row(
              repository,
              relative(root, package.file),
              f"TypeScript dependency {version} must have a lower bound of 7.0.0 or newer",
            ),
          ]
        }
      }
    }

    if ! found { findings += [row(repository, "package.json", "declare TypeScript >=7 in package.json dependencies")] }
  }

  let selected = [package for package in packages if is_typescript(root, package)]
  let configs = if selected.is_empty() { roots } else { selected }
  for package in configs { findings += typescript_config.check(root, package.file.parent(), repository)? }
  for package in roots {
    let file = relative(root, package.file)
    let engines = intent.field(package.data, "engines").require(intent.Object) ?? {}
    let node = intent.field(engines, "node").require(Str) ?? ""
    if ! floor(node, approved.node) {
      findings += [row(repository, file, f"engines.node must require Node.js >= {approved.node}")]
    }

    let volta = intent.field(package.data, "volta").require(intent.Object) ?? {}
    for name in ["node", "pnpm"] {
      continue unless name in volta
      let value = intent.field(volta, name).require(Str) ?? ""
      if let item = exact_pin(
        repository,
        file,
        if name == "node" {
          "Node.js"
        } else {
          "pnpm"
        },
        value,
        if name == "node" {
          approved.node
        } else {
          approved.pnpm
        },
      ) {
        findings += [item]
      }
    }

    findings += pin_files(root, package.file.parent(), repository, approved)
  }

  for package in selected { findings += script_findings(repository, relative(root, package.file), package.data)? }
  if "app" in tags and "library" not in tags {
    for package in roots {
      findings += app_findings(
        repository,
        relative(root, package.file),
        package.data,
        is_frontend(package.file.parent(), package.data),
      )
    }
  }

  for package in selected { findings += forbidden_findings(repository, relative(root, package.file), package.data)? }
  Ok(findings)
}

## Prepare only the source-preserving npm run to pnpm run repairs.
export proc plan(root: Path, repository: Str, tags: List[Str]) [fs, process, error] -> Result[Map[Str, Str], Error] {
  let _ = repository
  return Ok({}) unless "typescript" in tags
  var result: Map[Str, Str] = {}
  for file in manifest_paths(root)? {
    continue when file.is_symlink() ?? false
    guard let _ = typescript_config.read(file) else { continue }
    let source = file.read_text()?
    let fixed = typescript_scripts.repair(source)?
    if fixed != source { result = result.set(relative(root, file), fixed) }
  }

  Ok(result)
}

## Validate changed package documents and refuse remaining npm run commands.
export proc validate(
  root: Path,
  repository: Str,
  tags: List[Str],
  changed: List[Str],
) [fs, error] -> Result[List[Str], Error] {
  let _ = repository
  return Ok([]) unless "typescript" in tags
  var errors = []
  for name in changed {
    guard let data = typescript_config.read(root / name) else { |problem|
      errors += [f"{name} is invalid JSON after the pnpm script repair: {problem.message}"]
      continue
    }
    let scripts = intent.field(data, "scripts").require(intent.Object) ?? {}
    var remaining = false
    for item in scripts {
      guard let command = item.value.require(Str) else { continue }
      for group in typescript_scripts.commands(command)? {
        if group.len() > 1 and group[0] == "npm" and group[1] == "run" { remaining = true }
      }
    }

    if remaining { errors += [f"{name} still invokes npm run"] }
  }

  Ok(errors)
}
