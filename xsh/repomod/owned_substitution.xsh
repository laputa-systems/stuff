##! Find and plan substitutions for upstream tools with owned producers.
use casefold
use dependency_installs as installs
use finding
use fleet.intent
use owned_dockerfile
use owned_python
use ownedpolicy
use substitutes
use which
use workflow_plan

const ignored = [
  ".git",
  ".work",
  "work",
  "node_modules",
  "vendor",
  "dist",
  "build",
  "target",
  ".venv",
  "venv",
  "__pycache__",
  ".zig-cache",
  "zig-cache",
  "zig-pkg",
  ".next",
  ".nuxt",
  "third_party",
  "fixtures",
  "generated",
  "tests",
  "test",
  "testing",
  "docs",
  "doc",
  "examples",
  "example",
  "samples",
  ".cache",
  "coverage",
  ".tox",
  "eggs",
  ".direnv",
  "result",
  "Pods",
  "DerivedData",
  ".cargo-home",
  ".idea",
  ".vscode",
]
const id = "owned-tool-substitution"
const policy_relative = "fleet/policy/owned-substitutes.toml"
const owned_relative = "fleet/policy/owned-tools.toml"
const image_relative = "fleet/policy/owned-tools-image.toml"
const hint = "buildlib.tools or the laputa-systems/buildlib/setup action"

type Object = Map[Str, Any]

## One upstream acquisition or dependency and its owning producer.
export type Hit = {line: Int, label: Str, producer: Str, manager: Str?, package: Str?}

pure hit(line: Int, label: Str, producer: Str, manager: Str? = null, package: Str? = null) -> Hit {
  {line, label, producer, manager, package}
}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure lines(text: Str) -> List[Str] {
  rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(text, with: "\n").split("\n")
}

## Classify files scanned by the owned substitution rule.
export pure surface_kind(relative: Str) -> Str? {
  let parts = relative.split("/")
  let name = casefold.fold(parts[-1])
  return "manifest:cargo" when name == "cargo.toml"
  if name == "pyproject.toml" or (name.starts_with("requirements") and name.ends_with(".txt")) {
    return "manifest:pypi"
  }

  return "manifest:npm" when name == "package.json"
  if parts.len() >= 2 and parts[-2] == ".cargo" and name in ["config", "config.toml"] { return "cargo-config" }
  if parts.len() == 3 and parts[0] == ".github" and parts[1] == "workflows" and (name.ends_with(".yml") or name.ends_with(
    ".yaml",
  )) {
    return "workflow"
  }

  if name in ["makefile", "gnumakefile", "flake.nix"] or name.ends_with(".mk") or name.starts_with("dockerfile") or name.starts_with(
    "containerfile",
  ) or name.ends_with(".dockerfile") {
    return "text"
  }

  if "scripts" in parts[..parts.len() - 1] or "docker" in parts[..parts.len() - 1] { return "text" }
  null
}

pure requirement(raw: Any) -> Str? {
  guard let value = raw.require(Str) else { return null }
  let groups = rx"^\s*([A-Za-z0-9][A-Za-z0-9._-]*)".captures(value)
  if groups.is_empty() { null } else { groups[1] }
}

pure collect_deps(raw: Any) -> List[Str] {
  let table = object(raw)
  collect {
    for entry in table {
      let value = object(entry.value)
      if let Ok(package) = field(value, "package").require(Str) {
        yield if package == "" { entry.key } else { package }
      } else {
        yield entry.key
      }
    }
  }
}

pure from_list(raw: Any) -> List[Str] {
  guard let rows = raw.require(List[Any]) else { return [] }
  collect { for row in rows { if let name = requirement(row) { yield name } } }
}

