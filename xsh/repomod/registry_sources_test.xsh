##! Registry source checks and safe plan fixtures.
use registry_cargo_coverage as coverage
use registry_sources

const server_source = r"""
  use test_support.fake_http as fake
  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let status = context.require(Int)?
    let data = {schema_version: 4, registry: "cargo", generation: "fixture", packages: [{name: "example", source: "upstream", versions: [{version: "1"}]}]}
    Ok(fake.Reply(context:, response: fake.json_response(status, data)?))
  }
  cli main(port_file: Path, status: Int) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, status, route)?
  }
  """

proc port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }
  fail "catalog fixture server did not start"
}

test cargo_coverage_fetch_and_unavailable_catalog [fs, net, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.lock").write("[[package]]\nname='example'\nversion='1'\nsource='registry+https://github.com/rust-lang/crates.io-index'\n")
  let script = root / "server.xsh"
  script.write(server_source)
  let port_file = root / "port"
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port_file 200 ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let source = f"sparse+http://127.0.0.1:{port(port_file)?}/current/crates-io/"
  let good = {...policy(), cargo_source: source}
  assert coverage.check(root, [], good) is Ok(_)
  let bad_port = root / "bad-port"
  let unavailable = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $bad_port 503 ?
  defer { unavailable.cancel(signal: "KILL", kill_after: 0ms) }
  let bad_source = f"sparse+http://127.0.0.1:{port(bad_port)?}/current/crates-io/"
  let bad = {...policy(), cargo_source: bad_source}
  let result = coverage.check(root, [], bad)
  if let Err(problem) = result { assert "current/catalog.json could not be read" in problem.message } else { fail "accepted unavailable catalog" }
}

pure policy() -> registry_sources.Policy {
  registry_sources.Policy(
    enforce: true,
    cargo_source: "sparse+https://cargo.example/index/",
    cargo_native: "registry+https://cargo.example/index",
    npm_registry: "https://npm.example/",
    python_index: "https://pypi.example/simple",
    npm_allowed: [],
    artifact_mirror: "https://mirror.example",
    artifact_alpine: "https://alpine.example",
  )
}

pure coverage_policy() -> registry_sources.Policy {
  {...policy(), cargo_source: "sparse+https://cargo.example/current/crates-io/"}
}

proc write(root: Path, name: Str, text: Str) {
  let path = root / name
  path.parent().mkdir()
  path.write(text)
  Ok(())
}

test plan_config_and_check [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.lock", "version = 3\n")
  write(root, "package.json", "{}\n")
  write(root, "pyproject.toml", "[project]\nname = 'demo'\nversion = '1'\n")
  let initial = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert initial.len() == 3
  let changes = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)?
  assert changes.len() == 3
  for entry in changes { write(root, entry.key, entry.value) }
  assert registry_sources.check(root, "owner/repo", [], [], policy())?.is_empty()
}

test cargo_plan_requires_mirror_coverage [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.lock", "[[package]]\nname = 'missing'\nversion = '1.0.0'\nsource = 'registry+https://github.com/rust-lang/crates.io-index'\n")
  let catalog: Map[Str, Any] = {registry: "cargo", packages: []}
  let result = registry_sources.plan(root, "owner/repo", [], [], coverage_policy(), relock: false, cargo_catalog: catalog)
  if let Err(problem) = result { assert "missing@1.0.0" in problem.message } else { fail "accepted missing crate" }
  assert ! (root / ".cargo/config.toml").exists()?
}

