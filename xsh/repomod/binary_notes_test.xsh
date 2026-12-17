##! Binary release changelog checks and rewrite plans.

use binary_notes

const source = r"""name: release
on:
  workflow_dispatch:
jobs:
  build:
    strategy:
      matrix:
        target: [x86_64-unknown-linux-musl, aarch64-apple-darwin]
    steps:
      - run: cargo build --release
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

const golden = r"""name: release
on:
  workflow_dispatch:
jobs:
  build:
    strategy:
      matrix:
        target: [x86_64-unknown-linux-musl, aarch64-apple-darwin]
    steps:
      - run: cargo build --release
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

      - name: Write release notes
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          notes="$RUNNER_TEMP/release-notes.md"
          previous=$(gh release list --repo "$GITHUB_REPOSITORY" --exclude-drafts --limit 1 \
            --json tagName --jq '.[0].tagName // ""')
          if [[ -z "$previous" ]]; then
            printf 'Initial release at %s.\n' "$GITHUB_SHA" > "$notes"
            exit 0
          fi
          compare="repos/$GITHUB_REPOSITORY/compare/$previous...$GITHUB_SHA"
          status=$(gh api "$compare" --jq '.status')
          if [[ "$status" != ahead ]]; then
            printf 'Release notes rejected: %s is %s relative to %s, expected ahead\n' "$GITHUB_SHA" "$status" "$previous" >&2
            exit 1
          fi
          {
            printf '## Changes since %s\n\n' "$previous"
            gh api --paginate "$compare?per_page=100" --jq '.commits[] | "- \(.sha[0:12]) \(.commit.message | split("\n")[0])"'
            printf '\n**Full changelog**: %s/%s/compare/%s...%s\n' \
              "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$previous" "$GITHUB_SHA"
          } > "$notes"

      - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --notes-file "$RUNNER_TEMP/release-notes.md" --target "$GITHUB_SHA"
"""

proc write(root: Path, name: Str, value: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(value)
  Ok()
}

proc prepare(root: Path, contents: Str) {
  write(root, "Cargo.toml", "[package]\nname='demo'\nversion='1.0.0'\nedition='2024'\n")
  write(root, "src/main.rs", "fn main() {}\n")
  write(root, ".github/workflows/release.yml", contents)
  Ok()
}

test plan_matches_python_golden_and_is_idempotent [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  prepare(root, source)
  assert binary_notes.check(root, "acme/demo", true)?.is_empty()
  let rows = binary_notes.check(root, "acme/demo", false)?
  assert rows.len() == 1 and rows[0].fixable and rows[0].rule == "binary-release-notes"
  let plan = binary_notes.plan(root)?
  assert plan.len() == 1 and plan.get(".github/workflows/release.yml")? == golden
  assert (root / ".github/workflows/release.yml").read_text()? == source
  write(root, ".github/workflows/release.yml", golden)
  assert binary_notes.check(root, "acme/demo", false)?.is_empty()
  assert binary_notes.plan(root)?.is_empty()
}

test drifted_and_misplaced_step_is_repaired [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let start = golden.find("      - name: Write release notes") ?? 0
  let finish = golden.find("      - run: gh release create") ?? 0
  assert start > 0 and finish > start
  let note = golden[start..finish].replace("--limit 1", with: "--limit 2")
  let drifted = golden[..start] + golden[finish..] + "\n" + note
  prepare(root, drifted)
  let rows = binary_notes.check(root, "acme/demo", false)?
  assert rows.len() == 1 and rows[0].fixable
  let fixed = binary_notes.plan(root)?.get(".github/workflows/release.yml")?
  assert fixed.split("- name: Write release notes").len() == 2 and ! ("--limit 2" in fixed)
  assert (fixed.find("Write release notes") ?? 999999) < (fixed.find("gh release create") ?? 0)
  write(root, ".github/workflows/release.yml", fixed)
  assert binary_notes.check(root, "acme/demo", false)?.is_empty()
  assert binary_notes.plan(root)?.is_empty()
}

test action_publisher_needs_manual_review [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let old = """
          - run: gh release create \"\$RELEASE_TAG\" dist/demo.zip --prerelease --target \"\$GITHUB_SHA\"

    """
  let replacement = """
          - uses: softprops/action-gh-release@v2
            with:
              prerelease: true
              files: dist/demo.zip
              target_commitish: \${{ github.sha }}

    """
  assert old in source
  prepare(root, source.replace(old, with: replacement))
  let rows = binary_notes.check(root, "acme/demo", false)?
  assert rows.len() == 1 and ! rows[0].fixable
  assert binary_notes.plan(root)?.is_empty()
}

test captured_fleet_workflows [fs, process, error] { |ctx|
  let fixtures = ctx.file.parent().parent().parent() / "tests/repomod/fixtures/binary_release"
  for name in ["joshuarli_ish", "joshuarli_mactop", "joshuarli_gh", "laputa-systems_srv"] {
    let original = fixtures / name
    let root = ctx.temp_root / name
    let copied = run.capture --text cp -a $original $root
    assert copied.status.ok, copied.stderr
    if name == "joshuarli_gh" {
      (root / ".github/workflows/prerelease.yml").rename(to: root / ".github/workflows/release.yml")
    }

    let parts = name.split("_")
    let repository = parts[0] + "/" + parts[1]
    let rows = binary_notes.check(root, repository, false)?
    assert rows.len() == 1 and rows[0].fixable, name
    let changes = binary_notes.plan(root)?
    assert changes.len() == 1, name
    let fixed = changes.get(".github/workflows/release.yml")?
    assert binary_notes.notes_flag in fixed
    assert (fixed.find("- name: Write release notes") ?? 9999999) < (fixed.find("gh release create") ?? 0)
    write(root, ".github/workflows/release.yml", fixed)
    assert binary_notes.check(root, repository, false)?.is_empty(), name
    assert binary_notes.plan(root)?.is_empty(), name
  }
}

test generated_notes_script_executes_against_disposable_gh [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let bin = root / "bin"
  bin.mkdir()
  let fake = bin / "gh"
  let fake_source = r"""#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "release list --repo acme/demo "*) printf '%s\n' "$FAKE_PREVIOUS" ;;
  "api --paginate repos/acme/demo/compare/release-old...abc123?per_page=100 "*)
    printf -- '- 1111111111aa feat: one\n- 2222222222bb fix: two\n' ;;
  "api repos/acme/demo/compare/release-old...abc123 "*) printf '%s\n' "$FAKE_STATUS" ;;
  *) echo "unexpected gh $*" >&2; exit 2 ;;
