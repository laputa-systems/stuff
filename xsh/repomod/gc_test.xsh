##! Garbage collection safety tests.

use fleet.intent
use gc

test stray_paths_and_catalogued_checkout [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let managed = fp"{root}/acme/tool"
  managed.mkdir()
  let stray = fp"{root}/stray"
  stray.write_atomic("data")
  let empty = fp"{root}/empty"
  empty.mkdir()
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {acme: {tool: ["tool"]}},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let preview = gc.collect(data, true, false, 2)?
    assert [row.action for row in preview if row.repository == "stray"] == ["skipped"]
    assert [row.action for row in preview if row.repository == "empty"] == ["planned"]
    let removed = gc.collect(data, false, true, 2)?
    assert [row.action for row in removed if row.repository == "stray"] == ["removed"]
    assert managed.is_dir()?
    assert ! stray.exists()?
  }?
}

test force_refuses_recovery_ref [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let entry = fp"{root}/stale"
  entry.mkdir()
  let _ = run.text git -C $entry init -q
  let _ = run.text git -C $entry -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $entry update-ref refs/recovery/saved HEAD
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 1)?
    assert rows.len() == 1
    assert rows[0].action == "skipped"
    assert rows[0].message == "repository has recovery or unpublished ref refs/recovery/saved"
    assert entry.exists()?
  }?
}

test published_and_dirty_checkouts [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let origin = fp"{base}/origin.git"
  let seed = fp"{base}/seed"
  let stale = fp"{root}/stale"
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let _ = run.text git clone -q $origin $stale
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let preview = gc.collect(data, true, false, 2)?
    assert preview[0].action == "planned"
    fp"{stale}/change".write_atomic("dirty")
    let refused = gc.collect(data, false, false, 2)?
    assert refused[0].action == "skipped"
    assert refused[0].message == "checkout has uncommitted changes"
    let removed = gc.collect(data, false, true, 2)?
    assert removed[0].action == "removed"
    assert ! stale.exists()?
  }?
}

test symlink_and_catalogued_origin_are_protected [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let entry = fp"{root}/moved"
  let outside = fp"{base}/outside"
  outside.mkdir()
  let link = fp"{root}/link"
  let _ = run.text ln -s $outside $link
  let _ = run.text git init -q $entry
  let _ = run.text git -C $entry -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $entry remote add origin "https://GITHUB.COM/acme/tool.git"
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {acme: {tool: ["tool"]}},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 4)?
    assert [row.message for row in rows if row.repository == "link"] == ["path is a symlink; refusing to remove"]
    assert [row.message for row in rows if row.repository == "moved"] == [
      "origin matches catalogued acme/tool; move the checkout instead",
    ]
    assert entry.exists()?
    assert link.is_symlink()?
  }?
}

test force_refuses_registered_worktree [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let entry = fp"{root}/stale"
  let linked = fp"{base}/linked"
  let _ = run.text git init -q $entry
  let _ = run.text git -C $entry -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $entry worktree add -q --detach $linked
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 4)?
    assert rows[0].action == "skipped"
    assert rows[0].message == "repository has another registered worktree"
    assert entry.exists()?
  }?
}

test detached_ahead_and_stash_are_preserved [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let origin = fp"{base}/origin.git"
  let seed = fp"{base}/seed"
  let detached = fp"{root}/detached"
  let ahead = fp"{root}/ahead"
  let stashed = fp"{root}/stashed"
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  fp"{seed}/file".write_atomic("original")
  let _ = run.text git -C $seed add file
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let _ = run.text git clone -q $origin $detached
  let _ = run.text git clone -q $origin $ahead
  let _ = run.text git clone -q $origin $stashed
  let _ = run.text git -C $detached checkout -q --detach HEAD
  let _ = run.text git -C $ahead -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm ahead
  fp"{stashed}/file".write_atomic("change")
  let _ = run.text git -C $stashed -c user.name=Test -c "user.email=test@example.com" stash push -q
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, false, 4)?
    assert [row.message for row in rows if row.repository == "detached"] == ["HEAD is detached"]
    assert [row.action for row in rows if row.repository == "ahead"] == ["skipped"]
    assert [row.message for row in rows if row.repository == "stashed"] == ["repository has 1 stash entry"]
    assert detached.exists()? and ahead.exists()? and stashed.exists()?
  }?
}