test npm_plan_requires_mirror_coverage [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "a/pnpm-lock.yaml", "lockfileVersion: '9.0'\npackages:\n  encodeurl@2.0.3:\n    resolution: {integrity: sha512-a}\n  '@esbuild/win32-x64@0.25.12':\n    resolution: {integrity: sha512-b}\n    os: [win32]\n")
  write(root, "b/package-lock.json", json.encode({lockfileVersion: 3, packages: {
    "": {name: "demo"},
    "node_modules/@acme/one": {version: "1.0.0", resolved: "https://registry.npmjs.org/@acme/one/-/one-1.0.0.tgz"},
    "node_modules/local": {link: true, resolved: "local"},
    "node_modules/@acme/one/node_modules/win": {version: "2.0.0", os: ["win32"]},
  }})?)
  let partial: Map[Str, Any] = {registry: "npm", packages: [{name: "encodeurl", versions: [{version: "2.0.2"}]}]}
  let denied = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false, npm_catalog: partial)
  if let Err(problem) = denied {
    assert "missing versions: @acme/one@1.0.0, encodeurl@2.0.3;" in problem.message, problem.message
  } else { fail "accepted unpublished npm versions" }
  write(root, "package.json", "{}\n")
  write(root, "npm-shrinkwrap.json", json.encode({lockfileVersion: 3, packages: {
    "node_modules/shrunk": {version: "3.0.0", integrity: "sha512-c"},
  }})?)
  let shrunk = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false, npm_catalog: partial)
  if let Err(problem) = shrunk { assert "shrunk@3.0.0" in problem.message } else { fail "ignored npm-shrinkwrap.json" }
  let complete: Map[Str, Any] = {registry: "npm", packages: [
    {name: "shrunk", versions: [{version: "3.0.0"}]},
    {name: "encodeurl", versions: [{version: "2.0.3"}]},
    {name: "@acme/one", versions: [{version: "1.0.0"}]},
  ]}
  let changes = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false, npm_catalog: complete)?
  assert (changes.keys() |> sort |> collect()) == [".npmrc", "a/.npmrc", "b/.npmrc"]
}

test cargo_coverage_checks_nested_sources_and_plan_is_idempotent [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let crates = "registry+https://github.com/rust-lang/crates.io-index"
  write(root, "Cargo.toml", "[workspace]\nexclude = ['nested']\n")
  write(root, "Cargo.lock", f"[[package]]\nname = 'root-crate'\nversion = '1.0.0'\nsource = '{crates}'\n")
  write(root, "nested/Cargo.lock", f"[[package]]\nname = 'nested-crate'\nversion = '2.0.0'\nsource = '{crates}'\n[[package]]\nname = 'private-crate'\nversion = '3.0.0'\nsource = 'registry+https://other.example/index'\n")
  write(root, "fixtures/a/Cargo.lock", f"[[package]]\nname = 'vendored-only'\nversion = '1.0.0'\nsource = '{crates}'\n")
  write(root, "fixtures/a/.cargo/config.toml", "[source.crates-io]\nreplace-with = 'vendored'\n[source.vendored]\ndirectory = 'vendor'\n")
  let ignored = ["registry-sources:vendored:fixtures/a"]
  let incomplete: Map[Str, Any] = {registry: "cargo", packages: [
    {name: "root-crate", source: "upstream", versions: [{version: "1.0.0"}]},
    {name: "nested-crate", source: "native", versions: [{version: "2.0.0"}]},
  ]}
  let denied = registry_sources.plan(root, "owner/repo", [], ignored, coverage_policy(), relock: false, cargo_catalog: incomplete)
  if let Err(problem) = denied { assert "nested-crate@2.0.0" in problem.message } else { fail "accepted native-only crate" }
  assert ! (root / ".cargo/config.toml").exists()?
  let complete: Map[Str, Any] = {registry: "cargo", packages: [
    {name: "root-crate", source: "upstream", versions: [{version: "1.0.0"}]},
    {name: "nested-crate", source: "upstream", versions: [{version: "2.0.0"}]},
  ]}
  let wrong_source = {...coverage_policy(), cargo_source: "sparse+https://cargo.example/current/registry/"}
  let wrong = registry_sources.plan(root, "owner/repo", [], ignored, wrong_source, relock: false, cargo_catalog: complete)
  if let Err(problem) = wrong { assert "outside /current/crates-io/" in problem.message } else { fail "accepted native index" }
  let nested_source = {...coverage_policy(), cargo_source: "sparse+https://cargo.example/wrong/current/crates-io/"}
  assert registry_sources.plan(root, "owner/repo", [], ignored, nested_source, relock: false, cargo_catalog: complete) is Err(_)
  let changes = registry_sources.plan(root, "owner/repo", [], ignored, coverage_policy(), relock: false, cargo_catalog: complete)?
  assert changes.keys() == [".cargo/config.toml"]
  for entry in changes { write(root, entry.key, entry.value) }
  let no_evidence: Map[Str, Any] = {}
  assert registry_sources.plan(root, "owner/repo", [], ignored, coverage_policy(), relock: false, cargo_catalog: no_evidence)?.is_empty()
}

