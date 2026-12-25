##! The release workflow's tag step against a fake `gh` that keeps its state in files.

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Release = {steps: List[Map[Str, Any]]}

type Jobs = {release: Release}

type Workflow = {jobs: Jobs}

type Attempt = {ok: Bool, stderr: Str}

const SHA = "1111111111111111111111111111111111111111"
const OTHER = "2222222222222222222222222222222222222222"

const FAKE_GH = r"""
  #!/bin/sh
  missing() { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
  test -f "$STATE/broken" && { echo 'gh: Server Error (HTTP 502)' >&2; exit 1; }
  case "$2" in
    repos/o/r) echo main ;;
    repos/o/r/git/ref/tags/*) cat "$STATE/tag" 2>/dev/null || missing ;;
    repos/o/r/releases/tags/*) test -f "$STATE/release-broken" && { echo 'gh: Server Error (HTTP 502)' >&2; exit 1; }
      cat "$STATE/release" 2>/dev/null || missing ;;
    repos/o/r/git/refs) test -e "$STATE/tag" && exit 1
      echo "${6#sha=}" > "$STATE/tag" ;;
    *) echo "unexpected gh $*" >&2; exit 3 ;;
  esac
  """

proc tag_step() -> Result[Str, Error] {
  let source = fp"{fs.cwd()?}/.github/workflows/release.yml".read_text()?
  let steps = yaml.decode(source)?.require(Workflow)?.jobs.release.steps
  let found = [step for step in steps if (step.get("name") ?? "") is "Create release tag at triggering SHA"]
  fail "release.yml has no single tag step" unless found.len() == 1
  found[0].get("run")?.require()
}

proc attempt(ctx: Ctx) -> Result[Attempt, Error] {
  let script = tag_step()?
  let out = run.capture --text --timeout=30s PATH=f"{ctx.temp_root}:{e"PATH"?}" STATE=${ctx.temp_root} \
    REPOSITORY=o/r RELEASE_TAG=f"release-{SHA}" GITHUB_SHA=$SHA EVENT_NAME=workflow_dispatch \
    REF=refs/heads/main DEFAULT_BRANCH=main bash -euo pipefail -c $script
  Ok(Attempt(out.status.ok, out.stderr))
}

test a_rerun_reuses_only_its_own_unreleased_tag { |ctx|
  (ctx.temp_root / "gh").write(FAKE_GH, mode: 0o755)
  let tag = ctx.temp_root / "tag"
  let first = attempt(ctx)?
  assert first.ok, first.stderr
  assert tag.read_text()?.trim() == SHA
  let rerun = attempt(ctx)?
  assert rerun.ok, rerun.stderr

  (ctx.temp_root / "release-broken").write("")
  let unknown = attempt(ctx)?
  assert ! unknown.ok and "Could not verify that release" in unknown.stderr, unknown.stderr
  (ctx.temp_root / "release-broken").remove()

  (ctx.temp_root / "release").write("https://example.invalid/release\n")
  let released = attempt(ctx)?
  assert ! released.ok and "already released" in released.stderr, released.stderr
  (ctx.temp_root / "release").remove()

  tag.write(OTHER + "\n")
  let moved = attempt(ctx)?
  assert ! moved.ok and f"points at {OTHER}" in moved.stderr, moved.stderr
  assert tag.read_text()?.trim() == OTHER

  (ctx.temp_root / "broken").write("")
  assert ! attempt(ctx)?.ok
}
