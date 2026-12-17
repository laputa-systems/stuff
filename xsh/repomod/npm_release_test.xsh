##! npm release policy and source-preserving repairs on disposable files.

use finding
use fleet.intent
use npm_release

pure policy() -> intent.Object {
  {lockfiles: ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]}
}

proc check(root: Path) -> Result[List[finding.Finding]] {
  npm_release.check(root, "acme/demo", policy())
}

proc plan(root: Path) -> Result[Map[Str, Str]] {
  npm_release.plan(root, policy())
}

test version_drift_repairs_only_the_versions [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"name\":\"demo\",\"version\":\"2.0.0\",\"packageManager\":\"npm@10\"}\n")
  let lock = root / "package-lock.json"
  let original = "{\n  \"name\": \"demo\",\n  \"version\": \"1.0.0\",\n  \"lockfileVersion\": 3,\n  \"packages\": {\"\": {\"name\": \"demo\", \"version\": \"1.0.0\"}, \"dep\": {\"version\": \"1.0.0\"}}\n}\n"
  lock.write(original)
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].fixable
  let edits = plan(root)?
  assert edits.len() == 1
  let updated = edits["package-lock.json"]
  assert updated == original.replace(
    "\"version\": \"1.0.0\",\n  \"lockfileVersion\"",
    with: "\"version\": \"2.0.0\",\n  \"lockfileVersion\"",
  )
    .replace("\"name\": \"demo\", \"version\": \"1.0.0\"", with: "\"name\": \"demo\", \"version\": \"2.0.0\"")
  assert lock.read_text()? == original
  lock.write(updated)
  assert check(root)?.is_empty()
  assert plan(root)?.is_empty()
}

test lockfile_v1_and_missing_root_version [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"version\":\"2.0.0\"}")
  let lock = root / "package-lock.json"
  lock.write("{\"version\":\"1.0.0\",\"lockfileVersion\":1,\"dependencies\":{}}\n")
  assert check(root)?[0].fixable
  let edited = plan(root)?["package-lock.json"]
  assert edited == "{\"version\":\"2.0.0\",\"lockfileVersion\":1,\"dependencies\":{}}\n"
  lock.write("{\"version\":\"2.0.0\",\"lockfileVersion\":3,\"packages\":{\"\":{\"name\":\"demo\"}}}\n")
  let rows = check(root)?
  assert rows.len() == 1 and ! rows[0].fixable and "root version is missing" in rows[0].message
  assert plan(root)?.is_empty()
}

test private_workspace_and_exclusions [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write(
    "{\"private\":true,\"workspaces\":[\"packages/*\",\"!packages/internal\"],\"packageManager\":\"npm@10\"}",
  )
  (root / "packages/public").mkdir()
  (root / "packages/public/package.json").write("{\"name\":\"public\",\"version\":\"1.2.3\"}")
  (root / "packages/internal").mkdir()
  (root / "packages/internal/package.json").write("{\"name\":\"internal\"}")
  let lock = root / "package-lock.json"
  lock.write("{\"lockfileVersion\":3,\"packages\":{\"\":{},\"packages/public\":{\"version\":\"1.2.3\"}}}")
  assert check(root)?.is_empty()
  lock.write("{\"lockfileVersion\":3,\"packages\":{\"\":{}}}")
  let rows = check(root)?
  assert rows.len() == 1 and "no entry for public workspace package packages/public" in rows[0].message
  (root / "package.json").write("{\"private\":true}")
  assert check(root)?.is_empty()
}

test validation_and_refusals [fs, error] { |ctx|
  let root = ctx.temp_root
  let package = root / "package.json"
  assert check(root)?[0].message == "npm tag requires readable package metadata"
  package.write("{\"version\":\"1\",\"workspaces\":[\"../outside/*\"]}")
  assert "repository-relative" in check(root)?[0].message
  package.write("{\"version\":\"1\"}")
  assert check(root)?[0].message == "commit one lockfile for the package manager used to publish"
  (root / "yarn.lock").write("")
  (root / "bun.lock").write("")
  assert "multiple package manager lockfiles" in check(root)?[0].message
  assert plan(root)?.is_empty()
}

test workspace_manifest_symlink_is_reported [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"private\":true,\"workspaces\":[\"packages/*\"]}")
  (root / "packages/a").mkdir()
  (root / "packages/a/package.json").symlink(to: root / "missing")
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].message == "workspace package manifest is a symlink"
}

