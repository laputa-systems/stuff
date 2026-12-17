##! Cargo consumer pins and release handoff plans.
use audit_cargo as cargo
use audit_manifests as common
use audit_sandbox as sandbox
use casefold
use finding
use handoff_model as model

type Object = Map[Str, Any]

type Pin = {source: model.CrateSource?, requirement: Str?, package: Str?, rev: Str?, inline: Bool}

type Dependency = {manifest: Str, table: List[Str], key: Str, pin: Pin}

type Locked = {name: Str, version: Str, source: Str}

type Stale = {entry: Locked, target: Str}

pure short(value: Str) -> Str { if value.count_chars() > 12 { value[..12] } else { value } }

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure text(value: Any) -> Str? { if let Ok(found) = value.require(Str) { found } else { null } }

pure git_url(value: Str) -> Str { casefold.fold(rx"\.git$".replace(rx"/$".replace(value.trim(), with: ""), with: "")) }

pure index_key(value: Str) -> Str {
  casefold.fold(rx"/+$".replace(rx"^(?:sparse\+)?(?:registry\+)?".replace(value, with: ""), with: ""))
}

pure dep(key: Str, raw: Any, producer: model.Producer, registries: Map[Str, Str]) -> Result[Pin?, Error] {
  if let Ok(requirement) = raw.require(Str) {
    guard let name = producer.packages.get(common.normalize_rust(key)) else { return Ok(null) }
    return Ok(null) unless producer.publishes_to_crates_io
    return Ok(Pin(source: model.CrateSource(name:, index: null), requirement:, package: null, rev: null, inline: false))
  }

  guard let spec = raw.require(Object) else { return Ok(null) }
  return Ok(null) when field(spec, "workspace") == true
  guard let package = text(spec.get("package") ?? key) else { return Ok(null) }
  if let git = text(field(spec, "git")) {
    guard let rev = text(field(spec, "rev")) else { return Ok(null) }
    return Ok(null) unless git_url(git) == casefold.fold("https://github.com/" + producer.repository)
    return Ok(Pin(source: null, requirement: null, package:, rev:, inline: true))
  }

  return Ok(null) when "path" in spec
  guard let name = producer.packages.get(common.normalize_rust(package)) else { return Ok(null) }
  guard let requirement = text(field(spec, "version")) else { return Ok(null) }
  let raw_alias = field(spec, "registry")
  if raw_alias == null {
    return Ok(null) unless producer.publishes_to_crates_io
    return Ok(Pin(source: model.CrateSource(name:, index: null), requirement:, package: null, rev: null, inline: true))
  }

  guard let alias = text(raw_alias) else { fail "Cargo registry has no configured index" }
  guard let index = registries.get(alias) else { fail f"Cargo registry '{alias}' has no configured index" }
  Ok(Pin(source: model.CrateSource(name:, index:), requirement:, package: null, rev: null, inline: true))
}

proc dependencies(root: Path, producer: model.Producer) -> Result[List[Dependency], Error] {
  var registries: Map[Str, Str] = {}
  let config = root / ".cargo/config.toml"
  if (config.is_file() ?? false) and ! (config.is_symlink() ?? false) {
    let decoded = object(codec.decode("toml", config.read_text()?)?)
    for {key, value} in object(field(decoded, "registries")) {
      if let index = text(field(object(value), "index")) { registries = registries.set(key, index) }
    }
  }

  var result: List[Dependency] = []
  for manifest in cargo.manifests(root)? {
    let relative = f"{manifest.relative_to(root)}"
    let source = manifest.read_text()?
    let document = object(codec.decode("toml", source)?)
    var paths: List[List[Str]] = [
      ["dependencies"],
      ["dev-dependencies"],
      ["build-dependencies"],
      ["workspace", "dependencies"],
    ]
    let targets = object(field(document, "target"))
    let target_keys = toml.declared_keys(source, path: ["target"]) ?? targets.keys()
    for target in target_keys {
      for kind in ["dependencies", "dev-dependencies", "build-dependencies"] { paths += [["target", target, kind]] }
    }

    let patches = object(field(document, "patch"))
    let patch_keys = toml.declared_keys(source, path: ["patch"]) ?? patches.keys()
    for patch in patch_keys { paths += [["patch", patch]] }
    for table_path in paths {
      var value: Any = document
      for part in table_path { value = field(object(value), part) }
      let table = object(value)
      continue when table.is_empty()
      let keys = toml.declared_keys(source, path: table_path) ?? table.keys()
      for key in keys {
        if let pin = dep(key, field(table, key), producer, registries)? {
          result += [Dependency(manifest: relative, table: table_path, key:, pin:)]
        }
      }
    }
  }

  Ok(result)
}

## Discover the Cargo pins belonging to a producer.
export proc pins(root: Path, producer: model.Producer) [fs, error] -> Result[model.Pins, Error] {
  var crates: List[model.CrateSource] = []
  var kinds: Set[Str] = set.empty()
  for dependency in dependencies(root, producer)? {
    if let source = dependency.pin.source {
      if source not in crates { crates += [source] }
    } else {
      kinds = kinds.add("cargo-git")
    }
  }

  Ok(model.Pins(crates:, kinds:))
}

