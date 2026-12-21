##! Plan registry mirror inputs from repositories and isolated relocks.
use audit_sandbox as sandbox
use audit_upgrades
use fleet.intent
use mirror_locks as locks
use registry_report as registry
use typescript_stack

type Object = Map[Str, Any]

## One selected repository and its precomputed upgrade policy inputs.
export type Repository = {name: Str, root: Path, private: Bool, tags: List[Str], ignored: List[Str]}

## Configured source URLs, with null denoting the upstream default.
export type Sources = {cargo: Str?, npm: Str?, python: Str?}

## A uv lock excluded by its Python version constraint.
export type SkippedLockfile = {repository: Str, path: Str, requires_python: Str}

## A package deliberately held from publication.
export type Held = {package: locks.Package, reason: Str}

## Inputs and actionable packages for a mirror run.
export type Plan = {
  lockfiles: List[locks.Lockfile],
  missing: List[locks.Package],
  held: List[Held],
  failures: List[Str],
  skipped: List[SkippedLockfile],
}

## A deterministic offline substitute for one repository relock.
export type RelockOutcome = {repository: Str, work: Path?, error: Str?}

## A deterministic offline substitute for one pnpm executable relock.
export type PnpmOutcome = {version: Str, lockfile: locks.Lockfile?, error: Str?}

## Optional offline inputs; null opts into real isolated upgrade commands.
export type Fixtures = {relocks: List[RelockOutcome], pnpm: List[PnpmOutcome]}

type Work = {
  repository: Str,
  lockfiles: List[locks.Lockfile],
  pinned: Set[Str],
  skipped: List[SkippedLockfile],
  error: Str?,
}

type LockOrder = {ecosystem: Str, project: Str, path: Str}

type PackageOrder = {name: Str, version: Str}

const npm_upstream = "https://registry.npmjs.org/"
const pypi_upstream = "https://pypi.org/simple"
const pruned = [".git", ".work", ".venv", "node_modules", "target", "__pycache__", ".cargo-home"]

pure field(data: Object, name: Str) -> Any { intent.field(data, name) }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure eco_text(ecosystem: locks.Ecosystem) -> Str {
  if ecosystem == .Cargo { "cargo" } else if ecosystem == .Npm { "npm" } else { "pypi" }
}

pure lock_order(row: locks.Lockfile) -> LockOrder {
  LockOrder(ecosystem: eco_text(row.ecosystem), project: row.project, path: f"{row.path}")
}

pure package_order(item: locks.Package) -> PackageOrder { PackageOrder(name: item.name, version: item.version) }

## Select non-private, non-fork repositories which permit audit upgrades.
export pure eligible(repositories: List[Repository]) -> List[Repository] {
  [repo for repo in repositories if ! repo.private and "fork" not in repo.tags and "audit-upgrades" not in repo.ignored]
}

## Select ecosystems already using the mirror or eligible for registry-sources migration.
export pure mirrored_ecosystems(
  current: Sources,
  ignored: List[Str],
  policy: registry.Policy,
) -> List[locks.Ecosystem] {
  let moving = "registry-sources" not in ignored
  let result: List[locks.Ecosystem] = collect {
    if current.cargo == policy.cargo_source or (moving and current.cargo == null) { yield .Cargo }
    if current.npm == policy.npm_registry or (moving and (current.npm == null or current.npm == npm_upstream or current.npm == "https://registry.npmjs.org")) {
      yield .Npm
    }

    if current.python == policy.python_index or (moving and (current.python == null or current.python == pypi_upstream or current.python == "https://pypi.org/simple/")) {
      yield .Pypi
    }
  }
  result
}

pure unique_packages(items: List[locks.Package]) -> List[locks.Package] {
  var found: List[locks.Package] = []
  for item in items { if item not in found { found += [item] } }
  found
}

## Construct a final plan from discovered lockfiles and per-repository outcomes.
export pure assemble(
  lockfiles: List[locks.Lockfile],
  failures: List[Str],
  skipped: List[SkippedLockfile],
  served: List[locks.Served],
  holds: List[locks.Hold],
  approved_python: Map[Str, Str],
) -> Plan {
  let ordered = lockfiles |> sort-by(lock_order) |> collect()
  var wanted = unique_packages(
    [
      item
      for file in ordered
      for item in file.packages
    ],
  )
  if ! [file for file in ordered if file.ecosystem == .Pypi].is_empty() {
    wanted = unique_packages(
      wanted + [locks.Package(ecosystem: .Pypi, name: row.key, version: row.value) for row in approved_python],
    )
  }

  var missing: List[locks.Package] = []
  var held: List[Held] = []
  for package in wanted {
    continue when locks.is_served(package, served)
    let normalized = locks.package_key(package)
    let matches = [item for item in holds if item.package == normalized]
    if matches.is_empty() { missing += [package] } else { held += [Held(package:, reason: matches[0].reason)] }
  }

  let skipped_items = skipped |> sort |> collect()
  Plan(lockfiles: ordered, missing:, held:, failures: failures |> sort |> collect(), skipped: skipped_items)
}

