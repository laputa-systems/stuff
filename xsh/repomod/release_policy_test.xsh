##! Release policy validation at the package boundary.

use fleet.intent
use release_policy

test invalid_policy_inputs_are_not_used_as_paths [fs, error] { |ctx|
  let file = ctx.file.parent().parent().parent() / "fleet/policy/release-policy.toml"
  let data = codec.read("toml", file)?.require(intent.Object)?
  release_policy.validate(data)
  let binary = intent.object_at(data, "binary")?
  for key in ["portable_targets", "macos_targets"] {
    assert release_policy.validate(data.set("binary", binary.set(key, ["duplicate", "duplicate"]))) is Err(_)
  }

  assert release_policy.validate(data.set("binary", binary.set("linux_musl_suffix", ""))) is Err(_)
  let cargo = intent.object_at(data, "cargo")?
  for scripts in [["../external"], ["/external"], ["local", "local"], [""]] {
    assert release_policy.validate(data.set("cargo", cargo.set("bump_scripts", scripts))) is Err(_)
  }

  assert release_policy.validate(data.set("cargo", cargo.set("version_fields", ["unknown"]))) is Err(_)
  let npm = intent.object_at(data, "npm")?
  for files in [["../package-lock.json"], ["yarn.lock", "yarn.lock"], ["unknown"]] {
    assert release_policy.validate(data.set("npm", npm.set("lockfiles", files))) is Err(_)
  }

  let pypi = intent.object_at(data, "pypi")?
  assert release_policy.validate(data.set("pypi", pypi.set("build_backend", false))) is Err(_)
}