test cargo_coverage_rejects_bad_evidence_and_locks [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.lock", "[[package]]\nname = 'a'\nversion = '1'\nsource = 'sparse+https://index.crates.io/'\n")
  let malformed: List[Map[Str, Any]] = [
    {registry: "npm", packages: []},
    {registry: "cargo", packages: [{name: "a", versions: [{version: "1"}]}]},
    {registry: "cargo", packages: [{name: "a", source: "upstream", versions: "bad"}]},
  ]
  for catalog in malformed {
    assert registry_sources.plan(root, "owner/repo", [], [], coverage_policy(), relock: false, cargo_catalog: catalog) is Err(_)
  }
  write(root, "nested/Cargo.lock", "[[package]]\nname = 'broken'\nsource = 'registry+https://github.com/rust-lang/crates.io-index'\n")
  let catalog: Map[Str, Any] = {registry: "cargo", packages: [{name: "a", source: "upstream", versions: [{version: "1"}]}]}
  let result = registry_sources.plan(root, "owner/repo", [], [], coverage_policy(), relock: false, cargo_catalog: catalog)
  if let Err(problem) = result { assert "nested/Cargo.lock" in problem.message } else { fail "accepted incomplete lock" }
}

test vendored_fixture_scope [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let config = "[source.crates-io]\nreplace-with = 'vendored'\n[source.vendored]\ndirectory = 'vendor'\n"
  let ignored = ["registry-sources:vendored:fixtures/a"]
  write(root, "fixtures/a/Cargo.lock", "version = 3\n")
  write(root, "fixtures/a/.cargo/config.toml", config)
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.is_empty()
  assert registry_sources.plan(root, "owner/repo", [], ignored, policy(), relock: false)?.is_empty()
  assert registry_sources.check(root, "owner/repo", [], [], policy())?.len() == 1
  write(root, "fixtures/b/Cargo.lock", "version = 3\n")
  write(root, "fixtures/b/.cargo/config.toml", config)
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 1
  assert registry_sources.plan(root, "owner/repo", [], ignored, policy(), relock: false) is Err(_)
  assert (root / "fixtures/a/.cargo/config.toml").read_text()? == config
  write(root, "fixtures/a/Cargo.lock", "version = 3\n[[package]]\nname = 'bad'\nversion = '1.0.0'\nsource = 'registry+https://bad.example/index'\n")
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 2
  write(root, "fixtures/a/.cargo/config.toml", config.replace("directory = 'vendor'", with: "directory = '../vendor'"))
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
  write(root, "fixtures/a/.cargo/config.toml", "invalid = [")
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
  write(root, "fixtures/a/.cargo/config.toml", config.replace("replace-with = 'vendored'", with: "replace-with = 'other'"))
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
  write(root, "fixtures/a/.cargo/config.toml", config)
  write(root, ".cargo/config.toml", "[source.vendored]\ngit = 'https://bad.example/repo'\n")
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
  write(root, ".cargo/config.toml", "invalid = [")
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
  (root / ".cargo/config.toml").remove()
  (root / "fixtures/a/.cargo/config.toml").remove()
  assert registry_sources.check(root, "owner/repo", [], ignored, policy())?.len() == 3
}