## Extract package names in supported manifests; malformed documents produce no names.
export pure manifest_deps(kind: Str, filename: Str, text: Str) -> List[Str] {
  if kind == "manifest:pypi" and casefold.fold(filename) != "pyproject.toml" {
    return collect {
      for raw in lines(text) {
        let row = raw.trim()
        continue when row == "" or row.starts_with("#") or row.starts_with("-")
        if let name = requirement(row) { yield name }
      }
    }
  }

  let decoded = if kind == "manifest:npm" { json.decode(text) } else { codec.decode("toml", text) }
  guard let raw = decoded else { return [] }
  let doc = object(raw)
  if kind == "manifest:npm" {
    return collect {
      for key in ["dependencies", "devDependencies", "optionalDependencies"] {
        for entry in object(field(doc, key)) { yield entry.key }
      }
    }
  }

  if kind == "manifest:cargo" {
    let result: List[Str] = collect {
      for key in ["dependencies", "dev-dependencies", "build-dependencies"] { yield @collect_deps(field(doc, key)) }
      for target in object(field(doc, "target")) {
        for key in ["dependencies", "dev-dependencies", "build-dependencies"] {
          yield @collect_deps(field(object(target.value), key))
        }
      }

      yield @collect_deps(field(object(field(doc, "workspace")), "dependencies"))
    }
    return result
  }

  let project = object(field(doc, "project"))
  var result = from_list(field(project, "dependencies"))
  for entry in object(field(project, "optional-dependencies")) { result += from_list(entry.value) }
  for entry in object(field(doc, "dependency-groups")) { result += from_list(entry.value) }
  let tool = object(field(doc, "tool"))
  let uv = object(field(tool, "uv"))
  result += from_list(field(uv, "dev-dependencies"))
  result
}

pure escaped_regex(value: Str) -> Str { rx"([\\.^$|?*+()\[\]{}])".replace(value, with: "\\$1") }

pure dep_line(text: Str, name: Str, matched: Str) -> Int {
  let rows = lines(text)
  for candidate in [name, matched] {
    continue when candidate == ""
    let pattern = regex.compile("(?iu)(^|[^\\w.-])" + escaped_regex(candidate) + "([^\\w.-]|$)") ?? { |_| continue }
    for index, row in rows { return index + 1 when pattern.matches(row) }
  }

  1
}

## Find managed manifest dependencies, retaining source locations and producer identity.
export pure manifest_hits(kind: Str, filename: Str, text: Str, policy: substitutes.Policy) -> List[Hit] {
  let ecosystem = kind.split(":")[1]
  var result: List[Hit] = []
  for dep in manifest_deps(kind, filename, text) {
    guard let found = substitutes.manifest_producer(dep, ecosystem, policy) else { continue }
    let label = f"dependency '{dep}' ({ecosystem})"
    let item = hit(dep_line(text, dep, found.matched), label, found.producer)
    if [old for old in result if old.label == label and old.producer == found.producer].is_empty() { result += [item] }
  }

  var ordered: List[Hit] = []
  for item in result {
    var i = 0
    while i < ordered.len() and (ordered[i].line < item.line or (ordered[i].line == item.line and ordered[i].label <= item.label)) {
      i += 1
    }

    ordered = [@ordered[..i], item, @ordered[i..]]
  }

  ordered
}

pure command_args(text: Str, values: Map[Str, Str]) -> List[Str] {
  let result: List[Str] = collect {
    for raw in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") {
      let token = rx"""^['"]+|['"]+$""".replace(raw, with: "")
      break when token in ["&&", "||", ";", "|"]
      continue when token == "" or token.starts_with("-")
      yield @installs.expand(token, values, 0)
    }
  }
  result
}

pure manifest_name(token: Str) -> Str {
  let name = installs.package_name(token)
  if let i = name.find("[") { return name[..i] when i > 0 }
  name
}

pure preceding_word(source: Bytes, start: Int) -> Bool {
  return false when start == 0
  let before = source[..start] as Str
  rx"(?u)[\w.]$".matches(before)
}

