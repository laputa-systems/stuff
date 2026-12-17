use dependency_model as model
use dependency_store as store
use dependency_wire as wire
use fleet.intent

pure inspection(name: Str, commit: Str?, issues: List[model.Issue] = []) -> Result[store.Inspection, Error] {
  let data = wire.repository_data(name, ["tool"], [model.InputFile(path: "package.json", blob: "same")], issues)?
  Ok(store.Inspection(data:, commit:))
}

proc read_index(root: Path) -> Result[intent.Object, Error] {
  let decoded = codec.decode("json", (root / "index.json").read_text()?)?
  decoded.require()
}

# A damaged row must not prevent a different unchanged row retaining its original commit.
test damaged_record_does_not_discard_other_recorded_commits { |ctx|
  for damaged in ["entry", "state", "commit", "fingerprint"] {
    let root = test.temp_dir(ctx, name: f"row-{damaged}")?
    let a = inspection("acme/a", "old-a")?
    let b = inspection("acme/b", "old-b")?
    let _ = store.snapshot(root, [a, b], false)?
    let file = root / "index.json"
    let original = file.read_bytes()?
    let document = read_index(root)?
    let rows = intent.object_at(document, "repositories")?
    let row = intent.object_at(rows, "acme/a")?
    let broken = if damaged == "entry" {
      null
    } else if damaged == "state" {
      row.set("state", [])
    } else if damaged == "commit" {
      row.set("commit", [])
    } else {
      row.set("inputs_fingerprint", [])
    }
    file.write_atomic(codec.encode("json", document.set("repositories", rows.set("acme/a", broken)))?)
    let result = store.snapshot(root, [a, inspection("acme/b", "new-b")?], false)?
    assert result.entries.get("acme/a")?.commit == "old-a"
    assert result.entries.get("acme/b")?.commit == "old-b"
    assert result.written == [file]
    assert file.read_bytes()? == original
  }
}

# The recorded commit is reusable only if it exists and both input fingerprint and state match.
test recorded_commit_requires_present_commit_and_matching_state { |ctx|
  let root = test.temp_dir(ctx, name: "state")?
  let initial = inspection("acme/tool", null)?
  let _ = store.snapshot(root, [initial], false)?
  let present = store.snapshot(root, [inspection("acme/tool", "first")?], false)?
  assert present.entries.get("acme/tool")?.commit == "first"
  let no_current_commit = store.check(root, [inspection("acme/tool", null)?], false)?
  assert no_current_commit.entries.get("acme/tool")?.commit == "first"
  assert no_current_commit.drifted.is_empty()
  let issue = model.Issue(kind: "unsupported", message: "gap", path: null, locator: null)
  let partial = store.snapshot(root, [inspection("acme/tool", "second", [issue])?], false)?
  assert partial.entries.get("acme/tool")?.state == "partial"
  assert partial.entries.get("acme/tool")?.commit == "second"
  let repeated = store.snapshot(root, [inspection("acme/tool", "third", [issue])?], false)?
  assert repeated.entries.get("acme/tool")?.commit == "second"
  assert repeated.written.is_empty()
  let complete = store.snapshot(root, [inspection("acme/tool", "fourth")?], false)?
  assert complete.entries.get("acme/tool")?.state == "complete"
  assert complete.entries.get("acme/tool")?.commit == "fourth"
}
