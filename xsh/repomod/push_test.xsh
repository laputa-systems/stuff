##! Push checked commits to disposable Git remotes.

use fleet.intent
use push

test missing_checkout_is_skipped [fs, process, env, error, io] { |ctx|
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  assert push.run_push(data, ["acme/missing"], 1)? == 0
}

test invalid_worker_count_is_rejected [fs, process, env, error, io] { |ctx|
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  assert push.run_push(data, [], 0) is Err(_)
}

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {data: intent.Object, directory: Path, bare: Path}

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s git -c user.name=test -c "user.email=test@example.invalid" -C \
    $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc fixture(ctx: Ctx) -> Result[Fixture] {
  let directory = ctx.temp_root / "tool"
  let bare = ctx.temp_root / "remote.git"
  directory.mkdir()
  let _ = git(ctx.temp_root, ["init", "--bare", f"{bare}"])?
  let _ = git(directory, ["init", "-b", "main"])?
  (directory / "file").write("base\n")
  let _ = git(directory, ["add", "file"])?
  let _ = git(directory, ["commit", "-m", "base"])?
  let _ = git(directory, ["remote", "add", "origin", "https://github.com/acme/tool.git"])?
  let _ = git(directory, ["remote", "set-url", "--push", "origin", f"{bare}"])?
  let _ = git(directory, ["push", "-u", "origin", "main"])?
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  Ok({data, directory, bare})
}

proc commit(directory: Path, text: Str) -> Result[Str] {
  (directory / "file").write(text)
  let _ = git(directory, ["add", "file"])?
  let _ = git(directory, ["commit", "-m", text])?
  git(directory, ["rev-parse", "HEAD"])
}

test pushes_checked_commit_to_local_remote [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let expected = commit(f.directory, "local")?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 0
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == expected
}

test dirty_checkout_is_not_pushed [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let before = git(f.bare, ["rev-parse", "refs/heads/main"])?
  let _ = commit(f.directory, "local")?
  (f.directory / "file").write("dirty")
  assert push.run_push(f.data, ["acme/tool"], 1)? == 0
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == before
}

test concurrent_remote_advance_is_never_overwritten [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let base = git(f.directory, ["rev-parse", "HEAD"])?
  let remote = commit(f.directory, "upstream")?
  let _ = git(f.bare, ["fetch", f"{f.directory}", "refs/heads/main:refs/heads/main"])?
  assert git(f.directory, ["rev-parse", "origin/main"])? == base
  let _ = git(f.directory, ["reset", "--hard", base])?
  let local = commit(f.directory, "local")?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 1
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == remote
  assert git(f.directory, ["rev-parse", "HEAD"])? == local
  assert git(f.directory, ["config", "--get", "remote.origin.url"])? == "https://github.com/acme/tool.git"
}

test rejection_preserves_remote_and_local_commits [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let local = commit(f.directory, "local")?
  let hook = f.bare / "hooks" / "pre-receive"
  hook.write("#!/bin/sh\nexit 1\n")
  let mode = run.capture --text chmod +x $hook
  assert mode.status.ok
  let before = git(f.bare, ["rev-parse", "refs/heads/main"])?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 1
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == before
  assert git(f.directory, ["rev-parse", "HEAD"])? == local
}

test push_uses_checked_commit_if_branch_changes_in_hook [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let expected = commit(f.directory, "local")?
  let hook = f.directory / ".git" / "hooks" / "pre-push"
  hook.write(
    "#!/bin/sh\ngit checkout -qb feature\ngit -c user.name=test -c user.email=test@example.invalid commit --allow-empty -qm changed\n",
  )
  let mode = run.capture --text chmod +x $hook
  assert mode.status.ok
  assert push.run_push(f.data, ["acme/tool"], 1)? == 0
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == expected
  assert git(f.directory, ["branch", "--show-current"])? == "feature"
  assert git(f.directory, ["rev-parse", "HEAD"])? != expected
}

test detached_head_is_not_pushed [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let before = git(f.bare, ["rev-parse", "refs/heads/main"])?
  let _ = commit(f.directory, "local")?
  let _ = git(f.directory, ["checkout", "--detach"])?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 0
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == before
}

test behind_last_fetched_upstream_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let base = git(f.directory, ["rev-parse", "HEAD"])?
  let remote = commit(f.directory, "remote")?
  let _ = git(f.directory, ["push", "origin", "main"])?
  let _ = git(f.directory, ["reset", "--hard", base])?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 1
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == remote
}

test branch_with_mismatched_upstream_is_not_pushed [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let before = git(f.bare, ["rev-parse", "refs/heads/main"])?
  let _ = git(f.directory, ["checkout", "-b", "feature"])?
  let _ = git(f.directory, ["branch", "--set-upstream-to=origin/main"])?
  let _ = commit(f.directory, "local")?
  assert push.run_push(f.data, ["acme/tool"], 1)? == 0
  assert git(f.bare, ["rev-parse", "refs/heads/main"])? == before
}
