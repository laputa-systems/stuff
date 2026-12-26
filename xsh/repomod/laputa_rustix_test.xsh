##! Direct rustix dependency detection and fix planning.

use laputa_rustix
use rule

test scoped_plan_only_rewrites_other_manifests [fs, net, process, env, time, error, io] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "crates/epsh").mkdir()
  (root / "crates/other").mkdir()
  let source = "[dependencies]\nrustix = \"1\"\n"
  for name in ["Cargo.toml", "crates/epsh/Cargo.toml", "crates/other/Cargo.toml"] {
    (root / name).write(source)
  }
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\nexit 0\n")
  let mode = run.capture --text chmod +x $cargo
  assert mode.status.ok
  let repo = rule.Repo(name: "acme/tool", tags: ["tool", "rust"], private: false, ignored: ["laputa-rustix:manifest:crates/epsh/Cargo.toml"])
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  let changes = env (overlay) { rule.plan("laputa-rustix", root, repo)? }?
  assert "Cargo.toml" in changes and "crates/other/Cargo.toml" in changes
  assert "crates/epsh/Cargo.toml" not in changes
  for change in changes {
    let file = root / change.key
    file.dirname().mkdir()
    file.write(change.value)
  }
  assert (root / "crates/epsh/Cargo.toml").read_text()? == source
  let again = env (overlay) { rule.plan("laputa-rustix", root, repo)? }?
  assert again.is_empty()
}

test finds_bare_workspace_and_target_dependencies [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write(
    "[workspace]\nmembers = [\"a\"]\n\n[workspace.dependencies]\nrustix = \"1\"\n[target.'cfg(unix)'.dependencies]\nrustix = { version = \"1\" }\n",
  )
  let rows = laputa_rustix.check(root, "acme/demo")?
  assert rows.len() == 2
  assert rows[0].line == 5 and rows[0].column == 1
  assert rows[1].line == 7 and rows[1].column == 1
  assert rows[0].fixable and rows[0].rule == "laputa-rustix"
}

test ignores_local_migrated_and_other_packages [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write("[dependencies]\nrustix = { git = \"https://example.invalid/rustix\" }\n")
  assert laputa_rustix.check(root, "acme/demo")?.is_empty()
  (root / "Cargo.toml").write(
    "[dependencies]\nrustix = { version = \"1\", package = \"laputa-rustix\" }\nupstream = { version = \"1\", package = \"rustix\" }\n",
  )
  assert laputa_rustix.check(root, "acme/demo")?.is_empty()
}

test workspace_inheritance_follows_the_root [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write(
    "[workspace]\nmembers = [\"a\"]\n\n[workspace.dependencies]\nrustix = { version = \"1\", package = \"laputa-rustix\" }\n",
  )
  (root / "a").mkdir()
  (root / "a/Cargo.toml").write(
    "[package]\nname = \"a\"\n\n[dependencies]\nrustix = { workspace = true, features = [\"fs\"] }\n",
  )
  assert laputa_rustix.check(root, "acme/demo")?.is_empty()
}

