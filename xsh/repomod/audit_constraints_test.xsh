##! Offline Cargo/MSRV and Python constraint fixtures.
use audit_cargo as cargo
use audit_constraints as constraints

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

test python_constraints_and_errors {
  for row in [
    ["==0.17.2", "0.17.3", "false"],
    ["==0.17.2", "0.17.2", "true"],
    ["===0.17.2", "0.17.3", "false"],
    ["==0.17.*", "0.17.9", "true"],
    ["==0.17.*", "0.18.0", "false"],
    ["!=0.17.3", "0.17.3", "false"],
    [">=1.0,<2", "2.1.0", "false"],
    [">=1.0,<2", "1.9.0", "true"],
    ["<=2.0", "2.0.0", "true"],
    [">1", "1.0.0", "false"],
    ["~=1.4.2", "1.4.9", "true"],
    ["~=1.4.2", "1.5.0", "false"],
    ["~=1.4", "1.9", "true"],
    ["~=1.4", "2.0", "false"],
    ["===1.*", "2.0", "true"],
  ] { assert constraints.specifier_admits(row[0], row[1])? == (row[2] == "true"), row.join(" ") }

  let invalid = constraints.specifier_admits("=1", "1")
  assert invalid is Err(_)
  if let Err(problem) = invalid { assert "unsupported Python version specifier" in problem.message }
  let collected = constraints.python_specifiers(
    ["Pinned[extra]==1.0 ; python_version >= '3.15'", "pinned>=0.5", "open", "other (~=1.4)"],
  )
  assert collected.get("pinned")? == ["==1.0", ">=0.5"]
  assert collected.get("other")? == ["~=1.4"]
  assert "open" not in collected
  let separated = constraints.python_specifiers(["\u{1c}foo>=1\u{1f}"])
  assert separated.get("foo")? == [">=1"]
  assert constraints.specifier_admits("\u{1c}>=1\u{1f}", "1.0")?
}

test cargo_requirements_and_release_conflicts {
  let first = cargo.RustDependency(
    name: "Some_Crate",
    manifest: "Cargo.toml",
    has_path: false,
    has_git: false,
    has_version: false,
    path_value: null,
    git_value: null,
    version_req: null,
    registry: null,
  )
  let next = {...first, version_req: "=1.2.3", has_version: true}
  let after = {...next, version_req: "=2.0.0"}
  let requirements = constraints.rust_version_reqs([first, next, after])
  assert requirements.get("some-crate")? == "=1.2.3"
  let conflict = constraints.pin_conflict([["some_crate", ">=2.0"], ["another", "=1"]], requirements)?
  assert conflict == "it requires some_crate >=2.0 but the repository pins some_crate =1.2.3"
  assert constraints.pin_conflict([["some_crate", "^1.0"]], requirements)? == null
  assert constraints.pin_conflict([["bad"]], requirements) is Err(_)
}

test msrv_scope_and_inherited_workspace [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers=['old','new']\n[workspace.package]\nrust-version='1.85'\n")
  write(
    root,
    "old/Cargo.toml",
    "[package]\nname='old'\nrust-version.workspace=true\n[dependencies]\nitem={package='real_name', version='1'}\n",
  )
  write(root, "new/Cargo.toml", "[package]\nname='new'\nrust-version='1.90'\n[dependencies]\nother='1'\n")
  let versions = constraints.rust_versions(root)?
  assert versions.len() == 2
  let item = constraints.lowest_rust_version(versions, "real-name")
  assert item != null and item.version == "1.85" and item.scope == "the crates that use it"
  assert constraints.msrv_conflict("1.88", item) == "it needs Rust 1.88 but the lowest rust-version of the crates that use it is 1.85"
  let other = constraints.lowest_rust_version(versions, "other")
  assert other != null and other.version == "1.90"
  let fallback = constraints.lowest_rust_version(versions, "absent")
  assert fallback != null and fallback.version == "1.85" and fallback.scope == "the workspace"
  assert constraints.msrv_conflict("1.80", item) == null
  assert constraints.lowest_rust_version([], "x") == null
}
