##! Cargo release policy and safe repair plans.

use cargo_release
use fleet.intent

type Object = Map[Str, Any]

pure policy() -> Object {
  {version_fields: ["package.version", "workspace.package.version"], required_fields: ["name", "version", "license", "repository", "readme"], bump_command: "run the version-controlled Cargo release bump script after its dry run", bump_scripts: ["tools/bump_minor_release.sh", "scripts/bump_minor_release.sh"], bump_requirements: ["cargo owner", "cargo search", "cargo publish", "--dry-run", "git commit", "git tag"]}
}
proc write(root: Path, name: Str, value: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(value)
  Ok()
}
proc bump(root: Path) {
  write(root, "tools/bump_minor_release.sh", "#!/bin/sh\ncargo owner --list\ncargo search demo --limit 1\ncargo publish --dry-run\ngit commit -m release\ngit tag -a demo-v1.2.3\ncargo publish\n")
  Ok()
}

test single_package_safe_fix [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "README.md", "# demo\n")
  let source = "[package]\nname = \"demo\"\nversion = \"1.2.3\"\nlicense = \"MIT\"\nreadme = \"README.md\"\n"
  write(root, "Cargo.toml", source)
  bump(root)
  let rows = cargo_release.check(root, "acme/demo", ["crates-io"], policy())?
  assert rows.len() == 1 and rows[0].fixable and rows[0].message == "repository metadata is missing"
  let changes = cargo_release.plan(root, "acme/demo", ["crates-io"], policy())?
  assert changes.len() == 1
  assert changes.get("Cargo.toml")? == source + "repository = \"https://github.com/acme/demo\"\n"
  assert (root / "Cargo.toml").read_text()? == source
  write(root, "Cargo.toml", changes.get("Cargo.toml")?)
  assert cargo_release.check(root, "acme/demo", ["crates-io"], policy())?.is_empty()
  assert cargo_release.plan(root, "acme/demo", ["crates-io"], policy())?.is_empty()
}

test workspace_inheritance_and_unpublished_members [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "README.md", "# workspace\n")
  write(root, "Cargo.toml", "[workspace]\nmembers = [\"crates/*\"]\n[workspace.package]\nversion = \"2.0.0\"\nlicense = \"MIT\"\nrepository = \"https://github.com/acme/demo\"\nreadme = \"README.md\"\n")
  write(root, "crates/one/Cargo.toml", "[package]\nname = \"one\"\nversion.workspace = true\nlicense.workspace = true\nrepository.workspace = true\nreadme.workspace = true\n")
  write(root, "crates/two/Cargo.toml", "[package]\nname = \"two\"\nversion = \"0.6.0\"\nlicense.workspace = true\nrepository.workspace = true\nreadme.workspace = true\n")
  write(root, "crates/internal/Cargo.toml", "[package]\nname = \"internal\"\npublish = false\n")
  bump(root)
  assert cargo_release.check(root, "acme/demo", [], policy())?.is_empty()
  assert cargo_release.plan(root, "acme/demo", [], policy())?.is_empty()
  write(root, "Cargo.toml", "[workspace]\nmembers = [\"crates/internal\"]\n[workspace.package]\npublish = false\n")
  write(root, "crates/internal/Cargo.toml", "[package]\nname = \"internal\"\npublish.workspace = true\n")
  assert cargo_release.check(root, "acme/demo", [], policy())?.is_empty()
  assert cargo_release.plan(root, "acme/demo", [], policy())?.is_empty()
}

test wrong_origin_and_readme_are_not_fixable [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\nversion = \"1.2.3\"\nlicense = \"MIT\"\nrepository = \"https://github.com/someone-else/demo\"\nreadme = \"../../outside.md\"\n")
  let rows = cargo_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 3
  assert "points outside" in rows[0].message and ! rows[0].fixable
  assert "README" in rows[1].message and ! rows[1].fixable
  assert "version-controlled Cargo registry bump procedure" in rows[2].message
  assert cargo_release.plan(root, "acme/demo", [], policy())?.is_empty()
}

test missing_and_ambiguous_bump_scripts [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\nversion = \"1\"\nlicense = \"MIT\"\nrepository = \"https://github.com/acme/demo\"\n")
  write(root, "README.md", "# demo\n")
  let absent = cargo_release.check(root, "acme/demo", [], policy())?
  assert absent.len() == 1 and "version-controlled" in absent[0].message
  write(root, "tools/bump_minor_release.sh", "# cargo owner\ncargo search\n")
  let missing = cargo_release.check(root, "acme/demo", [], policy())?
  assert missing.len() == 1 and missing[0].message == "release bump procedure is missing cargo owner, cargo publish, --dry-run, git commit, git tag"
  write(root, "scripts/bump_minor_release.sh", "cargo owner\n")
  let ambiguous = cargo_release.check(root, "acme/demo", [], policy())?
  assert ambiguous.len() == 1 and "multiple Cargo release bump scripts" in ambiguous[0].message
}