pure manifest_commands(line: Str, values: Map[Str, Str], policy: substitutes.Policy) -> List[Hit] {
  let patterns = [
    rx"(?u)(?:pip3?|python[\d.]*\s+-m\s+pip)\s+install\b",
    rx"(?u)\buv\s+add\b",
    rx"(?u)\buv\s+pip\s+install\b",
    rx"(?u)\bcargo\s+install\b",
  ]
  let ecosystems = ["pypi", "pypi", "pypi", "cargo"]
  let labels = ["pip", "uv add", "uv pip install", "cargo install"]
  let source = bytes.from_text(line)
  let result: List[Hit] = collect {
    for i, pattern in patterns {
      for located in pattern.find(line) {
        if i == 0 {
          continue when preceding_word(source, located.start)
          let before = source[..located.start] as Str
          continue when before.ends_with("uv ")
        }

        let suffix = source[located.end..] as Str
        for raw in command_args(suffix, values) {
          let name = manifest_name(raw)
          continue when name == ""
          if let found = substitutes.manifest_producer(name, ecosystems[i], policy) {
            yield hit(0, f"package '{name}' installed by {labels[i]}", found.producer)
          }
        }
      }
    }
  }
  result
}

pure uv_producer(policy: substitutes.Policy) -> Str {
  for producer in policy.order {
    if let Ok(row) = policy.producers.get(producer) { return producer when "astral-sh/setup-uv" in row.actions }
  }

  "laputa-systems/python-build"
}

pure setup_supplies_python(rows: List[Str], index: Int) -> Bool {
  let raw = rows[index]
  let leading = rx"^ *".find(raw)[0].end
  let stripped = raw[leading..]
  let dash = rx"^[- ]*".find(stripped)[0].end
  let key_indent = leading + dash
  var with_at = -1
  for j in range(index + 1, rows.len()) {
    let item = rows[j]
    let text = item.trim()
    continue when text == ""
    let level = rx"^ *".find(item)[0].end
    break when level < key_indent or (level == key_indent and text.starts_with("- "))
    if level == key_indent and rx"^\s*with\s*:".matches(item) {
      with_at = j
      break
    }
  }

  if with_at >= 0 {
    for k in range(with_at + 1, rows.len()) {
      let inner = rows[k]
      break when inner.trim() != "" and rx"^ *".find(inner)[0].end <= key_indent
      return true when rx"^\s*python-version\s*:".matches(inner)
    }
  }

  for j in range(index + 1, rows.len()) { return true when rx"(?u)\buv\s+python\s+install\b".matches(rows[j]) }
  false
}

pure actions(text: Str, policy: substitutes.Policy) -> List[Hit] {
  let rows = lines(text)
  let expression = rx"^\s*-?\s*uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)@"
  var action_map: Map[Str, Str] = {}
  for producer in policy.order {
    guard let entry = policy.producers.get(producer) else { continue }
    for action in entry.actions { action_map = action_map.set(casefold.fold(action), producer) }
  }

  let result: List[Hit] = collect {
    for index, row in rows {
      let groups = expression.captures(row)
      continue when groups.is_empty()
      let action = rx"\.+$".replace(groups[1], with: "")
      guard let producer = action_map.get(casefold.fold(action)) else { continue }
      continue when casefold.fold(action) == "astral-sh/setup-uv" and ! setup_supplies_python(rows, index)
      yield hit(index + 1, f"action '{action}'", producer)
    }
  }
  result
}

pure compiler_producer(policy: substitutes.Policy) -> Result[Str?, Error] {
  for manager in ["apk", "apt", "dnf", "pacman"] {
    if let name = substitutes.package_producer("gcc", manager, policy)? { return Ok(name) }
  }

  Ok(null)
}

pure compiler_hits(line: Str, policy: substitutes.Policy) -> Result[List[Hit], Error] {
  guard let producer = compiler_producer(policy)? else { return Ok([]) }
  let pattern = rx"""(?u)(CC|CXX|HOSTCC|HOSTCXX|CMAKE_C_COMPILER|CMAKE_CXX_COMPILER)[ \t]*(?:[:?+]?=|:[ \t])[ \t]*["']?((?:[\w.]+-)*(?:gcc|g\+\+)(?:-\d+)?)"""
  let source = bytes.from_text(line)
  let result = collect {
    for found in pattern.find(line) {
      let before = source[..found.start] as Str
      continue when ! before.ends_with("-D") and rx"(?u)[\w-]$".matches(before)
      let after = source[found.end..] as Str
      continue when after != "" and ! rx"""(?u)^["'\s;)]""".matches(after)
      let groups = pattern.captures(found.text)
      yield hit(0, f"compiler setting '{groups[1]}={groups[2]}'", producer)
    }
  }
  Ok(result)
}

