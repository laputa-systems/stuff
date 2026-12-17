##! Publish a prepared mirror plan and verify catalog visibility.
use audit_cache
use audit_catalog as catalog
use audit_sandbox as sandbox
use diagnostic
use mirror_locks as locks
use mirror_plan as plan
use registry_report as registry

## Result of a mirror publication and catalog visibility check.
export type Report = {published: List[locks.Package], unserved: List[locks.Package], failures: List[Str]}

type Batch = {label: Str, argv: List[Str]}

## Read and normalize every configured mirror catalog; fixtures are keyed by catalog URL.
export proc read_served(
  policy: registry.Policy,
  fixtures: Map[Str, Any]? = null,
) [net, error] -> Result[List[locks.Served], Error] {
  let ecosystems: List[locks.Ecosystem] = [.Cargo, .Npm, .Pypi]
  let registries = [policy.cargo_source, policy.npm_registry, policy.python_index]
  let result: List[locks.Served] = collect {
    for i in range(ecosystems.len()) {
      let registry_url = registries[i]
      let content = if let mocked = fixtures {
        let url = catalog.mirror_catalog_url(registry_url)?
        let document = mocked.get(url) ?? { |_| fail "missing mirror catalog fixture" }
        catalog.parse_mirror_catalog(url, document)?
      } else {
        catalog.read_mirror_catalog(registry_url)?
      }
      yield @locks.normalize_served(ecosystems[i], content)
    }
  }
  Ok(result)
}

# Return the last line of a publisher failure, preferring stderr.
proc stuff(argv: List[Str]) -> Result[Str?, Error] {
  let result = run.capture --bytes stuff publish @argv
  return Ok(null) when result.status.ok
  let stderr = diagnostic.lossy(result.stderr)
  let stdout = diagnostic.lossy(result.stdout)
  let detail = if stderr != "" { stderr.trim() } else { stdout.trim() }
  if detail != "" {
    let rows = rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(detail, with: "\n").split("\n")
    return Ok(rows[-1])
  }

  let status = if result.status.signaled() {
    0 - (result.status.signal_number() ?? 0)
  } else {
    result.status.exit_code() ?? 1
  }
  Ok(f"exited with status {status}")
}

proc emit_failure(message: Str, progress: Bool) {
  if progress {
    io.write_stderr(f"failed {message}\n")
    io.flush_stderr()
  }

  Ok()
}

proc batches(items: List[Batch], combined: List[Str]?, progress: Bool) -> Result[List[Str], Error] {
  if let argv = combined {
    return Ok([]) when items.len() > 1 and stuff(argv)? == null
  }

  let failures: List[Str] = collect {
    for item in items {
      if let error = stuff(item.argv)? {
        let message = item.label + ": " + error
        yield message
        emit_failure(message, progress)
      }
    }
  }
  Ok(failures)
}

## Publish selected Cargo and Python packages in batches, and npm lockfiles individually.
export proc publish(selected: plan.Plan, progress = false) [process, error, io] -> Result[List[Str], Error] {
  var failures = []
  let cargo = plan.lockfiles_for(selected, .Cargo)
  if ! cargo.is_empty() {
    let items: List[Batch] = [Batch("cargo " + item.project, ["cargo", "--lockfile", f"{item.path}"]) for item in cargo]
    var combined: List[Str] = ["cargo"]
    for item in cargo { combined += ["--lockfile", f"{item.path}"] }
    failures += batches(items, combined, progress)?
  }

  let npm = plan.lockfiles_for(selected, .Npm)
  let npm_items: List[Batch] = [
    Batch("npm " + item.project, ["npm", "--lockfile", f"{item.path}", "--project", item.project])
    for item in npm
  ]
  failures += batches(npm_items, null, progress)?
  let python = [item.name + "==" + item.version for item in plan.missing_in(selected, .Pypi)]
  if ! python.is_empty() {
    let items: List[Batch] = [Batch("pypi " + spec, ["pypi", spec]) for spec in python]
    failures += batches(items, ["pypi", @python], progress)?
  }

  Ok(failures)
}

## Poll catalogs until all packages are served or the timeout expires. Snapshots are offline fixtures.
export proc wait_until_served(
  missing: List[locks.Package],
  policy: registry.Policy,
  timeout_seconds = 300,
  interval_seconds = 15,
  snapshots: List[List[locks.Served]]? = null,
) [net, time, error] -> Result[List[locks.Package], Error] {
  var pending = missing
  if let fake = snapshots {
    for served in fake {
      pending = [item for item in pending if ! locks.is_served(item, served)]
      break when pending.is_empty()
    }

    return Ok(pending)
  }

  let deadline = time.monotonic()? + timeout_seconds * 1000000000
  while ! pending.is_empty() {
    let served = read_served(policy)?
    pending = [item for item in pending if ! locks.is_served(item, served)]
    break when pending.is_empty() or time.monotonic()? >= deadline
    time.sleep(time.seconds(interval_seconds))
  }

  Ok(pending)
}