pure released_version(handoff: model.Handoff, source: model.CrateSource) -> Result[Str, Error] {
  for item in handoff.crate_versions { return Ok(item.version) when item.source == source }
  fail f"no release of {source.name} on {source.index ?? "sparse+https://index.crates.io/"} was resolved"
}

proc lock_directories(root: Path) -> Result[List[Path], Error] {
  var dirs = []
  for manifest in cargo.manifests(root)? {
    let directory = manifest.parent()
    let lock = directory / "Cargo.lock"
    if (lock.is_file() ?? false) and ! (lock.is_symlink() ?? false) {
      let relative = f"{directory.relative_to(root)}"
      if relative not in dirs { dirs += [relative] }
    }
  }

  Ok([root / value for value in dirs |> sort |> collect()])
}

proc locked(file: Path) -> Result[List[Locked], Error] {
  let document = object(codec.decode("toml", file.read_text()?)?)
  let packages = field(document, "package").require(List[Any]) ?? []
  Ok(
    collect {
      for item in packages {
        let row = object(item)
        guard let name = text(field(row, "name")) else { continue }
        guard let version = text(field(row, "version")) else { continue }
        guard let source = text(field(row, "source")) else { continue }
        yield Locked(name:, version:, source:)
      }
    },
  )
}

pure git_revision(source: Str, producer: model.Producer) -> Str? {
  return null unless source.starts_with("git+")
  let parts = source[4..].split("#")
  let location = parts[0].split("?")
  return null unless git_url(location[0]) == casefold.fold("https://github.com/" + producer.repository)
  return null when location.len() < 2
  let params = location[1..].join("?").split("&")
  var has_rev = false
  for row in params {
    let pair = row.split("=")
    let key = pair[0].percent_decode(plus_as_space: true) ?? pair[0]
    let value = if pair.len() > 1 { pair[1..].join("=") } else { "" }
    if key == "rev" and value != "" { has_rev = true }
  }

  return null unless has_rev
  if parts.len() > 1 { parts[1..].join("#") } else { "" }
}

pure version_parts(value: Str) -> List[Str] {
  var raw = value.trim()
  if raw.starts_with("v") { raw = raw[1..] }
  if raw.starts_with("V") { raw = raw[1..] }
  raw = raw.split("+")[0].split("-")[0]
  let result: List[Str] = collect {
    for part in raw.split(".") {
      let groups = rx"^([0-9]+)".captures(part)
      break when groups.is_empty()
      let number = rx"^0+".replace(groups[1], with: "")
      yield if number == "" { "0" } else { number }
    }
  }
  if result.is_empty() { ["0"] } else { result }
}

pure outdated(left: Str, right: Str) -> Bool {
  let a = version_parts(left)
  let b = version_parts(right)
  let common = if a.len() < b.len() { a.len() } else { b.len() }
  for index in range(common) {
    guard a[index].count_chars() == b[index].count_chars() else {
      return a[index].count_chars() < b[index].count_chars()
    }
    return a[index] < b[index] when a[index] != b[index]
  }

  a.len() < b.len()
}

pure stale(entries: List[Locked], handoff: model.Handoff, deps: List[Dependency]) -> Result[List[Stale], Error] {
  var result: List[Stale] = []
  for entry in entries {
    if let revision = git_revision(entry.source, handoff.producer) {
      if revision != handoff.revision { result += [Stale(entry:, target: handoff.revision)] }
      continue
    }

    var seen: List[model.CrateSource] = []
    for dependency in deps {
      guard let source = dependency.pin.source else { continue }
      continue when source in seen
      seen += [source]
      let version = released_version(handoff, source)?
      let matches_source = if source.index == null {
        entry.source == "registry+https://github.com/rust-lang/crates.io-index"
      } else {
        index_key(entry.source) == index_key(source.index)
      }
      let accepted = [
        d
        for d in deps
        if d.pin.source == source and cargo.req_satisfies(d.pin.requirement, entry.version)
      ]
      if common.normalize_rust(entry.name) == common.normalize_rust(source.name) and matches_source and outdated(
        entry.version,
        version,
      ) and ! accepted.is_empty() {
        result += [Stale(entry:, target: version)]
      }
    }
  }

  Ok(result)
}