pure wrapper_hits(line: Str, policy: substitutes.Policy) -> List[Hit] {
  let pattern = rx"""(?u)\b(?:RUSTC_WRAPPER|rustc-wrapper)\s*[:=]\s*["']?([^\s"']+)"""
  collect {
    for found in pattern.find(line) {
      let raw = pattern.captures(found.text)[1].trim().split("/")[-1]
      let name = if raw.ends_with(".exe") { raw[..raw.byte_len() - 4] } else { raw }
      if let result = substitutes.manifest_producer(name, "cargo", policy) {
        yield hit(0, f"rustc-wrapper '{name}'", result.producer)
      }
    }
  }
}

pure url_hits(line: Str, policy: substitutes.Policy) -> List[Hit] {
  let pattern = rx"""https?://[^\s'"`<>()\[\]{}|\\^]+"""
  let parse = rx"(?i)^https?://(?:[^/@]*@)?(\[[^]]+\]|[^/:?#]+)(?::[0-9]*)?([^?#]*)"
  var result: List[Hit] = []
  for located in pattern.find(line) {
    let raw = rx"""[.,;:!?)"']+$""".replace(located.text, with: "")
    let groups = parse.captures(raw)
    continue when groups.is_empty()
    var host = casefold.fold(groups[1])
    if host.starts_with("[") and host.ends_with("]") { host = host[1..host.byte_len() - 1] }
    let suffix = rx"^/+".replace(groups[2], with: "")
    var combined = host + (if suffix == "" { "" } else { "/" + suffix })
    if combined.ends_with(".git") { combined = combined[..combined.byte_len() - 4] }
    for producer in policy.order {
      guard let entry = policy.producers.get(producer) else { continue }
      for prefix in entry.urls {
        let wanted = rx"/+$".replace(casefold.fold(prefix), with: "")
        if combined == wanted or combined.starts_with(wanted + "/") {
          result += [hit(0, f"URL '{raw}'", producer)]
          break
        }
      }
    }
  }

  result
}

## Find upstream acquisitions on one command surface with original line numbers.
export pure file_hits(kind: Str, text: Str, policy: substitutes.Policy) -> Result[List[Hit], Error] {
  let values = installs.assignments(text)
  var result: List[Hit] = if kind == "workflow" { actions(text, policy) } else { [] }
  for line in installs.logical_lines(text) {
    let found: List[Hit] = collect {
      for install in installs.system_package_installs(line.text, values) {
        if let producer = substitutes.package_producer(install.name, install.manager, policy)? {
          yield hit(
            0,
            f"package '{install.name}' installed by {install.manager}",
            producer,
            manager: install.manager,
            package: install.name,
          )
        }
      }

      yield @manifest_commands(line.text, values, policy)
      yield @wrapper_hits(line.text, policy)
      yield @compiler_hits(line.text, policy)?
      yield @url_hits(line.text, policy)
      if rx"(?u)\buv\s+python\s+install\b".matches(line.text) {
        yield hit(0, "command 'uv python install'", uv_producer(policy))
      }
    }
    for item in found { result += [{...item, line: line.line}] }
  }

  var deduped: List[Hit] = []
  for item in result {
    if [old for old in deduped if old.line == item.line and old.label == item.label and old.producer == item.producer].is_empty() {
      deduped += [item]
    }
  }

  var ordered: List[Hit] = []
  for item in deduped {
    var i = 0
    while i < ordered.len() and (ordered[i].line < item.line or (ordered[i].line == item.line and ordered[i].label <= item.label)) {
      i += 1
    }

    ordered = [@ordered[..i], item, @ordered[i..]]
  }

  Ok(ordered)
}

