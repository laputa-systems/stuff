##! Rust project and workspace checks against disposable trees.

use rust_project

proc write(root: Path, relative: Str, text: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
}

proc package(root: Path, relative: Str, binary: Bool) {
  write(root, f"{relative}/Cargo.toml", "[package]\nname = \"demo\"\nversion = \"1.0.0\"\nedition = \"2024\"\n")
  write(root, f"{relative}/src/{if binary { "main" } else { "lib" }}.rs", "fn main() {}\n")
}

test binary_requires_lock_and_library_does_not [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", true)
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["tool"], [])?
  assert rows.len() == 1 and rows[0].file == "Cargo.lock" and rows[0].message == "commit Cargo.lock for the Rust executable"
  (ctx.temp_root / "src" / "main.rs").remove()
  write(ctx.temp_root, "src/lib.rs", "pub fn api() {}\n")
  assert rust_project.check(ctx.temp_root, "acme/demo", ["library", "rust"], [])?.is_empty()
}

test workspace_inheritance_and_workspace_lock [fs, process, error] { |ctx|
  write(ctx.temp_root, "Cargo.toml", "[workspace]\nmembers = [\"crates/*\"]\n[workspace.package]\nedition = \"2024\"\n")
  write(
    ctx.temp_root,
    "crates/api/Cargo.toml",
    "[package]\nname = \"api\"\nversion = \"1.0.0\"\nedition.workspace = true\n",
  )
  assert rust_project.check(ctx.temp_root, "acme/demo", ["library"], [])?.is_empty()
  write(ctx.temp_root, "crates/api/src/main.rs", "fn main() {}\n")
  write(ctx.temp_root, "crates/api/Cargo.lock", "version = 4\n")
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert rows.len() == 1 and rows[0].file == "Cargo.lock"
  write(ctx.temp_root, "Cargo.lock", "version = 4\n")
  assert rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?.is_empty()
}

test nested_workspace_lock_ignore_is_scoped [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", false)
  package(ctx.temp_root, "compare", true)
  package(ctx.temp_root, "tools/gen", true)
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["library", "rust"], ["rust-project:lockfile:compare"])?
  assert rows.len() == 1 and rows[0].file == "tools/gen/Cargo.lock"
  write(ctx.temp_root, "tools/gen/Cargo.lock", "version = 4\n")
  assert rust_project.check(ctx.temp_root, "acme/demo", ["rust"], ["rust-project:lockfile:compare"])?.is_empty()
}

test language_tag_without_manifest_is_reported [fs, process, error] { |ctx|
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["tool", "rust"], [])?
  assert rows.len() == 1 and rows[0].file == null and rows[0].message == "rust language tag has no Cargo.toml"
  assert rust_project.check(ctx.temp_root, "acme/demo", ["tool"], [])?.is_empty()
}

test invalid_workspace_inheritance_is_reported [fs, process, error] { |ctx|
  write(ctx.temp_root, "Cargo.toml", "[workspace]\nmembers = [\"cli\"]\n")
  write(
    ctx.temp_root,
    "cli/Cargo.toml",
    "[package]\nname = \"cli\"\nedition.workspace = true\nversion.workspace = true\nlicense.workspace = true\n[lints]\nworkspace = true\n",
  )
  let rows = rust_project.check(ctx.temp_root, "acme/demo", [], [])?
  assert [row.message for row in rows] == [
    "edition.workspace = true has no workspace edition",
    "license.workspace = true has no workspace.package.license",
    "version.workspace = true has no workspace.package.version",
    "lints.workspace = true has no workspace.lints",
  ]
}

