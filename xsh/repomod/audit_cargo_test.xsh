##! Offline Cargo audit manifest and requirement fixtures.
use audit_cargo as cargo

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

test requirements_preserve_audit_interpretation {
  for item in [
    ["0.22", "0.22.1", "yes"],
    ["0.22", "0.23.0", "no"],
    ["^1.2.3", "1.9.0", "yes"],
    ["^1.2.3", "2.0.0", "no"],
    ["=3.0.3", "3.0.3", "yes"],
    ["=3.0.3", "3.0.9", "no"],
    ["*", "99.0.0", "yes"],
    [">=1.0, <2.0", "1.5.0", "yes"],
    [">=1.0, <2.0", "2.0.0", "no"],
    ["=1.0 || >=2.0", "2.3.0", "yes"],
    ["||", "2.3.0", "no"],
    ["garbage", "0.0.0", "yes"],
    ["==1.0.0", "1.1.0", "yes"],
    ["~0.0.2", "0.0.3", "no"],
    ["^999999999999999999999999.0.0", "999999999999999999999999.5.0", "yes"],
  ] { assert cargo.req_satisfies(item[0], item[1]) == (item[2] == "yes"), item.join(" ") }

  assert cargo.req_satisfies(null, "anything")
  assert cargo.req_satisfies("\u{1c}=1.0\u{1f}", "1.0.0")
}

test discovers_inherits_and_preserves_declarations [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    "Cargo.toml",
    "[workspace]\nmembers=['deep/*']\n[workspace.dependencies]\nalias = { package = 'actual-name', path = 'deep/local', version = '1.2', registry = 'custom' }\nshared = '3'\n",
  )
  write(
    root,
    "deep/member/Cargo.toml",
    "[package]\nname='member_pkg'\n[dependencies]\nzeta='4'\nalias = { workspace = true }\nshared = {workspace=true}\n[build-dependencies]\nextra = {git='https://example.invalid/repo', version=5}\n[target.'cfg(unix)'.dev-dependencies]\nrenamed = {package='real', version='2'}\n",
  )
  write(root, "deep/local/Cargo.toml", "[package]\nname='local_pkg'\n")
  write(root, ".hidden/Cargo.toml", "[package]\nname='hidden'\n")
  write(root, "other/nested/Cargo.toml", "[package]\nname='not_discovered'\n")
  let paths = cargo.manifests(root)?
  assert [f"{file.relative_to(root)}" for file in paths] == [
    ".hidden/Cargo.toml",
    "Cargo.toml",
    "deep/local/Cargo.toml",
    "deep/member/Cargo.toml",
  ]
  let found = cargo.direct(root)?
  assert found.problems.is_empty()
  assert [item.name for item in found.dependencies] == ["zeta", "actual-name", "shared", "extra", "real"]
  let alias = found.dependencies[1]
  assert alias.manifest == "deep/member/Cargo.toml" and alias.path_value == "../local" and alias.version_req == "1.2" and alias.registry == "custom"
  assert alias.has_path and alias.has_version and ! alias.has_git
  let extra = found.dependencies[3]
  assert extra.has_git and extra.has_version and extra.version_req == null and extra.git_value == "https://example.invalid/repo"
  assert cargo.local_package_names(root)? == set.from(["hidden", "local-pkg", "member-pkg"])
  assert cargo.relative_crate(root, "deep/member/Cargo.toml", "../local")?
  assert ! cargo.relative_crate(root, "deep/member/Cargo.toml", "../../../outside")?
}

test package_root_and_parse_problem [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname='root'\n")
  write(root, "child/Cargo.toml", "[package\n")
  assert cargo.self_dependency(root, "child/Cargo.toml", "..")?
  assert cargo.relative_crate(root, "child/Cargo.toml", "..")?
  assert (cargo.direct(root)?).problems.len() == 1
  let outside = root / "outside"
  outside.mkdir()
  write(outside, "Cargo.toml", "[package]\nname='outside'\n")
  let linked = root / "link"
  let link = run.capture --text ln -s $outside $linked
  assert link.status.ok
  assert ! [file for file in cargo.manifests(root)? if f"{file.relative_to(root)}" == "link/Cargo.toml"].is_empty() == false
}