## Find owned rustc wrappers and GCC linkers in Cargo config files.
export pure cargo_config_hits(text: Str, policy: substitutes.Policy) -> Result[List[Hit], Error] {
  let decoded = codec.decode("toml", text) ?? { |_| return Ok([]) }
  let doc = object(decoded)
  let linkers: List[Hit] = collect {
    if let producer = compiler_producer(policy)? {
      for entry in object(field(doc, "target")) {
        let target = object(entry.value)
        guard let linker = field(target, "linker").require(Str) else { continue }
        let basename = linker.trim().split("/")[-1]
        continue unless rx"(?u)^(?:[\w.]+-)*gcc(?:-\d+)?$".matches(basename)
        yield hit(dep_line(text, linker, ""), f"Cargo linker '{basename}'", producer)
      }
    }
  }
  let build = object(field(doc, "build"))
  guard let wrapper = field(build, "rustc-wrapper").require(Str) else { return Ok(linkers) }
  let raw = rx"""^['"]+|['"]+$""".replace(wrapper.trim(), with: "")
  let base = raw.split("/")[-1]
  let name = if base.ends_with(".exe") { base[..base.byte_len() - 4] } else { base }
  return Ok(linkers) when name == ""
  guard let result = substitutes.manifest_producer(name, "cargo", policy) else { return Ok(linkers) }
  Ok([hit(dep_line(text, name, raw), f"rustc-wrapper '{name}'", result.producer), @linkers])
}

## One text surface or an operational read error.
export type Surface = {path: Str, kind: Str, text: Str}

pure path_order(value: Path) -> Str { f"{value}" }

proc enumerate(root: Path, directory: Path) [fs, error] -> Result[List[Surface], Error] {
  guard let visible = directory.glob("*") else { return Ok([]) }
  guard let hidden = directory.glob(".*") else { return Ok([]) }
  let children = [@visible, @hidden] |> sort-by(path_order) |> collect()
  var result: List[Surface] = []
  var directories = []
  for entry in children {
    continue when entry.is_symlink() ?? false
    if entry.is_dir() ?? false {
      if entry.name() not in ignored { directories += [entry] }
      continue
    }

    continue unless entry.is_file() ?? false
    let relative = f"{entry.relative_to(root)}"
    guard let kind = surface_kind(relative) else { continue }
    let read = entry.read_bytes()
    if let Err(problem) = read {
      result += [Surface(path: relative, kind: "error", text: problem.message)]
      continue
    }

    let raw = read?
    guard let source = raw.utf8() else { continue }
    result += [Surface(path: relative, kind:, text: source)]
  }

  for child in directories { result += enumerate(root, child)? }
  Ok(result)
}

## Walk install, workflow and manifest files without following symlinks or ignored directories.
export proc surface_files(root: Path) [fs, error] -> Result[List[Surface], Error] { enumerate(root, root) }

pure finding_at(
  repository: Str,
  path: Str,
  line: Int?,
  message: Str,
  fixable: Bool = false,
  kind: Str = "violation",
) -> finding.Finding {
  let base = finding.finding(repository, id, path, message, kind:, fixable:)
  {...base, line: line}
}

pure exemptions(policy: substitutes.Policy, repository: Str) -> Map[Str, substitutes.Exemption] {
  for entry in policy.exempt {
    if casefold.fold(entry.key) == casefold.fold(repository) {
      return {[casefold.fold(item.producer)]: item for item in entry.value}
    }
  }

  {}
}

pure canonical(policy: substitutes.Policy, name: Str) -> Str {
  for item in policy.order { return item when casefold.fold(item) == casefold.fold(name) }
  name
}