test explicit_binary_paths_may_be_missing_but_must_resolve_under_src [fs, process, error] { |ctx|
  write(
    ctx.temp_root,
    "Cargo.toml",
    "[package]\nname = \"demo\"\nedition = \"2024\"\n[[bin]]\nname = \"demo\"\npath = \"src/bin/missing.rs\"\n",
  )
  let rows = rust_project.check(ctx.temp_root, "acme/demo", [], [])?
  assert rows.len() == 1 and rows[0].file == "Cargo.lock"
  write(
    ctx.temp_root,
    "Cargo.toml",
    "[package]\nname = \"demo\"\nedition = \"2024\"\n[[bin]]\nname = \"demo\"\npath = \"outside/main.rs\"\n",
  )
  assert rust_project.check(ctx.temp_root, "acme/demo", [], [])?.is_empty()
}

test broken_and_external_symlinks_are_not_followed_for_lock_or_configs [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", true)
  let missing = ctx.temp_root / "missing"
  let lock = ctx.temp_root / "Cargo.lock"
  let config = ctx.temp_root / "rustfmt.toml"
  assert (run.capture --text ln -s $missing $lock).status.ok
  assert (run.capture --text ln -s $missing $config).status.ok
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert [row.message for row in rows] == [
    "Cargo.lock is a symlink and is not followed",
    "Rust tool configuration is a symlink",
  ]
}

test src_bin_target_ignores_symlinked_rust_files [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", false)
  write(ctx.temp_root, "other.rs", "fn main() {}\n")
  let directory = ctx.temp_root / "src" / "bin"
  directory.mkdir()
  let target = ctx.temp_root / "other.rs"
  let link = directory / "link.rs"
  assert (run.capture --text ln -s $target $link).status.ok
  assert rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?.is_empty()
  write(ctx.temp_root, "src/bin/local.rs", "fn main() {}\n")
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert rows.len() == 1 and rows[0].file == "Cargo.lock"
}

test explicit_target_symlink_outside_src_does_not_count [fs, process, error] { |ctx|
  write(
    ctx.temp_root,
    "Cargo.toml",
    "[package]\nname = \"demo\"\nedition = \"2024\"\n[[bin]]\nname = \"demo\"\npath = \"src/escape/tool.rs\"\n",
  )
  write(ctx.temp_root, "outside/tool.rs", "fn main() {}\n")
  let outside = ctx.temp_root / "outside"
  let link = ctx.temp_root / "src" / "escape"
  link.parent().mkdir()
  assert (run.capture --text ln -s $outside $link).status.ok
  assert rust_project.check(ctx.temp_root, "acme/demo", [], [])?.is_empty()
}

test invalid_lock_and_tool_configs_are_reported_in_order [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", true)
  write(ctx.temp_root, "Cargo.lock", "[broken\n")
  write(ctx.temp_root, "rustfmt.toml", "[broken\n")
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert rows.len() == 2
  assert rows[0].file == "Cargo.lock" and rows[0].message.starts_with("Cargo.lock is invalid TOML:")
  assert rows[1].file == "rustfmt.toml" and rows[1].message.starts_with("Rust tool configuration is invalid TOML:")
}

test missing_manifest_does_not_inspect_tool_configs [fs, process, error] { |ctx|
  write(ctx.temp_root, "rustfmt.toml", "[broken\n")
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert rows.len() == 1 and rows[0].message == "rust language tag has no Cargo.toml"
}

test manifest_errors_precede_missing_tag_diagnostic [fs, process, error] { |ctx|
  write(ctx.temp_root, "Cargo.toml", "[broken\n")
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], [])?
  assert rows.len() == 2 and rows[0].file == "Cargo.toml" and rows[1].file == null
  assert rows[0].message.starts_with("Cargo manifest is unreadable:")
}

test root_lockfile_ignore_is_scoped_to_dot [fs, process, error] { |ctx|
  package(ctx.temp_root, ".", true)
  assert rust_project.check(ctx.temp_root, "acme/demo", ["rust"], ["rust-project:lockfile:."])?.is_empty()
  let rows = rust_project.check(ctx.temp_root, "acme/demo", ["rust"], ["rust-project:lockfile:other"])?
  assert rows.len() == 1 and rows[0].file == "Cargo.lock"
}