test manager_lockfiles_and_workspace_diagnostics [fs, error] { |ctx|
  let root = ctx.temp_root
  let package = root / "package.json"
  package.write("{\"version\":\"1\",\"packageManager\":\"yarn@4\"}")
  let lock = root / "package-lock.json"
  lock.write("{\"version\":\"1\",\"lockfileVersion\":3,\"packages\":{\"\":{\"version\":\"1\"}}}")
  let mismatch = check(root)?
  assert mismatch.len() == 1 and mismatch[0].message == "packageManager selects yarn@4, but package-lock.json belongs to npm"
  package.write("{\"private\":true,\"workspaces\":{\"packages\":[\"packages/*\"]}}")
  (root / "packages/demo").mkdir()
  (root / "packages/demo/package.json").write("{\"version\":\"2\"}")
  lock.write("{\"lockfileVersion\":1,\"version\":\"1\"}")
  assert "v1 cannot verify" in check(root)?[0].message
  lock.write("{\"lockfileVersion\":3,\"packages\":{\"\":{},\"packages/demo\":{\"version\":\"1\"}}}")
  assert "version for packages/demo must match" in check(root)?[0].message
  package.write("{\"workspaces\":null}")
  assert "repository-relative" in check(root)?[0].message
}

test plan_preserves_unicode_and_refuses_ambiguous_structure [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"version\":\"é😀\"}")
  let lock = root / "package-lock.json"
  lock.write("{\"version\":\"old\",\"lockfileVersion\":3,\"packages\":{\"\":{\"version\":\"old\"}}}")
  let edited = plan(root)?["package-lock.json"]
  assert edited == "{\"version\":\"\\u00e9\\ud83d\\ude00\",\"lockfileVersion\":3,\"packages\":{\"\":{\"version\":\"\\u00e9\\ud83d\\ude00\"}}}"
  lock.write("{\"version\":\"old\",\"lockfileVersion\":3,\"packages\":{\"other\":{},\"\":{\"version\":\"old\"}}}")
  assert plan(root)?.is_empty()
}

test rejects_symlinked_root_and_lock [fs, error] { |ctx|
  let root = ctx.temp_root
  let package = root / "package.json"
  let other = root / "other"
  other.write("{\"version\":\"1\"}")
  package.symlink(to: other)
  assert "manifest is a symlink" in check(root)?[0].message
  assert plan(root)?.is_empty()
  package.remove()
  package.write("{\"version\":\"1\"}")
  (root / "package-lock.json").symlink(to: other)
  assert "lockfile is a symlink" in check(root)?[0].message
  assert plan(root)?.is_empty()
}

test recursive_workspaces_ignore_hidden_directories [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"private\":true,\"workspaces\":[\"packages/**\"]}")
  (root / "packages/.hidden/pkg").mkdir()
  (root / "packages/.hidden/pkg/package.json").write("{\"version\":\"1\"}")
  assert check(root)?.is_empty()
}

test recursive_workspaces_follow_in_tree_directory_links [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"private\":true,\"workspaces\":[\"packages/**\"]}")
  (root / "packages").mkdir()
  (root / "actual/pkg").mkdir()
  (root / "actual/pkg/package.json").write("{\"version\":\"1\"}")
  (root / "packages/link").symlink(to: root / "actual")
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].message == "commit one lockfile for the package manager used to publish"
}

test workspace_scans_confine_external_links_and_stop_cycles [fs, error] { |ctx|
  let root = ctx.temp_root / "repo"
  let outside = ctx.temp_root / "outside"
  (root / "packages").mkdir()
  (outside / "nested").mkdir()
  (outside / "nested/package.json").write("{\"version\":\"1\"}")
  (root / "package.json").write("{\"private\":true,\"workspaces\":[\"packages/**\"]}")
  (root / "packages/escape").symlink(to: outside)
  (root / "packages/loop").symlink(to: root)
  assert check(root)?.is_empty()
}

test boolean_lockfile_version_matches_python_v1 [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "package.json").write("{\"version\":\"2\"}")
  (root / "package-lock.json").write("{\"version\":\"1\",\"lockfileVersion\":true}")
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].fixable
  assert ! plan(root)?.is_empty()
  assert plan(root)?.get("package-lock.json")? == "{\"version\":\"2\",\"lockfileVersion\":true}"
}
