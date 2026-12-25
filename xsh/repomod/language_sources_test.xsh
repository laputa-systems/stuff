##! Language source discovery parity tests.

use language_sources

proc write(root: Path, relative: Str, contents = "") {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(contents)
  Ok()
}

test nested_manifests_and_fork_behavior [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "services/edge/go.mod", "module edge\n")
  write(root, "services/edge/cmd/edge/main.go")
  write(root, "components/engine/Cargo.toml", "[package]\nname = \"engine\"\n")
  write(root, "components/engine/src/lib.rs")
  write(root, "crates/worker/package.json", "{}\n")
  write(root, "crates/worker/entry.ts")
  let found = language_sources.sources(root)?
  assert "go" in found and "rust" in found and "typescript" in found
  let fork = language_sources.sources(root, nested_manifests: false)?
  assert ! ("go" in fork) and ! ("rust" in fork) and ! ("typescript" in fork)
}

test workspace_members_and_rust_candidates [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers = [\"cli\"]\n")
  write(root, "cli/Cargo.toml", "[package]\nname = \"cli\"\n[[bin]]\nname = \"cli\"\npath = \"main.rs\"\n")
  write(root, "cli/build.rs")
  assert "rust" not in language_sources.sources(root, nested_manifests: false)?
  write(root, "cli/main.rs")
  assert "rust" in language_sources.sources(root, nested_manifests: false)?
  let candidates = language_sources.cargo_candidates(root)?
  assert [f"{file.relative_to(root)}" for file in candidates] == ["Cargo.toml", "cli/Cargo.toml"]
  let found = language_sources.rust_manifests(root)?
  assert found.problems.is_empty()
  assert found.manifests.len() == 2
  assert found.manifests[1].workspace_root == root
}

test managed_helpers_and_python_layouts [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\n")
  write(root, "src/lib.rs")
  write(root, "scripts/bench.sh")
  write(root, "scripts/bench.py")
  write(root, ".github/scripts/release.py")
  assert language_sources.sources(root)? == set.from(["rust"])
  write(root, "pyproject.toml", "[project]\nname = \"demo\"\n")
  assert language_sources.sources(root)? == set.from(["rust", "python"])
  let flat = root / "flat"
  write(flat, "pyproject.toml", "[project]\nname = \"fleet-tool\"\n[tool.uv.build-backend]\nmodule-root = \"\"\n")
  write(flat, "fleet_tool/cli.py")
  assert "python" in language_sources.sources(flat)?
}

test standalone_xsh_shell_and_hidden_source [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "scripts/build.sh")
  write(root, ".github/scripts/release.py")
  write(root, "lib/adapters/aws.xsh")
  write(root, "tests/xsh/smoke.xsh")
  write(root, "a/b/c/d/deep.xsh")
  assert language_sources.sources(root)? == set.from(["shell", "python", "xsh"])
  let hidden = root / "hidden"
  write(hidden, "go.mod", "module hidden\n")
  write(hidden, ".hidden.go", "package hidden\n")
  assert "go" in language_sources.sources(hidden)?
}

test warnings [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\n")
  write(root, "src/lib.rs")
  let rows = language_sources.check(root, "acme/demo", ["typescript"])?
  assert [row.message for row in rows] == [
    "Rust source is present but the catalog has no rust tag",
    "TypeScript tag is present but no matching source was detected",
  ]
  assert [row.severity for row in rows] == ["warning", "warning"]
}

test ignored_and_symlinked_paths [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "checkout"
  root.mkdir()
  let _ = run.text git -C $root init -q
  write(root, ".gitignore", "/src/\n")
  write(root, "build.sh")
  write(root, "src/upstream/Cargo.toml", "[package]\nname = \"upstream\"\n")
  write(root, "src/upstream/src/lib.rs")
  write(root, "src/upstream/tool.py")
  let outside = base / "outside"
  write(outside, "Cargo.toml", "[package]\nname = \"outside\"\n")
  write(outside, "src/lib.rs")
  let link = root / "linked"
  let _ = run.text ln -s $outside $link
  assert language_sources.sources(root)? == set.from(["shell"])
  assert language_sources.cargo_candidates(root)?.is_empty()
}