test workspace_pruning_and_git_ignore [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nexclude = ['excluded']\n")
  write(root, "excluded/uv.lock", "invalid toml = [")
  write(root, "vendor/uv.lock", "invalid toml = [")
  write(root, "uv.lock", "[[package]]\nname = 'dep'\nsource = { git = 'https://example.com/a#hash' }\n")
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 2
  assert [row for row in rows if row.severity == "warning"].len() == 1
  let ignored = registry_sources.check(root, "owner/repo", [], ["registry-sources:git:dep"], policy())?
  assert ignored.len() == 1
  assert registry_sources.check(root, "owner/repo", ["fork"], [], policy())?.is_empty()
}

test lockfiles_in_ignored_directories_are_skipped [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".gitignore", "/dist/\nCargo.lock\n")
  write(root, "Cargo.lock", "version = 3\n")
  write(root, "dist/work/Cargo.lock", "version = 3\n")
  let init = run.capture --text git -C $root init -q
  assert init.status.ok
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert [row.file ?? "" for row in rows] == [".cargo/config.toml"]
}

test unapproved_package_lock_and_path [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".npmrc", "registry=https://npm.example/\n")
  write(
    root,
    "package-lock.json",
    r"""{"packages":{"node_modules/a":{"resolved":"https://bad.example/a.tgz"},"node_modules/b":{"link":true,"resolved":"../../outside"}}}""",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 2
  assert [row for row in rows if "bad.example" in row.message].len() == 1
  assert [row for row in rows if "outside the repository" in row.message].len() == 1
}

test relock_refuses_symlink [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let project = root / "project"
  project.mkdir()
  write(project, "pyproject.toml", "[project]\nname = 'demo'\nversion = '1'\n")
  (project / "link").symlink(to: root)
  let bin = root / "bin"
  bin.mkdir()
  write(bin, "uv", "#!/bin/sh\necho ran > should-not-run\n")
  (bin / "uv").chmod(0o755)
  let result = env ({REPOMOD_UV: f"{bin}/uv"}) { registry_sources.plan(project, "owner/repo", [], [], policy()) }?
  if let Err(problem) = result { assert "absolute target" in problem.message } else { fail "accepted absolute link" }
  (project / "link").remove()
  (project / "link").symlink(to: p"..")
  let escaped = env ({REPOMOD_UV: f"{bin}/uv"}) { registry_sources.plan(project, "owner/repo", [], [], policy()) }?
  if let Err(problem) = escaped {
    assert "target escapes checkout" in problem.message
  } else {
    fail "accepted parent link"
  }

  assert ! (project / "should-not-run").exists()?
}

test isolated_fake_uv_relock [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let project = root / "project"
  project.mkdir()
  write(project, "pyproject.toml", "[project]\nname = 'demo'\nversion = '1'\n")
  let bin = root / "bin"
  bin.mkdir()
  (project / "alias").symlink(to: p"pyproject.toml")
  write(bin, "uv", "#!/bin/sh\n[ -L alias ] && [ -f alias ] || exit 27\nprintf 'version = 1\\n' > uv.lock\n")
  (bin / "uv").chmod(0o755)
  let changes = env ({REPOMOD_UV: f"{bin}/uv"}) { registry_sources.plan(project, "owner/repo", [], [], policy())? }?
  assert changes.get("uv.lock")? == "version = 1\n"
  assert ! (project / "uv.lock").exists()?
  assert "tool.uv" not in (project / "pyproject.toml").read_text()?
}

