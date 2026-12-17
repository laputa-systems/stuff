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
    repos: {acme: {tool: ["tool"]}}, overrides: {}, policy: {}, archived: {},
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
    repos: {}, overrides: {}, policy: {}, archived: {},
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
    repos: {}, overrides: {}, policy: {}, archived: {},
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
