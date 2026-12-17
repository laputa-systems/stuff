##! Scratch actions-lock planning with disposable repositories and fake gh.

use action_lock
use action_plan
use actions_pins

type Context = {
  workflows: List[Str],
  pins: Map[Str, actions_pins.Pin],
  migrate: Bool,
  output: Str,
  write_workflow: Bool,
  fail_after: Bool,
}

const workflow = ".github/workflows/ci.yml"
const lock_path = ".github/workflows/actions.lock"
const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then
  if [ "${FAKE_MODE:-ok}" = authfail ]; then printf 'SECRET_TOKEN' >&2; exit 7; fi
  printf 'fixture-token\n'
  exit 0
fi
[ "$GH_TOKEN" = fixture-token ]
[ "$GH_ACTIONS_LOCK_REPO_ROOT" = "$PWD" ]
[ "$PWD" != "$FIXTURE_ROOT" ]
case "${FAKE_MODE:-ok}" in
  fail) printf 'SECRET_TOKEN' >&2; exit 17 ;;
  missing) exit 0 ;;
  undeclared) printf 'surprise\n' > surprise.txt ;;
  rewrite) printf 'tool rewrite\n' > .github/workflows/ci.yml ;;
  delete) rm .github/workflows/ci.yml ;;
  rename) mv .github/workflows/ci.yml .github/workflows/renamed.yml ;;
  symlink) rm .github/workflows/ci.yml; ln -s "$FAKE_LOCK" .github/workflows/ci.yml ;;
esac
printf '%s\n' "$*" > "$FAKE_LOG"
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""

proc write(root: Path, relative: Str, content: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text git -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok()
}

proc prepare(scratch: Path, context: Any) [fs, process, env, error] {
  let input = context.require(Context)?
  if input.write_workflow { (scratch / workflow).write_atomic(input.output) }
  let _ = action_plan.generate(scratch, input.workflows, input.pins, input.migrate)?
  fail "fixture preparation failed" when input.fail_after
  Ok()
}

proc output_lock(root: Path, commit: Str, include_other: Bool = false, key: Str = "actions/checkout@v4.4.0") {
  let other = if include_other { "  .github/workflows/other.yml: [" + key + "]\n" } else { "" }
  write(
    root,
    "fake.lock",
    "version: v0.0.3\ndependencies:\n  " + key + ":\n    commit: sha1-" + commit + "\nworkflows:\n  .github/workflows/ci.yml: [" + key + "]\n" + other,
  )
  Ok()
}

proc setup(root: Path) {
  write(root, "repo/.github/workflows/ci.yml", "name: before\n")
  let repo = root / "repo"
  git(repo, ["init", "-q"])
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  write(root, "bin/gh", fake_gh)
  let tool = root / "bin/gh"
  let chmod = run.capture --text chmod 755 $tool
  fail "cannot set fake gh executable" unless chmod.status.ok
  (root / "scratch").mkdir()
  output_lock(root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  Ok()
}

pure pins() -> Map[Str, actions_pins.Pin] {
  {
    "actions/checkout": actions_pins.Pin(
      channel: "v4",
      version: "v4.4.0",
      sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    ),
  }
}

proc run_fixture(root: Path, mode: Str, input: Context) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let repo = root / "repo"
  let overlay = {
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    FAKE_LOG: f"{root / "fake.log"}",
    FIXTURE_ROOT: f"{repo}",
    FAKE_MODE: mode,
    GH_TOKEN: "must-not-leak",
  }
  env (overlay) { action_plan.scratch_plan(repo, set.from([workflow, lock_path]), prepare, input)? }
}

pure default_context() -> Context {
  Context(
    workflows: [workflow],
    pins: pins(),
    migrate: false,
    output: "name: changed\n",
    write_workflow: true,
    fail_after: false,
  )
}