test cargo_ancestor_and_sources [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    ".cargo/config.toml",
    "[source.crates-io]\nreplace-with = 'stuff'\n[source.stuff]\nregistry = 'sparse+https://cargo.example/index/'\n",
  )
  write(
    root,
    "sub/Cargo.lock",
    "[[package]]\nname = 'one'\nsource = 'registry+https://github.com/rust-lang/crates.io-index'\n[[package]]\nname = 'two'\nsource = 'git+https://example.com/repo#hash'\n[[package]]\nname = 'three'\nsource = 'registry+https://other.example'\n",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 2
  assert [row for row in rows if row.severity == "warning" and "two" in row.message].len() == 1
  assert [row for row in rows if "three" in row.message].len() == 1
}

test pnpm_registry_and_links [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".npmrc", "registry=https://npm.example/\n")
  write(
    root,
    "pnpm-lock.yaml",
    "importers:\n  .:\n    dep:\n      version: link:../outside\npackages:\n  foo@1.0:\n    resolution: {tarball: https://other.example/foo.tgz}\n  ok@1.0:\n    resolution: {tarball: https://npm.example/ok.tgz}\n",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 2
  assert [row for row in rows if "outside the repository" in row.message].len() == 1
  assert [row for row in rows if "other.example" in row.message].len() == 1
}

test python_existing_index_refusal [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    "pyproject.toml",
    "[project]\nname = 'demo'\n[[tool.uv.index]]\nurl = 'https://other.example/simple'\ndefault = true\n",
  )
  let result = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)
  assert result is Err(_)
}

test python_lock_sources [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "uv.toml", "[[index]]\nurl = 'https://pypi.example/simple'\ndefault = true\n")
  write(
    root,
    "uv.lock",
    "[[package]]\nname = 'good'\nsource = { registry = 'https://pypi.example/simple' }\n[[package]]\nname = 'bad'\nsource = { registry = 'https://pypi.org/simple' }\n[[package]]\nname = 'gitdep'\nsource = { git = 'https://example.org/repo#abc' }\n[[package]]\nname = 'outside'\nsource = { directory = '../elsewhere' }\n",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 3
  assert [row for row in rows if "pypi.org" in row.message and row.fixable].len() == 1
  assert [row for row in rows if "gitdep" in row.message and row.severity == "warning"].len() == 1
  assert [row for row in rows if "outside the repository" in row.message].len() == 1
  assert registry_sources.check(root, "owner/repo", [], ["registry-sources:path:outside"], policy())?.len() == 2
}

test npm_platform_and_encoded_traversal [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".npmrc", "registry=https://npm.example/\n")
  write(
    root,
    "package-lock.json",
    r"""{"packages":{"node_modules/win":{"optional":true,"os":["win32"],"resolved":"https://other.example/win"},"node_modules/linux":{"optional":true,"os":["linux"],"cpu":["x64"],"resolved":"https://other.example/linux"},"node_modules/traversal":{"resolved":"https://npm.example/%2e%2e/escape"}}}""",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert rows.len() == 2
  assert [row for row in rows if "linux" in row.message and "win" not in row.message].len() == 1
  assert [row for row in rows if "traversal" in row.message].len() == 1
}

test insert_existing_uv_header [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "pyproject.toml", "# café\n[project]\nname = 'demo'\n[tool.uv]\nfoo = 'bar'\n")
  let plan = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)?
  let updated = plan.get("pyproject.toml")?
  assert "[tool.uv]\nenvironments = " in updated
  assert "foo = 'bar'" in updated
}

