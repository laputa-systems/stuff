##! Release contract classification tests.

use release_contract

pure workflow(command: Str) -> Str {
  "name: release\non:\n  workflow_dispatch:\njobs:\n  build:\n    steps:\n      - run: " + command + r"""

        - uses: actions/upload-artifact@v7
    release:
      env:
        RELEASE_TAG: release-${{ github.sha }}
      steps:
        - uses: actions/download-artifact@v7
        - run: zip dist/demo.zip demo
        - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --target "$GITHUB_SHA"
    """
}

proc setup(root: Path, command: Str) {
  (root / ".github/workflows").mkdir()
  (root / ".github/workflows/release.yml").write_atomic(workflow(command))
  Ok()
}

test cargo_executable_variants [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let manifest = root / "Cargo.toml"
  assert ! release_contract.cargo_has_executable(root)?
  manifest.write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n")
  assert ! release_contract.cargo_has_executable(root)?
  (root / "src").mkdir()
  (root / "src/main.rs").write_atomic("fn main() {}")
  assert release_contract.cargo_has_executable(root)?
  manifest.write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\nautobins = false\n")
  assert ! release_contract.cargo_has_executable(root)?
  manifest.write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\nautobins = false\n[[bin]]\nname = \"demo\"\n")
  assert release_contract.cargo_has_executable(root)?
}

test cargo_workspace_and_bin_directory [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  (root / "Cargo.toml").write_atomic("[workspace]\nmembers = [\"crates/*\"]\n")
  (root / "crates/app/src/bin").mkdir()
  (root / "crates/app/Cargo.toml").write_atomic("[package]\nname = \"app\"\nversion = \"1.0.0\"\n")
  (root / "crates/app/src/bin/server.rs").write_atomic("fn main() {}")
  assert release_contract.cargo_has_executable(root)?
}

test rust_prerelease_and_build_repository [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cargo build --release")
  (root / "Cargo.toml").write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool", "rust"])?
  let path = root / ".github/workflows/release.yml"
  path.write_atomic(workflow("cargo build --release") + "\nasset: package.tar.xz\nmanifest: package.manifest.json\n")
  assert ! release_contract.has_binary_release_contract(root, "acme/demo", ["build"])?
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool", "build"])?
  path.write_atomic(workflow("cargo build --lib") + "\nasset: wheel.whl\n")
  assert ! release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}