test ignored_tree_and_go_tests [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  for name in ["vendor", "third_party", "tests", "fixtures", "node_modules", "zig-pkg"] {
    write(root, f"{name}/dep/Cargo.toml", "[package]\nname = \"dep\"\n")
    write(root, f"{name}/dep/src/lib.rs")
    write(root, f"{name}/dep/package.json", "{}")
    write(root, f"{name}/dep/src/index.js")
  }

  write(root, "go.mod", "module example\n")
  write(root, "service_test.go", "package example\n")
  assert language_sources.sources(root)?.is_empty()
}

test cargo_manifest_diagnostics [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers = [12]\n")
  let result = language_sources.rust_manifests(root)?
  assert [problem.message for problem in result.problems] == ["workspace.members contains a non-string path"]
  assert result.manifests.len() == 1
}

test literal_glob_metacharacters_in_go_and_python_bases [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "services/[edge]/go.mod", "module edge\n")
  write(root, "services/[edge]/main.go", "package main\n")
  assert "go" in language_sources.sources(root)?
  let flat = root / "python"
  write(
    flat,
    "pyproject.toml",
    "[project]\nname = \"fleet\"\n[tool.uv.build-backend]\nmodule-root = \"\"\nmodule-name = \"[pkg]\"\n",
  )
  write(flat, "[pkg]/app.py")
  assert "python" in language_sources.sources(flat)?
}

test cargo_candidates_unicode_casefold_order [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "sz/Cargo.toml", "[package]\nname = \"sz\"\n")
  write(root, "ß/Cargo.toml", "[package]\nname = \"ss\"\n")
  let candidates = language_sources.cargo_candidates(root)?
  assert [f"{file.relative_to(root)}" for file in candidates] == ["ß/Cargo.toml", "sz/Cargo.toml"]
}

test native_source_and_managed_precedence [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Makefile", "all:\n\ttrue\n")
  write(root, "src/main.c")
  write(root, "src/main.cpp")
  write(root, "src/main.zig")
  assert language_sources.sources(root)? == set.from(["c", "cpp", "zig"])
  write(root, "go.mod", "module demo\n")
  write(root, "main.go", "package main\n")
  assert language_sources.sources(root)? == set.from(["go"])
  write(root, "build.zig")
  assert language_sources.sources(root)? == set.from(["go", "zig"])
  let rows = language_sources.check(root, "acme/demo", ["go"])?
  assert rows[0].message == "Zig source is present but the catalog has no zig tag"
}

test typescript_and_python_nested_manifest_boundaries [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "ts/tsconfig.json", "{}")
  write(root, "ts/src/capture.ts")
  write(root, "services/api/pyproject.toml", "[project]\n")
  write(root, "services/api/src/api/app.py")
  let found = language_sources.sources(root)?
  assert "typescript" in found
  assert "python" not in found
  assert language_sources.sources(root, nested_manifests: false)?.is_empty()
}

test explicit_deep_workspace_member [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[workspace]\nmembers = [\"a/b/c/d/e/member\"]\n")
  write(root, "a/b/c/d/e/member/Cargo.toml", "[package]\nname = \"demo\"\n")
  write(root, "a/b/c/d/e/member/src/main.rs")
  assert language_sources.cargo_candidates(root)?.len() == 1
  let manifests = language_sources.rust_manifests(root)?
  assert manifests.manifests.len() == 2
  assert "rust" in language_sources.sources(root, nested_manifests: false)?
}

test bare_dot_filename_has_no_extension [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "go.mod", "module demo\n")
  write(root, ".go", "package demo\n")
  assert "go" not in language_sources.sources(root)?
}

test a_directory_it_cannot_search_is_a_failure [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "pyproject.toml", "[project]\nname = \"demo\"\n")
  write(root, "src/demo/cli.py")
  assert language_sources.python_project(root)?
  let closed = root / "src"
  closed.chmod(0)
  if fs.children(closed) is Ok(_) {
    closed.chmod(0o755)
    return
  }
  let attempt = language_sources.python_project(root)
  closed.chmod(0o755)
  guard let _ = attempt else { |problem|
    assert "cannot search the checkout for" in problem.message, problem.message
    return
  }
  fail "an unreadable directory passed for one without sources"
}