test empty_root_and_invalid_workers [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/missing"
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    assert gc.collect(data, true, false, 1)?.is_empty()
    assert gc.collect(data, true, false, 0) is Err(_)
    fp"{root}/.repomod/locks".mkdir()
    assert gc.collect(data, false, false, 1)?.is_empty()
    assert fp"{root}/.repomod/locks".is_dir()?
  }?
}

test concurrent_recovery_ref_refuses_removal [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let origin = fp"{base}/origin.git"
  let seed = fp"{base}/seed"
  let stale = fp"{root}/stale"
  let bin = fp"{base}/bin"
  bin.mkdir()
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let _ = run.text git clone -q $origin $stale
  let wrapper = fp"{bin}/git"
  wrapper.write_atomic(
    "#!/bin/sh\nif [ \"$3\" = ls-remote ]; then\n  \"$REAL_GIT\" -C \"$2\" update-ref refs/recovery/concurrent HEAD || exit 1\nfi\nexec \"$REAL_GIT\" \"$@\"\n",
  )
  let _ = run.text chmod +x $wrapper
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  let real_git = process.which("git")?
  let search = e"PATH" ?? ""
  env ({REPOMOD_ROOT: f"{root}", REAL_GIT: f"{real_git}", PATH: f"{bin}:{search}"}) {
    let rows = gc.collect(data, false, false, 4)?
    assert rows[0].action == "skipped"
    assert rows[0].message == "repository changed during removal inspection"
    assert stale.exists()?
  }?
}

test unpublished_refs_and_hidden_untracked_are_preserved [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let origin = fp"{base}/origin.git"
  let seed = fp"{base}/seed"
  let branch = fp"{root}/branch"
  let tag = fp"{root}/tag"
  let hidden = fp"{root}/hidden"
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let _ = run.text git clone -q $origin $branch
  let _ = run.text git clone -q $origin $tag
  let _ = run.text git clone -q $origin $hidden
  let _ = run.text git -C $branch branch unpublished
  let _ = run.text git -C $tag tag unpublished
  let _ = run.text git -C $hidden config status.showUntrackedFiles no
  fp"{hidden}/local".write_atomic("preserve")
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, false, 4)?
    assert [row.action for row in rows] == ["skipped", "skipped", "skipped"]
    assert [row.message for row in rows if row.repository == "hidden"] == ["checkout has uncommitted changes"]
    assert branch.exists()? and tag.exists()? and hidden.exists()?
  }?
}

test removes_empty_parents_after_checkout [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  let owner = fp"{root}/oldowner"
  owner.mkdir()
  let stale = fp"{owner}/stale"
  let _ = run.text git init -q $stale
  let _ = run.text git -C $stale -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 2)?
    assert [row.action for row in rows] == ["removed", "removed"]
    assert [row.repository for row in rows] == ["oldowner", "oldowner/stale"]
    assert ! owner.exists()?
  }?
}

test force_refuses_linked_checkout [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let primary = fp"{base}/primary"
  let linked = fp"{root}/linked"
  let _ = run.text git init -q $primary
  let _ = run.text git -C $primary -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $primary worktree add -q --detach $linked
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 1)?
    assert rows[0].action == "skipped"
    assert rows[0].message == "checkout uses shared Git storage"
    assert linked.exists()?
  }?
}

test unavailable_remote_preserves_checkout [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fp"{base}/fleet"
  root.mkdir()
  let origin = fp"{base}/origin.git"
  let seed = fp"{base}/seed"
  let stale = fp"{root}/stale"
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let _ = run.text git clone -q $origin $stale
  origin.rename(to: fp"{base}/unavailable.git")
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, false, 1)?
    assert rows[0].failed
    assert stale.exists()?
  }?
}

