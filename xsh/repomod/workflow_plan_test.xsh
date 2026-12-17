##! Scratch actions-lock planning with disposable repositories and fake gh.

use workflow_plan

const workflow = ".github/workflows/ci.yml"
const source = "jobs:\n  build:\n    steps:\n      - uses: actions/checkout@v4.4.0\n"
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

proc fixture(root: Path, mode: Str, changes: Map[Str, Str]) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let repo = root / "repo"
  let overlay = {
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    FAKE_LOG: f"{root / "fake.log"}",
    FIXTURE_ROOT: f"{repo}",
    FAKE_MODE: mode,
    REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}",
  }
  env (overlay) { workflow_plan.lock(repo, changes)? }
}

proc policy(root: Path) {
  write(
    root,
    "fleet/policy/actions.toml",
    "[actions.\"actions/checkout\"]\nchannel = \"v4\"\nversion = \"v4.4.0\"\nsha = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n",
  )
  Ok()
}

test skips_non_workflows_without_dependencies [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let changes: Map[Str, Str] = {"README.md": "hello", ".github/workflows/nested/no.yml": "no"}
  assert workflow_plan.lock(root, changes)? == changes
}

test locks_and_preserves_planned_changes_without_live_mutation [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  policy(root)
  let result = fixture(root, "ok", {".github/workflows/ci.yml": source, "README.md": "planned"})?
  assert result.get(workflow)? == source
  assert result.get("README.md")? == "planned"
  assert "actions/checkout@v4.4.0" in result.get(lock_path)?
  assert (root / "repo" / workflow).read_text()? == "name: before\n"
  assert ! (root / "repo" / lock_path).exists()?
  assert (root / "fake.log").read_text()? == "actions-lock --no-narrow --no-interactive --ignore-local-actions .github/workflows/ci.yml\n"
  assert (root / "scratch").glob("*")?.is_empty()
}

test refuses_rewrites_unapproved_and_missing_coverage [fs, process, env, error] {
  for mode in ["rewrite", "undeclared", "fail", "authfail", "missing", "direct", "coverage", "malformed"] {
    let temp = fs.tempdir()?
    let root = temp.host_path()?
    setup(root)
    policy(root)
    if mode == "direct" { output_lock(root, "cccccccccccccccccccccccccccccccccccccccc") }
    if mode == "coverage" { write(root, "fake.lock", "version: v0.0.3\ndependencies: {}\nworkflows: {}\n") }
    if mode == "malformed" { write(root, "fake.lock", "not a lock\n") }
    let actual = if mode in ["direct", "coverage", "malformed"] { "ok" } else { mode }
    let result = fixture(root, actual, {".github/workflows/ci.yml": source})
    assert result is Err(_), mode
    if let Err(problem) = result {
      let expected = if mode == "rewrite" {
        "unexpectedly rewrote"
      } else if mode == "undeclared" {
        "undeclared file"
      } else if mode == "fail" {
        "exit status 17"
      } else if mode == "authfail" {
        "gh auth token failed"
      } else if mode == "missing" {
        "did not produce"
      } else if mode == "direct" {
        "expected approved SHA"
      } else if mode == "coverage" {
        "has no lock pin"
      } else {
        "cannot read"
      }
      assert expected in problem.message, problem.message
      assert ! ("SECRET_TOKEN" in problem.message)
    }

    assert (root / "scratch").glob("*")?.is_empty(), mode
    assert (root / "repo" / workflow).read_text()? == "name: before\n"
  }
}

test preserves_crlf_and_accepts_unknown_or_other_version [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  policy(root)
  let text = "jobs:\r\n  build:\r\n    steps:\r\n      - uses: unknown/action@v1\r\n      - uses: actions/checkout@v3\r\n"
  let result = fixture(root, "ok", {".github/workflows/ci.yml": text})?
  assert result.get(workflow)? == text
}

test sorts_workflows_and_rejects_existing_invalid_lock_before_tool [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  setup(root)
  policy(root)
  let repo = root / "repo"
  write(repo, lock_path, "broken lock\n")
  git(repo, ["add", lock_path])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "invalid lock"])
  let changes: Map[Str, Str] = {".github/workflows/z.yaml": "name: z\n", ".github/workflows/ci.yml": source}
  let refused = fixture(root, "ok", changes)
  assert refused is Err(_)
  assert ! (root / "fake.log").exists()?
  write(repo, lock_path, "version: v0.0.3\ndependencies: {}\nworkflows: {}\n")
  git(repo, ["add", lock_path])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "valid lock"])
  let result = fixture(root, "ok", changes)?
  assert result.get(".github/workflows/z.yaml")? == "name: z\n"
  assert (root / "fake.log").read_text()? == "actions-lock --no-narrow --no-interactive --ignore-local-actions .github/workflows/ci.yml .github/workflows/z.yaml\n"
  assert (root / "scratch").glob("*")?.is_empty()
}