## Lockfiles which contain at least one package still missing in the ecosystem.
export pure lockfiles_for(plan: Plan, ecosystem: locks.Ecosystem) -> List[locks.Lockfile] {
  [file for file in plan.lockfiles if file.ecosystem == ecosystem and ! [item for item in file.packages if item in plan.missing].is_empty()]
}

## Missing packages in deterministic name and version order.
export pure missing_in(plan: Plan, ecosystem: locks.Ecosystem) -> List[locks.Package] {
  [item for item in plan.missing if item.ecosystem == ecosystem] |> sort-by(package_order) |> collect()
}

pure held_order(row: Held) -> PackageOrder { package_order(row.package) }

## Held packages in deterministic name and version order.
export pure held_in(plan: Plan, ecosystem: locks.Ecosystem) -> List[Held] {
  [item for item in plan.held if item.package.ecosystem == ecosystem] |> sort-by(held_order) |> collect()
}

## Render the mirror plan's user-visible summary.
export pure summary(plan: Plan) -> List[Str] {
  var lines = []
  let ecosystems: List[locks.Ecosystem] = [.Cargo, .Npm, .Pypi]
  for ecosystem in ecosystems {
    let label = eco_text(ecosystem)
    let missing = missing_in(plan, ecosystem)
    if ! missing.is_empty() {
      lines += [f"{label}: {missing.len()} missing on stuff"]
      for item in missing { lines += [f"  {item.name} {item.version}"] }
    }

    let held = held_in(plan, ecosystem)
    if ! held.is_empty() {
      lines += [f"{label}: {held.len()} held, not published"]
      for item in held { lines += [f"  {item.package.name} {item.package.version}: {item.reason}"] }
    }
  }

  var unverified: Map[Str, List[locks.Package]] = {}
  for file in plan.lockfiles {
    if ! file.unverified.is_empty() {
      unverified = unverified.set(file.project, unique_packages((unverified.get(file.project) ?? []) + file.unverified))
    }
  }

  if ! unverified.is_empty() {
    lines += ["cargo: lockfile entries stuff cannot verify, left out of publication"]
    for project in (unverified.keys() |> sort |> collect()) {
      let packages = unverified.get(project)? |> sort-by(package_order) |> collect()
      let shown = if packages.len() < 5 { packages.len() } else { 5 }
      let names = [f"{item.name} {item.version}" for item in packages[..shown]].join(", ")
      let extra = if packages.len() > 5 { f", and {packages.len() - 5} more" } else { "" }
      lines += [f"  {project}: {packages.len()} without a Cargo.lock checksum, not published: {names}{extra}"]
    }
  }

  if lines.is_empty() { lines = ["stuff already serves every locked and upgradable version"] }
  if ! plan.skipped.is_empty() {
    lines += [f"pypi: {plan.skipped.len()} uv.lock skipped, requires-python excludes Python 3.15"]
    for item in plan.skipped { lines += [f"  {item.repository}: {item.path} ({item.requires_python})"] }
  }

  lines
}

pure toml_document(text: Str?) -> Object {
  guard let source = text else { return {} }
  let parsed = toml.decode(source) ?? { |_| return {} }
  object(parsed)
}

proc maybe_text(path: Path) -> Str? {
  return null unless path.is_file() ?? false
  if let Ok(text) = path.read_text() { text } else { null }
}

