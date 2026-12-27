##! The language policy file: validation and the committed policy.

use language_class as class
use language_policy

const valid = """
  version = 1

  [[exception]]
  repository = "acme/demo"
  path = "tools/*"
  role = "oracle"
  reason = "Independent oracle."

  [[migrated]]
  repository = "acme/demo"
  paths = ["*"]
  baseline = ""
  reason = "XSH-first."
  """

test valid_policy_decodes_roles_and_surfaces [error] {
  let policy = language_policy.parse(valid)?
  assert policy.exceptions.len() == 1
  assert policy.exceptions[0].role == .Oracle
  assert policy.migrated[0].paths == ["*"]
  assert policy.migrated[0].baseline == ""
  assert language_policy.parse("version = 1\n")?.exceptions.is_empty()
  let scoped = language_policy.context(policy, "acme/demo", ["tool"])
  assert scoped.exceptions.len() == 1
  assert language_policy.context(policy, "acme/other", []).exceptions.is_empty()
}

test invalid_policies_are_rejected [error] {
  assert language_policy.parse("") is Err(_)
  assert language_policy.parse("version = 2\n") is Err(_)
  assert language_policy.parse("version = 1\nextra = 1\n") is Err(_)
  assert language_policy.parse(valid.replace("oracle", with: "wizard")) is Err(_)
  assert language_policy.parse(valid.replace("Independent oracle.", with: " ")) is Err(_)
  assert language_policy.parse(valid.replace("acme/demo", with: "demo")) is Err(_)
  assert language_policy.parse(valid.replace("paths = [\"*\"]", with: "paths = []")) is Err(_)
  assert language_policy.parse("version = 1\n[[migrated]]\nrepository = \"acme/demo\"\n") is Err(_)
  assert language_policy.parse(valid.replace("paths = [\"*\"]", with: "paths = [\"[z-a]\"]")) is Err(_)
  assert language_policy.parse(valid.replace("tools/*", with: "[z-a]")) is Err(_)
}

test committed_policy_is_valid [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let policy = language_policy.load(language_policy.policy_file(root / "fleet" / "catalog.toml"))?
  assert ! policy.migrated.is_empty()
  assert language_policy.rust_disposition(policy, "laputa-systems/stuff", "crates/stuff-oci/src/lib.rs") == .Native
  assert language_policy.rust_disposition(policy, "laputa-systems/stuff", "crates/stuff-cargo-shard/src/lib.rs") == .Transitional
  assert language_policy.rust_disposition(policy, "laputa-systems/xsh", "crates/xsh-fuzz/tests/support/effect_oracle.rs") == .Oracle
  assert language_policy.rust_disposition(policy, "laputa-systems/xsh", "experiments/native-lex/generated.rs") == .Generated
  for surface in policy.migrated {
    assert rx"^(?:[0-9a-f]{40}|[0-9a-f]{64})?$".matches(surface.baseline), f"{surface.repository} baseline is not a commit"
  }
}

test rust_dispositions_are_validated_and_scoped [error] {
  let source = """
    version = 1
    [[rust_disposition]]
    repository = "acme/demo"
    path = "src/lib.rs"
    disposition = "transitional"
    reason = "Replace after parity."
    """
  let policy = language_policy.parse(source)?
  assert language_policy.rust_disposition(policy, "acme/demo", "src/lib.rs") == .Transitional
  assert language_policy.rust_disposition(policy, "acme/demo", "src/other.rs") == .Unknown
  assert language_policy.rust_disposition(policy, "acme/other", "src/lib.rs") == .Unknown
  assert language_policy.parse(source.replace("transitional", with: "magic")) is Err(_)
  assert language_policy.parse(source.replace("src/lib.rs", with: "*")) is Err(_)
  assert language_policy.parse(source.replace("src/lib.rs", with: "../lib.rs")) is Err(_)
  assert language_policy.parse(source.replace("Replace after parity.", with: " ")) is Err(_)
  assert language_policy.parse(source + "\nextra = 1\n") is Err(_)
  assert language_policy.parse(source + source.replace("version = 1", with: "")) is Err(_)
}
