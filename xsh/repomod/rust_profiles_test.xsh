##! Rust profile findings, repair plans, and validation.

use rust_profiles

const base = "[package]\nname = \"demo\"\nversion = \"0.1.0\"\n"
const thin = "[profile.release]\nopt-level = 3\nlto = \"thin\"\npanic = \"abort\"\nstrip = false\n"
const fat = "[profile.release]\nopt-level = 3\nlto = \"fat\"\ncodegen-units = 1\npanic = \"abort\"\nstrip = true\n"
const release_workflow = r"""
  name: release
  on:
    workflow_dispatch:
  jobs:
    build:
      strategy:
        matrix:
          target: [x86_64-unknown-linux-musl, aarch64-apple-darwin]
      steps:
        - run: cargo build --profile dist --target "${{ matrix.target }}"
        - uses: actions/upload-artifact@v7
        - uses: actions/download-artifact@v7
        - run: zip dist/demo.zip demo
    release:
      env:
        RELEASE_TAG: release-${{ github.sha }}
      steps:
        - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --target "$GITHUB_SHA"
  """

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc setup(ctx: Ctx, source: Str) -> Result[Path] {
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write(source)
  Ok(root)
}

proc workflow(root: Path, source: Str) {
  (root / ".github" / "workflows").mkdir()
  (root / ".github" / "workflows" / "release.yml").write(source)
  Ok()
}

test absent_profiles_are_clean_and_forks_are_skipped [fs, error] { |ctx|
  let root = setup(ctx, base)?
  assert rust_profiles.check(root, "acme/demo", ["tool", "rust"])?.is_empty()
  assert rust_profiles.plan(root, "acme/demo", ["tool", "rust"])?.is_empty()
  (root / "Cargo.toml").write(base + fat)
  assert rust_profiles.check(root, "acme/demo", ["tool", "rust", "fork"])?.is_empty()
  assert rust_profiles.plan(root, "acme/demo", ["tool", "rust", "fork"])?.is_empty()
}

test fat_release_is_repaired_and_validated [fs, error] { |ctx|
  let root = setup(ctx, base + fat)?
  let rows = rust_profiles.check(root, "acme/demo", ["tool", "rust"])?
  assert rows.len() == 1 and rows[0].fixable
  let plan = rust_profiles.plan(root, "acme/demo", ["tool", "rust"])?
  assert plan.len() == 1
  (root / "Cargo.toml").write(plan.get("Cargo.toml")?)
  assert rust_profiles.validate(root, "acme/demo", ["tool", "rust"], ["Cargo.toml"])?.is_empty()
  assert rust_profiles.check(root, "acme/demo", ["tool", "rust"])?.is_empty()
}

test binary_release_requires_dist_profile [fs, error] { |ctx|
  let root = setup(ctx, base + thin)?
  (root / "src").mkdir()
  (root / "src" / "main.rs").write("fn main() {}")
  workflow(root, release_workflow)
  let rows = rust_profiles.check(root, "acme/demo", ["tool", "rust"])?
  assert [row for row in rows if row.fixable].len() == 1
  let plan = rust_profiles.plan(root, "acme/demo", ["tool", "rust"])?
  (root / "Cargo.toml").write(plan.get("Cargo.toml")?)
  assert rust_profiles.validate(root, "acme/demo", ["tool", "rust"], ["Cargo.toml"])?.is_empty()
}

test prerelease_and_make_release_findings_are_manual [fs, error] { |ctx|
  let root = setup(ctx, base + thin)?
  (root / "src").mkdir()
  (root / "src" / "main.rs").write("fn main() {}")
  workflow(root, release_workflow.replace("cargo build --profile dist", with: "cargo build --release"))
  (root / "Makefile").write("release:\n\tcargo build --release -p demo\n")
  let rows = rust_profiles.check(root, "acme/demo", ["tool", "rust"])?
  assert [row for row in rows if ! row.fixable and row.file == ".github/workflows/release.yml"].len() == 1
  assert [row for row in rows if ! row.fixable and row.file == "Makefile"].len() == 1
}

test unrelated_release_tests_are_not_flagged [fs, error] { |ctx|
  let root = setup(ctx, base + thin)?
  workflow(root, "name: ci\non: push\njobs:\n  test:\n    steps:\n      - run: cargo test --release\n")
  (root / "Makefile").write("test-ci:\n\tcargo test --release\n")
  assert rust_profiles.check(root, "acme/demo", ["tool", "rust"])?.is_empty()
}

