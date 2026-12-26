##! Offline static ELF verifier workflow plans and findings.
use binary_static
use workflows

const source = r"""name: release
on:
  workflow_dispatch:
jobs:
  build:
    strategy:
      matrix:
        target: [x86_64-unknown-linux-musl, aarch64-apple-darwin]
    steps:
      - run: cargo build --release --target x86_64-unknown-linux-musl
      - uses: actions/upload-artifact@v7
        with:
          path: demo
  release:
    env:
      RELEASE_TAG: release-${{ github.sha }}
    steps:
      - uses: actions/download-artifact@v7
        with:
          path: dist
      - run: zip dist/demo.zip demo
      - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --target "$GITHUB_SHA"
"""

proc fixture(root: Path, text: Str) -> Result[Path, Error] {
  (root / "src").mkdir()
  (root / "src" / "main.rs").write("fn main() {}\n")
  (root / "Cargo.toml").write("[package]\nname = 'demo'\nversion = '1.0.0'\n")
  let workflows = root / ".github" / "workflows"
  workflows.mkdir()
  let file = workflows / "release.yml"
  file.write(text)
  Ok(file)
}

test step_matches_python_golden [error] {
  let ordinary = binary_static.render_step(6, false).join("\n")
  let image = binary_static.render_step(6, true).join("\n")
  assert bytes.from_text(ordinary).sha256().hex() == "21b0bd8ad9eadaa822a538a7d14e7a117326820ad20981a061f1a70b28e7c6be"
  assert bytes.from_text(image).sha256().hex() == "d729ddfab59f047fb1d32bbdae0e50e4ddde914a997bd3a1a03e486789ea9325"
  assert ! ("python3 - --trace" in ordinary)
  assert "--trace \"$RUNNER_TEMP/linker-trace\"" in image
}

test check_plan_and_idempotence [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = fixture(root, source)?
  let findings = binary_static.check(root, "acme/demo", ["tool", "fork"], false)?
  assert findings.len() == 1
  assert findings[0].rule == "binary-release-static"
  assert findings[0].fixable
  let edits = binary_static.plan(root)?
  let changed = edits.get(".github/workflows/release.yml")?
  assert (changed.find("actions/download-artifact") ?? -1) < (changed.find(
    "Verify Linux ELF artifacts are fully static",
  ) ?? -1)
  assert (changed.find("Verify Linux ELF artifacts are fully static") ?? -1) < (changed.find("gh release create") ?? -1)
  assert "ELFCLASS64" in changed and "DT_NEEDED" in changed
  assert ! ("--trace \"$RUNNER_TEMP/linker-trace\"" in changed)
  file.write(changed)
  assert binary_static.check(root, "acme/demo", ["tool"], false)?.is_empty()
  assert binary_static.plan(root)?.is_empty()
  assert binary_static.check(root, "acme/demo", ["tool", "macos"], false)?.is_empty()
  assert binary_static.check(root, "acme/demo", ["tool"], true)?.is_empty()
}

test relocate_wrong_step [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = fixture(root, source)?
  let corrected = binary_static.plan(root)?.get(".github/workflows/release.yml")?
  let step = binary_static.render_step(6, false).join("\n")
  let misplaced = corrected.replace(step, with: "") + step + "\n"
  file.write(misplaced)
  let findings = binary_static.check(root, "acme/demo", ["tool"], false)?
  assert findings.len() == 1 and findings[0].fixable
  let again = binary_static.plan(root)?.get(".github/workflows/release.yml")?
  assert (again.find("actions/download-artifact") ?? -1) < (again.find("Verify Linux ELF artifacts are fully static") ?? -1)
  assert (again.find("Verify Linux ELF artifacts are fully static") ?? -1) < (again.find("gh release create") ?? -1)
  assert again.split("Verify Linux ELF artifacts are fully static").len() == 2
}

test image_mode_and_nonfixable_jobs [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = fixture(root, source)?
  (root / "Dockerfile").write(r"""ARG BASE=ghcr.io/joshuarli/musl-toolchain
FROM ${BASE}@sha256:701a7cf586e604f6aa45f157f1c4686659dff39124ccba0b5de92f9dbc9f648a
""")
  let catalog = ctx.core_dir.parent() / "fleet" / "catalog.toml"
  file.write(source.replace("      - run: zip dist", with: "      - run: echo linker-trace\n      - run: zip dist"))
  let untraced = env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.check(root, "acme/demo", ["tool"], false)? }?
  assert untraced.len() == 1 and ! untraced[0].fixable and "linker trace" in untraced[0].message
  assert env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.plan(root)? }?.is_empty()
  let writer = "      - run: cat dist/linker-trace-* > \"$RUNNER_TEMP/linker-trace\"\n"
  file.write(source.replace("      - run: zip dist", with: writer + "      - run: zip dist"))
  let edits = env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.plan(root)? }?
  let changed = edits.get(".github/workflows/release.yml")?
  assert "--trace \"$RUNNER_TEMP/linker-trace\"" in changed
  assert (changed.find("cat dist/linker-trace-*") ?? -1) < (changed.find("Verify Linux ELF artifacts") ?? -1)
  file.write(changed)
  assert env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.check(root, "acme/demo", ["tool"], false)? }?.is_empty()
  let missing = source.replace(
    "      - uses: actions/download-artifact@v7\n        with:\n          path: dist\n",
    with: "",
  )
    .replace(
      "      - uses: actions/upload-artifact@v7",
      with: "      - uses: actions/download-artifact@v7\n      - uses: actions/upload-artifact@v7",
    )
  file.write(missing)
  let findings = binary_static.check(root, "acme/demo", ["tool"], false)?
  assert findings.len() == 1 and ! findings[0].fixable
  assert binary_static.plan(root)?.is_empty()
}

