##! Binary release standards and source-preserving archive plans.

use binary_standard
use fleet.intent

pure policy() -> intent.Object {
  {
    portable_targets: ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"],
    macos_targets: ["aarch64-apple-darwin"],
    linux_arches: ["x86_64", "aarch64"],
    linux_musl_suffix: "-linux-musl",
    forbidden_target_markers: ["unknown-linux-gnu", "gnueabi"],
  }
}

proc write(root: Path, source: Str) {
  (root / ".github/workflows").mkdir()
  (root / ".github/workflows/release.yml").write(source)
}

pure standard(targets: List[Str]) -> Str {
  let rows = ["            target: " + item for item in targets].join("\n")
  r"""name: release
on:
  workflow_dispatch:
jobs:
  preflight:
    steps:
      - run: |
          default_branch=$(gh api "repos/$REPOSITORY" --jq '.default_branch')
          if [[ "$REF" != "refs/heads/$default_branch" ]]; then exit 1; fi
  build:
    strategy:
      matrix:
        include:
""" + rows + r"""
    steps:
      - run: cargo build --locked --release --target "${{ matrix.target }}"
      - uses: actions/upload-artifact@v7
  release:
    env:
      RELEASE_TAG: release-${{ github.sha }}
    steps:
      - uses: actions/download-artifact@v7
      - run: |
          gh api "repos/$REPOSITORY/git/refs" -f "ref=refs/tags/$RELEASE_TAG" -f "sha=$GITHUB_SHA"
          tar -cJf dist/demo.tar.xz demo
          sha256sum dist/demo.tar.xz > dist/SHA256SUMS
          gh release create "$RELEASE_TAG" dist/demo.tar.xz dist/SHA256SUMS --prerelease --verify-tag
"""
}

test scopes_glibc_and_private_or_fork [fs, error] { |ctx|
  let root = ctx.temp_root
  let portable = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
  write(root, standard(portable))
  assert binary_standard.check(root, "acme/demo", ["tool"], false, policy())?.is_empty()
  write(root, standard(["aarch64-apple-darwin"]))
  assert "must build exactly" in binary_standard.check(root, "acme/demo", ["tool"], false, policy())?[0].message
  assert binary_standard.check(root, "acme/demo", ["tool", "macos"], false, policy())?.is_empty()
  write(root, standard(["x86_64-linux-musl", "aarch64-linux-musl"]))
  assert binary_standard.check(root, "acme/demo", ["tool", "linux"], false, policy())?.is_empty()
  write(root, standard(["x86_64-unknown-linux-gnu", "aarch64-unknown-linux-gnu"]))
  assert "glibc markers" in binary_standard.check(root, "acme/demo", ["tool"], false, policy())?[0].message
  assert binary_standard.check(root, "acme/demo", ["tool", "fork"], false, policy())?.is_empty()
  assert binary_standard.check(root, "acme/demo", ["tool"], true, policy())?.is_empty()
}

test static_smoke_is_excluded_from_target_detection [fs, error] { |ctx|
  let root = ctx.temp_root
  let source = standard(["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"])
  let smoke = "      - name: Verify Linux ELF artifacts are fully static\n        run: |\n          echo x86_64-unknown-linux-gnu\n      - name: next\n        run: echo good\n"
  write(root, source + "\n" + smoke)
  let rows = binary_standard.check(root, "acme/demo", ["tool"], false, policy())?
  assert rows.is_empty(), [row.message for row in rows].join("; ")
}

test unknown_prerelease_reports_format_and_non_template_is_manual [fs, error] { |ctx|
  let root = ctx.temp_root
  let source = standard(["aarch64-apple-darwin"]).replace(".tar.xz", with: ".zip")
  write(root, source)
  let rows = binary_standard.check(root, "acme/demo", ["tool"], false, policy())?
  assert [item for item in rows if ".tar.xz archives" in item.message and ! item.fixable].len() == 1
  assert binary_standard.plan(root, ["tool"], false)?.is_empty()
  write(root, "on: push\njobs:\n  release:\n    steps:\n      - run: echo hello\n")
  assert binary_standard.check(root, "acme/demo", ["tool"], false, policy())?.is_empty()
}

