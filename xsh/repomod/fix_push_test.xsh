##! Fix publication checks against disposable bare Git repositories.
use fix_push

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {directory: Path, bare: Path, base: Str}

const branch = "repomod/fix/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const forge_api = "http://127.0.0.1:3000/api/v3"
const forge_origin = "ssh://git@127.0.0.1:2222/tool.git"

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s GIT_TERMINAL_PROMPT=0 git -c user.name=test -c \
    "user.email=test@example.invalid" -C $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc fixture(ctx: Ctx, origin = "https://github.com/acme/tool.git") -> Result[Fixture] {
  let directory = ctx.temp_root / "checkout"
  let bare = ctx.temp_root / "remote.git"
  directory.mkdir()
  let _ = git(ctx.temp_root, ["init", "--bare", "--initial-branch=main", f"{bare}"])?
  let _ = git(directory, ["init", "--initial-branch=main"])?
  (directory / "README").write("base\n")
  let _ = git(directory, ["add", "README"])?
  let _ = git(directory, ["commit", "-m", "base"])?
  let base = git(directory, ["rev-parse", "HEAD"])?
  let _ = git(directory, ["remote", "add", "origin", origin])?
  let _ = git(directory, ["config", f"url.file://{bare}.insteadOf", origin])?
  let _ = git(directory, ["remote", "set-url", "--push", "origin", f"{bare}"])?
  let _ = git(directory, ["push", "-u", "origin", "main"])?
  let _ = git(directory, ["remote", "set-head", "origin", "main"])?
  let _ = git(directory, ["branch", branch, base])?
  Ok({directory, bare, base})
}

proc push(f: Fixture, tip: Str, replaces: Str? = null) -> Result[fix_push.Outcome] {
  fix_push.push_fix_branch("acme/tool", f.directory, branch, "main", f.base, tip, f.base, "main", replaces:)
}

proc child(f: Fixture, parent: Str, message: Str) -> Result[Str] {
  git(f.directory, ["commit-tree", f"{f.base}^{{tree}}", "-p", parent, "-m", message])
}

test pushes_checked_tip [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let tip = child(f, f.base, "fix")?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", tip])?
    assert push(f, tip)?.state == "pushed"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == tip
    assert git(f.directory, ["rev-parse", "HEAD"])? == f.base
  }
}

test refuses_missing_dirty_invalid_and_moved_refs [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let missing = fix_push.push_fix_branch(
      "acme/tool",
      ctx.temp_root / "missing",
      branch,
      "main",
      f.base,
      f.base,
      f.base,
      "main",
    )?
    assert missing.state == "skipped" and missing.message == "checkout is unavailable"
    assert fix_push.push_fix_branch("acme/tool", f.directory, "invalid", "main", f.base, f.base, f.base, "main")?.message == "fix branch name is invalid"
    (f.directory / "README").write("dirty\n")
    assert push(f, f.base)?.message == "checkout is dirty"
    (f.directory / "README").write("base\n")
    assert push(f, "0000000000000000000000000000000000000000")?.message == "fix branch tip changed before push"
    let _ = git(f.directory, ["checkout", "-b", "feature"])?
    assert push(f, f.base)?.message == "canonical checkout changed since fixing"
    assert fix_push.remote_ref(f.directory, branch, "remote fix branch")? == null
  }
}

test refuses_wrong_origin_and_missing_default [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let _ = git(f.directory, ["remote", "set-url", "origin", f"{f.bare}"])?
    assert push(f, f.base)?.message == "origin does not match the catalogued GitHub repository"
    let _ = git(f.directory, ["remote", "set-url", "origin", "https://github.com/acme/tool.git"])?
    let _ = git(f.directory, ["checkout", "-b", "feature"])?
    let _ = git(f.directory, ["branch", "-D", "main"])?
    let outcome = fix_push.push_fix_branch("acme/tool", f.directory, branch, "main", f.base, f.base, f.base, "feature")?
    assert outcome.message == "local default branch main is unavailable; sync before publishing fixes"
  }
}

test remote_default_advance_blocks_publication [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let other = child(f, f.base, "remote")?
    let _ = git(f.directory, ["push", "origin", f"{other}:refs/heads/main"])?
    assert push(f, f.base)?.message == "remote default branch changed; sync before publishing fixes"
    assert fix_push.remote_ref(f.directory, branch, "remote fix branch")? == null
  }
}

test lease_replaces_only_observed_tip [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let previous = child(f, f.base, "previous")?
    let rebuilt = child(f, f.base, "rebuilt")?
    let _ = git(f.directory, ["push", "origin", f"{previous}:refs/heads/{branch}"])?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", rebuilt])?
    assert push(f, rebuilt, replaces: previous)?.state == "pushed"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == rebuilt
    let moved = child(f, rebuilt, "other")?
    let _ = git(f.directory, ["push", "origin", f"{moved}:refs/heads/{branch}"])?
    let again = child(f, f.base, "again")?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", again])?
    let outcome = push(f, again, replaces: rebuilt)?
    assert outcome.state == "failed" and outcome.message == "remote fix branch moved since repomod last fixed it; integrate or delete it"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == moved
  }
}

