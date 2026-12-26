##! Upgrade findings from real lockfiles with offline registry replies.
use audit_latest as latest
use audit_sandbox as sandbox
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

test a_known_breaking_release_is_manual_and_the_safe_consumers_are_named [fs, net, env, time, error, io] { |ctx|
  let versions: List[latest.Override] = [{ecosystem: "crates", name: "sha2", version: "0.11.2"}]
  let found: List[upgrades.Review] = collect {
    for entry in [["acme/behind", "0.10.9"], ["acme/current", "0.11.0"], ["acme/pinned", "=0.10.9"]] {
      let repository = entry[0]
      let requirement = entry[1]
      let locked = requirement.replace("=", with: "")
      let root = ctx.temp_root / repository
      root.mkdir()
      (root / "Cargo.toml").write(
        f"[package]\nname = \"local\"\nversion = \"0.1.0\"\n[dependencies]\nsha2 = \"{requirement}\"\n",
      )
      (root / "Cargo.lock").write(f"[[package]]\nname = \"sha2\"\nversion = \"{locked}\"\n")
      yield upgrades.review(root, repository, [], [], {}, 1000.0, null, [], versions)?
    }
  }
  assert ! found[0].findings[0].fixable and found[0].upgrades.is_empty()
  assert "manual because sha2 0.11.0 breaks callers" in found[0].findings[0].message
  assert found[1].findings[0].fixable and "manual" not in found[1].findings[0].message
  assert "manual because sha2 0.11.0 breaks callers" in found[2].findings[0].message
  let rows = [@found[0].findings, @found[1].findings, @found[2].findings]
  assert upgrades.consumers(rows) == ["crates:sha2@0.11.2: safe for acme/current; manual for acme/behind, acme/pinned"]
  assert upgrades.consumers(found[1].findings).is_empty()
}

test ignored_npm_packages_are_held_back_by_the_fixer [error] {
  let ignored = ["gha-settings", "audit-upgrades:crates:serde", "audit-upgrades:npm:@cloudflare/vite-plugin"]
  assert upgrades.held_npm(ignored, {vite: "8.3.8"}) == ["vite", "@cloudflare/vite-plugin"]
}

test only_ecosystems_with_a_fixable_finding_are_relocked [fs, net, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "Cargo.toml").write("[package]\nname = \"local\"\nversion = \"0.1.0\"\n[dependencies]\nserde = \"1\"\n")
  (root / "Cargo.lock").write("[[package]]\nname = \"serde\"\nversion = \"1.0.0\"\n")
  (root / "pyproject.toml").write("[project]\nname = \"demo\"\nversion = \"1\"\ndependencies = [\"requests<3\"]\n")
  (root / "uv.lock").write("[[package]]\nname = \"requests\"\nversion = \"2.1\"\n")
  (root / "package.json").write("{\"name\":\"demo\"}\n")
  (root / "pnpm-lock.yaml").write("lockfileVersion: '9.0'\n")
  let tasks = sandbox.tasks(root, [])?
  assert [item.tool for item in tasks] == ["uv", "pnpm", "cargo"]
  let versions: List[latest.Override] = [
    {ecosystem: "crates", name: "serde", version: "1.0.5"},
    {ecosystem: "pypi", name: "requests", version: "3"},
  ]
  let stale = upgrades.review(root, "acme/demo", [], [], {}, 1000.0, null, [], versions)?
  assert stale.findings.len() == 2 and stale.upgrades.is_empty()
  assert [item.tool for item in upgrades.repair_tasks(tasks, stale.findings)?] == ["cargo"]
  (root / "Cargo.lock").write("[[package]]\nname = \"serde\"\nversion = \"1.0.5\"\n")
  let repaired = upgrades.review(root, "acme/demo", [], [], {}, 1000.0, null, [], versions)?
  assert upgrades.repair_tasks(tasks, repaired.findings)?.is_empty()
  let unknown = sandbox.UpgradeTask(directory: root, argv: ["gem", "update"], tool: "gem")
  assert upgrades.repair_tasks([unknown], stale.findings) is Err(_)
}