test relative_root_handles_workspace_and_self_paths [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    "Cargo.toml",
    "[package]\nname='root'\n[workspace]\nmembers=['child']\n[workspace.dependencies]\nshared={path='local',version='1'}\nself={path='.',version='1'}\n",
  )
  write(
    root,
    "child/Cargo.toml",
    "[package]\nname='child'\n[dependencies]\nshared={workspace=true}\nself={workspace=true}\n",
  )
  write(root, "local/Cargo.toml", "[package]\nname='local'\n")
  cd (root) {
    let direct = cargo.direct(p".")?
    assert direct.dependencies.len() == 2 and direct.dependencies[0].path_value == "../local" and direct.dependencies[1].path_value == ".."
    assert cargo.self_dependency(p".", "child/Cargo.toml", "..")?
    assert cargo.relative_crate(p".", "child/Cargo.toml", "../local")?
  }?
}

test workspace_globs_match_hidden_directories [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers=['deep/?hidden', 'deep/[.]other']\n")
  write(root, "deep/.hidden/Cargo.toml", "[package]\nname='hidden'\n")
  write(root, "deep/.other/Cargo.toml", "[package]\nname='other'\n")
  let paths = [f"{file.relative_to(root)}" for file in cargo.manifests(root)?]
  assert paths == ["Cargo.toml", "deep/.hidden/Cargo.toml", "deep/.other/Cargo.toml"]
}

test a_member_naming_its_own_directory_is_listed_once [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "fuzz/Cargo.toml", "[package]\nname='fuzz'\n[workspace]\nmembers=['.', './deep/part']\n")
  write(root, "fuzz/deep/part/Cargo.toml", "[package]\nname='part'\n")
  let paths = [f"{file.relative_to(root)}" for file in cargo.manifests(root)?]
  assert paths == ["fuzz/Cargo.toml", "fuzz/deep/part/Cargo.toml"]
}

test inheritance_overrides_nested_and_nonstrings [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    "Cargo.toml",
    "[workspace]\nmembers=['deep/child']\n[workspace.dependencies]\nitem={package='root-name',path='root-path',version='1',registry='root-reg'}\nshared='2'\n",
  )
  write(
    root,
    "deep/Cargo.toml",
    "[workspace]\n[workspace.dependencies]\nitem={package='nested-name',path='nested-path',version='3',registry='nested-reg'}\n",
  )
  write(
    root,
    "deep/child/Cargo.toml",
    "[dependencies]\nitem={workspace=true,path='override',version=4,registry='ignored'}\nshared={workspace=true}\nunresolved={workspace=true}\nunknown=9\n",
  )
  let result = cargo.direct(root)?
  assert result.problems.is_empty() and result.dependencies.len() == 3
  let item = result.dependencies[0]
  assert item.name == "nested-name" and item.path_value == "../override" and item.registry == "nested-reg"
  assert item.has_version and item.version_req == null
  assert result.dependencies[1].name == "shared" and result.dependencies[1].version_req == "2"
  assert result.dependencies[2].name == "unresolved" and ! result.dependencies[2].has_version
}

test dependency_and_target_declarations_keep_source_order [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    "Cargo.toml",
    "[package]\nname='inline'\n[dependencies]\nz = '1'\na = '2'\n[target.'cfg(z)'.dependencies]\nz = '1'\n[target.'cfg(a)'.dependencies]\na = '1'\n",
  )
  let result = cargo.direct(root)?
  assert [item.name for item in result.dependencies] == ["z", "a", "z", "a"]
  write(root, "Cargo.toml", "dependencies = {z='1', a='2'}\n[package]\nname='inline'\n")
  let inline = cargo.direct(root)?
  assert [item.name for item in inline.dependencies] == ["z", "a"]
}