test policy_pins_require_the_published_commit_even_for_docs_only_changes [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    assert fix_push.unpublished_policy(f.directory, pin_head: true)?.paths.is_empty()
    (f.directory / "README").write("unpublished\n")
    let _ = git(f.directory, ["commit", "-am", "docs only"])?
    assert fix_push.unpublished_policy(f.directory)?.paths.is_empty()
    if let Err(problem) = fix_push.unpublished_policy(f.directory, pin_head: true) {
      assert "cannot pin Stuff HEAD" in problem.message
    } else {
      fail "unpublished commit accepted"
    }
  }
}

test policy_drift_includes_python_and_native_sources [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let _ = git(f.directory, ["branch", "-D", branch])?
    for name in [
      "repomod/rule.py",
      "xsh/repomod/rule.xsh",
      "xsh/fleet/observe.xsh",
      "fleet/policy/demo.toml",
      "docs/readme.md",
    ] {
      let target = f.directory / name
      target.parent().mkdir()
      target.write("original\n")
    }

    let _ = git(f.directory, ["add", "."])?
    let _ = git(f.directory, ["commit", "-m", "policy baseline"])?
    let _ = git(f.directory, ["push", "origin", "main"])?
    assert fix_push.unpublished_policy(f.directory)?.paths.is_empty()
    (f.directory / "repomod/rule.py").write("modified\n")
    (f.directory / "xsh/repomod/rule.xsh").write("modified\n")
    (f.directory / "xsh/fleet/new.xsh").write("new\n")
    (f.directory / "docs/readme.md").write("ignored\n")
    let observed = fix_push.unpublished_policy(f.directory)?
    assert observed.branch == "origin/main"
    assert observed.paths == ["repomod/rule.py", "xsh/fleet/new.xsh", "xsh/repomod/rule.xsh"]
  }
}

test validated_commit_survives_fix_ref_movement_during_push [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let checked = child(f, f.base, "checked")?
    let moved = child(f, f.base, "moved")?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", checked])?
    let hook = f.directory / ".git/hooks/pre-push"
    hook.write(f"#!/bin/sh\ngit update-ref refs/heads/{branch} {moved}\n", mode: 0o755)
    assert push(f, checked)?.state == "pushed"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == checked
    assert git(f.directory, ["rev-parse", f"refs/heads/{branch}"])? == moved
  }
}

test rejected_push_preserves_remote_tip [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let tip = child(f, f.base, "existing")?
    let _ = git(f.directory, ["push", "origin", f"{tip}:refs/heads/{branch}"])?
    let outcome = push(f, f.base)?
    assert outcome.state == "failed" and "[rejected]" in (outcome.message ?? "")
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == tip
  }
}

test missing_remote_default_and_invalid_ref [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    assert fix_push.remote_ref(f.directory, "bad ref", "remote default branch") is Err(_)
    let _ = git(f.bare, ["update-ref", "-d", "refs/heads/main"])?
    let outcome = push(f, f.base)?
    assert outcome.state == "failed" and outcome.message == "cannot verify remote default branch main: remote branch was not found"
  }
}

test lease_prevents_remote_move_after_verification [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let old = child(f, f.base, "old")?
    let new = child(f, f.base, "new")?
    let moved = child(f, old, "moved")?
    let _ = git(f.directory, ["push", "origin", f"{old}:refs/heads/{branch}", f"{moved}:refs/heads/temporary"])?
    let _ = git(f.bare, ["update-ref", "-d", "refs/heads/temporary"])?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", new])?
    let hook = f.directory / ".git/hooks/pre-push"
    hook.write(f"#!/bin/sh\ngit --git-dir='{f.bare}' update-ref refs/heads/{branch} {moved}\n", mode: 0o755)
    let outcome = push(f, new, replaces: old)?
    assert outcome.state == "failed"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == moved
  }
}

test policy_fetches_remote_changes_before_comparison [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let _ = git(f.directory, ["branch", "-D", branch])?
    let target = f.directory / "fleet/policy/rule.toml"
    target.parent().mkdir()
    target.write("version = 1\n")
    let _ = git(f.directory, ["add", "."])?
    let _ = git(f.directory, ["commit", "-m", "policy"])?
    let _ = git(f.directory, ["push", "origin", "main"])?
    let other = ctx.temp_root / "other"
    let _ = git(ctx.temp_root, ["clone", f"{f.bare}", f"{other}"])?
    (other / "fleet/policy/rule.toml").write("version = 2\n")
    let _ = git(other, ["add", "."])?
    let _ = git(other, ["commit", "-m", "merged"])?
    let _ = git(other, ["push", "origin", "main"])?
    target.write("version = 2\n")
    assert fix_push.unpublished_policy(f.directory)?.paths.is_empty()
  }
}