## Read the configured top-level Cargo, npm and Python registry sources.
export proc configured_sources(root: Path) [fs] -> Sources {
  let cargo_doc = toml_document(maybe_text(root / ".cargo/config.toml"))
  let sources = object(field(cargo_doc, "source"))
  let replacement = field(object(field(sources, "crates-io")), "replace-with").require(Str) ?? ""
  let cargo = field(object(field(sources, replacement)), "registry").require(Str)
  var npm = null
  if let text = maybe_text(root / ".npmrc") {
    for line in text.split("\n") {
      let stripped = line.trim()
      continue when stripped == "" or stripped.starts_with("#") or stripped.starts_with(";") or "=" not in stripped
      let pieces = stripped.split("=")
      let value = pieces[1..].join("=").trim()
      if pieces[0].trim() == "registry" and value != "" {
        npm = value
        break
      }
    }
  }

  var python = null
  for relative in ["uv.toml", "pyproject.toml"] {
    let doc = toml_document(maybe_text(root / relative))
    let section = if relative == "uv.toml" { doc } else { object(field(object(field(doc, "tool")), "uv")) }
    let indexes = field(section, "index").require(List[Any]) ?? []
    for raw in indexes {
      let entry = object(raw)
      if field(entry, "default") is true {
        if let Ok(url) = field(entry, "url").require(Str) {
          python = url
          break
        }
      }
    }

    break when python != null
  }

  Sources(cargo: if let Ok(value) = cargo { value } else { null }, npm:, python:)
}

pure wanted_file(name: Str, ecosystems: List[locks.Ecosystem]) -> Bool {
  ! [ecosystem for ecosystem in ecosystems if (name == "Cargo.lock" and ecosystem == .Cargo) or (name == "pnpm-lock.yaml" and ecosystem == .Npm) or (name == "uv.lock" and ecosystem == .Pypi)].is_empty()
}

pure path_order(path: Path) -> Str { f"{path}" }

proc walk(directory: Path, ecosystems: List[locks.Ecosystem]) -> Result[List[Path], Error] {
  guard let entries = fs.children(directory) else { return Ok([]) }
  let found: List[Path] = collect {
    for entry in entries {
      let file = entry.path
      if file.is_dir() ?? false {
        continue when file.name() in pruned or (file.is_symlink() ?? false)
        yield @walk(file, ecosystems)?
      } else if wanted_file(file.name(), ecosystems) and ! (file.is_symlink() ?? false) and (file.is_file() ?? false) {
        yield file
      }
    }
  }
  Ok(found |> sort-by(path_order) |> collect())
}

## Discover lockfiles using Git-visible paths, or a pruned full walk outside Git.
## Refuse non-UTF-8 Git paths rather than include ignored files through a fallback walk.
export proc lockfiles_in(
  root: Path,
  ecosystems: List[locks.Ecosystem],
) [fs, process, error] -> Result[List[Path], Error] {
  guard (root / ".git").exists() else { return walk(root, ecosystems) }
  let attempt = try { run.capture --bytes --timeout=120s git -C $root ls-files -z --cached --others --exclude-standard }
  guard let response = attempt else { return walk(root, ecosystems) }
  return walk(root, ecosystems) unless response.status.ok
  let output = response.stdout.utf8() ?? { |_| fail "cannot inspect Git-visible paths that are not UTF-8" }
  let found: List[Path] = collect {
    for relative in set.from(output.split("\0")) {
      continue when relative == ""
      let parts = relative.split("/")
      continue when ! [part for part in parts[..parts.len() - 1] if part in pruned].is_empty()
      let file = root / relative
      continue unless wanted_file(file.name(), ecosystems)
      yield file when (file.is_file() ?? false) and ! (file.is_symlink() ?? false)
    }
  }
  Ok(found |> sort-by(path_order) |> collect())
}

## Construct the stable project label used by mirror publication.
export pure project_id(repository: Str, root: Path, file: Path) -> Str {
  let relative = f"{file.parent().relative_to(root)}"
  let base = repository.replace("/", with: "-")
  if relative == "." { base } else { base + "-" + relative.replace("/", with: "-") }
}

## Collect exact packageManager pnpm release pins beside visible pnpm locks.
export proc pinned_pnpm_versions(
  root: Path,
  ecosystems: List[locks.Ecosystem],
) [fs, process, error] -> Result[Set[Str], Error] {
  var versions: Set[Str] = set.empty()
  for lock in lockfiles_in(root, ecosystems)? {
    continue unless lock.name() == "pnpm-lock.yaml"
    guard let text = maybe_text(lock.parent() / "package.json") else { continue }
    let data = codec.decode("json", text) ?? { |_| continue }
    let manager = field(object(data), "packageManager").require(Str) ?? ""
    let matched = rx"^pnpm@([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)(?:\+.*)?$".captures(manager)
    if ! matched.is_empty() { versions = versions.add(matched[1]) }
  }

  Ok(versions)
}

