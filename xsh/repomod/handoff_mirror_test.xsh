##! Release mirroring with disposable caches and fake local commands.
use fleet.intent
use handoff_mirror as handoff
use handoff_model as model
use mirror_locks as locks
use registry_report as registry

pure producer() -> model.Producer {
  model.Producer(repository: "acme/example", packages: {}, publishes_to_crates_io: true, tools: {})
}

pure version(name: Str, index: Str?) -> model.CrateVersion {
  model.CrateVersion(model.CrateSource(name:, index:), "1.0")
}

pure release(versions: List[model.CrateVersion]) -> model.Handoff {
  model.Handoff(
    producer: producer(),
    revision: "abc",
    assets: null,
    crate_versions: versions,
    package_versions: {},
    archive_sha256: null,
  )
}

pure policy() -> registry.Policy {
  registry.Policy(
    enforce: true,
    cargo_source: "sparse+https://mirror.example/",
    cargo_native: "https://native.example/",
    npm_registry: "https://npm.invalid/",
    python_index: "https://pypi.invalid/",
    npm_allowed: [],
    artifact_mirror: "",
    artifact_alpine: "",
  )
}

pure fixtures(path: Path, snapshots: List[List[locks.Served]]) -> handoff.Fixtures {
  handoff.Fixtures(policy: policy(), cache_path: path, served: [], holds: [], snapshots:)
}

proc cache_file(path: Path) {
  path.write_atomic(
    "{\"latest\":{\"crates:sparse+https://mirror.example/:one:0\":{\"version\":\"0\"},\"crates:https://native.example/:two:0\":{\"version\":\"0\"},\"crates:sparse+https://mirror.example/:other:0\":{\"version\":\"0\"}}}",
  )
  Ok()
}