test repairs_an_existing_cargo_source [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let approved = policy().cargo_source
  write(root, "Cargo.lock", "version = 4\n")
  for existing in [
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\n",
    "[source.crates-io]\nreplace-with = 'stuff'\n\n[source.stuff]\nregistry = 'https://old.example'\n",
    f"[source.crates-io]\nreplace-with = 'old'\n\n[source.old]\nregistry = 'https://old.example'\n\n[source.mirror]\nregistry = '{approved}'\n",
    f"[source.stuff]\nregistry = '{approved}'\nreplace-with = 'crates-io'\n",
    f"[source.crates-io]\nregistry = '{approved}'\n",
    f"[source.crates-io]\nreplace-with = 'mirror'\n\n[source.mirror]\nregistry = '{rx"/$".replace(approved, with: "")}'\n",
  ] {
    write(root, ".cargo/config.toml", f"# Keep this comment.\n[net]\ngit-fetch-with-cli = true\n\n{existing}\n[build]\njobs = 2\n")
    let repaired = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)?.get(".cargo/config.toml")?
    write(root, ".cargo/config.toml", repaired)
    assert registry_sources.check(root, "owner/repo", [], [], policy())?.is_empty(), repaired
    assert repaired.split(rx"/$".replace(approved, with: "")).len() == 2 and "replace-with = 'crates-io'" not in repaired, repaired
    assert "# Keep this comment.\n[net]\ngit-fetch-with-cli = true\n" in repaired and "[build]\njobs = 2\n" in repaired, repaired
  }
}

test refuses_cargo_sources_it_cannot_repair [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let approved = policy().cargo_source
  write(root, "Cargo.lock", "version = 4\n")
  for existing in [
    "source = 'custom'\n",
    "[source.crates-io]\nreplace-with = 'vendored-sources'\n\n[source.vendored-sources]\ndirectory = 'vendor'\n",
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\n\n[source.stuff]\ndirectory = 'vendor'\n",
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nlocal-registry = 'vendor'\n",
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\ngit = 'https://git.example/index'\n",
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\nreplace-with = 'last'\n\n[source.last]\ndirectory = 'vendor'\n",
    "[source.crates-io]\nreplace-with = 'stuff'\n\n[source.stuff]\nregistry = 'https://old.example'\nreplace-with = 'last'\n\n[source.last]\ndirectory = 'vendor'\n",
    f"[source.one]\nregistry = '{approved}'\n\n[source.two]\nregistry = '{approved}'\n",
  ] {
    write(root, ".cargo/config.toml", existing)
    match registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false) {
      Ok(_) => fail existing
      Err(problem) => assert problem.message.ends_with(" by hand"), problem.message
    }
  }
}

test refuses_cargo_sources_nearer_than_the_root [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "sub/Cargo.lock", "version = 4\n")
  write(root, "sub/.cargo/config.toml", "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\n")
  match registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false) {
    Ok(_) => fail "the nearer sources were ignored"
    Err(problem) => assert "sub/.cargo/config.toml sets its own sources" in problem.message, problem.message
  }
  write(root, "sub/.cargo/config.toml", "[build]\njobs = 2\n")
  assert registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)?.keys() == [".cargo/config.toml"]
}

test follows_cargo_replacements_to_their_end [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let approved = f"[source.stuff]\nregistry = '{policy().cargo_source}'\n"
  let crates = "[source.crates-io]\nreplace-with = 'stuff'\n\n"
  write(root, "Cargo.lock", "version = 4\n")
  for bad in [
    f"{crates}{approved}replace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\n",
    f"{crates}{approved}replace-with = 'vendored'\n\n[source.vendored]\ndirectory = 'vendor'\n",
    f"{crates}{approved}replace-with = 'crates-io'\n",
  ] {
    write(root, ".cargo/config.toml", bad)
    let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
    assert rows.len() == 1 and "does not replace crates-io" in rows[0].message, bad
  }
  write(root, ".cargo/config.toml", f"[source.crates-io]\nreplace-with = 'first'\n\n[source.first]\nreplace-with = 'stuff'\n\n{approved}")
  assert registry_sources.check(root, "owner/repo", [], [], policy())?.is_empty()
}

