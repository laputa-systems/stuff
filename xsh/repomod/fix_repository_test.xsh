##! Isolated repository fix workflow tests.
use fix_publication
use fix_repository
use fleet.github
use fleet.intent
use rule

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {data: intent.Object, repo: rule.Repo, directory: Path, base: Str, remote: Path}

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s GIT_TERMINAL_PROMPT=0 git -c user.name=test -c \
    "user.email=test@example.invalid" -C $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc fixture(ctx: Ctx) -> Result[Fixture] {
  let directory = ctx.temp_root / "tool"
  let remote = ctx.temp_root / "remote.git"
  directory.mkdir()
  let _ = git(ctx.temp_root, ["init", "--bare", "--initial-branch=main", f"{remote}"])?
  let _ = git(directory, ["init", "--initial-branch=main"])?
  (directory / "README.md").write("# Tool\n")
  let _ = git(directory, ["add", "."])?
  let _ = git(directory, ["commit", "-m", "base"])?
  let base = git(directory, ["rev-parse", "HEAD"])?
  let _ = git(directory, ["remote", "add", "origin", "https://github.com/acme/tool.git"])?
  let _ = git(directory, ["config", f"url.file://{remote}.insteadOf", "https://github.com/acme/tool.git"])?
  let _ = git(directory, ["remote", "set-url", "--push", "origin", f"{remote}"])?
  let _ = git(directory, ["push", "-u", "origin", "main"])?
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  let repo = rule.Repo(name: "acme/tool", tags: [], private: false, ignored: [])
  Ok({data, repo, directory, base, remote})
}

pure client() -> github.Client { github.Client(base: "http://127.0.0.1:1", token: "") }

proc execute(f: Fixture, selected: List[Str]) -> Result[fix_repository.Outcome] {
  fix_repository.fix_repository(f.data, f.repo, selected, "main", f.base, client())
}

test skips_unavailable_or_dirty_checkouts [fs, net, process, env, time, error, io] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let empty = execute(f, [])?
    assert empty.skipped == "all selected fixer rules are ignored"
    (f.directory / "README.md").write("dirty\n")
    let dirty = execute(f, ["generated-artifacts"])?
    assert dirty.skipped == "checkout is dirty"
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test blocks_recovery_refs_and_prior_worktrees [fs, net, process, env, time, error, io] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let reference = "refs/repomod/recovery/acme/tool/saved"
    let _ = git(f.directory, ["update-ref", reference, f.base])?
    let outcome = execute(f, ["generated-artifacts"])?
    assert outcome.recovery_ref == reference
    assert outcome.failures.len() == 1 and outcome.failures[0].rule == "recovery"
    assert git(f.directory, ["rev-parse", reference])? == f.base
  }
}

test no_change_removes_generated_branch_and_worktree [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let f = fixture(ctx)?
    let outcome = execute(f, ["generated-artifacts"])?
    assert outcome.commits.is_empty()
    assert outcome.branch == null
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
    assert git(f.directory, ["for-each-ref", "--format=%(refname)", "refs/heads/repomod/fix/"])? == ""
    assert git(f.directory, ["worktree", "list", "--porcelain"])?.split("worktree ").len() == 2
  }
}

test creates_fix_commit_and_rebuilds_without_touching_canonical [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let first = execute(f, ["generated-artifacts"])?
    for failure in first.failures { print (failure.rule + ": " + failure.message) }
    assert first.commits.len() == 1
    assert first.branch != null and first.branch_head == first.commits[0].head
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
    assert ! (f.directory / ".gitignore").exists()?
    let repeated = execute(f, ["generated-artifacts"])?
    assert repeated.branch == first.branch
    assert repeated.commits.is_empty()
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
    assert git(f.directory, ["rev-parse", f"refs/heads/{first.branch}"])? == first.branch_head
  }
}