test scratch_plan_returns_only_validated_changes_and_cleans_up [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let result = run_fixture(root, "ok", default_context())?
  assert result.get(workflow)? == "name: changed\n"
  assert "actions/checkout@v4.4.0" in result.get(lock_path)?
  assert (root / "repo" / workflow).read_text()? == "name: before\n"
  assert ! (root / "repo" / lock_path).exists()?
  assert (root / "fake.log").read_text()? == "actions-lock --no-narrow --no-interactive --ignore-local-actions .github/workflows/ci.yml\n"
  assert (root / "scratch").glob("*")?.is_empty()
  let registered = run.capture --text git -C ${root / "repo"} worktree list --porcelain
  assert registered.status.ok and ! ("gha-" in registered.stdout)
}

test refuses_unapproved_pins_undeclared_files_and_private_failures [fs, process, env, error] {
  for mode in ["direct", "undeclared", "fail", "authfail", "missing", "callback"] {
    let temp = fs.tempdir()?
    let root = temp.host_path()?
    setup(root)
    if mode == "direct" { output_lock(root, "cccccccccccccccccccccccccccccccccccccccc") }
    var input = default_context()
    if mode == "callback" { input.fail_after = true }
    let fake_mode = if mode in ["direct", "callback"] { "ok" } else { mode }
    let result = run_fixture(root, fake_mode, input)
    assert result is Err(_), mode
    if let Err(problem) = result {
      let expected = if mode == "direct" {
        "expected approved SHA"
      } else if mode == "undeclared" {
        "undeclared file"
      } else if mode == "fail" {
        "exit status 17"
      } else if mode == "authfail" {
        "gh auth token failed"
      } else if mode == "missing" {
        "did not produce"
      } else {
        "fixture preparation failed"
      }
      assert expected in problem.message, problem.message
      assert ! ("SECRET_TOKEN" in problem.message) and ! ("fixture-token" in problem.message)
    }

    assert (root / "scratch").glob("*")?.is_empty(), mode
    assert (root / "repo" / workflow).read_text()? == "name: before\n"
    let listed = run.capture --text git -C ${root / "repo"} worktree list --porcelain
    assert listed.status.ok and ! ("gha-" in listed.stdout), mode
  }
}

test moved_pins_require_explicit_acceptance_and_preserve_other_coverage [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let repo = root / "repo"
  output_lock(root, "cccccccccccccccccccccccccccccccccccccccc", true)
  write(repo, lock_path, (root / "fake.lock").read_text()?)
  git(repo, ["add", lock_path])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "old lock"])
  output_lock(root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", true)
  let changed = run_fixture(root, "ok", default_context())?
  assert lock_path in changed
  assert "--accept-moved" in (root / "fake.log").read_text()?
  assert (root / "repo" / lock_path).read_text()? != changed.get(lock_path)?
  output_lock(root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", false)
  let refused = run_fixture(root, "ok", default_context())
  assert refused is Err(_)
  if let Err(problem) = refused { assert "changed lock coverage for .github/workflows/other.yml" in problem.message }
  assert (root / "scratch").glob("*")?.is_empty()
}

test unknown_existing_direct_pin_cannot_move [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let repo = root / "repo"
  let key = "unknown/action@v1.0.0"
  output_lock(root, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", false, key)
  write(repo, lock_path, (root / "fake.lock").read_text()?)
  git(repo, ["add", lock_path])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "old lock"])
  output_lock(root, "cccccccccccccccccccccccccccccccccccccccc", false, key)
  let refused = run_fixture(root, "ok", default_context())
  assert refused is Err(_)
  if let Err(problem) = refused { assert "changed without a catalog approval" in problem.message }
  assert (root / "scratch").glob("*")?.is_empty()
}

test tool_deletions_renames_and_symlinks_are_refused [fs, process, env, error] {
  for mode in ["delete", "rename", "symlink"] {
    let temp = fs.tempdir()?
    let root = temp.host_path()?
    setup(root)
    let result = run_fixture(root, mode, default_context())
    assert result is Err(_), mode
    if let Err(problem) = result {
      let expected = if mode == "symlink" { "non-regular file" } else { "removed or renamed" }
      assert expected in problem.message, problem.message
    }

    assert (root / "scratch").glob("*")?.is_empty(), mode
  }
}