test checkout_change_during_remote_lookup_refuses_push [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let bin = ctx.temp_root / "bin"
    bin.mkdir()
    let wrapper = bin / "git"
    wrapper.write(
      f"#!/bin/sh\ncase \"$*\" in *ls-remote*) /usr/bin/git -C '{f.directory}' checkout -qb changed ;; esac\nexec /usr/bin/git \"$@\"\n",
      mode: 0o755,
    )
    let observed = env ({PATH: f"{bin}:/usr/bin:/bin"}) { push(f, f.base)? }?
    assert observed.state == "skipped" and observed.message == "checkout changed before push"
    assert fix_push.remote_ref(f.directory, branch, "remote fix branch")? == null
    assert git(f.directory, ["branch", "--show-current"])? == "changed"
  }
}

test changed_local_default_is_not_published [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let _ = git(f.directory, ["checkout", "-b", "feature"])?
    let moved = child(f, f.base, "moved")?
    let _ = git(f.directory, ["update-ref", "refs/heads/main", moved])?
    let observed = fix_push.push_fix_branch("acme/tool", f.directory, branch, "main", f.base, f.base, f.base, "feature")?
    assert observed.state == "skipped" and observed.message == "local default branch changed since fixing; sync before publishing fixes"
    assert fix_push.remote_ref(f.directory, branch, "remote fix branch")? == null
  }
}

test policy_requires_origin_head [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let _ = git(f.directory, ["symbolic-ref", "--delete", "refs/remotes/origin/HEAD"])?
    let failure = fix_push.unpublished_policy(f.directory)
    assert failure is Err(_)
    if let Err(problem) = failure { assert "cannot resolve origin/HEAD" in problem.message }
  }
}

test invalid_and_symlink_checkout_are_refused [fs, process, env, error] { |ctx|
  env ({GIT_ALLOW_PROTOCOL: "file"}) {
    let f = fixture(ctx)?
    let link = ctx.temp_root / "link"
    link.symlink(to: f.directory)
    let invalid = fix_push.push_fix_branch("acme/tool", ctx.temp_root, branch, "main", f.base, f.base, f.base, "main")?
    let linked = fix_push.push_fix_branch("acme/tool", link, branch, "main", f.base, f.base, f.base, "main")?
    assert invalid.state == "skipped" and invalid.message == "directory is not a valid Git checkout"
    assert linked.state == "skipped" and linked.message == "directory is not a valid Git checkout"
  }
}

proc forge_environment(ctx: Ctx, reported: Str) -> Result[Map[Str, Str]] {
  (ctx.temp_root / "config/repomod").mkdir()
  (ctx.temp_root / "config/repomod/forge-remotes.toml").write(f"[forge.\"{forge_api}\"]\n{reported}")
  Ok({GIT_ALLOW_PROTOCOL: "file", XDG_CONFIG_HOME: f"{ctx.temp_root}/config", GITHUB_API_URL: forge_api})
}

test pushes_checked_tip_to_the_remote_the_forge_reports [fs, process, env, error] { |ctx|
  env (forge_environment(ctx, f"\"acme/tool\" = [\"{forge_origin}\"]\n")?) {
    let f = fixture(ctx, forge_origin)?
    let tip = child(f, f.base, "fix")?
    let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", tip])?
    assert push(f, tip)?.state == "pushed"
    assert git(f.bare, ["rev-parse", f"refs/heads/{branch}"])? == tip
  }
}

test refuses_a_forge_remote_the_forge_does_not_report_for_the_repository [fs, process, env, error] { |ctx|
  let reports = [
    {
      listed: "\"acme/tool\" = [\"ssh://git@127.0.0.1:2223/tool.git\"]\n",
      message: "origin is not a clone URL the forge reports for acme/tool",
    },
    {
      listed: "\"acme/other\" = [\"" + forge_origin + "\"]\n",
      message: "origin is the forge's clone URL for acme/other, not acme/tool",
    },
    {
      listed: "\"acme/tool\" = [\"" + forge_origin + "\"]\n\"acme/other\" = [\"" + forge_origin + "\"]\n",
      message: "origin is a clone URL the forge reports for more than one repository: acme/other, acme/tool",
    },
  ]
  for report in reports {
    let temp = fs.tempdir()?
    let root = temp.host_path()?
    let local = {...ctx, temp_root: root}
    env (forge_environment(local, report.listed)?) {
      let f = fixture(local, forge_origin)?
      let tip = child(f, f.base, "fix")?
      let _ = git(f.directory, ["update-ref", f"refs/heads/{branch}", tip])?
      let outcome = push(f, tip)?
      assert outcome.state == "failed" and outcome.message == report.message
      assert fix_push.remote_ref(f.directory, branch, "remote fix branch")? == null
    }
  }
}
