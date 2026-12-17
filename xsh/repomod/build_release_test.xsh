##! Build release workflow parity.

use build_release

const fixture = r"""name: release
on:
  workflow_dispatch:
jobs:
  preflight:
    runs-on: ubuntu-26.04
    steps:
      - name: Require the default branch
        env:
          REF: ${{ github.ref }}
        run: |
          default_branch=$(gh api "repos/$REPOSITORY" --jq '.default_branch')
          if [[ "$REF" != "refs/heads/$default_branch" ]]; then exit 1; fi
  release:
    needs: preflight
    env:
      RELEASE_TAG: release-${{ github.sha }}
    steps:
      - run: |
          tar -cJf demo-1.0-x86_64-unknown-linux-musl.tar.xz out
          printf '{}' > demo-1.0-x86_64-unknown-linux-musl.manifest.json
          sha256sum demo-1.0-* > SHA256SUMS
          sha256sum -c SHA256SUMS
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
      - run: |
          gh release create "$RELEASE_TAG" --target "$GITHUB_SHA" --prerelease --verify-tag \
            --notes-file "$RUNNER_TEMP/release-notes.md" demo-1.0-* SHA256SUMS
"""

proc write(root: Path, source: Str) {
  let file = root / ".github/workflows/release.yml"
  file.parent().mkdir()
  file.write_atomic(source)
  Ok()
}

test missing_private_and_symlink [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  assert build_release.check(root, "acme/demo", ["build"], true)?.is_empty()
  let absent = build_release.check(root, "acme/demo", ["build"], false)?
  assert absent.len() == 1 and absent[0].kind == "violation" and absent[0].file == ".github/workflows/release.yml"
  let workflows = root / ".github/workflows"
  workflows.mkdir()
  let original = root / "real.yml"
  original.write_atomic(fixture)
  let linked = workflows / "release.yml"
  let made = run.capture --text ln -s $original $linked
  assert made.status.ok
  let rows = build_release.check(root, "acme/demo", ["build"], false)?
  assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].file == ".github/workflows/release.yml"
}

test compliant_and_workflow_variations [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, fixture)
  assert build_release.check(root, "acme/demo", ["build"], false)?.is_empty()
  let changes = [
    {
      old: "  workflow_dispatch:\n",
      replacement: "  workflow_dispatch:\n  push:\n",
      expected: "only on workflow_dispatch",
    },
    {
      old: "on:\n  workflow_dispatch:\n",
      replacement: "on:\n  push:\n",
      expected: "only on workflow_dispatch",
    },
    {
      old: "  preflight:\n",
      replacement: "  guard:\n",
      expected: "needs a preflight job",
    },
    {
      old: "refs/heads/$default_branch",
      replacement: "main",
      expected: "preflight job must compare github.ref",
    },
    {
      old: r"REF: ${{ github.ref }}",
      replacement: "REF: x",
      expected: "preflight job must compare github.ref",
    },
    {
      old: r"release-${{ github.sha }}",
      replacement: r"release-${{ github.run_id }}",
      expected: r"release-${{ github.sha }} tag",
    },
    {
      old: "Write release notes",
      replacement: "Notes",
      expected: "shared 'Write release notes' step",
    },
    {
      old: r""" --notes-file "$RUNNER_TEMP/release-notes.md" demo""",
      replacement: " demo",
      expected: "must pass --notes-file",
    },
    {
      old: " --prerelease",
      replacement: "",
      expected: "must pass --prerelease",
    },
    {
      old: " --verify-tag",
      replacement: "",
      expected: "must pass --verify-tag",
    },
    {
      old: r""" --target "$GITHUB_SHA""" + "\"",
      replacement: "",
      expected: "must pass --target",
    },
    {
      old: r""" --target "$GITHUB_SHA""" + "\"",
      replacement: " --target main",
      expected: "must pass --target",
    },
    {
      old: "SHA256SUMS",
      replacement: "CHECKSUMS",
      expected: "SHA256SUMS file",
    },
    {
      old: "sha256sum -c SHA256SUMS",
      replacement: "true",
      expected: "sha256sum -c",
    },
    {
      old: ".tar.xz",
      replacement: ".zip",
      expected: ".tar.xz archives",
    },
    {
      old: ".manifest.json",
      replacement: ".json",
      expected: ".manifest.json manifests",
    },
  ]
  for change in changes {
    assert change.old in fixture, change.old
    write(root, fixture.replace(change.old, with: change.replacement))
    let rows = build_release.check(root, "acme/demo", ["build"], false)?
    assert ! [row for row in rows if change.expected in row.message].is_empty(), change.expected
    assert rows.len() <= 2, change.expected
  }

  let alternate = fixture.replace("sha256sum -c SHA256SUMS", with: "sha256sum --check SHA256SUMS")
    .replace(r"""--target "$GITHUB_SHA""" + "\"", with: r"--target ${{ github.sha }}")
  write(root, alternate)
  assert build_release.check(root, "acme/demo", ["build"], false)?.is_empty()
  write(root, fixture.replace("          sha256sum -c SHA256SUMS\n", with: "          # sha256sum -c SHA256SUMS\n"))
  let commented = build_release.check(root, "acme/demo", ["build"], false)?
  assert ! [row for row in commented if "sha256sum -c" in row.message].is_empty()
}

test flow_triggers_and_exact_notes [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  for trigger in ["on: workflow_dispatch\n", "on: [workflow_dispatch]\n", "'on': ['workflow_dispatch']\n"] {
    write(root, fixture.replace("on:\n  workflow_dispatch:\n", with: trigger))
    assert build_release.check(root, "acme/demo", ["build"], false)?.is_empty(), trigger
  }

  let altered = fixture.replace("printf 'Initial release at %s.\\n'", with: "printf 'Changed release at %s.\\n'")
  assert altered != fixture
  write(root, altered)
  let rows = build_release.check(root, "acme/demo", ["build"], false)?
  assert rows.len() == 1 and "shared 'Write release notes' step" in rows[0].message
  let missing = fixture.replace("gh release create", with: "echo release")
  write(root, missing)
  let absent = build_release.check(root, "acme/demo", ["build"], false)?
  assert ! [row for row in absent if "must publish with gh release create" in row.message].is_empty()
  assert ! [row for row in absent if "shared 'Write release notes' step" in row.message].is_empty()
}

test another_publish_job_requires_its_own_notes [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let additional = r"""
  second:
    steps:
      - run: gh release create "$TAG" --prerelease --verify-tag --target "$GITHUB_SHA" --notes-file "$RUNNER_TEMP/release-notes.md"
"""
  write(root, fixture + additional)
  let rows = build_release.check(root, "acme/demo", ["build"], false)?
  assert rows.len() == 1 and "shared 'Write release notes' step" in rows[0].message
}

test symlinked_workflow_parent_is_operational [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let outside = root / "outside"
  outside.mkdir()
  let linked = root / ".github"
  let result = run.capture --text ln -s $outside $linked
  assert result.status.ok
  let rows = build_release.check(root, "acme/demo", ["build"], false)?
  assert rows.len() == 2 and rows[0].kind == "operational" and rows[0].file == ".github"
  assert rows[1].file == ".github/workflows/release.yml" and rows[1].kind == "violation"
}