proc fake_tools(bin: Path, fail_cargo: Bool) {
  bin.mkdir()
  let stuff = bin / "stuff"
  stuff.write_atomic(r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG"
exit 0
""")
  stuff.chmod(0o755)
  let cargo = bin / "cargo"
  let script = if fail_cargo {
    "#!/bin/sh\necho closure-error >&2\nexit 7\n"
  } else {
    r"""#!/bin/sh
cat > Cargo.lock <<'LOCK'
version = 4
[[package]]
name = "one"
version = "1.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "verified"
LOCK
"""
  }
  cargo.write_atomic(script)
  cargo.chmod(0o755)
  Ok()
}

test empty_handoff_skips_policy_and_io [fs, net, process, env, time, error, io] {
  assert ! handoff.serve_crates(release([]), true)?
}

test no_mirror_still_invalidates_all_selected_names [fs, net, process, env, time, error, io] { |ctx|
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let selected = release([version("one", null), version("two", "sparse+https://other.invalid")])
  assert ! handoff.serve_crates(selected, false, fixtures(file, []))?
  let content = file.read_text()?
  assert "mirror.example/:one:0" not in content and "native.example/:two:0" not in content
  assert "mirror.example/:other:0" in content
}

test alternate_registry_does_not_invoke_publication [fs, net, process, env, time, error, io] { |ctx|
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let selected = release([version("two", "sparse+https://other.invalid")])
  assert ! handoff.serve_crates(selected, true, fixtures(file, []))?
  assert "native.example/:two:0" not in file.read_text()?
}

test mirror_success_and_unserved [fs, net, process, env, time, error, io] { |ctx|
  let bin = ctx.temp_root / "bin"
  fake_tools(bin, false)
  let log = ctx.temp_root / "calls"
  let file = ctx.temp_root / "audit.json"
  let item = release([version("one", null)])
  let served = locks.Served(.Cargo, "one", set.from(["1.0"]))
  cache_file(file)
  let success = env ({PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", FAKE_LOG: f"{log}", TMPDIR: f"{ctx.temp_root}"}) {
    handoff.serve_crates(item, true, fixtures(file, [[served]]))?
  }?
  assert ! success and "publish cargo --lockfile" in log.read_text()?
  assert "mirror.example/:one:0" not in file.read_text()?
  cache_file(file)
  let failed = env ({PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", FAKE_LOG: f"{log}", TMPDIR: f"{ctx.temp_root}"}) {
    handoff.serve_crates(item, true, fixtures(file, [[]]))?
  }?
  assert failed and "mirror.example/:one:0" not in file.read_text()?
}

test cargo_failure_reports_failure_and_invalidates [fs, net, process, env, time, error, io] { |ctx|
  let bin = ctx.temp_root / "bin"
  fake_tools(bin, true)
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let result = env ({PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", FAKE_LOG: f"{ctx.temp_root / "calls"}", TMPDIR: f"{ctx.temp_root}"}) {
    handoff.serve_crates(release([version("one", null)]), true, fixtures(file, []))?
  }?
  assert result and "mirror.example/:one:0" not in file.read_text()?
}

test malformed_generated_lock_aborts [fs, net, process, env, time, error, io] { |ctx|
  let bin = ctx.temp_root / "bin"
  fake_tools(bin, false)
  (bin / "cargo").write_atomic("#!/bin/sh\nprintf 'not toml [' > Cargo.lock\n")
  (bin / "cargo").chmod(0o755)
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let attempt = env ({PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", FAKE_LOG: f"{ctx.temp_root / "calls"}", TMPDIR: f"{ctx.temp_root}"}) {
    handoff.serve_crates(release([version("one", null)]), true, fixtures(file, []))
  }?
  assert attempt is Err(_)
  assert "mirror.example/:one:0" in file.read_text()?
}

test held_crate_reports_failure_and_invalidates [fs, net, process, env, time, error, io] { |ctx|
  let bin = ctx.temp_root / "bin"
  fake_tools(bin, false)
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let pkg = locks.Package(ecosystem: .Cargo, name: "one", version: "1.0")
  let held = locks.Hold(locks.package_key(pkg), "held for fixture")
  let fake = handoff.Fixtures(policy: policy(), cache_path: file, served: [], holds: [held], snapshots: [])
  let log = ctx.temp_root / "calls"
  let result = env ({PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", FAKE_LOG: f"{log}", TMPDIR: f"{ctx.temp_root}"}) {
    handoff.serve_crates(release([version("one", null)]), true, fake)?
  }?
  assert result and ! (log.exists() ?? false) and "mirror.example/:one:0" not in file.read_text()?
}

test held_message_reaches_stderr [fs, process, env, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  fake_tools(bin, false)
  let file = ctx.temp_root / "audit.json"
  cache_file(file)
  let script = r"""use handoff_mirror as handoff
use handoff_model as model
use mirror_locks as locks
use registry_report as registry
cli main(file: Path) [fs,process,env,net,time,io,error] {
  let policy = registry.Policy(enforce: true, cargo_source: "https://example.invalid", cargo_native: "https://native.invalid", npm_registry: "https://npm.invalid", python_index: "https://pypi.invalid", npm_allowed: [], artifact_mirror: "", artifact_alpine: "")
  let item = model.CrateVersion(source: model.CrateSource(name: "one", index: null), version: "1.0")
  let producer = model.Producer(repository: "acme/example", packages: {}, publishes_to_crates_io: true, tools: {})
  let release = model.Handoff(producer:, revision: "abc", assets: null, crate_versions: [item], package_versions: {}, archive_sha256: null)
  let pkg = locks.Package(ecosystem: .Cargo, name: "one", version: "1.0")
  let hold = locks.Hold(package: locks.package_key(pkg), reason: "held for fixture")
  let fake = handoff.Fixtures(policy:, cache_path: file, served: [], holds: [hold], snapshots: [])
  let failed = handoff.serve_crates(release, true, fake)?
  print f"failed={failed}"
}
"""
  let module_dir = ctx.file.parent()
  let overlay = {
    XSH_MODULE_PATH: f"{module_dir}:{module_dir.parent()}",
    PATH: f"{bin}:/usr/bin:/bin",
    REPOMOD_CARGO: f"{bin}/cargo",
    FAKE_LOG: f"{ctx.temp_root / "calls"}",
    TMPDIR: f"{ctx.temp_root}",
  }
  test.expect(
    ctx,
    script,
    status: 0,
    args: [file],
    env: overlay,
    stdout: ["failed=true"],
    stderr: ["mirror: cargo:one@1.0 held, not published: held for fixture"],
  )?
}