test failed_cleanup_is_reported_and_preserves_worktree_for_recovery [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let wrapper = r"""#!/bin/sh
case " $* " in
  *" worktree remove "*) printf 'deliberate cleanup failure\n' >&2; exit 1 ;;
esac
exec /usr/bin/git "$@"
"""
  write(root, "bin/git", wrapper)
  let executable = root / "bin/git"
  let chmod = run.capture --text chmod 755 $executable
  assert chmod.status.ok
  var input = default_context()
  input.fail_after = true
  let refused = run_fixture(root, "ok", input)
  assert refused is Err(_)
  if let Err(problem) = refused {
    assert "fixture preparation failed" in problem.message
    assert "scratch cleanup failed: deliberate cleanup failure" in problem.message
  }

  let left = (root / "scratch").glob("*")?
  assert left.len() == 1 and (left[0] / ".git").is_file()?
  let repo = root / "repo"
  let recovery = run.capture --text /usr/bin/git -C $repo worktree remove --force left[0]
  assert recovery.status.ok, recovery.stderr
  assert (root / "scratch").glob("*")?.is_empty()
}

test migrate_mode_is_explicit [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  var input = default_context()
  input.migrate = true
  let result = run_fixture(root, "ok", input)?
  assert lock_path in result
  assert "--migrate-local-actions" in (root / "fake.log").read_text()?
}

test cancellation_cleans_the_scratch_worktree [fs, process, env, error] { |ctx|
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let repo = root / "repo"
  let scratch = root / "scratch"
  let modules = f"{ctx.file.parent()}:{ctx.file.parent().parent()}"
  let marker = root / "callback-entered"
  let nested = r"""
use action_plan
proc interrupted(scratch: Path, context: Any) [fs, process, env, error] -> Result[Unit, Error] {
  fp"{context.require(Str)?}".write_atomic("entered")
  let _ = run.capture --text sh -c r"kill -TERM $PPID; sleep 2"
  Ok()
}
cli main(root: Path, marker: Str) [fs, process, env, error] {
  let _ = action_plan.scratch_plan(root, set.from([]), interrupted, marker)?
}
"""
  let result = test.run_xsh(
    ctx,
    nested,
    script_args: [f"{repo}", f"{marker}"],
    env: {TMPDIR: f"{scratch}", XSH_MODULE_PATH: modules},
  )?
  assert ! result.success
  assert marker.exists()?, result.stderr
  assert scratch.glob("*")?.is_empty(), result.stderr
  let listed = run.capture --text /usr/bin/git -C $repo worktree list --porcelain
  assert listed.status.ok and ! ("gha-" in listed.stdout), listed.stdout
}

test changed_workflow_bytes_preserve_crlf [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  var input = default_context()
  input.output = "name: changed\r\non: push\r\n"
  let changes = run_fixture(root, "ok", input)?
  assert changes.get(workflow)? == input.output
}

proc erase_scratch(scratch: Path, context: Any) [fs, process, env, error] {
  let _ = context
  let result = run.capture --text rm -rf $scratch
  fail "fixture could not remove scratch" unless result.status.ok
  Ok()
}

test removed_scratch_is_unregistered [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  let repo = root / "repo"
  let scratch = root / "scratch"
  let result = env ({TMPDIR: f"{scratch}"}) { action_plan.scratch_plan(repo, set.from([]), erase_scratch, null) }?
  assert result is Err(_)
  assert scratch.glob("*")?.is_empty()
  let listed = run.capture --text git -C $repo worktree list --porcelain
  assert listed.status.ok and ! ("gha-" in listed.stdout), listed.stdout
}

test missing_gh_is_a_clear_failure [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let empty = root / "empty-bin"
  empty.mkdir()
  let result = env ({PATH: f"{empty}"}) { action_plan.generate(root, [], pins(), false) }?
  assert result is Err(_)
  if let Err(problem) = result {
    assert problem.message == "gh with actions-lock support is required to fix GitHub Actions workflows"
  }
}