proc read_lock(
  repository: Str,
  tree: Path,
  path: Path,
  policy: registry.Policy,
  scratch: Path,
) -> Result[locks.Lockfile, Error] {
  let text = path.read_text()?
  let project = project_id(repository, tree, path)
  if path.name() == "Cargo.lock" {
    let checked = locks.cargo_check(text)?
    if let content = checked.verified_text {
      let digest = hash.sha256(bytes.from_text(f"{path}")).hex()[..16]
      let dest = scratch / "verified-cargo-locks" / digest / "Cargo.lock"
      dest.parent().mkdir()
      dest.write_atomic(content)
      return Ok(
        locks.Lockfile(ecosystem: .Cargo, project:, path: dest, packages: checked.packages, unverified: checked.unverified),
      )
    }

    return Ok(locks.Lockfile(ecosystem: .Cargo, project:, path:, packages: checked.packages, unverified: []))
  }

  if path.name() == "uv.lock" {
    return Ok(locks.Lockfile(ecosystem: .Pypi, project:, path:, packages: locks.parse_uv_lock(text)?, unverified: []))
  }

  Ok(
    locks.Lockfile(
      ecosystem: .Npm,
      project:,
      path:,
      packages: locks.parse_pnpm_lock(text, [policy.npm_registry, npm_upstream])?,
      unverified: [],
    ),
  )
}

proc relock(repo: Repository, work: Path, policy: registry.Policy) -> Result[Bool, Error] {
  let tasks = sandbox.tasks(repo.root, repo.tags)?
  var changes: Map[Str, Str] = {}
  if ! [task for task in tasks if task.tool == "cargo"].is_empty() {
    changes = audit_upgrades.inspect(repo.root, repo.name, repo.tags, repo.ignored, true)?.upgrades
  }

  let held = audit_upgrades.held_npm(repo.ignored, typescript_stack.frontend_versions(repo.name)?)
  sandbox.upgrade(repo.root, repo.tags, work, true, changes, pypi_upstream, policy.npm_registry, held)
}

proc repo_work(repo: Repository, policy: registry.Policy, scratch: Path, fixtures: Fixtures?) -> Result[Work, Error] {
  fail "checkout is missing; run repomod sync" unless repo.root.is_dir() ?? false
  let selected = mirrored_ecosystems(configured_sources(repo.root), repo.ignored, policy)
  if selected.is_empty() {
    return Ok(Work(repository: repo.name, lockfiles: [], pinned: set.empty(), skipped: [], error: null))
  }

  let pinned = pinned_pnpm_versions(repo.root, selected)?
  var trees = [repo.root]
  var relock_error = null
  let work = scratch / hash.sha256(bytes.from_text(repo.name)).hex() / "sandbox" / repo.root.name()
  if fixtures == null {
    let result = relock(repo, work, policy)
    if let Ok(changed) = result {
      if changed { trees += [work] }
    } else if let Err(problem) = result {
      relock_error = "upstream relock failed: " + problem.message
    }
  } else {
    let outcomes = [value for value in fixtures.relocks if value.repository == repo.name]
    fail f"missing offline relock result for {repo.name}" when outcomes.is_empty()
    let result = outcomes[0]
    if let issue = result.error {
      relock_error = "upstream relock failed: " + issue
    } else if let tree = result.work {
      trees += [tree]
    }
  }

  var parsed: List[locks.Lockfile] = []
  var skipped: List[SkippedLockfile] = []
  for tree in trees {
    for path in lockfiles_in(tree, selected)? {
      if path.name() == "uv.lock" {
        let relative = f"{path.relative_to(tree)}"
        let text = path.read_text() ?? { fail f"{relative}: " + .message }
        let requires = locks.uv_lock_requires_python(text) ?? { fail f"{relative}: " + .message }
        if requires != null and ! locks.admits_fleet_python(requires) {
          let item = SkippedLockfile(repository: repo.name, path: relative, requires_python: requires)
          if item not in skipped { skipped += [item] }
          continue
        }
      }

      parsed += [read_lock(repo.name, tree, path, policy, scratch)?]
    }
  }

  Ok(Work(repository: repo.name, lockfiles: parsed, pinned:, skipped:, error: relock_error))
}

type RepositoryResult = {repository: Str, work: Work?, error: Str?}