test cleanup_failure_retains_worktree_and_branch [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let f = fixture(ctx)?
    let bin = ctx.temp_root / "bin"
    bin.mkdir()
    let wrapper = bin / "git"
    wrapper.write(
      "#!/bin/sh\ncase \"$*\" in *'worktree remove'*) echo 'simulated cleanup failure' >&2; exit 1 ;; esac\nexec /usr/bin/git \"$@\"\n",
      mode: 0o755,
    )
    let result = env ({PATH: f"{bin}:/usr/bin:/bin"}) { execute(f, ["generated-artifacts"])? }?
    assert result.recovery_worktree != null and result.branch != null
    assert "simulated cleanup failure" in (result.cleanup_error ?? "")
    assert fp"{result.recovery_worktree}".is_dir()?
    assert git(f.directory, ["rev-parse", f"refs/heads/{result.branch}"])? == f.base
    let next = execute(f, ["generated-artifacts"])?
    assert next.failures.len() == 1 and next.failures[0].rule == "recovery"
  }
}

test several_pending_branches_stop_before_mutating [fs, net, process, env, time, error, io] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let tip = git(f.directory, ["commit-tree", f"{f.base}^{{tree}}", "-p", f.base, "-m", "existing"])?
    let a = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let b = "repomod/fix/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    let _ = git(f.directory, ["branch", a, tip])?
    let _ = git(f.directory, ["branch", b, tip])?
    let result = execute(f, ["generated-artifacts"])?
    assert result.branch == a
    assert result.failures.len() == 1 and "all descend" in result.failures[0].message
    assert git(f.directory, ["rev-parse", f"refs/heads/{a}"])? == tip
    assert git(f.directory, ["rev-parse", f"refs/heads/{b}"])? == tip
  }
}

proc fake_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

proc diverge(f: Fixture, message: Str) -> Result[Str] {
  let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let _ = git(f.directory, ["checkout", "-b", branch])?
  (f.directory / "fix.txt").write("stale fix\n")
  let _ = git(f.directory, ["add", "fix.txt"])?
  let tip = git(f.directory, ["commit", "-m", message])?
  let _ = git(f.directory, ["checkout", "main"])?
  (f.directory / "main.txt").write("upstream\n")
  let _ = git(f.directory, ["add", "main.txt"])?
  let _ = git(f.directory, ["commit", "-m", "advance main"])?
  Ok(tip)
}

test foreign_diverged_branch_is_preserved [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    let _ = diverge(f, "manual work")?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let before = git(f.directory, ["rev-parse", f"refs/heads/{branch}"])?
    let port_file = ctx.temp_root / "port"
    let log = ctx.temp_root / "server.log"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let port = fake_port(port_file)?
    let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "fake")
    let result = fix_repository.fix_repository(f.data, f.repo, ["generated-artifacts"], "main", f.base, connection)?
    assert result.failures.len() == 1 and "not a repomod fixer's" in result.failures[0].message
    assert git(f.directory, ["rev-parse", f"refs/heads/{branch}"])? == before
  }
}

test unpublished_known_diverged_branch_is_retired [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    let _ = diverge(f, "chore(repomod): ignore generated artifact directories")?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let port_file = ctx.temp_root / "port"
    let log = ctx.temp_root / "server.log"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let port = fake_port(port_file)?
    let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "fake")
    let result = fix_repository.fix_repository(f.data, f.repo, ["generated-artifacts"], "main", f.base, connection)?
    assert result.retired_branches.len() == 1 and result.retired_branches[0].branch == branch
    assert git(f.directory, ["for-each-ref", "--format=%(refname)", f"refs/heads/{branch}"])? == ""
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test simultaneous_runs_share_repository_lock [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let script = ctx.file.parent() / "fix_repository_fixture.xsh"
    let first = ctx.temp_root / "first.json"
    let second = ctx.temp_root / "second.json"
    let command = "\"$1\" \"$2\" \"$3\" \"$4\" \"$5\" & a=$!; \"$1\" \"$2\" \"$3\" \"$4\" \"$6\" & b=$!; wait $a && wait $b"
    let execution = run.capture --text --timeout=60s /bin/sh -c $command worker ${ctx.xsh_bin} $script \
      ${ctx.temp_root} ${f.base} $first $second
    assert execution.status.ok, execution.stderr
    let one = json.decode(first.read_text()?)?.require(intent.Object)?
    let two = json.decode(second.read_text()?)?.require(intent.Object)?
    assert (intent.field(one, "commits") == 1 and intent.field(two, "commits") == 0) or (intent.field(one, "commits") == 0 and intent.field(
      two,
      "commits",
    ) == 1)
    assert intent.field(one, "failures") == 0 and intent.field(two, "failures") == 0
    assert intent.field(one, "branch") == intent.field(two, "branch")
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test canonical_change_during_fixer_preserves_branch [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let hook = f.directory / ".git/hooks/pre-commit"
    hook.write(f"#!/bin/sh\nprintf 'user work\\n' >> '{f.directory}/README.md'\n", mode: 0o755)
    let result = execute(f, ["generated-artifacts"])?
    assert result.commits.len() == 1 and result.branch_head != null
    assert [failure for failure in result.failures if failure.rule == "publish"].len() == 1
    assert "user work" in (f.directory / "README.md").read_text()?
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
    assert git(f.directory, ["rev-parse", f"refs/heads/{result.branch ?? ""}"])? == result.branch_head
  }
}

