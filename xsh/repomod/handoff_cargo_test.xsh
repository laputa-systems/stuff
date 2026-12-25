##! Offline Cargo release handoff fixtures.
use handoff_cargo as handoff
use handoff_model as model

pure producer() -> model.Producer {
  model.Producer(
    repository: "acme/project",
    packages: {demo: "demo", support: "support"},
    publishes_to_crates_io: true,
    tools: {},
  )
}

pure release() -> model.Handoff {
  model.Handoff(
    producer: producer(),
    revision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    assets: null,
    crate_versions: [
      model.CrateVersion(model.CrateSource(name: "demo", index: null), "0.5.1"),
      model.CrateVersion(model.CrateSource(name: "support", index: "sparse+https://example.invalid/index/"), "0.5.1"),
    ],
    package_versions: {},
    archive_sha256: null,
  )
}

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write(content)
  Ok()
}

test pins_findings_and_manifest_plan [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()? / "consumer"
  root.mkdir()
  let before = "[package]\nname='consumer'\nversion='1.0'\n[dependencies]\ndemo = '0.4'\nalias = { package = 'support', version = '=0.4.0', registry = 'private' }\ngitdep = {git='https://github.com/acme/project.git', rev='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}\nlocal = {package='demo',path='../demo',version='0.4'}\n"
  write(root, "Cargo.toml", before)
  write(root, ".cargo/config.toml", "[registries.private]\nindex='sparse+https://example.invalid/index/'\n")
  let pins = handoff.pins(root, producer())?
  assert pins.crates.len() == 2 and "cargo-git" in pins.kinds
  let rows = handoff.findings(root, "acme/consumer", release())?
  assert rows.len() == 3
  assert rows[0].message == "Cargo.toml requires demo 0.4; acme/project released 0.5.1"
  assert rows[1].message == "Cargo.toml requires support =0.4.0; acme/project released 0.5.1"
  assert rows[2].message == "Cargo.toml pins gitdep at aaaaaaaaaaaa; acme/project released bbbbbbbbbbbb"
  assert rows[0].fixable and rows[0].rule == "release-handoff"
  let changes = handoff.plan(root, release())?
  let after = changes.get("Cargo.toml")?
  assert "demo = '0.5'" in after
  assert "version = '=0.5.1'" in after
  assert "rev='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'" in after
  assert "path='../demo',version='0.4'" in after
  assert (root / "Cargo.toml").read_text()? == before
}

test missing_registry_and_unmovable_requirement [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()? / "consumer"
  root.mkdir()
  write(root, "Cargo.toml", "[dependencies]\ndemo={version='0.4',registry='missing'}\n")
  assert handoff.pins(root, producer()) is Err(_)
  write(root, "Cargo.toml", "[dependencies]\ndemo='>=0.1, <0.2'\n")
  assert handoff.plan(root, release()) is Err(_)
}

test lock_refresh_and_conflict [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "consumer"
  let bin = base / "bin"
  root.mkdir()
  bin.mkdir()
  let manifest = "[package]\nname='consumer'\nversion='1'\n[dependencies]\ndemo='0.4'\n"
  let lock = "version = 3\n[[package]]\nname = 'demo'\nversion = '0.4.0'\nsource = 'registry+https://github.com/rust-lang/crates.io-index'\n"
  let updated = lock.replace("0.4.0", with: "0.5.1")
  write(root, "Cargo.toml", manifest)
  write(root, "Cargo.lock", lock)
  let script = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$CALLS\"\nif [ ! -e \"$CONFLICT\" ]; then : > \"$CONFLICT\"; echo 'failed to select a version for `blocker`' >&2; exit 101; fi\nif [ \"$3\" = blocker ]; then exit 0; fi\ncat > Cargo.lock <<'END'\n" + updated + "END\n"
  write(bin, "cargo", script)
  (bin / "cargo").chmod(0o755)
  env ({REPOMOD_CARGO: f"{bin}/cargo", CALLS: f"{base / "calls"}", CONFLICT: f"{base / "conflict"}"}) {
    let rows = handoff.findings(root, "acme/consumer", release())?
    assert rows.len() == 2 and rows[1].message == "Cargo.lock locks demo 0.4.0; acme/project released 0.5.1"
    let changes = handoff.plan(root, release())?
    assert changes.get("Cargo.lock")? == updated
    assert (root / "Cargo.lock").read_text()? == lock
    let calls = (base / "calls").read_text()?
    assert "update --package blocker" in calls
    assert calls.split("\n").len() == 4
  }?
}