test merges_nearer_cargo_sources_over_farther_ones [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let approved = f"[source.stuff]\nregistry = '{policy().cargo_source}'\n"
  let crates = "[source.crates-io]\nreplace-with = 'stuff'\n"
  write(root, "sub/Cargo.lock", "version = 4\n")
  write(root, ".cargo/config.toml", f"{crates}\n{approved}")
  for good in ["[build]\njobs = 2\n", crates, approved] {
    write(root, "sub/.cargo/config.toml", good)
    assert registry_sources.check(root, "owner/repo", [], [], policy())?.is_empty(), good
  }
  for bad in [
    "[source.crates-io]\nreplace-with = 'other'\n\n[source.other]\nregistry = 'https://wrong.example'\n",
    "[source.stuff]\nregistry = 'https://wrong.example'\n",
    "[source.stuff]\nreplace-with = 'other'\n",
    "[source\n",
    "source = 'stuff'\n",
    "[source]\nstuff = 'other'\n",
    "[source.stuff]\nreplace-with = 3\n",
    "[source.stuff]\nregistry = 3\n",
  ] {
    write(root, "sub/.cargo/config.toml", bad)
    let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
    assert [row.file ?? "" for row in rows] == ["sub/.cargo/config.toml"], bad
    assert registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false) is Err(_), bad
  }
}

test refusal_of_existing_registry_config [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "package.json", "{}")
  write(root, ".npmrc", "registry=https://wrong.example/\n")
  assert registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false) is Err(_)
}

test allowed_npm_and_scope_overrides [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let allowed = registry_sources.Policy(
    enforce: true,
    cargo_source: "sparse+https://cargo.example/index/",
    cargo_native: "sparse+https://cargo.example/native/",
    npm_registry: "https://npm.example/",
    python_index: "https://pypi.example/simple",
    npm_allowed: ["https://work.example/npm/"],
    artifact_mirror: "https://mirror.example/",
    artifact_alpine: "https://mirror.example/alpine/",
  )
  write(root, ".npmrc", "registry=https://work.example/npm/\n")
  write(
    root,
    "package-lock.json",
    r"""{"packages":{"node_modules/ok":{"resolved":"https://work.example/npm/ok.tgz"},"node_modules/bad":{"resolved":"https://work.example/npm/%2e%2e/bad.tgz"}}}""",
  )
  let rows = registry_sources.check(root, "owner/repo", [], [], allowed)?
  assert rows.len() == 1 and "bad" in rows[0].message
  write(root, ".npmrc", "registry=https://work.example/npm/\n@x:registry=https://wrong.example/\n")
  write(root, "pnpm-workspace.yaml", "registries: {}\n")
  assert registry_sources.check(root, "owner/repo", [], [], allowed)?.len() == 3
}

test disabled_policy_still_allows_planning [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "package.json", "{}")
  let disabled = registry_sources.Policy(
    enforce: false,
    cargo_source: "sparse+https://cargo.example/index/",
    cargo_native: "sparse+https://cargo.example/native/",
    npm_registry: "https://npm.example/",
    python_index: "https://pypi.example/simple",
    npm_allowed: [],
    artifact_mirror: "https://mirror.example/",
    artifact_alpine: "https://mirror.example/alpine/",
  )
  assert registry_sources.check(root, "owner/repo", [], [], disabled)?.is_empty()
  assert registry_sources.plan(root, "owner/repo", [], [], disabled, relock: false)?.len() == 1
}

test crlf_pnpm_and_project [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".npmrc", "registry=https://npm.example/\r\n")
  write(
    root,
    "pnpm-lock.yaml",
    "packages:\r\n  bad@1.0:\r\n    resolution: {tarball: https://other.example/bad.tgz}\r\n",
  )
  write(root, "pyproject.toml", "[project]\r\nname = 'demo'\r\n")
  let rows = registry_sources.check(root, "owner/repo", [], [], policy())?
  assert [row for row in rows if "other.example (bad)" in row.message].len() == 1
  let edits = registry_sources.plan(root, "owner/repo", [], [], policy(), relock: false)?
  assert "\r" not in edits.get("pyproject.toml")?
}
