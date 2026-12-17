##! Mirror publication with isolated fake commands and catalog snapshots.
use mirror_locks as locks
use mirror_plan as plan
use mirror_publish as publish
use registry_report as registry

pure policy() -> registry.Policy {
  registry.Policy(enforce: true, cargo_source: "sparse+https://cargo.example/index", cargo_native: "https://cargo.example", npm_registry: "https://npm.example/npm", python_index: "https://pypi.example/simple", npm_allowed: [], artifact_mirror: "", artifact_alpine: "")
}
pure package(ecosystem: locks.Ecosystem, name: Str, version: Str) -> locks.Package { locks.Package(ecosystem:, name:, version:) }
pure selected(root: Path) -> plan.Plan {
  let a = package(.Cargo, "one", "1")
  let b = package(.Cargo, "two", "2")
  let c = package(.Npm, "three", "3")
  let x = package(.Pypi, "x", "1")
  let y = package(.Pypi, "y", "2")
  let files: List[locks.Lockfile] = [locks.Lockfile(ecosystem: .Cargo, project: "good", path: root / "good.lock", packages: [a], unverified: []), locks.Lockfile(ecosystem: .Cargo, project: "bad", path: root / "bad.lock", packages: [b], unverified: []), locks.Lockfile(ecosystem: .Npm, project: "web", path: root / "pnpm-lock.yaml", packages: [c], unverified: [])]
  plan.Plan(lockfiles: files, missing: [a,b,c,x,y], held: [], failures: ["relock failed"], skipped: [])
}
proc fake_stuff(bin: Path) [fs,error] -> Result[Unit,Error] {
  bin.mkdir()?
  let file = bin / "stuff"
  file.write_atomic(r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG"
case "$*" in
  *--lockfile*--lockfile*) printf 'batch failed\n' >&2; exit 1;;
  *bad.lock*) printf 'integrity\nchecksum mismatch\n' >&2; exit 1;;
  'publish pypi x==1 y==2') exit 1;;
  'publish pypi y==2') printf 'python rejected\n' >&2; exit 1;;
esac
exit 0
""")?
  file.chmod(0o755)?
  Ok()
}

test batch_fallback_isolates_failures [fs, process, env, io, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  let log = ctx.temp_root / "calls"
  fake_stuff(bin)?
  let failures = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.publish(selected(ctx.temp_root))? }?
  assert failures == ["cargo bad: checksum mismatch", "pypi y==2: python rejected"]
  let calls = log.read_text()?
  assert calls.split("\n").len() == 8
  assert "publish npm --lockfile" in calls and "--project web" in calls
}

test served_catalogs_and_wait [net, time, error] {
  let cargo: Map[Str, Any] = {packages: [{name: "serde_json", versions: [{version: "1"}]}]}
  let npm: Map[Str, Any] = {packages: [{name: "React", versions: [{version: "2"}]}]}
  let pypi: Map[Str, Any] = {packages: [{name: "My_Pkg", versions: [{version: "v1.0"}]}]}
  let fixtures: Map[Str, Any] = {"https://cargo.example/current/catalog.json": cargo, "https://npm.example/current/catalog.json": npm, "https://pypi.example/current/catalog.json": pypi}
  let served = publish.read_served(policy(), fixtures)?
  assert locks.is_served(package(.Cargo, "serde-json", "1"), served)
  assert locks.is_served(package(.Npm, "react", "2"), served)
  assert locks.is_served(package(.Pypi, "my-pkg", "1.0"), served)
  let wanted = [package(.Cargo, "serde_json", "1"), package(.Npm, "missing", "9")]
  assert publish.wait_until_served(wanted, policy(), snapshots: [[], served])? == [wanted[1]]
  assert publish.wait_until_served([wanted[0]], policy(), snapshots: [[], served])?.is_empty()
}

test report_preserves_failures_and_only_marks_served [fs, process, env, net, time, io, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  let log = ctx.temp_root / "calls"
  fake_stuff(bin)?
  let row = locks.Served(ecosystem: .Cargo, name: "one", versions: set.from(["1"]))
  let planned = selected(ctx.temp_root)
  let dry = publish.report(planned, policy(), true, ctx.temp_root / "dry-cache.json", snapshots: [[row]])?
  assert dry.failures == ["relock failed"] and dry.published.is_empty() and ! (log.exists() ?? false)
  let actual = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.report(planned, policy(), false, ctx.temp_root / "report-cache.json", snapshots: [[row]])? }?
  assert actual.published == [package(.Cargo, "one", "1")] and actual.unserved.len() == 4
  assert actual.failures == ["relock failed", "cargo bad: checksum mismatch", "pypi y==2: python rejected"]
}

test invalidates_cache_only_after_confirmed_publication [fs, process, env, net, time, io, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  let log = ctx.temp_root / "calls"
  let cache = ctx.temp_root / "audit-cache.json"
  fake_stuff(bin)?
  cache.write_atomic("{\"latest\":{\"crates:sparse+https://cargo.example/index:one:0\":{\"version\":\"0\"},\"crates:other:one:0\":{\"version\":\"0\"}}}")?
  let row = locks.Served(ecosystem: .Cargo, name: "one", versions: set.from(["1"]))
  let planned = selected(ctx.temp_root)
  let result = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.report(planned, policy(), false, cache, snapshots: [[row]])? }?
  assert result.published.len() == 1
  let content = cache.read_text()?
  assert "crates:sparse+https://cargo.example/index:one:0" not in content and "crates:other:one:0" in content
}

proc fake_cargo(bin: Path) [fs,error] -> Result[Unit,Error] {
  let file = bin / "cargo"
  file.write_atomic(r"""#!/bin/sh
