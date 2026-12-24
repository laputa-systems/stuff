##! Offline audit policy behavior on disposable projects.
use audit_policy as audit

proc check(
  root: Path,
  catalog: Path,
  tags: List[Str],
  ignored: List[Str],
  id: Str,
) [fs, env, error] -> Result[List[Str], Error] {
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { audit.check(root, "acme/demo", tags, ignored, id)? }?
  Ok([row.message for row in rows])
}

test python_locks_sources_and_nested_requirements [fs, env, error] { |ctx|
  let root = ctx.temp_root / "project"
  root.mkdir()
  (root / "nested").mkdir()
  (root / "vendor").mkdir()
  (root / "vendor/requirements.txt").write_atomic("ignored")
  (root / "fixtures").mkdir()
  (root / "fixtures/requirements.txt").write_atomic("ignored")
  (root / "nested/requirements.txt").write_atomic("bad")
  (root / "requirements-dev.txt").write_atomic("bad")
  (root / "pyproject.toml").write_atomic(
    "[project]\nname = 'demo'\ndependencies = ['foo @ git+https://example.org/foo', 'bar @ file:../bar']\n",
  )
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  assert check(root, catalog, ["python"], [], "audit-lock")? == ["uv.lock is required"]
  assert check(root, catalog, ["python"], [], "audit-banned")? == [
    "remove requirements.txt",
    "remove requirements file",
  ]
  let sources = check(root, catalog, ["python"], [], "audit-registry")?
  assert sources.len() == 2 and "git+https://example.org/foo" in sources[0] and "file:../bar" in sources[1]
  assert check(root, catalog, ["python", "fork"], [], "audit-banned")?.is_empty()
  assert check(root, catalog, ["python"], ["registry-sources:git:foo"], "audit-registry")?.len() == 1
}

test rust_bans_and_catalog_exceptions [fs, env, error] { |ctx|
  let root = ctx.temp_root / "rust"
  root.mkdir()
  (root / "Cargo.toml").write_atomic(
    "[package]\nname = 'demo'\nversion = '0.1.0'\n[dependencies]\ntokio = '1'\nfoo = {git = 'https://example.invalid/foo'}\n",
  )
  (root / "Cargo.lock").write_atomic(
    "version = 4\n[[package]]\nname = 'demo'\nversion = '0.1.0'\n[[package]]\nname = 'tokio'\nversion = '1.54.1'\n[[package]]\nname = 'tokio-macros'\nversion = '2.7.2'\n",
  )
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  let banned = check(root, catalog, ["rust"], [], "audit-banned")?
  assert banned == ["remove tokio; use smolith instead", "remove tokio-macros 2.7.2; use smolith instead"]
  assert check(root, catalog, ["rust"], ["audit-banned:direct:tokio"], "audit-banned")? == [
    "remove tokio-macros 2.7.2; use smolith instead",
  ]
  assert check(root, catalog, ["rust"], ["registry-sources:git:foo"], "audit-registry")?.is_empty()
  assert check(root, catalog, ["rust"], [], "audit-registry")?.len() == 1
}

test http2_is_banned_outside_role_exceptions [fs, env, error] { |ctx|
  let root = ctx.temp_root / "h2"
  root.mkdir()
  (root / "Cargo.toml").write_atomic(
    "[package]\nname = 'demo'\nversion = '0.1.0'\n[dependencies]\nh12tiny-client = '0.9'\n",
  )
  (root / "Cargo.lock").write_atomic(
    "version = 4\n[[package]]\nname = 'demo'\nversion = '0.1.0'\n[[package]]\nname = 'h12tiny-client'\nversion = '0.9.0'\n[[package]]\nname = 'laputa-h2-futures-lite'\nversion = '0.4.13'\n",
  )
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  assert check(root, catalog, ["rust"], [], "audit-banned")? == [
    "remove laputa-h2-futures-lite 0.4.13; use http1-only instead",
  ]
  let excepted = env ({REPOMOD_CATALOG: f"{catalog}"}) {
    audit.check(root, "laputa-systems/xsh", ["rust"], [], "audit-banned")?
  }?
  assert excepted.is_empty()
}

test javascript_finds_yarn_and_missing_lock [fs, env, error] { |ctx|
  let root = ctx.temp_root / "js"
  root.mkdir()
  (root / "package.json").write_atomic(
    "{\"name\":\"demo\",\"packageManager\":\"yarn@1.2\",\"dependencies\":{\"bad\":\"git+https://example.invalid/x\"}}",
  )
  (root / "yarn.lock").write_atomic("bad")
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  assert check(root, catalog, ["javascript"], [], "audit-lock")? == ["pnpm-lock.yaml is required"]
  let banned = check(root, catalog, ["javascript"], [], "audit-banned")?
  assert banned.len() == 2 and "yarn packageManager" in banned[0] and "yarn.lock" in banned[1]
  assert check(root, catalog, ["javascript"], [], "audit-registry")?.len() == 1
}

test registry_severity_and_path_ignores [fs, env, error] { |ctx|
  let root = ctx.temp_root / "project"
  root.mkdir()
  (root / "pyproject.toml").write_atomic(
    "[project]\nname = 'demo'\ndependencies = ['foo @ git+https://example.org/foo', 'bar @ file:../bar']\n",
  )
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { audit.check(root, "acme/demo", ["python"], [], "audit-registry")? }?
  assert rows.len() == 2 and rows[0].severity == "warning" and rows[1].severity == "error"
  assert check(root, catalog, ["python"], ["registry-sources:path:bar"], "audit-registry")?.len() == 1
}

test go_replace_and_local_js [fs, env, error] { |ctx|
  let root = ctx.temp_root / "go"
  root.mkdir()
  (root / "go.mod").write_atomic(
    "module example.org/demo\n\nreplace example.org/a => ../a\nreplace example.org/b => example.org/c v1.0.0\n",
  )
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  assert check(root, catalog, ["go"], [], "audit-registry")? == [
    "remove filesystem replace replace example.org/a => ../a",
  ]
  let js = ctx.temp_root / "js"
  js.mkdir()
  (js / "child").mkdir()
  (js / "child/package.json").write_atomic("{\"name\":\"child\"}")
  (js / "package.json").write_atomic("{\"dependencies\":{\"local\":\"file:./child\",\"remote\":\"file:../outside\"}}")
  let findings = check(js, catalog, ["javascript"], [], "audit-registry")?
  assert findings == ["dependency 'remote' uses \"file:../outside\"; depend on the registry version instead"]
}

test javascript_symlink_escape_is_not_local [fs, env, error] { |ctx|
  let root = ctx.temp_root / "js"
  let outside = ctx.temp_root / "outside"
  root.mkdir()
  outside.mkdir()
  (outside / "package.json").write_atomic("{\"name\":\"external\"}")
  (root / "link").symlink(to: outside)
  (root / "package.json").write_atomic("{\"dependencies\":{\"external\":\"file:./link\"}}")
  let catalog = ctx.file.parent().parent().parent() / "fleet/catalog.toml"
  assert check(root, catalog, ["javascript"], [], "audit-registry")? == [
    "dependency 'external' uses \"file:./link\"; depend on the registry version instead",
  ]
}
