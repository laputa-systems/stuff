##! Offline audit manifest and lockfile fixtures.
use audit_manifests as audit

proc write(root: Path, name: Str, text: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write(text)
  Ok(())
}

test source_classification {
  assert audit.normalize_python("Foo_Bar...Baz") == "foo-bar-baz"
  assert audit.normalize_rust("Straße_ABC") == "strasse-abc"
  assert audit.pep508_name(" Foo_Bar[extra]>=1 ; python_version > '3' ") == "foo-bar"
  assert audit.pep508_name("Foo @ git+https://example/repo") == "foo"
  assert audit.pep508_name("# comment") == null
  assert audit.pep508_is_filesystem("foo @ https://example/pkg")
  assert audit.pep508_is_git_url("foo @ git+https://example/pkg")
  assert ! audit.pep508_is_git_url("foo @ https://example/pkg")
  assert audit.js_spec_is_git("https://example/repo.git#main")
  assert audit.js_spec_is_git("github:owner/repo")
  assert ! audit.js_spec_is_git("https://example/archive.tar.gz")
  assert audit.js_spec_is_filesystem("workspace:*")
  assert audit.js_spec_is_filesystem("C:\\project")
  assert ! audit.js_spec_is_filesystem("^1.2.3")
}

test python_and_cargo_locks [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(
    root,
    "pyproject.toml",
    "[project]\ndependencies=['Foo_Bar>=1', 42, 'pkg @ file:../pkg']\n[project.optional-dependencies]\nz=['Z>=1']\na=['A>=1']\n[dependency-groups]\ndev=['Dev>=1', {include-group='other'}]\n",
  )
  let direct = audit.python_direct(root)?
  assert direct.error == null and direct.document != null
  assert direct.specs == ["Foo_Bar>=1", "pkg @ file:../pkg", "Z>=1", "A>=1", "Dev>=1"]
  write(
    root,
    "uv.lock",
    "[[package]]\nname='Zed_pkg'\nversion='1'\n[[package]]\nname='aa'\nversion='4'\n[[package]]\nname='zed-pkg'\nversion='2'\n[[package]]\nname='bad'\nversion=1\n",
  )
  let uv = audit.read_locked(root / "uv.lock", "pypi")?
  assert uv.error == null and uv.order == ["zed-pkg", "aa"]
  assert uv.versions.get("zed-pkg")? == ["1", "2"]
  assert audit.first_versions(uv).get("zed-pkg")? == "1"
  write(root, "Cargo.lock", "[[package]]\nname='FOO_Bar'\nversion='1'\n[[package]]\nname='foo-bar'\nversion='2'\n")
  let cargo = audit.read_locked(root / "Cargo.lock", "cargo")?
  assert cargo.versions.get("foo-bar")? == ["1", "2"]
  write(root, "Cargo.lock", "invalid=[")
  assert audit.read_locked(root / "Cargo.lock", "cargo")?.error != null
  (root / "uv-link.lock").symlink(to: p"uv.lock")
  let skipped = audit.read_locked(root / "uv-link.lock", "pypi")?
  assert skipped.error == null and skipped.versions.is_empty()
  write(root, "pyproject.toml", "invalid=[")
  assert audit.python_direct(root)?.error != null
}

test js_roots_dependencies_and_relative_paths [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(
    root,
    "package.json",
    r"""{"dependencies":{"a":"1","b":"2"},"devDependencies":{"a":"3","bad":9},"optionalDependencies":{"a":"4"}}""",
  )
  write(root, "z/package.json", "{}")
  write(root, "a/package.json", "{}")
  write(root, "node_modules/evil/package.json", "{}")
  write(root, "other.txt", "content")
  (root / "alias").symlink(to: p"a")
  let projects = audit.js_project_roots(root)?
  assert projects == [root, root / "a", root / "z"]
  let deps = audit.js_direct(root)?
  assert deps.get("a")? == "4" and deps.get("b")? == "2" and "bad" not in deps
  assert audit.is_relative_js_dependency(root, root / "a", "workspace:*")?
  assert audit.is_relative_js_dependency(root, root / "a", "workspace:other")?
  assert audit.is_relative_js_dependency(root, root / "a", "file:../other.txt")?
  assert audit.is_relative_js_dependency(root, root / "a", "file:../z")?
  assert ! audit.is_relative_js_dependency(root, root / "a", "file:../../outside")?
  assert ! audit.is_relative_js_dependency(root, root, "workspace:C:\\outside")?
  assert ! audit.is_relative_js_dependency(root, root, "https://example.test/repo")?
}

test pnpm_locks_and_policy [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  let lock = "importers:\n  .:\n    dependencies:\n      zed:\n        version: 1.2.3(peer@4)\n      '@scope/a':\n        version: 3.4\npackages:\n  zed@1.2.3: {}\n  '@scope/a@3.4.0': {}\n---\nsnapshots:\n  zed@1.2.3(peer@4): {}\n  zed@2.0.0: {}\n"
  write(root, "pnpm-lock.yaml", lock)
  let all = audit.pnpm_all(root)?
  assert all.error == null and all.order == ["zed", "@scope/a"]
  assert all.versions.get("zed")? == ["1.2.3", "2.0.0"]
  let locked = audit.pnpm_locked(root)?
  assert locked.get("zed")? == "1.2.3" and locked.get("@scope/a")? == "3.4"
  write(
    root,
    "pnpm-workspace.yaml",
    "minimumReleaseAge: 120 # comment\nminimumReleaseAgeExclude:\n  - 'safe@1.0'\n  # keep\n  - \"scope/*\"\n",
  )
  write(root, ".npmrc", "minimum-release-age=20\n")
  let policy = audit.js_release_policy(root, root)?
  assert policy.minimum_age_minutes == 120 and policy.exempt == ["safe@1.0", "scope/*"]
  write(root, "child/package.json", "{}")
  write(root, "child/pnpm-workspace.yaml", "packages:\n - x\n")
  write(root, "child/.npmrc", "other=1\n")
  let child = audit.js_release_policy(root, root / "child")?
  assert child.minimum_age_minutes == 20 and child.exempt.is_empty()
  write(root, "child/.npmrc", "minimum-release-age=bad\n")
  if let Err(problem) = audit.js_release_policy(root, root / "child") {
    assert problem.message == "minimum-release-age must be a whole number of minutes, got 'bad'"
  } else {
    fail "accepted invalid age"
  }

  write(root, "pnpm-lock.yaml", "packages: []\n")
  assert audit.pnpm_all(root)?.error == "packages must be a mapping"
  write(root, "pnpm-lock.yaml", "packages: {}\n---\n- value\n")
  assert audit.pnpm_all(root)?.error == "lockfile must contain mappings"
}