test skips_fixture_vendor_and_workspace_exclusions [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write("[workspace]\nexclude = [\"third\"]\n")
  for dir in ["tests/fixtures/demo", "vendor/x", "third", "crates/demo"] {
    let path_value = fp"{root}/{dir}"
    path_value.mkdir()
    (path_value / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  }

  let rows = laputa_rustix.check(root, "acme/demo")?
  assert rows.len() == 1
  assert rows[0].file == "crates/demo/Cargo.toml"
}

test invalid_spec_and_manifest_are_operational [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write("[dependencies]\nrustix = 1\n")
  let invalid = laputa_rustix.check(root, "acme/demo")?
  assert invalid.len() == 1 and invalid[0].kind == "operational" and ! invalid[0].fixable
  (root / "Cargo.toml").write("[dependencies\nrustix = ")
  let malformed = laputa_rustix.check(root, "acme/demo")?
  assert malformed.len() == 1 and malformed[0].kind == "operational"
}

test multiline_inline_dependency_is_detected [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write(
    "[dependencies]\nrustix = { version = \"1.1.4\", features = [\n  \"event\",\n  \"fs\",\n] }\n",
  )
  let rows = laputa_rustix.check(root, "acme/demo")?
  assert rows.len() == 1 and rows[0].fixable, rows[0].message
}

test plan_rewrites_and_refreshes_only_scratch_lock [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let original = "[package]\nname = \"demo\"\nversion = \"0.1.0\"\n\n[dependencies]\nrustix = \"1\"\n"
  (root / "Cargo.toml").write(original)
  (root / "Cargo.lock").write("version = 4\n")
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write(
    "#!/bin/sh\n[ \"$1\" = metadata ] && [ \"$2\" = --format-version ] && [ \"$3\" = 1 ] && [ \"$CARGO_TERM_COLOR\" = never ] || exit 9\ncp .cargo/config.toml \"$CAPTURE\" || exit 10\nprintf 'version = 5\\n' > Cargo.lock\n",
  )
  let mode = run.capture --text chmod +x $cargo
  assert mode.status.ok
  let capture = ctx.temp_root / "seen.toml"
  let overlay = {REPOMOD_CARGO: f"{cargo}", CAPTURE: f"{capture}"}
  let changes = env (overlay) { laputa_rustix.plan(root, "acme/demo", ["rust"])? }?
  assert changes.get("Cargo.toml")? == "[package]\nname = \"demo\"\nversion = \"0.1.0\"\n\n[dependencies]\nrustix = { package = \"laputa-rustix\", registry = \"mycrates\", version = \"1\" }\n"
  assert changes.get("Cargo.lock")? == "version = 5\n"
  let config = changes.get(".cargo/config.toml")?
  assert "[source.crates-io]" in config
  assert capture.read_text()? == config
  assert (root / "Cargo.toml").read_text()? == original
  assert (root / "Cargo.lock").read_text()? == "version = 4\n"
  assert ! (root / ".cargo").exists()?
}

test plan_preserves_multiline_features_and_fork_registry_policy [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write(
    "[dependencies]\nrustix = { version = \"1.1.4\", features = [\n    \"event\",\n    \"fs\",\n] }\n",
  )
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\nexit 0\n")
  let mode = run.capture --text chmod +x $cargo
  assert mode.status.ok
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  let changes = env (overlay) { laputa_rustix.plan(root, "acme/demo", ["fork"])? }?
  assert changes.get("Cargo.toml")? == "[dependencies]\nrustix = { package = \"laputa-rustix\", registry = \"mycrates\", version = \"1.1.4\", features = [\n    \"event\",\n    \"fs\",\n] }\n"
  assert ! ("[source.crates-io]" in changes.get(".cargo/config.toml")?)
}

test refuses_conflicting_or_legacy_registry_configuration [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  let config_dir = root / ".cargo"
  config_dir.mkdir()
  let config = config_dir / "config.toml"
  config.write("[registries.mycrates]\nindex = \"https://wrong.invalid/\"\n")
  assert laputa_rustix.plan(root, "acme/demo", []) is Err(_)
  config.write("[registries\n")
  assert laputa_rustix.plan(root, "acme/demo", []) is Err(_)
  config.write("registries = { other = { index = \"sparse+https://example.invalid/\" } }\n")
  assert laputa_rustix.plan(root, "acme/demo", []) is Err(_)
  config.unlink()
  (config_dir / "config").write("")
  assert laputa_rustix.plan(root, "acme/demo", []) is Err(_)
}

test refuses_symlink_escape_before_running_cargo [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  (root / "Cargo.lock").write("original\n")
  let outside = ctx.temp_root / "outside"
  outside.mkdir()
  let link = root / "escape"
  let created = run.capture --text ln -s $outside $link
  assert created.status.ok
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\nexit 3\n")
  let chmod = run.capture --text chmod +x $cargo
  assert chmod.status.ok
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  env (overlay) {
    guard let _ = laputa_rustix.plan(root, "acme/demo", []) else { |problem|
      assert "cannot safely copy symlink" in problem.message
      return
    }
    fail "expected unsafe symlink refusal"
  }?
}

test already_migrated_is_a_fixed_point [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  (root / "Cargo.toml").write(
    "[dependencies]\nrustix = { package = \"laputa-rustix\", registry = \"mycrates\", version = \"1\" }\n",
  )
  assert laputa_rustix.plan(root, "acme/demo", [])?.is_empty()
}

test failed_cargo_metadata_refuses_the_plan [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  (root / "Cargo.lock").write("version = 4\n")
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\necho 'package unavailable' >&2\nexit 101\n")
  let chmod = run.capture --text chmod +x $cargo
  assert chmod.status.ok
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  env (overlay) {
    guard let _ = laputa_rustix.plan(root, "acme/demo", []) else { |problem|
      assert "cargo metadata failed in .: package unavailable" in problem.message
      return
    }
    fail "expected cargo failure"
  }?
}

test scratch_copy_preserves_internal_relative_symlinks [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  (root / "actual").write("content")
  let link = root / "link"
  let made = run.capture --text ln -s actual $link
  assert made.status.ok
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\nexit 0\n")
  let chmod = run.capture --text chmod +x $cargo
  assert chmod.status.ok
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  let changes = env (overlay) { laputa_rustix.plan(root, "acme/demo", [])? }?
  assert "Cargo.toml" in changes
}

test plan_preserves_existing_registry_configuration [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[dependencies]\nrustix = \"1\"\n")
  let config_dir = root / ".cargo"
  config_dir.mkdir()
  let config = config_dir / "config.toml"
  let original = "[source.crates-io]\nreplace-with = \"vendored\"\n\n[source.vendored]\ndirectory = \"vendor\"\n"
  config.write(original)
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let cargo = bin / "cargo"
  cargo.write("#!/bin/sh\nexit 0\n")
  let chmod = run.capture --text chmod +x $cargo
  assert chmod.status.ok
  let overlay = {REPOMOD_CARGO: f"{cargo}"}
  let changes = env (overlay) { laputa_rustix.plan(root, "acme/demo", [])? }?
  assert changes.get(".cargo/config.toml")? == original + "\n[registries.mycrates]\nindex = \"sparse+https://crates.17166969.xyz/current/registry/\"\n"
  assert config.read_text()? == original
}

test symlinked_manifest_is_operational [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let external = ctx.temp_root / "actual.toml"
  external.write("[dependencies]\nrustix = \"1\"\n")
  let link = root / "Cargo.toml"
  let made = run.capture --text ln -s $external $link
  assert made.status.ok
  let rows = laputa_rustix.check(root, "acme/demo", ["laputa-rustix:manifest:Cargo.toml"])?
  assert rows.len() == 1
  assert rows[0].kind == "operational"
  assert rows[0].message == "manifest is a symlink"
}