test symlinked_worktree_root_is_rejected [fs, net, process, env, time, error, io] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let outside = ctx.temp_root / "outside"
    outside.mkdir()
    let parent = ctx.temp_root / ".repomod/worktrees"
    parent.mkdir()
    (parent / "acme").symlink(to: outside)
    let result = execute(f, ["generated-artifacts"])?
    assert result.failures.len() == 1 and "repomod worktree path contains a symlink" in result.failures[0].message
    assert (fs.children(outside)? |> collect()).is_empty()
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test open_diverged_pull_request_blocks_retirement [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    let _ = diverge(f, "chore(repomod): ignore generated artifact directories")?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let before = git(f.directory, ["rev-parse", f"refs/heads/{branch}"])?
    let fake = ctx.temp_root / "fake.xsh"
    let original = (ctx.file.parent() / "merge_fake.xsh").read_text()?
    let response = r"""var value: Any = [{number: 1, node_id: "N", html_url: "https://example.invalid/1", state: "open", merged_at: null, auto_merge: null, head: {ref: branch, sha: sha, repo: {full_name: "acme/tool"}}}]"""
    fake.write(original.replace("var value: Any = []", with: response))
    let port_file = ctx.temp_root / "port"
    let log = ctx.temp_root / "server.log"
    let server = spawn run ${ctx.xsh_bin} $fake $port_file $log ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let port = fake_port(port_file)?
    let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "fake")
    let result = fix_repository.fix_repository(f.data, f.repo, ["generated-artifacts"], "main", f.base, connection)?
    assert result.failures.len() == 1 and "its pull request https://example.invalid/1 is open" in result.failures[0].message
    assert git(f.directory, ["rev-parse", f"refs/heads/{branch}"])? == before
  }
}

test pending_branch_with_manual_commit_is_continued [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let _ = git(f.directory, ["checkout", "-b", branch])?
    (f.directory / "manual.txt").write("user work\n")
    let _ = git(f.directory, ["add", "manual.txt"])?
    let _ = git(f.directory, ["commit", "-m", "manual work"])?
    let manual = git(f.directory, ["rev-parse", "HEAD"])?
    let _ = git(f.directory, ["checkout", "main"])?
    let result = execute(f, ["generated-artifacts"])?
    assert result.branch == branch and result.commits.len() == 1 and result.replaced_head == null
    assert git(f.directory, ["rev-parse", f"refs/heads/{branch}^"])? == manual
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
    assert ! (f.directory / "manual.txt").exists()?
  }
}