test archive_template_repair_is_exact_and_idempotent [fs, error] { |ctx|
  let repo = ctx.file.parent().parent().parent()
  let fixture = repo / "tests/repomod/fixtures/binary_release/ish_archive/release.yml"
  let source = fixture.read_text()?
  let root = ctx.temp_root
  write(root, source)
  let findings = binary_standard.check(root, "acme/demo", ["tool"], false, policy())?
  assert [row for row in findings if row.fixable and ".tar.xz archives" in row.message].len() == 1
  let plan = binary_standard.plan(root, ["tool"], false)?
  assert plan.len() == 1
  let fixed = plan[".github/workflows/release.yml"]
  assert "--numeric-owner --mode=0755 -cJf" in fixed
  assert "sha256sum *.tar.xz | LC_ALL=C sort -k2 > SHA256SUMS" in fixed
  assert "dist/archives/*.tar.xz dist/archives/SHA256SUMS" in fixed
  assert ! ("dist/zips" in fixed)
  assert (root / ".github/workflows/release.yml").read_text()? == source
  write(root, fixed)
  assert binary_standard.check(root, "acme/demo", ["tool"], false, policy())?.is_empty()
  assert binary_standard.plan(root, ["tool"], false)?.is_empty()
  let drift = fixed.replace("--numeric-owner --mode=0755 -cJf", with: "--numeric-owner -cJf")
  write(root, drift)
  assert [row for row in binary_standard.check(root, "acme/demo", ["tool"], false, policy())? if row.fixable and "executable binaries" in row.message].len() == 1
  assert binary_standard.plan(root, ["tool"], false)?[".github/workflows/release.yml"] == fixed
  assert binary_standard.plan(root, ["tool", "fork"], false)?.is_empty()
  assert binary_standard.plan(root, ["tool"], true)?.is_empty()
}

test reports_all_missing_format_contracts [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "jobs:\n  publish:\n    steps:\n      - run: gh release create release-v1 demo.zip --prerelease\n")
  let rows = binary_standard.check(root, "acme/demo", ["tool"], false, policy())?
  assert rows.len() == 7
  assert [item for item in rows if "workflow_dispatch" in item.message].len() == 1
  assert [item for item in rows if "triggering commit" in item.message].len() == 2
  assert [item for item in rows if "SHA256SUMS" in item.message and ! item.fixable].len() == 1
  assert [item for item in rows if "preflight" in item.message].len() == 1
}

test workflow_symlinks_are_operational_and_never_planned [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / ".github/workflows").mkdir()
  (root / ".github/workflows/release.yml").symlink(to: root / "missing")
  let rows = binary_standard.check(root, "acme/demo", ["tool"], false, policy())?
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert rows[0].message == "workflow symlinks are not followed"
  assert binary_standard.plan(root, ["tool"], false)?.is_empty()
}

test multiple_archive_templates_are_not_fixed [fs, error] { |ctx|
  let repo = ctx.file.parent().parent().parent()
  let source = (repo / "tests/repomod/fixtures/binary_release/ish_archive/release.yml").read_text()?
  let lines = source.split("\n")
  let start = [i for i in range(lines.len()) if lines[i].trim() == "mkdir dist/zips"][0]
  let end = [i for i in range(start, lines.len()) if lines[i].trim() == "sha256sum -c SHA256SUMS"][0]
  let duplicate = [@lines[..end + 1], @lines[start..end + 1], @lines[end + 1..]]
  write(ctx.temp_root, duplicate.join("\n"))
  assert binary_standard.plan(ctx.temp_root, ["tool"], false)?.is_empty()
}