cat > Cargo.lock <<'LOCK'
version = 4
[[package]]
name = "requested"
version = "1.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "verified"
[[package]]
name = "unverified"
version = "2.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
LOCK
""")?
  file.chmod(0o755)?
  Ok()
}

test cargo_closure_held_and_verified [fs, process, env, net, time, io, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  let log = ctx.temp_root / "calls"
  fake_stuff(bin)?
  fake_cargo(bin)?
  let pkg = package(.Cargo, "requested", "1.0")
  let row = locks.Served(ecosystem: .Cargo, name: "requested", versions: set.from(["1.0"]))
  let scratch = ctx.temp_root / "scratch"
  scratch.mkdir()?
  let result = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.mirror_crates([pkg], policy(), [], [], scratch, snapshots: [[row]])? }?
  assert result.published == [pkg] and result.unserved.is_empty()
  let filtered = (scratch / "verified-cargo-locks/Cargo.lock").read_text()?
  assert "requested" in filtered and "unverified" not in filtered
  assert "publish cargo --lockfile" in log.read_text()?
  let held = locks.Hold(package: locks.package_key(pkg), reason: "held for fixture")
  let other = ctx.temp_root / "held"
  other.mkdir()?
  let blocked = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.mirror_crates([pkg], policy(), [], [held], other, snapshots: [])? }?
  assert blocked.failures == ["cargo:requested@1.0 held, not published: held for fixture"] and blocked.published.is_empty()
}

test cargo_closure_refuses_unsafe_scratch [fs, process, env, net, time, io, error] { |ctx|
  let scratch = ctx.temp_root / "scratch"
  (scratch / "crates").mkdir()?
  (scratch / "crates/keep").write_atomic("safe")?
  let pkg = package(.Cargo, "requested", "1.0")
  assert publish.mirror_crates([pkg], policy(), [], [], scratch, snapshots: []) is Err(_)
  assert (scratch / "crates/keep").read_text()? == "safe"
  let link = ctx.temp_root / "link"
  link.symlink(to: scratch)?
  assert publish.mirror_crates([pkg], policy(), [], [], link, snapshots: []) is Err(_)
  let nested = scratch / "nested"
  nested.mkdir()?
  assert publish.mirror_crates([pkg], policy(), [], [], link / "nested", snapshots: []) is Err(_)
}

test successful_batches_and_already_served [fs, process, env, net, time, io, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  let log = ctx.temp_root / "calls"
  fake_stuff(bin)?
  (bin / "stuff").write_atomic(r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG"
exit 0
""")?
  (bin / "stuff").chmod(0o755)?
  let failures = env ({PATH: f"{bin}:/usr/bin:/bin", FAKE_LOG: f"{log}"}) { publish.publish(selected(ctx.temp_root))? }?
  assert failures.is_empty() and log.read_text()?.split("\n").len() == 4
  let pkg = package(.Cargo, "done", "1")
  let served = [locks.Served(ecosystem: .Cargo, name: "done", versions: set.from(["1"]))]
  let before = log.read_text()?
  let result = publish.mirror_crates([pkg], policy(), served, [], ctx.temp_root / "missing", snapshots: [])?
  assert result.published.is_empty() and result.failures.is_empty() and log.read_text()? == before
}