test detached_and_remote_mismatch_are_skipped [fs, net, process, env, time, error, io] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let wrong = fix_repository.fix_repository(
      f.data,
      f.repo,
      ["generated-artifacts"],
      "main",
      "0000000000000000000000000000000000000000",
      client(),
    )?
    assert wrong.skipped == "local default branch differs from GitHub default branch; sync before fixing"
    let _ = git(f.directory, ["checkout", "--detach"])?
    let detached = execute(f, ["generated-artifacts"])?
    assert detached.skipped == "checkout HEAD is detached"
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test rebuild_withdraws_ignored_prior_fix [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let first = execute(f, ["generated-artifacts"])?
    assert first.commits.len() == 1
    f.repo.ignored = ["generated-artifacts"]
    let rerun = execute(f, ["repo-template"])?
    assert rerun.branch == first.branch and rerun.replaced_head == first.branch_head
    assert rerun.failures.len() == 1 and "every fix" in rerun.failures[0].message
    assert git(f.directory, ["rev-parse", f"refs/heads/{first.branch ?? ""}"])? == f.base
  }
}

test interrupted_detached_rebuild_keeps_recovery_worktree [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let first = execute(f, ["generated-artifacts"])?
    assert first.commits.len() == 1
    let marker = ctx.temp_root / "hook-ready"
    let hook = f.directory / ".git/hooks/pre-commit"
    hook.write(f"#!/bin/sh\nprintf ready > '{marker}'\nwhile :; do sleep 1; done\n", mode: 0o755)
    let script = ctx.file.parent() / "fix_repository_fixture.xsh"
    let worker = spawn run ${ctx.xsh_bin} $script ${ctx.temp_root} ${f.base} ${ctx.temp_root / "result.json"} ?
    for _ in range(500) {
      break when marker.exists()
      time.sleep(20ms)
    }

    assert marker.exists()?
    worker.cancel(signal: "TERM", kill_after: 1s)
    let after = execute(f, ["generated-artifacts"])?
    assert after.recovery_worktree != null
    assert after.failures.len() == 1 and after.failures[0].rule == "recovery"
    assert git(f.directory, ["rev-parse", f"refs/heads/{first.branch ?? ""}"])? == first.branch_head
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test failed_detached_rebuild_retains_unsettled_commits [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    let first = execute(f, ["generated-artifacts"])?
    assert first.commits.len() == 1
    let failed = execute(f, ["unknown-rule"])?
    assert failed.recovery_worktree != null
    assert [row for row in failed.failures if row.rule == "repository"].len() == 1
    assert git(f.directory, ["rev-parse", f"refs/heads/{first.branch ?? ""}"])? == first.branch_head
    let scratch = fp"{failed.recovery_worktree}"
    assert git(scratch, ["show", "HEAD:.gitignore"])? != ""
  }
}

test full_listing_is_required_before_fix_push [fs, net, process, env, time, error, io] { |ctx|
  env ({
    GIT_ALLOW_PROTOCOL: "file",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    var f = fixture(ctx)?
    (f.directory / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
    (f.directory / "demo.py").write("value = 1\n")
    let _ = git(f.directory, ["add", "pyproject.toml", "demo.py"])?
    let _ = git(f.directory, ["commit", "-m", "project"])?
    let _ = git(f.directory, ["push", "origin", "main"])?
    f.base = git(f.directory, ["rev-parse", "HEAD"])?
    var outcome = execute(f, ["generated-artifacts"])?
    guard let branch = fix_publication.candidate(outcome, "main") else { fail "expected a fix branch" }
    outcome.recovery_worktree = "retained"
    assert fix_publication.candidate(outcome, "main") == null
    outcome.recovery_worktree = null
    outcome.failures = [fix_repository.Failure(rule: "publish", message: "changed")]
    assert fix_publication.candidate(outcome, "main") == null
    let port_file = ctx.temp_root / "port"
    let log = ctx.temp_root / "server.log"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/merge_fake.xsh"} $port_file $log ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let port = fake_port(port_file)?
    let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "fake")
    let blocked = fix_publication.publish(f.data, ["acme/tool", "acme/broken"], [branch], 8, connection, false)?
    assert blocked.len() == 1 and blocked[0].state == "held"
    assert git(f.remote, ["branch", "--list", branch.name])? == ""
    let sent = fix_publication.publish(f.data, ["acme/tool"], [branch], 8, connection, false)?
    assert sent.len() == 1 and sent[0].state == "pr-failed", json.encode(sent)?
    assert git(f.remote, ["rev-parse", f"refs/heads/{branch.name}"])? == branch.head
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}