test workflow_symlink_is_an_operational_finding [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = fixture(root, source)?
  let link = root / ".github" / "workflows" / "extra.yml"
  link.symlink(to: file)
  let findings = binary_static.check(root, "acme/demo", ["tool"], false)?
  let problems = [row for row in findings if row.kind == "operational"]
  assert problems.len() == 1
  assert problems[0].file == ".github/workflows/extra.yml"
  assert problems[0].message == "workflow symlinks are not followed"
}

test every_publishing_job_must_be_repairable [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let second = r"""  another:
    steps:
      - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --target "$GITHUB_SHA"
"""
  let file = fixture(root, source + second)?
  let findings = binary_static.check(root, "acme/demo", ["tool"], false)?
  assert findings.len() == 1 and ! findings[0].fixable
  assert binary_static.plan(root)?.is_empty()
  let repairable = second.replace("    steps:\n", with: "    steps:\n      - uses: actions/download-artifact@v7\n")
  file.write(source + repairable)
  let updated = binary_static.plan(root)?.get(".github/workflows/release.yml")?
  assert updated.split("Verify Linux ELF artifacts are fully static").len() == 3
  file.write(updated)
  assert binary_static.check(root, "acme/demo", ["tool"], false)?.is_empty()
  assert binary_static.plan(root)?.is_empty()
}

test image_mode_requires_matching_digest [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let writer = "      - run: cat dist/linker-trace-* > \"$RUNNER_TEMP/linker-trace\"\n"
  let _ = fixture(root, source.replace("      - run: zip dist", with: writer + "      - run: zip dist"))?
  let catalog = ctx.core_dir.parent() / "fleet" / "catalog.toml"
  let dockerfile = root / "Dockerfile"
  dockerfile.write(
    "FROM ghcr.io/joshuarli/musl-toolchain:latest@sha256:701a7cf586e604f6aa45f157f1c4686659dff39124ccba0b5de92f9dbc9f648a\n",
  )
  let yes = env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.plan(root)? }?
  assert "python3 - --trace" in yes.get(".github/workflows/release.yml")?
  dockerfile.write("FROM ghcr.io/joshuarli/musl-toolchain@sha256:wrong\n")
  let no = env ({REPOMOD_CATALOG: f"{catalog}"}) { binary_static.plan(root)? }?
  assert ! ("python3 - --trace" in no.get(".github/workflows/release.yml")?)
}

test proposed_workflow_passes_the_workflow_validator [fs, process, env, error] { |ctx|
  let runnable = source.replace("  build:\n", with: "  build:\n    runs-on: ubuntu-latest\n")
    .replace("  release:\n", with: "  release:\n    runs-on: ubuntu-latest\n")
    .replace("@v7", with: "@0123456789abcdef0123456789abcdef01234567")
  let file = fixture(ctx.temp_root, runnable)?
  let updated = binary_static.plan(ctx.temp_root)?.get(".github/workflows/release.yml")?
  file.write(updated)
  let diagnostics = workflows.validate(ctx.temp_root, [".github/workflows/release.yml"])?
  assert diagnostics.is_empty(), diagnostics.join("\n")
}

test embedded_verifier_matches_the_fleet_verifier [fs, error] { |ctx|
  let expected = (ctx.core_dir.parent() / "docker" / "musl" / "verify-static-elf").read_text()?
  let rows = binary_static.render_step(0, false)
  let body = [if line == "" { "" } else { line[4..] } for line in rows[4..rows.len() - 1]].join("\n")
  assert "#!/usr/bin/env python3\n" + body + "\n" == expected
}

test a_repository_verifier_is_not_replaced [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let shell = "        run: test \"$(count dist)\" -eq 2\n"
  let python = "        run: |\n          python3 - <<'PY'\n          assert len(files) == 2\n          PY\n"
  for step in [shell, python] {
    let own = "      - name: Verify Linux ELF artifacts are fully static\n" + step
    let _ = fixture(root, source.replace("      - run: zip dist", with: own + "      - run: zip dist"))?
    let findings = binary_static.check(root, "acme/demo", ["tool"], false)?
    assert findings.len() == 1 and ! findings[0].fixable and "by hand" in findings[0].message
    assert binary_static.plan(root)?.is_empty()
  }
}
