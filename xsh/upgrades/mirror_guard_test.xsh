##! A mirror's availability and the packed digest promised to consumers differ.

use mirror_guard

const revision = "dddddddddddddddddddddddddddddddddddddddd"
const file = "node-v26.14.0-linux-x64-musl.tar.xz"

pure pin(sha256: Str) -> mirror_guard.Pin {
  {consumer: "joshuarli/usr", revision, source: "tools/sync/sync_node.xsh", file, sha256}
}

proc catalog(stage: Path, checksum: Str, size: Int) {
  (stage / "catalog.json").write_atomic(codec.encode("json", {registry: "mirror", schemaVersion: 1, generation: "fixture", artifacts: [{file, sha256: checksum, bytes: size, upstream: {sha256: checksum}}]})?)
  Ok()
}

test packed_bytes_must_match_consumer_lock [fs, error] { |ctx|
  let stage = test.temp_dir(ctx, name: "mirror-stage")?
  let old = bytes.from_text("old archive")
  let fresh = bytes.from_text("new archive")
  let old_digest = hash.sha256(old).hex()
  let new_digest = hash.sha256(fresh).hex()
  let artifact = stage / file
  artifact.write("old archive")
  catalog(stage, old_digest, old.len())
  assert mirror_guard.verify(stage, [pin(old_digest)])? == 1
  artifact.write("new archive")
  catalog(stage, new_digest, fresh.len())
  assert mirror_guard.verify(stage, [pin(old_digest)]) is Err(_)
  assert mirror_guard.verify(stage, [pin(new_digest)])? == 1
  # A stale or forged catalog must not be enough to pass.
  artifact.write("old archive")
  assert mirror_guard.verify(stage, [pin(new_digest)]) is Err(_)
}

test empty_missing_duplicate_and_traversal_refused [fs, error] { |ctx|
  let stage = test.temp_dir(ctx, name: "mirror-invalid")?
  let data = bytes.from_text("archive")
  let sha = hash.sha256(data).hex()
  catalog(stage, sha, data.len())
  assert mirror_guard.verify(stage, []) is Err(_)
  assert mirror_guard.verify(stage, [pin(sha)]) is Err(_)
  var invalid = pin(sha)
  invalid.file = "../escape"
  assert mirror_guard.verify(stage, [invalid]) is Err(_)
  (stage / file).write("archive")
  (stage / "catalog.json").write_atomic(codec.encode("json", {registry: "mirror", schemaVersion: 1, generation: "fixture", artifacts: [{file, sha256: sha, bytes: data.len()}, {file, sha256: sha, bytes: data.len()}]})?)
  assert mirror_guard.verify(stage, [pin(sha)]) is Err(_)
}

test staged_symlink_is_not_an_artifact [fs, error] { |ctx|
  let stage = test.temp_dir(ctx, name: "mirror-symlink")?
  let bytes = bytes.from_text("archive")
  let checksum = hash.sha256(bytes).hex()
  catalog(stage, checksum, bytes.len())
  let target = stage / "target"
  target.write("archive")
  (stage / file).symlink(to: target)
  assert mirror_guard.verify(stage, [pin(checksum)]) is Err(_)
  (stage / file).remove()
  (stage / file).write("archive")
  var another = pin(checksum)
  another.consumer = "acme/other"
  assert mirror_guard.verify(stage, [pin(checksum), another])? == 1
}

test upgrade_cli_preflight_checks_staged_bytes [fs, process, error] { |ctx|
  let stage = test.temp_dir(ctx, name: "mirror-cli")?
  let checksum = hash.sha256(bytes.from_text("archive")).hex()
  catalog(stage, checksum, 7)
  let artifact = stage / file
  artifact.write("archive")
  let pins = stage / "pins.json"
  pins.write_atomic(codec.encode("json", [pin(checksum)])?)
  let cli = ctx.core_dir / "upgrades/cli.xsh"
  let runtime = ctx.xsh_bin
  let good = run.capture --text --timeout=60s $runtime $cli mirror-check --stage $stage --pins $pins
  assert good.status.ok and good.stdout == "verified 1 supplied consumer pins across 1 staged artifacts\n" and good.stderr == ""
  artifact.write("changed")
  let bad = run.capture --text --timeout=60s $runtime $cli mirror-check --stage $stage --pins $pins
  assert ! bad.status.ok and "staged artifact digest does not match catalog" in bad.stderr
}