## Report stale Cargo manifest pins and resolved lockfile entries.
export proc findings(
  root: Path,
  repository: Str,
  handoff: model.Handoff,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let deps = dependencies(root, handoff.producer)?
  let result: List[finding.Finding] = collect {
    for dependency in deps {
      let pin = dependency.pin
      var message = null
      if let rev = pin.rev {
        if rev != handoff.revision {
          message = f"{dependency.manifest} pins {pin.package ?? ""} at {short(rev)}; {handoff.producer.repository} released {short(handoff.revision)}"
        }
      } else if let source = pin.source {
        let version = released_version(handoff, source)?
        if ! cargo.req_satisfies(pin.requirement, version) {
          message = f"{dependency.manifest} requires {source.name} {pin.requirement ?? ""}; {handoff.producer.repository} released {version}"
        }
      }

      if let value = message {
        yield finding.finding(repository, "release-handoff", dependency.manifest, value, fixable: true)
      }
    }

    for directory in lock_directories(root)? {
      let file = directory / "Cargo.lock"
      let relative = f"{file.relative_to(root)}"
      for item in stale(locked(file)?, handoff, deps)? {
        let shown = if rx"^[0-9a-f]{40}$".matches(item.target) { item.target[..12] } else { item.target }
        yield finding.finding(
          repository,
          "release-handoff",
          relative,
          f"{relative} locks {item.entry.name} {item.entry.version}; {handoff.producer.repository} released {shown}",
          fixable: true,
        )
      }
    }
  }
  Ok(result)
}

pure moved(requirement: Str, version: Str) -> Result[Str, Error] {
  let found = rx"(?u)^(=|\^|~)?\s*(\d+(?:\.\d+){0,2})$".captures(requirement.trim())
  fail f"cannot move Cargo requirement '{requirement}' to {version}" when found.is_empty()
  let operator = found[1]
  return Ok(operator + version) when operator == "=" or ! rx"(?u)^\d+\.\d+\.\d+$".matches(version)
  Ok(operator + version.split(".")[..found[2].split(".").len()].join("."))
}

# Cargo exposes this conflict only in its human-readable diagnostic. Keep that
# foreign-text boundary here, returning the one retryable blocker identity.
pure conflict_package(diagnostic: Str) -> Str? {
  let matched = rx"failed to select a version for `([^`]+)`".captures(diagnostic)
  if matched.is_empty() { null } else { matched[1] }
}

proc refresh_lock(directory: Path, handoff: model.Handoff, deps: List[Dependency]) {
  var attempted: List[Locked] = []
  var unlocked: Set[Str] = set.empty()
  loop {
    let pending = stale(locked(directory / "Cargo.lock")?, handoff, deps)?
    break when pending.is_empty()
    let item = pending[0]
    let entry = item.entry
    fail f"cargo update left {entry.name} {entry.version} in Cargo.lock" when entry in attempted
    attempted += [entry]
    let spec = entry.source.split("#")[0] + "#" + entry.name + "@" + entry.version
    let task = sandbox.UpgradeTask(
      directory:,
      argv: ["cargo", "update", "--package", spec, "--precise", item.target],
      tool: "cargo",
    )
    if let Err(problem) = sandbox.run_task(task, directory) {
      guard let blocker = conflict_package(problem.message) else { fail problem.message }
      fail problem.message when blocker in unlocked
      unlocked = unlocked.add(blocker)
      attempted = [candidate for candidate in attempted if candidate != entry]
      sandbox.run_task(
        sandbox.UpgradeTask(directory:, argv: ["cargo", "update", "--package", blocker], tool: "cargo"),
        directory,
      )
    }
  }

  Ok(())
}

## Build a manifest and lockfile plan in an isolated copy, without changing the checkout.
export proc plan(root: Path, handoff: model.Handoff) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let deps = dependencies(root, handoff.producer)?
  var edits: Map[Str, List[sandbox.EditTarget]] = {}
  for dependency in deps {
    let pin = dependency.pin
    var after = null
    var old = ""
    var suffix = []
    if let rev = pin.rev {
      if rev != handoff.revision {
        old = rev
        after = handoff.revision
        suffix = ["rev"]
      }
    } else if let source = pin.source {
      let version = released_version(handoff, source)?
      let requirement = pin.requirement ?? ""
      if ! cargo.req_satisfies(requirement, version) {
        old = requirement
        after = moved(requirement, version)?
        if pin.inline { suffix = ["version"] }
      }
    }

    if let next = after {
      let path = [@dependency.table, dependency.key, @suffix]
      let target = sandbox.EditTarget(path:, old:, new: next)
      edits = edits.set(dependency.manifest, [@edits.get(dependency.manifest) ?? [], target])
    }
  }

  var locks = [
    f"{(directory / "Cargo.lock").relative_to(root)}"
    for directory in lock_directories(root)?
    if ! stale(locked(directory / "Cargo.lock")?, handoff, deps)?.is_empty()
  ]
  return Ok({}) when edits.is_empty() and locks.is_empty()
  if ! locks.is_empty() and process.which("cargo") is Err(_) {
    fail "cargo is required to refresh Cargo.lock and was not found"
  }

  let temp = fs.tempdir()?
  defer { temp.close() }
  let work = temp.host_path()? / "handoff" / "sandbox" / root.name()
  sandbox.stage(root, work)
  for {key, value} in edits {
    let file = work / key
    let before = file.read_text()?
    file.write(sandbox.edit_manifest(before, value, key)?)
  }

  for relative in locks { refresh_lock((work / relative).parent(), handoff, deps) }
  var result: Map[Str, Str] = {}
  for relative in [@edits.keys(), @locks] {
    let updated = (work / relative).read_text()?
    if updated != (root / relative).read_text()? { result = result.set(relative, updated) }
  }

  Ok(result)
}
