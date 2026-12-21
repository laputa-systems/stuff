##! Upgrade findings from real lockfiles with offline registry replies.
use audit_latest as latest
use audit_upgrades as upgrades
use fleet.intent

test python_specifiers_and_ignores [fs, net, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "pyproject.toml").write_atomic(
    "[project]\nname = \"demo\"\nversion = \"1\"\ndependencies = [\"Requests<3\", \"other-pkg\", \"unknown\"]\n",
  )
  (root / "uv.lock").write_atomic(
    "[[package]]\nname = \"requests\"\nversion = \"2.1\"\n[[package]]\nname = \"other-pkg\"\nversion = \"1\"\n[[package]]\nname = \"unknown\"\nversion = \"2\"\n",
  )
  let versions: List[latest.Override] = [{ecosystem: "pypi", name: "requests", version: "3"}]
  let result = upgrades.review(root, "acme/demo", [], ["audit-upgrades:pypi:Other_Pkg"], {}, 1000.0, null, [], versions)?
  assert result.findings.len() == 2
  assert result.findings[0].message == "pypi:requests 2.1 is outdated; latest is 3"
  assert ! result.findings[0].fixable
  assert result.findings[1].message == "could not resolve latest version for pypi:unknown"
  assert result.findings[1].kind == "operational"
}

test rust_release_constraints_and_manifest_edits [fs, net, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "Cargo.toml").write_atomic(
    "[package]\nname = \"local\"\nversion = \"0.1.0\"\nrust-version = \"1.70\"\n[dependencies]\nserde = \"1\"\n",
  )
  (root / "Cargo.lock").write_atomic("[[package]]\nname = \"serde\"\nversion = \"1.0.0\"\n")
  let versions: List[latest.Override] = [{ecosystem: "crates", name: "serde", version: "2.0.0"}]
  let document = codec.decode(
    "json",
    "{\"crate_releases\":{\"public:serde:2.0.0\":{\"fetched_at\":999,\"release\":{\"rust_version\":\"1.80\",\"requirements\":[]}}}}",
  )?.require(intent.Object)?
  let held = upgrades.review(root, "acme/demo", [], [], document, 1000.0, null, [], versions)?
  assert held.findings.len() == 1
  assert ! held.findings[0].fixable and "1.80" in held.findings[0].message
  assert held.upgrades.is_empty()
  let allowed = upgrades.review(root, "acme/demo", [], [], {}, 1000.0, null, [], versions)?
  assert allowed.findings[0].fixable
  assert allowed.upgrades.get("serde")? == "2.0.0"
}

test ignored_npm_packages_are_held_back_by_the_fixer [error] {
  let ignored = ["gha-settings", "audit-upgrades:crates:serde", "audit-upgrades:npm:@cloudflare/vite-plugin"]
  assert upgrades.held_npm(ignored, {vite: "8.3.8"}) == ["vite", "@cloudflare/vite-plugin"]
}