test invalid_manifest_is_operational_and_not_fixed [fs, error] { |ctx|
  let root = setup(ctx, "[package\n")?
  let rows = rust_profiles.check(root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert rust_profiles.plan(root, "acme/demo", ["rust"]) is Err(_)
  assert rust_profiles.validate(root, "acme/demo", ["rust"], ["Cargo.toml"])?.len() == 1
  assert rust_profiles.validate(root, "acme/demo", ["rust"], ["Makefile"])?.is_empty()
}

test symlink_manifest_is_not_followed [fs, process, error] { |ctx|
  let root = setup(ctx, base)?
  let manifest = root / "Cargo.toml"
  let target = ctx.temp_root / "external"
  manifest.rename(to: target)
  let link = run.capture --text ln -s $target $manifest
  assert link.status.ok
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.is_empty()
  assert rust_profiles.plan(root, "acme/demo", ["rust"])?.is_empty()
  assert rust_profiles.validate(root, "acme/demo", ["rust"], ["Cargo.toml"])? == ["Cargo.toml is missing"]
}

test release_accepts_uncapped_values_and_rejects_single_unit [fs, error] { |ctx|
  let root = setup(
    ctx,
    base + "[profile.release]\nopt-level = \"3\"\nlto = \"thin\"\npanic = \"abort\"\nstrip = \"none\"\ncodegen-units = 2\n",
  )?
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.is_empty()
  let file = root / "Cargo.toml"
  let before = file.read_text()?
  file.write(before.replace("codegen-units = 2", with: "codegen-units = 1"))
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.len() == 1
}

test existing_sections_are_preserved_around_repair [fs, error] { |ctx|
  let root = setup(ctx, base + fat + "\n[dependencies]\nserde = \"1\"\n")?
  let plan = rust_profiles.plan(root, "acme/demo", ["rust"])?
  let updated = plan.get("Cargo.toml")?
  assert updated.starts_with(base)
  assert "[dependencies]\nserde = \"1\"\n" in updated
  assert "lto = \"thin\"" in updated
  assert "codegen-units = 1" not in updated
}

test a_repair_keeps_the_scope_of_trimmed_paths [fs, error] { |ctx|
  let root = setup(ctx, base + thin + "trim-paths = \"object\"\n")?
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.is_empty()
  (root / "Cargo.toml").write(base + fat + "trim-paths = \"object\"\n")
  let plan = rust_profiles.plan(root, "acme/demo", ["rust"])?
  let updated = plan.get("Cargo.toml")?
  assert updated == base + thin + "trim-paths = \"object\"\n"
}

test unsafe_workflow_paths_are_reported [fs, process, error] { |ctx|
  let root = setup(ctx, base + thin)?
  let outside = ctx.temp_root / "outside"
  outside.mkdir()
  (root / ".github").mkdir()
  let link = root / ".github" / "workflows"
  let status = run.capture --text ln -s $outside $link
  assert status.status.ok
  let rows = rust_profiles.check(root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert rows[0].file == ".github/workflows"
}

test numeric_float_profile_values_follow_python_comparison [fs, error] { |ctx|
  let root = setup(
    ctx,
    base + "[profile.release]\nopt-level = 3.0\nlto = \"thin\"\npanic = \"abort\"\ncodegen-units = 2\n",
  )?
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.is_empty()
  let file = root / "Cargo.toml"
  let source = file.read_text()?
  file.write(source.replace("codegen-units = 2", with: "codegen-units = 1.0"))
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.len() == 1
}

test unicode_word_character_before_gh_is_not_a_prerelease_command [fs, error] { |ctx|
  let root = setup(ctx, base + thin)?
  workflow(root, "steps:\n  - run: cargo build --release\n  - run: égh release create tag --prerelease\n")
  assert rust_profiles.check(root, "acme/demo", ["rust"])?.is_empty()
}

test dist_profile_rules_follow_python_value_semantics [fs, error] { |ctx|
  let dist = "[profile.dist]\ninherits = \"release\"\nlto = \"fat\"\ncodegen-units = true\nstrip = true\n"
  let root = setup(ctx, base + thin + dist)?
  (root / "src").mkdir()
  (root / "src" / "main.rs").write("fn main() {}")
  workflow(root, release_workflow)
  assert rust_profiles.check(root, "acme/demo", ["tool", "rust"])?.is_empty()
  let file = root / "Cargo.toml"
  let previous = file.read_text()?
  file.write(previous.replace("strip = true", with: "strip = false"))
  assert [row for row in rust_profiles.check(root, "acme/demo", ["tool", "rust"])? if row.fixable].len() == 1
  let plan = rust_profiles.plan(root, "acme/demo", ["tool", "rust"])?
  assert "strip = true" in plan.get("Cargo.toml")?
}
