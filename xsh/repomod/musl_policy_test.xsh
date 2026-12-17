##! Offline musl toolchain policy parsing and validation.
use musl_policy as policy

proc source() -> Result[Str] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  (catalog.parent() / "policy/musl-toolchain.toml").read_text()
}

test parse_checked_fleet_policy [fs, env, error] {
  let parsed = policy.parse(source()?)?
  assert parsed.upstream_version == "1.2.6" and parsed.upstream_released == "2026-03-20"
  let stable = policy.channel(parsed, "stable")?
  assert stable.branch == "3.24" and stable.packages["x86_64"]["musl"] == "1.2.6-r3"
  assert stable.manifests["amd64"].starts_with("sha256:")
  assert parsed.toolchain.archives["llvm"]["x86_64"].url.starts_with("https://")
  assert parsed.adapters["laputa-systems/zzz"].zig_version == "0.17.1"
  assert parsed.image != null and parsed.image.reference == "ghcr.io/joshuarli/musl-toolchain"
  if let Ok(_) = policy.channel(parsed, "edge") { fail "unknown channel must fail" }
}

test rejects_invalid_policy_and_digest [fs, env, error] {
  let original = source()?
  for bad in [
    "not valid = [",
    original.replace("version = 1\n", with: "version = 2\n"),
    original.replace("released = \"2026-03-20\"", with: "released = \"2026-02-30\""),
    original.replace("branch = \"3.24\"", with: "branch = \"edge\""),
    original.replace("sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6", with: "sha256:broken"),
    original.replace("musl-dev = \"1.2.6-r3\"", with: "musl-dev = \"1.2.5-r0\""),
  ] { if let Ok(_) = policy.parse(bad) { fail "invalid policy accepted" } }
}

test adapter_and_archive_checks [fs, env, error] {
  let original = source()?
  let bad = original + "\n[adapters.\"example/escape\"]\nkind = \"node-build\"\nworkflow = \"../outside.yml\"\n"
  if let Ok(_) = policy.parse(bad) { fail "escaping adapter path accepted" }
  let bad_kind = original + "\n[adapters.\"example/demo\"]\nkind = \"unsupported\"\n"
  if let Ok(_) = policy.parse(bad_kind) { fail "unknown adapter accepted" }
  let good = original + "\n[adapters.\"example/demo\"]\nkind = \"node-build\"\nworkflow = \".github/workflows/build.yml\"\n"
  let parsed = policy.parse(good)?
  let adapter = parsed.adapters["example/demo"]
  assert adapter.kind == "node-build" and adapter.workflow == ".github/workflows/build.yml" and adapter.lock == null
}

test load_refuses_symlink_and_invalid_paths [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let file = root / "policy.toml"
  file.write_atomic(source()?)
  let parsed = policy.load(file)?
  assert parsed.upstream_version == "1.2.6"
  let linked = root / "linked.toml"
  run ln -s $file $linked
  let result = policy.load(linked)
  if let Err(problem) = result { assert "is a symlink" in problem.message } else { fail "symlink must fail" }
  if let Ok(_) = policy.load(root / "missing") { fail "missing policy must fail" }
}

test checksums_are_normalized_and_exemptions_preserved [fs, env, error] {
  let original = source()?
  let initial = policy.parse(original)?
  let sha = initial.toolchain.musl_sha256
  let normalized = policy.parse(original.replace(sha, with: sha.upper()))?
  assert normalized.toolchain.musl_sha256 == sha
  assert normalized.stock_alpine_exemptions == initial.stock_alpine_exemptions
  assert normalized.owner_rebuilds == initial.owner_rebuilds
}