test go_and_swift_prereleases [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "go build ./cmd/demo")
  (root / "go.mod").write_atomic("module example.com/demo\n")
  (root / "cmd/demo").mkdir()
  (root / "cmd/demo/main.go").write_atomic("package main\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  (root / ".github/workflows/release.yml").write_atomic(workflow("swift build -c release"))
  (root / "Package.swift").write_atomic("let package = Package(targets: [.executableTarget(name: \"demo\")])\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}

test captured_binary_roles_and_exceptions [fs, error] { |ctx|
  let fixtures = ctx.file.parent().parent().parent() / "tests/repomod/fixtures/binary_release"
  for name in [
    "laputa-systems/srv",
    "joshuarli/ish",
    "laputa-systems/diff-pretty",
    "laputa-systems/xsh",
    "joshuarli/mactop",
    "joshuarli/gh",
    "laputa-systems/zzz",
    "laputa-systems/git-build",
  ] {
    let root = fixtures / name.replace("/", with: "_")
    for tags in [
      ["tool"],
      ["tool", "fork"],
      ["tool", "fork", "fork-diverged", "rust"],
      ["tool", "linux"],
      ["tool", "macos", "swift"],
      ["tool", "rust"],
    ] {
      assert release_contract.check_tags(root, name, tags, false)?.is_empty(), name
    }

    for extra in ["app", "library"] {
      let rows = release_contract.check_tags(root, name, ["tool", extra], false)?
      assert rows.len() == 1 and rows[0].severity == "error", name
      assert rows[0].message.ends_with(f"remove {extra}")
    }

    assert release_contract.check_tags(root, name, ["library"], true)?.is_empty()
  }
}

test prerelease_warnings_are_distinct_from_package_releases [fs, error] { |ctx|
  let root = ctx.temp_root
  let repo = "acme/demo"
  setup(root, "echo release")
  let rows = release_contract.check_tags(root, repo, [], false)?
  assert rows.len() == 1 and rows[0].severity == "warning"
  for tag in ["extension", "build"] {
    assert release_contract.check_tags(root, repo, [tag], false)?.is_empty()
  }

  (root / ".github/workflows/release.yml").write_atomic(workflow("echo package.whl"))
  assert release_contract.check_tags(root, repo, ["library"], false)?.is_empty()
}

test c_make_and_docker_contracts [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "make release")
  (root / "Makefile").write_atomic("CC = cc\nrelease:\n\t$(CC) src/main.c -o demo\n")
  assert ! release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  (root / "src").mkdir()
  (root / "src/main.c").write_atomic("int main(void) { return 0; }")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  (root / "src/main.c").unlink()
  (root / "Dockerfile").write_atomic("RUN curl git-2.0.tar.xz && make CC=cc\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}

test cmake_and_zig_contracts [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cmake --build build")
  (root / "CMakeLists.txt").write_atomic("add_executable(demo main.c)\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  (root / ".github/workflows/release.yml").write_atomic(workflow("zig build"))
  (root / "build.zig").write_atomic("const exe = b.addExecutable(.{});\n")
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  (root / ".github/workflows/release.yml").write_atomic(workflow("make release"))
  (root / "Makefile").write_atomic("demo: main.zig\n\tzig build-exe main.zig\n")
  (root / "main.zig").write_atomic("pub fn main() void {}")
  assert release_contract.has_binary_release_contract(root, "acacme/demo", ["tool"])?
}

test incomplete_and_commented_contracts [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cargo build --release")
  (root / "Cargo.toml").write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  let file = root / ".github/workflows/release.yml"
  let source = workflow("cargo build --release")
  for missing in [
    source.replace("workflow_dispatch:", with: "push:"),
    source.replace("actions/upload-artifact@v7", with: "other/upload@v7"),
    source.replace("actions/download-artifact@v7", with: "other/download@v7"),
    source.replace("--prerelease", with: "--draft"),
    source.replace("--target \"$GITHUB_SHA\"", with: "--verify-tag"),
    source.replace("- uses: actions/upload-artifact@v7", with: "# - uses: actions/upload-artifact@v7"),
  ] {
    file.write_atomic(missing)
    assert ! release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  }
}

test unicode_word_boundary_is_not_a_release_command [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cargo build --release")
  (root / "Cargo.toml").write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  let file = root / ".github/workflows/release.yml"
  file.write_atomic(workflow("cargo build --release").replace("gh release create", with: "égh release create"))
  assert ! release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}

test workspace_member_parent_segment [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  (root / "Cargo.toml").write_atomic("[workspace]\nmembers = [\"alias/../app\"]\n")
  (root / "alias").mkdir()
  (root / "app").mkdir()
  (root / "app/Cargo.toml").write_atomic("[package]\nname = \"app\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"app\"\n")
  assert release_contract.cargo_has_executable(root)?
}

test absolute_workspace_member_is_confined [fs, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "root"
  let inside = root / "app"
  let outside = base / "outside"
  inside.mkdir()
  outside.mkdir()
  (inside / "Cargo.toml").write_atomic("[package]\nname = \"app\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"app\"\n")
  (outside / "Cargo.toml").write_atomic(
    "[package]\nname = \"outside\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"outside\"\n",
  )
  let manifest = root / "Cargo.toml"
  manifest.write_atomic(f"[workspace]\nmembers = [\"{outside}\"]\n")
  assert ! release_contract.cargo_has_executable(root)?
  manifest.write_atomic(f"[workspace]\nmembers = [\"{inside}\"]\n")
  assert release_contract.cargo_has_executable(root)?
}

test symlinked_manifest_and_main_are_confined [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "root"
  root.mkdir()
  let outside = base / "outside.rs"
  outside.write_atomic("fn main() {}")
  (root / "src").mkdir()
  let main = root / "src/main.rs"
  let _ = run.text ln -s $outside $main
  let manifest = root / "Cargo.toml"
  manifest.write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n")
  assert ! release_contract.cargo_has_executable(root)?
  manifest.unlink()
  let elsewhere = base / "Cargo.toml"
  elsewhere.write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  let _ = run.text ln -s $elsewhere $manifest
  assert ! release_contract.cargo_has_executable(root)?
}

test workspace_double_star_is_one_component [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  (root / "Cargo.toml").write_atomic("[workspace]\nmembers = [\"**\"]\n")
  (root / "level/app").mkdir()
  (root / "level/app/Cargo.toml").write_atomic(
    "[package]\nname = \"app\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"app\"\n",
  )
  assert ! release_contract.cargo_has_executable(root)?
}

test workflow_newline_normalization [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cargo build --release")
  (root / "Cargo.toml").write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  let file = root / ".github/workflows/release.yml"
  file.write_atomic(("# comment\n" + workflow("cargo build --release")).replace("\n", with: "\r"))
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}

test api_tag_and_release_action [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root, "cargo build --release")
  (root / "Cargo.toml").write_atomic("[package]\nname = \"demo\"\nversion = \"1.0.0\"\n[[bin]]\nname = \"demo\"\n")
  let file = root / ".github/workflows/release.yml"
  let source = workflow("cargo build --release")
  let api = r"""
    - run: gh api "repos/$REPOSITORY/git/refs" -f "ref=refs/tags/$RELEASE_TAG" -f "sha=$GITHUB_SHA"
    """
  file.write_atomic(source.replace("--target \"$GITHUB_SHA\"", with: "--verify-tag") + "\n" + api)
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
  let action = source.replace("gh release create", with: "softprops/action-gh-release")
    .replace("--prerelease", with: "") + "\n  prerelease: true\n"
  file.write_atomic(action)
  assert release_contract.has_binary_release_contract(root, "acme/demo", ["tool"])?
}