test unsafe_symlink_manifest_and_readme [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "repo"
  root.mkdir()
  let outside = base / "outside"
  outside.mkdir()
  write(outside, "README.md", "# outside\n")
  write(outside, "Cargo.toml", "[package]\nname='out'\n")
  let link = root / "linked"
  let result = run.capture --text ln -s $outside $link
  assert result.status.ok
  write(root, "Cargo.toml", "[workspace]\nmembers = ['linked']\n[package]\nname='demo'\nversion='1'\nlicense='MIT'\nrepository='https://github.com/acme/demo'\nreadme='linked/README.md'\n")
  bump(root)
  let rows = cargo_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 1 and "README" in rows[0].message
  assert cargo_release.plan(root, "acme/demo", [], policy())?.is_empty()
}

test workspace_member_symlink_and_fix_boundaries [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers = ['linked', 'crates/*']\n")
  write(root, "crates/real/Cargo.toml", "[package]\nname = 'real'\nversion = '1'\nlicense = 'MIT'\n")
  write(root, "crates/real/README.md", "# real\n")
  bump(root)
  let link = root / "linked"
  let target = root / "crates/real"
  let result = run.capture --text ln -s $target $link
  assert result.status.ok
  let rows = cargo_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 3
  assert rows[0].file == "crates/real/Cargo.toml" and rows[0].fixable
  assert rows[1].file == "linked/Cargo.toml" and rows[1].fixable
  assert rows[2].file == "linked/Cargo.toml" and "README" in rows[2].message
  let plans = cargo_release.plan(root, "acme/demo", [], policy())?
  assert plans.len() == 2 and "linked/Cargo.toml" in plans
}

test inheritance_errors_and_policy_sources [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers = ['pkg']\n[package]\nname='root'\nversion='1'\nlicense='MIT'\nrepository='https://github.com/acme/demo'\n")
  write(root, "README.md", "root\n")
  write(root, "pkg/Cargo.toml", "[package]\nname='child'\nversion.workspace = true\nlicense.workspace = true\nrepository.workspace = true\nreadme.workspace = true\n")
  bump(root)
  let rows = cargo_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 4
  assert [row.message for row in rows] == ["version.workspace = true has no workspace version", "license.workspace = true has no workspace license", "repository.workspace = true has no workspace repository", "declare an existing package README or add the Cargo default README.md"]
  assert [row.fixable for row in rows] == [false, false, false, false]
  let restricted = policy().set("version_fields", ["package.version"])
  let restricted_rows = cargo_release.check(root, "acme/demo", [], restricted)?
  assert restricted_rows[0].message == "workspace.package.version is not an approved version source"
}

test repository_plan_preserves_existing_sections [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let source = "[package]\nname = 'demo'\nversion = '1'\n[dependencies]\nserde = '1'\n"
  write(root, "Cargo.toml", source)
  let changes = cargo_release.plan(root, "acme/demo", [], policy())?
  assert changes.get("Cargo.toml")? == "[package]\nname = 'demo'\nversion = '1'\nrepository = \"https://github.com/acme/demo\"\n[dependencies]\nserde = '1'\n"
  assert (root / "Cargo.toml").read_text()? == source
}

test origin_casefold_and_git_suffix [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "README.md", "# demo\n")
  bump(root)
  let base = "[package]\nname='demo'\nversion='1'\nlicense='MIT'\n"
  write(root, "Cargo.toml", base + "repository='https://github.com/acme/Straße'\n")
  assert cargo_release.check(root, "acme/STRASSE", [], policy())?.is_empty()
  write(root, "Cargo.toml", base + "repository='https://github.com/acme/STRASSE.GIT'\n")
  let rows = cargo_release.check(root, "acme/strasse", [], policy())?
  assert rows.len() == 1 and "points outside" in rows[0].message
}

test member_globs_must_be_checkout_relative [fs, error] { |ctx|
  let root = ctx.temp_root / "repo"
  write(root, "Cargo.toml", f"[workspace]\nmembers = ['{root}/pkg', '../repo/pkg']\n")
  write(root, "pkg/Cargo.toml", "[package]\nname = 'local'\n")
  assert cargo_release.plan(root, "acme/demo", [], policy())?.is_empty()
}