test gc_cli_preserves_unpublished_and_linked_state [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repos"
  let origin = ctx.temp_root / "origin.git"
  let seed = ctx.temp_root / "seed"
  let catalog = ctx.temp_root / "catalog.toml"
  root.mkdir()
  catalog.write(
    "version = 3\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\nkeep = [\"tool\"]\n",
  )
  let _ = run.text git init --bare -q $origin
  let _ = run.text git init -q $seed
  let _ = run.text git -C $seed -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  let _ = run.text git -C $seed push -q $origin HEAD
  let config = ctx.temp_root / "gitconfig"
  config.write("[status]\nshowUntrackedFiles = no\n")
  let cases = ["branch", "dirty-worktree", "hidden", "missing-worktree", "tag"]
  for name in cases {
    let entry = root / name
    let linked = ctx.temp_root / name
    let _ = run.text git clone -q $origin $entry
    if name == "hidden" {
      (entry / "local").write("preserve")
    } else if name in ["branch", "tag"] {
      let _ = run.text git -C $entry $name unpublished
    } else {
      let _ = run.text git -C $entry worktree add -q --detach $linked
      if name == "dirty-worktree" { (linked / "local").write("preserve") } else { linked.remove() }
    }
  }

  let cli = ctx.file.parent() / "cli.xsh"
  for dry in [true, false] {
    let flags = if dry { ["--dry-run"] } else { [] }
    let result = run.capture --text --timeout=60s REPOMOD_ROOT=$root GIT_CONFIG_GLOBAL=$config ${ctx.xsh_bin} $cli gc \
      --catalog $catalog @flags
    assert result.status.exit_code()? == 1, result.stderr
    for name in cases {
      assert f"{name}: skipped: " in result.stdout, result.stdout
      assert (root / name / ".git").is_dir()?
    }

    assert (ctx.temp_root / "dirty-worktree" / "local").read_text()? == "preserve"
    assert (root / "hidden" / "local").read_text()? == "preserve"
  }
}

test unreadable_directory_is_reported_and_the_rest_collected [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let locked = fp"{root}/lockedowner"
  locked.mkdir()
  let stray = fp"{root}/stray"
  stray.write_atomic("data")
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  let _ = run.text chmod 000 $locked
  let rows = env ({REPOMOD_ROOT: f"{root}"}) { gc.collect(data, true, false, 2) }?
  let _ = run.text chmod 755 $locked
  let found = rows?
  assert [row.message for row in found if row.repository == "lockedowner"] == [
    "cannot read directory: Permission denied (os error 13)",
  ]
  assert [row.action for row in found if row.repository == "lockedowner"] == ["skipped"]
  assert [row.action for row in found if row.repository == "stray"] == ["skipped"]
}

test a_tree_below_an_owner_directory_is_one_row [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let scratch = fp"{root}/oldowner/scratch"
  fp"{scratch}/deep/er".mkdir()
  fp"{scratch}/deep/er/file".write_atomic("data")
  fp"{scratch}/other".write_atomic("data")
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 2)?
    assert [row.repository for row in rows] == ["oldowner/scratch"]
    assert rows[0].action == "skipped"
    assert rows[0].message == "directory is not a valid Git checkout; refusing to remove an unverified path"
    assert fp"{scratch}/deep/er/file".exists()?
  }?
}

test ignored_and_pending_catalog_entries_are_protected [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let ignored = fp"{root}/acme/private"
  let pending = fp"{root}/acme/later"
  ignored.mkdir()
  pending.mkdir()
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {acme: {private: ["IGNORE"], later: []}},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    assert gc.collect(data, false, true, 2)?.is_empty()
    assert ignored.is_dir()? and pending.is_dir()?
  }?
}

test catalogued_checkout_inside_an_owner_checkout_is_protected [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let owner = fp"{root}/acme"
  let managed = fp"{owner}/tool"
  let _ = run.text git init -q $owner
  let _ = run.text git -C $owner -c user.name=Test -c "user.email=test@example.com" commit --allow-empty -qm initial
  managed.mkdir()
  fp"{managed}/file".write_atomic("keep")
  let data: intent.Object = {
    workspace: {root: f"{root}", personal_owner: "owner"},
    repos: {acme: {tool: ["tool"]}},
    overrides: {},
    policy: {},
    archived: {},
  }
  env ({REPOMOD_ROOT: f"{root}"}) {
    let rows = gc.collect(data, false, true, 2)?
    assert fp"{managed}/file".exists()?, "the catalogued checkout was removed"
    assert [row.action for row in rows if row.repository in ["acme", "acme/tool"]].is_empty()
  }?
}
