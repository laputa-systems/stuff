##! Offline qualification of the combined handoff rule.
use handoff
use handoff_model as model
use tools_lock

pure release() -> model.Handoff {
  let tool: Map[Str, Any] = {
    repository: "acme/project",
    tag: "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    product: "tool",
    version: "0.5.1",
    assets: {},
  }
  let producer = model.Producer(
    repository: "acme/project",
    packages: {demo: "demo"},
    publishes_to_crates_io: true,
    tools: {tool: tool},
  )
  let crate = model.CrateVersion(model.CrateSource(name: "demo", index: null), "0.5.1")
  model.Handoff(
    producer:,
    revision: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    assets: null,
    crate_versions: [crate],
    package_versions: {demo: "0.5.1"},
    archive_sha256: "newdigest",
  )
}

test all_pin_kinds_and_combined_plan [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let manifest = "[dependencies]\ndemo='0.4'\ngitdep={git='https://github.com/acme/project.git',rev='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}\n"
  let source = "{\n  \"name\": \"demo\",\n  \"url\": \"https://codeload.github.com/acme/project/tar.gz/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\n  \"sha256\": \"old\",\n  \"version\": \"0.4\"\n}\n"
  let lock = "{\n  \"schema\": 1,\n  \"tools\": {\n    \"tool\": {\n      \"tag\": \"old\"\n    }\n  }\n}\n"
  (root / "Cargo.toml").write_atomic(manifest)
  (root / "sources.lock.json").write_atomic(source)
  (root / "tools.lock.json").write_atomic(lock)
  let selected = handoff.pins(root, release().producer)?
  assert selected.crates == [model.CrateSource(name: "demo", index: null)]
  assert selected.kinds == set.from(["cargo-git", "source-archive", "tools-lock"])
  let rows = handoff.check(root, "acme/consumer", release())?
  assert rows.len() == 4
  assert [item.file ?? "" for item in rows] == ["Cargo.toml", "Cargo.toml", "sources.lock.json", "tools.lock.json"]
  assert rows[3].message == "tools.lock.json pins tool at 'old'; fleet/policy/tools-lock.toml approves 'release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'"
  assert rows[3].fixable
  let changes = handoff.plan(root, release())?
  assert "demo='0.5'" in changes.get("Cargo.toml")?
  assert "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" in changes.get("sources.lock.json")?
  assert "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" in changes.get("tools.lock.json")?
  assert (root / "Cargo.toml").read_text()? == manifest
  assert (root / "sources.lock.json").read_text()? == source
  assert (root / "tools.lock.json").read_text()? == lock
  assert handoff.commit_message(release()) == "build(deps): adopt project bbbbbbbbbbbb"
  assert "**/Cargo.lock" in handoff.allowed_paths
  for item in tools_lock.lock_paths { assert item in handoff.allowed_paths }
}

test malformed_and_unfixable_inputs [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "tools.lock.json").write_atomic("bad json")
  assert handoff.pins(root, release().producer) is Err(_)
  assert handoff.check(root, "acme/consumer", release()) is Err(_)
  (root / "tools.lock.json").write_atomic("{\"tools\":{\"tool\":null}}")
  let rows = handoff.check(root, "acme/consumer", release())?
  assert rows.len() == 1
  assert rows[0].message == "tools.lock.json pins tool at None; fleet/policy/tools-lock.toml approves 'release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'"
  (root / "sources.lock.json").write_atomic(
    "{\"url\":\"https://codeload.github.com/acme/project/tar.gz/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"sha512\":\"unsafe\"}",
  )
  assert handoff.plan(root, release()) is Err(_)
}

test locks_at_supported_paths_and_nonobject_document [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / ".github").mkdir()
  (root / "tools").mkdir()
  (root / "tools/sync").mkdir()
  (root / "tools.lock.json").write_atomic("[]")
  (root / ".github/tools.lock.json").write_atomic("{\"schema\":1,\"tools\":{\"other\":{}}}")
  (root / "tools/sync/tools.lock.json").write_atomic("{\"schema\":0,\"tools\":{\"tool\":{\"tag\":null}}}")
  let observed = handoff.pins(root, release().producer)?
  assert observed.kinds == set.from(["tools-lock"])
  let rows = handoff.check(root, "acme/consumer", release())?
  assert rows.len() == 1 and rows[0].file == "tools/sync/tools.lock.json"
  assert "at None;" in rows[0].message
  assert (handoff.plan(root, release())?).is_empty()
}