# Execute a plan with optional invalidation for the explicit-crate route.
proc execute_report(
  selected: plan.Plan,
  policy: registry.Policy,
  dry_run: Bool,
  cache_path: Path?,
  progress = false,
  snapshots: List[List[locks.Served]]? = null,
) -> Result[Report, Error] {
  var failures = selected.failures
  for message in selected.failures { emit_failure(message, progress) }
  if dry_run or selected.missing.is_empty() { return Ok(Report(published: [], unserved: [], failures:)) }
  failures += publish(selected, progress)?
  let unserved = wait_until_served(selected.missing, policy, snapshots:)?
  let published = [item for item in selected.missing if item not in unserved]
  if ! published.is_empty() {
    if let file = cache_path {
      let _ = audit_cache.forget_latest(file, [policy.cargo_source, policy.npm_registry, policy.python_index])?
    }
  }

  Ok(Report(published:, unserved:, failures:))
}

## Publish a prepared plan and invalidate cached versions after confirmed publication.
export proc report(
  selected: plan.Plan,
  policy: registry.Policy,
  dry_run: Bool,
  cache_path: Path,
  progress = false,
  snapshots: List[List[locks.Served]]? = null,
) [fs, net, process, time, error, io] -> Result[Report, Error] {
  execute_report(selected, policy, dry_run, cache_path, progress:, snapshots:)
}

# Resolve requested Cargo releases in a disposable scratch project.
proc closure_lockfile(packages: List[locks.Package], scratch: Path) -> Result[locks.Lockfile, Error] {
  fail "mirror scratch directory is missing or unsafe" when (scratch.is_symlink() ?? false) or ! (scratch.is_dir() ?? false)
  fail "mirror scratch path contains a symlink" when path.absolute(scratch)?.normalize() != scratch.resolve()?
  let directory = scratch / "crates"
  fail "mirror scratch project already exists" when (directory.is_symlink() ?? false) or (directory.exists() ?? false)
  (directory / "src").mkdir()
  (directory / "src/lib.rs").write_atomic("")
  var dependencies = ""
  for item in packages {
    dependencies += json.encode(item.name)? + " = " + json.encode("=" + item.version)? + "\n"
  }

  let source = "[package]\nname = \"repomod-mirror-crates\"\nversion = \"0.0.0\"\nedition = \"2021\"\npublish = false\n\n[dependencies]\n" + dependencies
  (directory / "Cargo.toml").write_atomic(source)
  sandbox.run_task(sandbox.UpgradeTask(directory:, argv: ["cargo", "generate-lockfile"], tool: "cargo"), scratch)
  var lockfile = directory / "Cargo.lock"
  let parsed = locks.cargo_check(lockfile.read_text()?)?
  if let verified = parsed.verified_text {
    let out = scratch / "verified-cargo-locks"
    fail "verified lock scratch path already exists" when (out.is_symlink() ?? false) or (out.exists() ?? false)
    out.mkdir()
    lockfile = out / "Cargo.lock"
    lockfile.write_atomic(verified)
  }

  Ok(
    locks.Lockfile(
      ecosystem: .Cargo,
      project: "repomod-mirror-crates",
      path: lockfile,
      packages: parsed.packages,
      unverified: parsed.unverified,
    ),
  )
}

## Resolve and publish an explicit Cargo release closure using a disposable scratch directory.
export proc mirror_crates(
  packages: List[locks.Package],
  policy: registry.Policy,
  served: List[locks.Served],
  holds: List[locks.Hold],
  scratch: Path,
  snapshots: List[List[locks.Served]]? = null,
) [fs, net, process, env, time, error, io] -> Result[Report, Error] {
  let wanted = [item for item in packages if ! locks.is_served(item, served)]
  return Ok(Report(published: [], unserved: [], failures: [])) when wanted.is_empty()
  let lockfile = closure_lockfile(wanted, scratch)?
  var missing: List[locks.Package] = []
  var held: List[plan.Held] = []
  for item in lockfile.packages {
    continue when locks.is_served(item, served)
    let matching = [hold for hold in holds if hold.package == locks.package_key(item)]
    if matching.is_empty() { missing += [item] } else { held += [plan.Held(item, matching[0].reason)] }
  }

  let selected = plan.Plan(lockfiles: [lockfile], missing:, held:, failures: [], skipped: [])
  let failures = [
    f"{locks.label(item.package)} held, not published: {item.reason}"
    for item in plan.held_in(selected, .Cargo)
  ]
  let updated = plan.Plan(
    lockfiles: selected.lockfiles,
    missing: selected.missing,
    held: selected.held,
    failures:,
    skipped: [],
  )
  execute_report(updated, policy, false, null, snapshots:)
}
