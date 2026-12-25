##! The list of crate releases that need code changes in their callers.

use breaking_upgrades

const policy = "version = 1\n[[crate]]\nname = \"sha2\"\nversion = \"0.11.0\"\nreason = \"digest output changed\"\n"

test only_an_upgrade_that_crosses_the_release_is_held [error] {
  let rows = breaking_upgrades.parse(policy)?
  assert breaking_upgrades.reason(rows, "sha2", "0.10.9", "0.11.0") == "sha2 0.11.0 breaks callers: digest output changed"
  assert breaking_upgrades.reason(rows, "sha2", "0.10.9", "0.12.1") != null
  assert breaking_upgrades.reason(rows, "sha2", "0.11.0", "0.12.1") == null
  assert breaking_upgrades.reason(rows, "sha2", "0.10.8", "0.10.9") == null
  assert breaking_upgrades.reason(rows, "sha1", "0.10.9", "0.11.0") == null
}

test refuses_a_policy_it_cannot_apply_exactly [error] {
  for source in [
    "",
    "version = 2\n[[crate]]\nname = \"a\"\nversion = \"1.0.0\"\nreason = \"b\"\n",
    policy.replace("0.11.0", with: "0.11"),
    policy + "note = \"extra\"\n",
    policy + policy.replace("version = 1\n", with: ""),
  ] {
    assert breaking_upgrades.parse(source) is Err(_), source
  }
}
