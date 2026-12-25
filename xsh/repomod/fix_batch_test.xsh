##! Fix batch results and offline metadata handling.
use fix_batch as batch
use fix_publication as publication
use fix_repository as fixrepo
use fleet.github
use fleet.intent
use rule

pure conn() -> github.Client { github.Client(base: "http://127.0.0.1:1", token: "") }

pure data() -> intent.Object {
  {workspace: {root: "/nonexistent", personal_owner: "acme"}, repos: {acme: {demo: ["tool"]}}}
}

pure repo() -> rule.Repo {
  rule.Repo(name: "acme/demo", tags: ["tool"], private: false, ignored: ["generated-artifacts"])
}

pure fixture_remotes() -> intent.Object {
  {"acme/demo": {default_branch: "main", sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", error: null, archived: false}}
}

test render_mixed_outcome_and_recovery {
  let outcome = {
    ...fixrepo.empty("acme/demo"),
    branch: "repomod/fix/one",
    commits: [fixrepo.Commit(rule: "rule-a", head: "1234567890abcdef")],
    failures: [fixrepo.Failure(rule: "rule-b", message: "bad")],
    retired_branches: [fixrepo.Retired(branch: "old", reason: "merged")],
    recovery_ref: "refs/recovery/a",
    recovery_worktree: "/tmp/recovery space",
    cleanup_error: "cleanup failed",
  }
  let rendered = batch.render_outcome(outcome, "/tmp/space dir", false)
  assert rendered.stdout == "acme/demo\n    deleted stale fix branch old: merged\n    branch repomod/fix/one\n    committed rule-a 1234567890ab\n"
  assert "    failed rule-b: bad\n" in rendered.stderr
  assert "git -C '/tmp/space dir' merge --ff-only refs/recovery/a" in rendered.stderr
  assert "preserved recovery worktree '/tmp/recovery space'" in rendered.stderr
  assert rendered.failed
}

test skip_and_publication_rendering {
  let skipped = {...fixrepo.empty("acme/demo"), skipped: "dirty"}
  let ordinary = batch.render_outcome(skipped, null, false)
  assert ordinary.stdout == "" and ordinary.stderr == "acme/demo\n    skipped: dirty\n" and ! ordinary.failed
  assert batch.render_outcome(skipped, null, true).failed
  assert batch.render_outcome(skipped, null, true, color: true).stderr.starts_with("\u{1b}[36macme/demo\u{1b}[0m\n")
  let pushed = batch.render_publication(
    publication.ResultRow(repository: "acme/demo", state: "pushed", message: "url; auto-merge enabled"),
  )
  assert pushed.stdout == "acme/demo: pushed; PR url; auto-merge enabled\n" and ! pushed.failed
  let held = batch.render_publication(publication.ResultRow(repository: "acme/demo", state: "held", message: "wait"))
  assert held.stderr == "acme/demo: wait\n" and held.failed
  let failed = batch.render_publication(
    publication.ResultRow(repository: "acme/demo", state: "pr-failed", message: "bad"),
  )
  assert failed.stderr == "acme/demo: pushed; PR failed: bad\n" and failed.failed
  let stale = batch.render_publication(publication.ResultRow(repository: "acme/demo", state: "stale", message: null))
  assert stale.stdout == "acme/demo: stale\n" and ! stale.failed
}

test empty_rules_skipped_and_bad_metadata [fs, net, process, env, time, error, io] {
  assert batch.run_batch(data(), [repo()], ["generated-artifacts"], fixture_remotes(), 2, false, 8, conn(), false)? == 0
  assert batch.run_batch(data(), [repo()], ["generated-artifacts"], fixture_remotes(), 2, false, 8, conn(), true)? == 1
  assert batch.run_batch(data(), [repo()], ["generated-artifacts"], {}, 2, false, 8, conn(), false)? == 1
  assert batch.run_batch(data(), [], [], {}, 0, false, 8, conn(), false) is Err(_)
  assert batch.run_batch(data(), [], [], {}, 1, false, 9, conn(), false) is Err(_)
}

proc git(root: Path, arguments: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text --timeout=30s GIT_TERMINAL_PROMPT=0 git -c user.name=test -c \
    "user.email=test@example.invalid" -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok(result.stdout.trim())
}

test processes_disposable_checkouts_in_parallel [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let base = ctx.temp_root
    var remotes: intent.Object = {}
    var repos: List[rule.Repo] = []
    for name in ["one", "two"] {
      let work = base / name
      let bare = base / (name + ".git")
      work.mkdir()
      let _ = git(base, ["init", "--bare", "--initial-branch=main", f"{bare}"])?
      let _ = git(work, ["init", "--initial-branch=main"])?
      (work / "README.md").write("# fixture\n")
      let _ = git(work, ["add", "."])?
      let _ = git(work, ["commit", "-m", "fixture"])?
      let sha = git(work, ["rev-parse", "HEAD"])?
      let url = f"https://github.com/acme/{name}.git"
      let _ = git(work, ["remote", "add", "origin", url])?
      let _ = git(work, ["config", f"url.file://{bare}.insteadOf", url])?
      let _ = git(work, ["remote", "set-url", "--push", "origin", f"{bare}"])?
      let _ = git(work, ["push", "-u", "origin", "main"])?
      let id = f"acme/{name}"
      repos += [rule.Repo(name: id, tags: ["tool"], private: false, ignored: [])]
      remotes = remotes.set(id, {default_branch: "main", sha: sha, archived: false, error: null})
    }

    let config: intent.Object = {
      workspace: {root: f"{base}", personal_owner: "acme"},
      repos: {acme: {one: ["tool"], two: ["tool"]}},
    }
    assert batch.run_batch(config, repos, ["generated-artifacts"], remotes, 2, false, 8, conn(), true)? == 0
    for item in repos {
      let directory = base / item.name.split("/")[1]
      assert git(directory, ["status", "--porcelain"])? == ""
      assert git(directory, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
    }
  }?
}

test an_unreadable_policy_fails_the_batch [fs, net, process, env, time, error, io] { |ctx|
  let base = ctx.temp_root
  let work = base / "one"
  work.mkdir()
  (work / "README.md").write("# fixture\n")
  let _ = git(work, ["init", "--initial-branch=main"])?
  let _ = git(work, ["add", "."])?
  let _ = git(work, ["commit", "-m", "fixture"])?
  let _ = git(work, ["remote", "add", "origin", "https://github.com/acme/one.git"])?
  let sha = git(work, ["rev-parse", "HEAD"])?
  let policy = base / "fleet/policy"
  policy.mkdir()
  (policy / "generated-artifacts.toml").write("version = \n")
  let config: intent.Object = {
    workspace: {root: f"{base}", personal_owner: "acme"},
    repos: {acme: {one: ["tool"]}},
  }
  let remotes: intent.Object = {"acme/one": {default_branch: "main", sha: sha, archived: false, error: null}}
  let repos = [rule.Repo(name: "acme/one", tags: ["tool"], private: false, ignored: [])]
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert batch.run_batch(config, repos, ["generated-artifacts"], remotes, 1, false, 8, conn(), false)? == 1
  }
  assert git(work, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
}

proc fake_port(file: Path) -> Result[Str, Error] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

proc fixable_checkout(base: Path) -> Result[Str, Error] {
  let directory = base / "tool"
  let bare = base / "remote.git"
  directory.mkdir()
  let _ = git(base, ["init", "--bare", "--initial-branch=main", f"{bare}"])?
  let _ = git(directory, ["init", "--initial-branch=main"])?
  (directory / "pyproject.toml").write("[project]\nname='demo'\nversion='1'\n")
  (directory / "demo.py").write("value = 1\n")
  let _ = git(directory, ["add", "."])?
  let _ = git(directory, ["commit", "-m", "fixture"])?
  let sha = git(directory, ["rev-parse", "HEAD"])?
  let url = "https://github.com/acme/tool.git"
  let _ = git(directory, ["remote", "add", "origin", url])?
  let _ = git(directory, ["config", f"url.file://{bare}.insteadOf", url])?
  let _ = git(directory, ["remote", "set-url", "--push", "origin", f"{bare}"])?
  let _ = git(directory, ["push", "-u", "origin", "main"])?
  Ok(sha)
}

test a_batch_skips_the_fixers_a_repository_ignores [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let base = ctx.temp_root
    let sha = fixable_checkout(base)?
    let config: intent.Object = {workspace: {root: f"{base}", personal_owner: "acme"}, repos: {acme: {tool: ["tool"]}}}
    let remotes: intent.Object = {"acme/tool": {default_branch: "main", sha: sha, archived: false, error: null}}
    let ignoring = rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: ["generated-artifacts"])
    assert batch.run_batch(config, [ignoring], ["generated-artifacts"], remotes, 1, false, 8, conn(), false)? == 0
    assert git(base / "tool", ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
  }?
}

test held_or_failed_fixes_are_not_pushed [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let base = ctx.temp_root
    let directory = base / "tool"
    let bare = base / "remote.git"
    let sha = fixable_checkout(base)?
    let file = base / "port"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $file ${base / "server.log"} ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let port = fake_port(file)?
    let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "fake")
    let config: intent.Object = {
      workspace: {root: f"{base}", personal_owner: "acme"},
      repos: {acme: {tool: ["tool"], broken: ["tool"]}},
    }
    let remotes: intent.Object = {"acme/tool": {default_branch: "main", sha: sha, archived: false, error: null}}
    let selected = [rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: [])]
    assert batch.run_batch(config, selected, ["generated-artifacts"], remotes, 2, false, 8, connection, true)? == 1
    assert git(bare, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
    assert git(directory, ["rev-parse", "HEAD"])? == sha
    assert git(directory, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? != ""
    let complete: intent.Object = {
      workspace: {root: f"{base}", personal_owner: "acme"},
      repos: {acme: {tool: ["tool"]}},
    }
    let policy = base / "fleet/policy"
    policy.mkdir()
    (policy / "generated-artifacts.toml").write("version = \n")
    let before = git(directory, ["for-each-ref", "--format=%(objectname)", "refs/heads/repomod/fix/"])?
    env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
      assert batch.run_batch(complete, selected, ["generated-artifacts"], remotes, 2, false, 8, connection, true)? == 1
    }
    assert git(bare, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
    assert git(directory, ["for-each-ref", "--format=%(objectname)", "refs/heads/repomod/fix/"])? == before
    assert batch.run_batch(complete, selected, ["generated-artifacts"], remotes, 2, false, 8, connection, true)? == 1
    assert git(bare, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? != ""
    assert git(directory, ["rev-parse", "HEAD"])? == sha
  }?
}
