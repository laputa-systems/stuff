use dependency_model as model
use dependency_store as store
use dependency_wire as wire
use fleet.intent

pure inspection(name: Str, commit: Str?, blob: Str = "a") -> Result[store.Inspection, Error] {
  let data = wire.repository_data(name, ["tool"], [model.InputFile(path: "package.json", blob:)], [])?
  Ok(store.Inspection(data:, commit:))
}

proc index(file: Path) -> Result[intent.Object, Error] {
  let raw = codec.decode("json", file.read_text()?)?
  raw.require(intent.Object)
}

test full_snapshot_is_idempotent_and_keeps_unchanged_commit { |ctx|
  let root = test.temp_dir(ctx, name: "stable")?
  let first = inspection("acme/tool", "old")?
  let initial = store.snapshot(root, [first], false)?
  assert initial.written == [root / "repos/acme/tool.json", root / "index.json"]
  assert initial.deleted.is_empty()
  assert store.check(root, [first], false)?.drifted.is_empty()
  let before = (root / "index.json").read_bytes()?
  let moved = inspection("acme/tool", "new")?
  let repeated = store.snapshot(root, [moved], false)?
  assert repeated.written.is_empty() and repeated.entries.get("acme/tool")?.commit == "old"
  assert (root / "index.json").read_bytes()? == before
  let changed = inspection("acme/tool", "new", "different")?
  let drift = store.check(root, [changed], false)?
  assert drift.drifted == [root / "repos/acme/tool.json", root / "index.json"]
  assert (root / "index.json").read_bytes()? == before
  let updated = store.snapshot(root, [changed], false)?
  assert updated.entries.get("acme/tool")?.commit == "new"
  assert store.check(root, [changed], false)?.drifted.is_empty()
}

test filtered_snapshots_preserve_other_repositories_and_reject_bad_index { |ctx|
  let root = test.temp_dir(ctx, name: "filtered")?
  let a = inspection("acme/a", "one")?
  let b = inspection("other/b", "two")?
  let full = store.snapshot(root, [b, a], false)?
  assert full.written.len() == 3
  let other = root / "repos/other/b.json"
  let saved = other.read_bytes()?
  let before = (root / "index.json").read_bytes()?
  let filtered = store.snapshot(root, [inspection("acme/a", "new")?], true)?
  assert filtered.written.is_empty() and filtered.deleted.is_empty()
  assert other.read_bytes()? == saved and (root / "index.json").read_bytes()? == before
  let bad = "{\"schema\":1,\"parser_version\":99,\"repositories\":{}}\n"
  (root / "index.json").write_atomic(bad)
  let rejected = store.snapshot(root, [inspection("acme/a", "new", "changed")?], true)
  assert rejected is Err(_)
  assert (root / "index.json").read_text()? == bad and other.read_bytes()? == saved
  let malformed = "{"
  (root / "index.json").write_atomic(malformed)
  let invalid = store.snapshot(root, [a], true)
  assert invalid is Err(_)
  assert (root / "index.json").read_text()? == malformed
}

test full_snapshot_removes_dropped_files_without_following_symlinks { |ctx|
  let root = test.temp_dir(ctx, name: "delete")?
  let a = inspection("acme/a", "one")?
  let b = inspection("other/b", "two")?
  let _ = store.snapshot(root, [a, b], false)?
  let external = root / "outside.json"
  external.write_atomic("untouched")
  let link = root / "repos/acme/linked.json"
  let created = run.capture --text ln -s $external $link
  assert created.status.ok
  let extra = root / "repos/other/b.json"
  let report = store.check(root, [a], false)?
  assert extra in report.drifted
  assert link not in report.drifted
  let result = store.snapshot(root, [a], false)?
  assert result.deleted == [extra]
  assert ! extra.exists()? and ! (root / "repos/other").exists()?
  assert link.is_symlink()? and external.read_text()? == "untouched"
}