esac
"""
  fake.write_atomic(fake_source)
  let mode = run.capture --text chmod 755 $fake
  assert mode.status.ok
  let changes = binary_notes.edits(source) ?? []
  assert changes.len() == 1
  let block = changes[0].block
  let lines = collect {
    for line in block[4..] {
      break when line == ""
      assert line.starts_with("          ")
      yield line[10..]
    }
  }
  let script = lines.join("\n")
  let runner = root / "runner"
  runner.mkdir()
  let notes = runner / "release-notes.md"
  let search = f"{bin}:/usr/bin:/bin"
  let ahead = run.capture --text PATH=$search RUNNER_TEMP=$runner GITHUB_REPOSITORY=acme/demo GITHUB_SHA=abc123 \
    GITHUB_SERVER_URL=https://github.com FAKE_PREVIOUS=release-old FAKE_STATUS=ahead bash -euo pipefail -c $script
  assert ahead.status.exit_code()? == 0, ahead.stderr
  assert notes.read_text()? == "## Changes since release-old\n\n- 1111111111aa feat: one\n- 2222222222bb fix: two\n\n**Full changelog**: https://github.com/acme/demo/compare/release-old...abc123\n"
  let initial = run.capture --text PATH=$search RUNNER_TEMP=$runner GITHUB_REPOSITORY=acme/demo GITHUB_SHA=abc123 \
    GITHUB_SERVER_URL=https://github.com FAKE_PREVIOUS="" FAKE_STATUS=ahead bash -euo pipefail -c $script
  assert initial.status.exit_code()? == 0 and notes.read_text()? == "Initial release at abc123.\n"
  let rejected = run.capture --text PATH=$search RUNNER_TEMP=$runner GITHUB_REPOSITORY=acme/demo GITHUB_SHA=abc123 \
    GITHUB_SERVER_URL=https://github.com FAKE_PREVIOUS=release-old FAKE_STATUS=diverged bash -euo pipefail -c $script
  assert rejected.status.exit_code()? == 1 and "abc123 is diverged relative to release-old" in rejected.stderr
}