pure semantic(repository: Str, policy: substitutes.Policy, known: List[Str], owned: Set[Str]) -> List[finding.Finding] {
  let ordered = known |> sort-by(casefold.fold) |> collect()
  return [] when ! ordered.is_empty() and ordered[0] != repository
  var result: List[finding.Finding] = [
    finding_at(repository, policy_relative, null, f"owned-substitutes producer {name} is not an owned-tools producer")
    for name in policy.order
    if casefold.fold(name) not in owned
  ]
  for entry in policy.exempt {
    let name = entry.key
    if name.split("/").len() != 2 {
      result += [
        finding_at(
          repository,
          policy_relative,
          null,
          f"exempt {ownedpolicy.repr(name)} is not an OWNER/REPO catalog key",
        ),
      ]
      continue
    }

    if ! known.is_empty() and name not in known {
      result += [
        finding_at(
          repository,
          policy_relative,
          null,
          f"owned-substitutes exempts {name}, which is not an active catalog repository",
        ),
      ]
    }

    for item in entry.value {
      if [key for key in policy.order if casefold.fold(key) == casefold.fold(item.producer)].is_empty() {
        result += [
          finding_at(repository, policy_relative, null, f"exempt.{name} names unknown producer {item.producer}"),
        ]
      }
    }
  }

  result
}

pure docker_path(path: Str) -> Bool {
  let name = casefold.fold(path.split("/")[-1])
  name.starts_with("dockerfile") or name.starts_with("containerfile") or name.ends_with(".dockerfile")
}

proc catalog_data(file: Path) [fs, error] -> Result[Object, Error] {
  codec.decode("toml", file.read_text()?)?.require()
}

proc policy_paths() [env] -> Path { fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}" }

## Check the owned-tool substitution rule in one repository.
export proc check(root: Path, repository: Str) [fs, env, error] -> Result[List[finding.Finding], Error] {
  let catalog_path = policy_paths()
  let policy_file = catalog_path.parent() / "policy/owned-substitutes.toml"
  guard let policy = substitutes.load(policy_file) else { |problem|
    return Ok([finding_at(repository, policy_relative, null, problem.message, kind: "operational")])
  }
  let owned_result = try {
    let owned_policy = ownedpolicy.load(catalog_path.parent() / "policy/owned-tools.toml")?
    let doc = catalog_data(catalog_path)?
    let rows = which.catalogued(doc)?
    let known = [entry.value.id for entry in rows if entry.value.managed]
    var producers: Set[Str] = set.from([casefold.fold(item.repo) for item in owned_policy.producers])
    for name in known {
      if casefold.fold(name.split("/")[0]) in set.from([casefold.fold(owner) for owner in owned_policy.owners]) {
        producers = producers.add(casefold.fold(name))
      }
    }

    {known, producers}
  }
  guard let registry = owned_result else { |problem|
    return Ok([finding_at(repository, owned_relative, null, problem.message, kind: "operational")])
  }
  var result = semantic(repository, policy, registry.known, registry.producers)
  var reported: List[finding.Finding] = []
  let exempt = exemptions(policy, repository)
  var suppressed: Set[Str] = set.empty()
  let context = owned_python.context(root)?
  var image_error = false
  for surface in surface_files(root)? {
    if surface.kind == "error" {
      result += [finding_at(repository, surface.path, null, surface.text, kind: "operational")]
      continue
    }

    let filename = surface.path.split("/")[-1]
    let hits = if surface.kind.starts_with("manifest:") {
      manifest_hits(surface.kind, filename, surface.text, policy)
    } else if surface.kind == "cargo-config" {
      cargo_config_hits(surface.text, policy)?
    } else {
      file_hits(surface.kind, surface.text, policy)?
    }
    var workflow_rewrite: owned_python.Rewrite? = null
    var docker_rewrite: owned_dockerfile.Rewrite? = null
    if surface.kind == "workflow" {
      if let ctx = context { workflow_rewrite = owned_python.rewrite_workflow(surface.text, ctx) }
    } else if surface.kind == "text" and docker_path(surface.path) {
      let planned = try {
        if let ctx = owned_dockerfile.context(repository, policy)? {
          owned_dockerfile.rewrite(surface.text, ctx)?
        } else {
          null
        }
      }
      if let Err(problem) = planned {
        if ! image_error {
          result += [finding_at(repository, image_relative, null, problem.message, kind: "operational")]
          image_error = true
        }
      } else {
        docker_rewrite = planned?
      }
    }

    for item in hits {
      let key = casefold.fold(item.producer)
      continue when key == casefold.fold(repository)
      if key in exempt {
        suppressed = suppressed.add(key)
        continue
      }

      let producer = canonical(policy, item.producer)
      let remedy = if surface.kind.starts_with("manifest:") {
        f"depend on {producer}'s package instead of the upstream one"
      } else {
        f"acquire it through {hint} instead of the upstream install"
      }
      var fixable = false
      if let rewrite = workflow_rewrite {
        fixable = item.line in rewrite.install_lines or item.line in rewrite.setup_lines
      } else if let rewrite = docker_rewrite {
        if item.manager == "apk" {
          if let package = item.package {
            fixable = ! [row for row in rewrite.removed if row.line == item.line and row.package == casefold.fold(
              package,
            )].is_empty()
          }
        }
      }

      reported += [
        finding_at(
          repository,
          surface.path,
          item.line,
          f"{item.label} duplicates owned producer {producer}; {remedy}",
          fixable:,
        ),
      ]
    }

    if let rewrite = docker_rewrite {
      for line in (rewrite.prepended.to_list() |> sort |> collect()) {
        reported += [
          finding_at(
            repository,
            surface.path,
            line,
            "ENV PATH puts /opt/laputa/bin before the base image's PATH, so the owned-tools image shadows packages the stage still installs; append it with ENV PATH=$PATH:/opt/laputa/bin",
            fixable: true,
          ),
        ]
      }

      for line in (rewrite.stale.to_list() |> sort |> collect()) {
        reported += [
          finding_at(
            repository,
            surface.path,
            line,
            "Takes the owned-tools image at a digest fleet policy no longer approves; repin it to the digest in fleet/policy/owned-tools-image.toml",
            fixable: true,
          ),
        ]
      }
    }
  }

  for entry in exempt {
    if entry.key not in suppressed {
      reported += [
        finding_at(
          repository,
          policy_relative,
          null,
          f"stale exemption for producer {entry.value.producer}: it matches no finding in this repository; remove it or restore the install it was granted for",
        ),
      ]
    }
  }

  Ok(result + reported)
}