proc one_repository(repo: Repository, policy: registry.Policy, scratch: Path, fixtures: Fixtures?) -> RepositoryResult {
  let result = repo_work(repo, policy, scratch, fixtures)
  if let Ok(work) = result {
    RepositoryResult(repository: repo.name, work:, error: null)
  } else if let Err(problem) = result {
    RepositoryResult(repository: repo.name, work: null, error: problem.message)
  } else {
    RepositoryResult(repository: repo.name, work: null, error: "unknown error")
  }
}

proc pnpm_lock(version: Str, scratch: Path) -> Result[locks.Lockfile, Error] {
  let directory = scratch / f"pnpm-exe-{version}"
  directory.mkdir()
  let manifest: Object = {name: "pnpm-exe", private: true, dependencies: {"@pnpm/exe": version}}
  (directory / "package.json").write_atomic(codec.encode("json", manifest)?)
  let task = sandbox.UpgradeTask(
    directory:,
    argv: ["pnpm", "install", "--lockfile-only", "--ignore-scripts", "--registry=" + npm_upstream],
    tool: "pnpm",
  )
  sandbox.run_task(task, scratch)
  let path = directory / "pnpm-lock.yaml"
  let packages = locks.parse_pnpm_lock(path.read_text()?, [npm_upstream])?
  Ok(locks.Lockfile(ecosystem: .Npm, project: f"pnpm-exe-{version}", path:, packages:, unverified: []))
}

pure path_inside(candidate: Path, root: Path) -> Bool {
  let child = f"{candidate}"
  let parent = f"{root}"
  return child.starts_with("/") when parent == "/"
  child == parent or child.starts_with(parent + "/")
}

proc validate_scratch(scratch: Path, repositories: List[Repository]) {
  fail f"scratch directory must already exist: {scratch}" unless scratch.is_dir() ?? false
  let absolute = path.absolute(scratch).normalize()
  let canonical = scratch.resolve()?
  fail f"scratch directory resolves through a symlink: {scratch}" unless absolute == canonical
  for repo in repositories {
    continue unless repo.root.exists() ?? false
    let checkout = repo.root.resolve()?
    fail f"scratch directory overlaps checkout: {repo.name}" when path_inside(canonical, checkout) or path_inside(
      checkout,
      canonical,
    )
  }

  Ok(())
}

## Plan mirror inputs; non-null fixtures replace all networked relocks with offline outcomes.
export proc plan(
  repositories: List[Repository],
  policy: registry.Policy,
  served: List[locks.Served],
  scratch: Path,
  workers: Int,
  holds: List[locks.Hold],
  approved_python: Map[Str, Str],
  fixtures: Fixtures?,
) [fs, net, process, env, time, error, io] -> Result[Plan, Error] {
  validate_scratch(scratch, repositories)
  let maximum = if repositories.is_empty() { 1 } else { repositories.len() }
  let jobs = if workers < 1 { 1 } else if workers > maximum { maximum } else { workers }
  let results = repositories |> par-map(jobs:) { |repo| one_repository(repo, policy, scratch, fixtures) } |> collect()
  var lockfiles: List[locks.Lockfile] = []
  var failures = []
  var skipped: List[SkippedLockfile] = []
  var pins: Map[Str, List[Str]] = {}
  for result in results {
    if let issue = result.error {
      failures += [result.repository + ": " + issue]
      continue
    }

    guard let work = result.work else { continue }
    lockfiles += work.lockfiles
    skipped += work.skipped
    for version in work.pinned { pins = pins.set(version, [@pins.get(version) ?? [], result.repository]) }
    if let issue = work.error { failures += [result.repository + ": " + issue] }
  }

  for version in (pins.keys() |> sort |> collect()) {
    let pinners = pins.get(version) ?? [] |> sort |> collect()
    if fixtures == null {
      let result = pnpm_lock(version, scratch)
      if let Ok(file) = result {
        lockfiles += [file]
      } else if let Err(problem) = result {
        failures += [f"{pinners.join(", ")}: @pnpm/exe@{version} (packageManager pin): {problem.message}"]
      }
    } else {
      let outcomes = [item for item in fixtures.pnpm if item.version == version]
      if outcomes.is_empty() {
        failures += [f"{pinners.join(", ")}: @pnpm/exe@{version} (packageManager pin): missing offline result"]
        continue
      }

      let result = outcomes[0]
      if let file = result.lockfile {
        lockfiles += [file]
      } else {
        failures += [
          f"{pinners.join(", ")}: @pnpm/exe@{version} (packageManager pin): {result.error ?? "missing lockfile"}",
        ]
      }
    }
  }

  Ok(assemble(lockfiles, failures, skipped, served, holds, approved_python))
}
