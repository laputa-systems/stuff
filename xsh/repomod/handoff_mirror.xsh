##! Serve released crates and invalidate the matching audit cache entries.
use audit_cache
use fleet.cache
use handoff_model as model
use mirror_locks as locks
use mirror_publish as mirror
use registry_policy
use registry_report as registry

## Offline mirror inputs; when supplied no registry is contacted.
export type Fixtures = {policy: registry.Policy, cache_path: Path, served: List[locks.Served], holds: List[locks.Hold], snapshots: List[List[locks.Served]]}

pure package_order(item: locks.Package) -> Str { locks.label(item) }
proc selected_policy(fixtures: Fixtures?) [fs, env, error] -> Result[registry.Policy, Error] {
  if let fake = fixtures { return Ok(fake.policy) }
  registry_policy.current()
}
proc selected_holds(fixtures: Fixtures?) [fs, env, error] -> Result[List[locks.Hold], Error] {
  if let fake = fixtures { return Ok(fake.holds) }
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  locks.read_holds(catalog.parent() / "policy/mirror-holds.toml")
}
proc attempt_mirror(packages: List[locks.Package], policy: registry.Policy, holds: List[locks.Hold], fixtures: Fixtures?) [fs, process, env, net, time, io, error] -> Result[mirror.Report, Error] {
  let served = if let fake = fixtures { fake.served } else { mirror.read_served(policy)? }
  let snapshots = if let fake = fixtures { fake.snapshots } else { null }
  let temporary = fs.tempdir()?
  defer { temporary.close() }
  mirror.mirror_crates(packages, policy, served, holds, temporary.host_path()?, snapshots:)
}

## Optionally mirror crates.io handoff versions; always forget cached versions for selected crates.
## Returns true if any publication failed or a requested release remains unserved.
export proc serve_crates(resolved: model.Handoff, mirror_releases: Bool, fixtures: Fixtures? = null) [fs, process, env, net, time, io, error] -> Result[Bool, Error] {
  return Ok(false) when resolved.crate_versions.is_empty()
  let policy = selected_policy(fixtures)?
  let crates: List[locks.Package] = [locks.Package(ecosystem: .Cargo, name: item.source.name, version: item.version) for item in resolved.crate_versions if item.source.index == null]
  var failed = false
  if ! crates.is_empty() and mirror_releases {
    let holds = selected_holds(fixtures)?
    let attempted = attempt_mirror(crates, policy, holds, fixtures)
    let report = match attempted {
      Ok(value) => value,
      Err(problem) => {
        match problem {
          CodecError.Syntax {..} => { return Err(problem) }
          CodecError.DuplicateKey {..} => { return Err(problem) }
          else => {}
        }
        mirror.Report(published: [], unserved: [], failures: [problem.message])
      },
    }
    for item in report.published |> sort-by(package_order) |> collect() { print ("mirror: published " + locks.label(item)) }
    for message in report.failures {
      io.write_stderr(f"mirror: {message}\n")?
      io.flush_stderr()?
      failed = true
    }
    for item in report.unserved {
      io.write_stderr("mirror: " + locks.label(item) + " is not served\n")?
      io.flush_stderr()?
      failed = true
    }
  }
  let names = set.from([item.source.name for item in resolved.crate_versions]).to_list()
  let file = if let fake = fixtures { fake.cache_path } else { cache.file("audit.json") }
  let _ = audit_cache.forget_latest(file, [policy.cargo_source, policy.cargo_native], names: names)
  Ok(failed)
}