## Plan safe workflow and container rewrites, locking changed workflows in scratch.
export proc plan(root: Path, repository: Str) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let catalog = policy_paths()
  guard let policy = substitutes.load(catalog.parent() / "policy/owned-substitutes.toml") else { return Ok({}) }
  let exempt = exemptions(policy, repository)
  let producer = casefold.fold(uv_producer(policy))
  let files = surface_files(root)?
  var changes: Map[Str, Str] = {}
  if producer != casefold.fold(repository) and producer not in exempt {
    if let ctx = owned_python.context(root)? {
      if let lock_changes = owned_python.lock_plan_checked(root, ctx)? {
        var rewrites: Map[Str, Str] = {}
        for surface in files {
          continue unless surface.kind == "workflow"
          if let rewrite = owned_python.rewrite_workflow(surface.text, ctx) {
            if rewrite.text != surface.text { rewrites = rewrites.set(surface.path, rewrite.text) }
          }
        }

        if ! rewrites.is_empty() {
          changes = rewrites
          for entry in lock_changes { changes = changes.set(entry.key, entry.value) }
        }
      }
    }
  }

  for surface in files {
    continue unless surface.kind == "text" and docker_path(surface.path)
    let attempted = try {
      if let ctx = owned_dockerfile.context(repository, policy)? {
        owned_dockerfile.rewrite(surface.text, ctx)?
      } else {
        null
      }
    }
    if let Ok(rewrite) = attempted {
      if let value = rewrite { if value.text != surface.text { changes = changes.set(surface.path, value.text) } }
    }
  }

  workflow_plan.lock(root, changes)
}
