use audit_cache as cache
use fleet.intent

test ttl_accepts_only_finite_numbers_with_strict_boundary [error] {
  assert cache.fresh(1000, 87399.9)
  assert ! cache.fresh(1000, 87400.0)
  assert cache.fresh(1000.5, 87400.0)
  assert cache.fresh(2000, 1000.0)
  assert ! cache.fresh(true, 1000.0)
  assert ! cache.fresh("1000", 1000.0)
  assert ! cache.fresh(null, 1000.0)
  if let Ok(nan) = "NaN".parse_float() { assert ! cache.fresh(nan, 1000.0) }
  if let Ok(infinity) = "inf".parse_float() { assert ! cache.fresh(infinity, 1000.0) }
}

test merge_preserves_unmodified_concurrent_entries [error] {
  let original: intent.Object = {latest: {old: 1, changed: 1}, osv: {same: 1}, top: 1}
  let current: intent.Object = {latest: {old: 1, changed: 2, concurrent: 3}, osv: {same: 2}, top: 9, new: true}
  let working: intent.Object = {latest: {changed: 4, mine: 5}, osv: {same: 1}, top: 1}
  let result = cache.merge(current, original, working)
  let latest = intent.object_at(result, "latest")?
  assert "old" not in latest
  assert intent.field(latest, "changed") is 4 and intent.field(latest, "mine") is 5 and intent.field(
    latest,
    "concurrent",
  ) is 3
  assert intent.field(intent.object_at(result, "osv")?, "same") is 2
  assert intent.field(result, "top") is 9 and intent.field(result, "new") is true
}

test merge_treats_equivalent_python_numbers_as_unchanged [error] {
  let original: intent.Object = {latest: {item: {time: 1, enabled: true}}}
  let working: intent.Object = {latest: {item: {time: 1.0, enabled: 1}}}
  let current: intent.Object = {latest: {item: {time: 99, enabled: false}}}
  let merged = cache.merge(current, original, working)
  let item = intent.object_at(intent.object_at(merged, "latest")?, "item")?
  assert intent.field(item, "time") is 99 and intent.field(item, "enabled") is false
}

test cache_sessions_merge_and_recover_bad_content { |ctx|
  let root = test.temp_dir(ctx, name: "sessions")?
  let path = root / "audit.json"
  path.write_atomic("{broken")
  let first = cache.begin(path)
  let second = cache.begin(path)
  assert first.original.is_empty()
  let one: intent.Object = {latest: {"pypi:first:1": {version: "1", fetched_at: 1.0}}, osv: {}}
  let two: intent.Object = {latest: {"pypi:second:1": {version: "2", fetched_at: 1.0}}, osv: {}}
  cache.commit(path, first.original, one)
  cache.commit(path, second.original, two)
  let latest = intent.object_at(cache.read(path), "latest")?
  assert "pypi:first:1" in latest and "pypi:second:1" in latest
  assert path.read_text()?.ends_with("\n")
}

test forget_latest_targets_only_requested_entries { |ctx|
  let root = test.temp_dir(ctx, name: "forget")?
  let path = root / "audit.json"
  let original: intent.Object = {}
  let source = "https://mirror.example/v1"
  let cache_data: intent.Object = {
    latest: {
      "crates:https://mirror.example/v1:laputa-ptytest:1": 1,
      "crates:https://mirror.example/v1:laputa-ptytest-support:1": 2,
      "crates:laputa-ptytest:1": 3,
      "npm:https://mirror.example/v1:laputa-ptytest:1": 4,
    },
    npm_releases: {
      "https://mirror.example/v1:pkg": 5,
    },
    osv: {
      keep: 6,
    },
  }
  cache.commit(path, original, cache_data)
  assert cache.forget_latest(path, [source], ["Laputa-Ptytest"])? == 2
  let after = cache.read(path)
  let latest = intent.object_at(after, "latest")?
  assert latest.len() == 2 and "crates:laputa-ptytest:1" in latest and "crates:https://mirror.example/v1:laputa-ptytest-support:1" in latest
  assert intent.object_at(after, "npm_releases")?.len() == 1
  assert cache.forget_latest(path, [source])? == 2
  let final = cache.read(path)
  assert intent.object_at(final, "latest")?.len() == 1
  assert intent.object_at(final, "npm_releases")?.is_empty()
  assert intent.field(intent.object_at(final, "osv")?, "keep") is 6
  let session = cache.begin(path)
  let with_unicode = session.working.set(
    "latest",
    intent.object_at(session.working, "latest")?.set("npm:https://mirror.example/v1:strasse:1", 7),
  )
  cache.commit(path, session.original, with_unicode)
  assert cache.forget_latest(path, [source], ["Straße"])? == 1
}

test overlapping_processes_merge_without_losing_updates { |ctx|
  let root = test.temp_dir(ctx, name: "concurrent")?
  let script = root / "worker.xsh"
  script.write_atomic(r"""use audit_cache as cache
use fleet.intent
cli main(path: Path, ready: Path, gate: Path, name: Str) {
  let session = cache.begin(path)
  let entries = intent.object_at(session.working, "latest")?.set(name, {version: "1", fetched_at: 1.0})
  let working = session.working.set("latest", entries)
  ready.write_atomic("ready")
  for _ in range(500) {
    if gate.exists()? {
      cache.commit(path, session.original, working)
      return
    }
    time.sleep(10ms)
  }
  fail "gate timed out"
}
""")
  let path = root / "audit.json"
  let ready_a = root / "ready-a"
  let ready_b = root / "ready-b"
  let gate = root / "gate"
  let module_dir = ctx.file.parent()
  let module_root = module_dir.parent()
  env ({XSH_MODULE_PATH: f"{module_dir}:{module_root}"}) {
    let first = spawn run ${ctx.xsh_bin} $script $path $ready_a $gate first ?
    let second = spawn run ${ctx.xsh_bin} $script $path $ready_b $gate second ?
    defer { first.cancel(signal: "KILL", kill_after: 0ms) }
    defer { second.cancel(signal: "KILL", kill_after: 0ms) }
    var ready = false
    for _ in range(500) {
      if ready_a.exists() and ready_b.exists() {
        ready = true
        break
      }

      time.sleep(10ms)
    }

    assert ready
    let lock = fs.lock(root / "audit.json.lock")?
    gate.write_atomic("go")
    time.sleep(100ms)
    assert ! path.exists()?
    fs.unlock(lock)
    let initial = process.wait_any([first, second])?
    assert initial.status.ok
    let remaining = if initial.index == 0 { second } else { first }
    let finished = process.wait_any([remaining])?
    assert finished.status.ok
  }
  let latest = intent.object_at(cache.read(path), "latest")?
  assert "first" in latest and "second" in latest
}

test lock_symlink_refuses_write { |ctx|
  let root = test.temp_dir(ctx, name: "lock-link")?
  let outside = root / "outside"
  outside.write_atomic("untouched")
  let lock = root / "audit.json.lock"
  let linked = run.capture --text ln -s $outside $lock
  assert linked.status.ok
  let path = root / "audit.json"
  let result = cache.commit(path, {}, {latest: {item: 1}})
  assert result is Err(_)
  assert outside.read_text()? == "untouched" and ! path.exists()?
}
