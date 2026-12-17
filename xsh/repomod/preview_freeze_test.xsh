use dependency_preview as preview
use fleet.intent
use preview_freeze as freeze

# The frozen dataset is an independent byte oracle for compact sorted JSON.
test fixture_round_trip_and_private_refusal { |ctx|
  let root = test.temp_dir(ctx, name: "freeze")?
  let original = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let copy = root / "source"
  let copied = run.capture --text cp -R $original $copy
  assert copied.status.ok
  let meta = codec.decode("json", (copy / "meta.json").read_text()?)?.require(intent.Object)?
  let timestamp = intent.field(meta, "rendered_at").require(Int)?
  let raw_status = codec.decode("json", (copy / "status.json").read_text()?)?
  let observations = preview.status_document(raw_status)?
  let public = {name: false for name in freeze.REPOSITORIES}
  let files = freeze.plan(
    copy / "inventory",
    copy / "loc",
    copy / "enrichment.json",
    freeze.REPOSITORIES,
    public,
    observations,
    timestamp,
  )?
  for {key, value} in files { assert value == (copy / key).read_text()? }
  let cache_path = copy / "enrichment.json"
  let cache = codec.decode("json", cache_path.read_text()?)?.require(intent.Object)?
  let seeded = cache.set("results", intent.object_at(cache, "results")?.set("private-secret@1", {note: "hidden"}))
    .set("sources", intent.object_at(cache, "sources")?.set("private-secret", ["secret"]))
  cache_path.write_atomic(codec.encode("json", seeded)?)
  let name = freeze.REPOSITORIES[0]
  let one = freeze.plan(
    copy / "inventory",
    copy / "loc",
    copy / "enrichment.json",
    [name],
    public,
    observations,
    timestamp,
  )?
  let only_index = codec.decode("json", one.get("inventory/index.json")?)?.require(intent.Object)?
  let rows = intent.object_at(only_index, "repositories")?
  assert rows.len() == 1 and name in rows
  assert "inventory/repos/" + freeze.REPOSITORIES[1] + ".json" not in one
  let only_status = codec.decode("json", one.get("status.json")?)?.require(intent.Object)?
  assert only_status.len() == 1 and name in only_status
  assert "private-secret" not in one.get("enrichment.json")?
  let output = root / "output"
  freeze.write(output, files)
  for {key, value} in files { assert value == (output / key).read_text()? }
  let forbidden = public.set(freeze.REPOSITORIES[0], true)
  assert freeze.plan(
    copy / "inventory",
    copy / "loc",
    copy / "enrichment.json",
    freeze.REPOSITORIES,
    forbidden,
    observations,
    timestamp,
  ) is Err(_)
  let unknown: Map[Str, Bool] = {}
  assert freeze.plan(
    copy / "inventory",
    copy / "loc",
    copy / "enrichment.json",
    freeze.REPOSITORIES,
    unknown,
    observations,
    timestamp,
  ) is Err(_)
  assert (output / "meta.json").read_text()? == files.get("meta.json")?
}

test output_path_validation_precedes_mutation { |ctx|
  let root = test.temp_dir(ctx, name: "paths")?
  let output = root / "output"
  output.mkdir()
  (output / "keep").write_atomic("safe")
  assert freeze.write(output, {"../escape": "bad"}) is Err(_)
  assert (output / "keep").read_text()? == "safe"
  let outside = root / "outside"
  outside.mkdir()
  let linked = root / "linked"
  let made = run.capture --text ln -s $outside $linked
  assert made.status.ok
  assert freeze.write(linked / "fixture", {"meta.json": "bad"}) is Err(_)
  assert ! (outside / "fixture").exists()?
}