test lock_sources_and_refusals [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "consumer"
  let bin = base / "bin"
  root.mkdir()
  bin.mkdir()
  write(root, "Cargo.toml", "[dependencies]\ndemo='0.4'\n")
  let lock = "[[package]]\nname='demo'\nversion='0.4.0'\nsource='registry+https://github.com/rust-lang/crates.io-index'\n[[package]]\nname='tool'\nversion='1'\nsource='git+https://github.com/acme/project?%72ev=old#aaaa'\n[[package]]\nname='ignored'\nversion='1'\nsource='git+https://github.com/acme/project?rev=#aaaa'\n"
  write(root, "Cargo.lock", lock)
  let rows = handoff.findings(root, "acme/consumer", release())?
  assert rows.len() == 3
  assert rows[2].message == "Cargo.lock locks tool 1; acme/project released bbbbbbbbbbbb"
  write(bin, "cargo", "#!/bin/sh\nexit 0\n")
  (bin / "cargo").chmod(0o755)
  env ({REPOMOD_CARGO: f"{bin}/cargo"}) {
    let plan = handoff.plan(root, release())
    assert plan is Err(_)
    if let Err(problem) = plan { assert "cargo update left demo 0.4.0" in problem.message }
  }
  assert (root / "Cargo.lock").read_text()? == lock
}

test fork_and_missing_release [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[dependencies]\ndemo='0.4'\n")
  let fork = model.Producer(
    repository: "acme/project",
    packages: {demo: "demo"},
    publishes_to_crates_io: false,
    tools: {},
  )
  assert (handoff.pins(root, fork)?).crates.is_empty()
  let missing = model.Handoff(
    producer: producer(),
    revision: "abc",
    assets: null,
    crate_versions: [],
    package_versions: {},
    archive_sha256: null,
  )
  assert handoff.findings(root, "acme/consumer", missing) is Err(_)
}

test workspace_target_patch_and_precision [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()? / "consumer"
  root.mkdir()
  let source = "[workspace]\n[workspace.dependencies]\ndemo='^0.4'\n[target.'cfg(unix)'.build-dependencies]\ndemo='~0.4.2'\n[patch.crates-io]\ndemo={version='=0.4.0'}\n"
  write(root, "Cargo.toml", source)
  let rows = handoff.findings(root, "acme/consumer", release())?
  assert rows.len() == 3
  let changes = handoff.plan(root, release())?
  let result = changes.get("Cargo.toml")?
  assert "demo='^0.5'" in result
  assert "demo='~0.5.1'" in result
  assert "demo={version='=0.5.1'}" in result
  assert (root / "Cargo.toml").read_text()? == source
}

test repeated_conflict_stops [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "consumer"
  let bin = base / "bin"
  root.mkdir()
  bin.mkdir()
  write(root, "Cargo.toml", "[dependencies]\ndemo='0.4'\n")
  write(
    root,
    "Cargo.lock",
    "[[package]]\nname='demo'\nversion='0.4.0'\nsource='registry+https://github.com/rust-lang/crates.io-index'\n",
  )
  write(
    bin,
    "cargo",
    "#!/bin/sh\nif [ \"$3\" = blocker ]; then exit 0; fi\necho 'failed to select a version for `blocker`' >&2\nexit 101\n",
  )
  (bin / "cargo").chmod(0o755)
  env ({REPOMOD_CARGO: f"{bin}/cargo"}) {
    let result = handoff.plan(root, release())
    assert result is Err(_)
    if let Err(problem) = result { assert "failed to select a version for `blocker`" in problem.message }
  }?
}
