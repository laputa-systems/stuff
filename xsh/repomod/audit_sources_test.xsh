##! Offline registry-source and upgrade-exclusion behavior.
use audit_latest as latest
use audit_registry as registry
use audit_sources as sources

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

pure item(ecosystem: Str, name: Str) -> latest.LockedDependency {
  latest.LockedDependency(ecosystem:, name:, locked: "1", direct: true, release_policy: null)
}

test empty_and_configured_sources [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  assert sources.configured_sources(root)? == null
  write(
    root,
    ".cargo/config.toml",
    "[source.crates-io]\nreplace-with='stuff'\n[source.stuff]\nregistry='sparse+https://crates.example/'\n",
  )
  write(
    root,
    ".npmrc",
    "# registry=ignored\n ; ignored\nregistry = \nregistry = https://npm.example/?a=b\nregistry=https://second.example/\n",
  )
  write(root, "pyproject.toml", "[[tool.uv.index]]\nurl='https://python.example/'\ndefault=true\n")
  let values = sources.configured_sources(root)?
  assert values == registry.RegistrySources(
    cargo: "sparse+https://crates.example/",
    npm: "https://npm.example/?a=b",
    python: "https://python.example/",
  )
  write(root, "uv.toml", "[[index]]\nurl='https://preferred.example/'\ndefault=true\n")
  assert sources.configured_python_index(root)? == "https://preferred.example/"
  write(root, "uv.toml", "broken = [\n")
  assert sources.configured_python_index(root)? == "https://python.example/"
}

test scope_and_named_cargo_overrides [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(
    root,
    ".npmrc",
    "registry=https://default.example/\n@SCOPE:registry=https://old.example/\n@SCOPE:registry=https://scope.example/?a=b\n",
  )
  write(root, ".cargo/config.toml", "[registries.native]\nindex='sparse+https://native.example/'\n")
  write(
    root,
    "Cargo.toml",
    "[package]\nname='demo'\nversion='0.1.0'\n[dependencies]\nfoo_bar = {version='1',registry='native'}\n",
  )
  let overrides = sources.dependency_registries(root)?
  let defaults = registry.RegistrySources(cargo: "cargo-default", npm: "npm-default", python: "py-default")
  assert sources.sources_for_dependency(item("npm", "@scope/pkg"), defaults, overrides) == registry.RegistrySources(
    cargo: "cargo-default",
    npm: "https://scope.example/?a=b",
    python: "py-default",
  )
  assert sources.sources_for_dependency(item("crates", "Foo_Bar"), defaults, overrides) == registry.RegistrySources(
    cargo: "sparse+https://native.example/",
    npm: "npm-default",
    python: "py-default",
  )
  assert sources.sources_for_dependency(item("npm", "plain"), defaults, overrides) == defaults
  assert sources.sources_for_dependency(item("npm", "@scope/pkg"), null, overrides) == registry.RegistrySources(
    cargo: null,
    npm: "https://scope.example/?a=b",
    python: null,
  )
}

test missing_cargo_registry_is_error [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[dependencies]\nfoo={version='1',registry='missing'}\n")
  let result = sources.dependency_registries(root)
  if let Err(problem) = result {
    assert problem.message == "Cargo registry 'missing' has no configured index"
  } else {
    fail "expected missing registry error"
  }
}

test excludes_non_registry_sources_and_only_unversioned_paths [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(
    root,
    "pyproject.toml",
    "[project]\ndependencies=['Git_Pkg @ git+https://example.invalid/repo', 'remote>=1']\n[tool.uv.sources]\nLocal_Pkg={path='../local'}\nGit_Override={git='https://example.invalid/repo'}\nOther={index='pypi'}\n",
  )
  write(
    root,
    "Cargo.toml",
    "[package]\nname='My_Local'\n[dependencies]\ngit_dep={git='https://example.invalid/repo',version='1'}\nlocal_dep={path='../local'}\nversioned={path='../local',version='1'}\n",
  )
  write(
    root,
    "package.json",
    "{\"dependencies\":{\"@TEAM/Local\":\"workspace:*\",\"git\":\"git+https://example.invalid/repo\",\"remote\":\"^1\"}}",
  )
  let skipped = sources.non_registry_names(root, {uv: "1", ruff: "1", ty: "1"})?
  assert skipped["pypi"] == set.from(["git-pkg", "local-pkg", "git-override", "uv", "ruff", "ty"])
  assert skipped["crates"] == set.from(["my-local", "git-dep", "local-dep"])
  assert skipped["npm"] == set.from(["@team/local", "git"])
}

test no_specs_does_not_exclude_approved_tools [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(root, "pyproject.toml", "[project]\nname='demo'\n")
  let result = sources.non_registry_names(root, {uv: "1"})?
  assert "pypi" not in result
}