test invalid_recorded_state_and_corrupt_index_are_rebuilt { |ctx|
  let root = test.temp_dir(ctx, name: "corrupt")?
  let old = inspection("acme/tool", "old")?
  let _ = store.snapshot(root, [old], false)?
  let index_path = root / "index.json"
  let document = index(index_path)?
  let repositories = intent.object_at(document, "repositories")?
  let broken = intent.object_at(repositories, "acme/tool")?.set("state", ["complete"])
  let damaged = document.set("repositories", repositories.set("acme/tool", broken))
  index_path.write_atomic(codec.encode("json", damaged)?)
  let moved = inspection("acme/tool", "new")?
  let repaired = store.snapshot(root, [moved], false)?
  assert repaired.written == [index_path]
  assert repaired.entries.get("acme/tool")?.commit == "new"
  index_path.write_atomic(bytes.from_ints([255])?)
  assert store.check(root, [moved], false)?.drifted == [index_path]
  assert store.snapshot(root, [moved], false)?.written == [index_path]
}

test unsafe_paths_are_refused_before_any_write { |ctx|
  let root = test.temp_dir(ctx, name: "refuse")?
  let invalid = inspection("../escape", "one")?
  let refused = store.snapshot(root, [invalid], false)
  assert refused is Err(_)
  assert ! (root / "index.json").exists()?
  let outside = root / "outside"
  outside.mkdir()
  let repos = root / "repos"
  let created = run.capture --text ln -s $outside $repos
  assert created.status.ok
  let blocked = store.snapshot(root, [inspection("acme/tool", "one")?], false)
  assert blocked is Err(_)
  assert ! (outside / "acme/tool.json").exists()? and ! (root / "index.json").exists()?
}

test first_filtered_snapshot_matches_full_snapshot { |ctx|
  let root = test.temp_dir(ctx, name: "first-filtered")?
  let selected = root / "selected"
  let full = root / "full"
  let item = inspection("acme/tool", "one")?
  let _ = store.snapshot(selected, [item], true)?
  let _ = store.snapshot(full, [item], false)?
  assert (selected / "index.json").read_bytes()? == (full / "index.json").read_bytes()?
  assert (selected / "repos/acme/tool.json").read_bytes()? == (full / "repos/acme/tool.json").read_bytes()?
}

test filtered_update_keeps_unselected_index_fields { |ctx|
  let root = test.temp_dir(ctx, name: "preserve")?
  let a = inspection("acme/a", "one")?
  let b = inspection("acme/b", "two")?
  let _ = store.snapshot(root, [a, b], false)?
  let file = root / "index.json"
  let data = index(file)?
  let rows = intent.object_at(data, "repositories")?
  let other = intent.object_at(rows, "acme/b")?.set("extra", "preserve")
  let updated = data.set("repositories", rows.set("acme/b", other))
  file.write_atomic(codec.encode("json", updated)?)
  let saved = (root / "repos/acme/b.json").read_bytes()?
  let _ = store.snapshot(root, [inspection("acme/a", "new", "changed")?], true)?
  let after = intent.object_at(index(file)?, "repositories")?
  assert intent.field(intent.object_at(after, "acme/b")?, "extra") is "preserve"
  assert intent.field(intent.object_at(after, "acme/b")?, "commit") is "two"
  assert (root / "repos/acme/b.json").read_bytes()? == saved
}

test selected_file_symlink_is_refused { |ctx|
  let root = test.temp_dir(ctx, name: "file-link")?
  let outside = root / "outside"
  outside.write_atomic("safe")
  let directory = root / "repos/acme"
  directory.mkdir()
  let target = directory / "tool.json"
  let created = run.capture --text ln -s $outside $target
  assert created.status.ok
  let result = store.snapshot(root, [inspection("acme/tool", "one")?], false)
  assert result is Err(_)
  assert target.is_symlink()? and outside.read_text()? == "safe"
  assert ! (root / "index.json").exists()?
}

test relative_inventory_paths_work_inside_fixture { |ctx|
  let root = test.temp_dir(ctx, name: "relative")?
  cd (root) {
    let item = inspection("acme/tool", "one")?
    let result = store.snapshot(p"inventory", [item], false)?
    assert result.written == [p"inventory/repos/acme/tool.json", p"inventory/index.json"]
    assert store.check(p"inventory", [item], false)?.drifted.is_empty()
  }?
}