test go_requirements_and_replace [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(
    root,
    "go.mod",
    "module example.com/app\nrequire a v1.0.0 // indirect\nrequire (\n  z v2.0.0\n  a v1.1.0\n)\nreplace x => ../local\nreplace y v1 => github.com/y v2\nreplace z => ./here // note\n",
  )
  let got = audit.go_requirements(root)?
  assert got.order == ["a", "z"] and got.versions.get("a")? == "v1.1.0" and got.direct.get("a")? == true
  assert audit.go_replace_filesystem(root)? == ["replace x => ../local", "replace z => ./here // note"]
}

test missing_files_are_absent [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  assert audit.read_locked(root / "Cargo.lock", "cargo")?.versions.is_empty()
  assert audit.python_direct(root)?.document == null
  assert audit.js_direct(root)?.is_empty()
  assert audit.js_project_roots(root)?.is_empty()
  assert audit.pnpm_all(root)?.error == null and audit.pnpm_all(root)?.versions.is_empty()
  assert audit.pnpm_locked(root)?.is_empty()
  assert audit.js_release_policy(root, root)?.minimum_age_minutes == 1440
  assert audit.go_requirements(root)?.versions.is_empty()
  assert audit.go_replace_filesystem(root)?.is_empty()
}

test pnpm_fallback_and_refusals [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(
    root,
    "pnpm-lock.yaml",
    "packages:\n  beta@2.0.0: {}\n  alpha@1.0.0: {}\nsnapshots:\n  alpha@1.0.0(peer@2): {}\n  alpha@1.1.0: {}\n",
  )
  let all = audit.pnpm_all(root)?
  assert all.error == null and all.order == ["beta", "alpha"]
  assert all.versions.get("alpha")? == ["1.0.0", "1.1.0"]
  assert audit.pnpm_locked(root)?.get("alpha")? == "1.0.0"
  write(root, "pnpm-lock.yaml", "")
  assert audit.pnpm_all(root)?.error == "lockfile must contain mappings"
  write(root, "pnpm-lock.yaml", "packages:\n  a: [\n")
  assert audit.pnpm_all(root)?.error != null
  write(root, "pnpm-workspace.yaml", "minimumReleaseAge: invalid\n")
  if let Err(problem) = audit.js_release_policy(root, root) {
    assert problem.message == "minimumReleaseAge must be a whole number of minutes, got 'invalid'"
  } else {
    fail "accepted invalid workspace policy"
  }
}

test linked_manifests_ignored [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(root, "source.toml", "[project]\ndependencies=['real']\n")
  (root / "pyproject.toml").symlink(to: p"source.toml")
  assert audit.python_direct(root)?.document == null
  write(root, "source.json", r"""{"dependencies":{"real":"1"}}""")
  (root / "package.json").symlink(to: p"source.json")
  assert audit.js_direct(root)?.is_empty() and audit.js_project_roots(root)?.is_empty()
  write(root, "source.yaml", "packages:\n  pkg@1.0.0: {}\n")
  (root / "pnpm-lock.yaml").symlink(to: p"source.yaml")
  assert audit.pnpm_all(root)?.versions.is_empty()
}

test local_paths_cannot_resolve_outside [fs, error] {
  let tmp = fs.tempdir()?
  let base = tmp.host_path()?
  let root = base / "project"
  root.mkdir()
  write(base, "outside.txt", "external")
  write(root, "inside.txt", "inside")
  (root / "outside-link").symlink(to: p"../outside.txt")
  (root / "inside-link").symlink(to: p"inside.txt")
  assert ! audit.is_relative_js_dependency(root, root, "file:outside-link")?
  assert audit.is_relative_js_dependency(root, root, "file:inside-link")?
}

test pnpm_merged_mapping_order [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(
    root,
    "pnpm-lock.yaml",
    "first: &first\n  z@1.0.0: {}\n  a@1.0.0: {}\nsecond: &second\n  q@1.0.0: {}\n  v@1.0.0: {}\npackages:\n  own@1.0.0: {}\n  <<: [*first, *second]\n  end@1.0.0: {}\n",
  )
  let result = audit.pnpm_all(root)?
  assert result.error == null
  assert result.order == ["q", "v", "z", "a", "own", "end"]
}

test overlapping_yaml_merges_are_refused [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(root, "pnpm-lock.yaml", "a: &a {pkg@1.0.0: {}}\nb: &b {pkg@1.0.0: {}}\npackages:\n  <<: [*a, *b]\n")
  let result = audit.pnpm_all(root)?
  assert result.error != null and result.versions.is_empty()
}

test duplicate_json_manifest_is_unreadable [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(root, "package.json", r"""{"dependencies":{"first":"1"},"dependencies":{"second":"2"}}""")
  assert audit.js_direct(root)?.is_empty()
}
