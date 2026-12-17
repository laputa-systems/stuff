use workflow_settings

proc fixture(root: Path, source: Str) -> Result[Path, Error] {
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  let file = directory / "ci.yml"
  file.write_atomic(source)
  Ok(file)
}

test missing_settings_are_fixed_and_idempotent { |ctx|
  let root = test.temp_dir(ctx, name: "settings")?
  let file = fixture(root, "name: ci\non: push\njobs:\n  test:\n    runs-on: ubuntu-latest\n")?
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G001", "G002", "G003"]
  assert [row.line ?? 0 for row in rows] == [1, 1, 1]
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "cancel-in-progress: true\n" in updated
  assert "shell: bash -euo pipefail {0}\n" in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
}

test wrong_settings_point_to_keys { |ctx|
  let root = test.temp_dir(ctx, name: "settings-wrong")?
  let file = fixture(root, "concurrency:\n  group: wrong\n  cancel-in-progress: false\ndefaults:\n  run:\n    shell: sh\n")?
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.line ?? 0 for row in rows] == [2, 3, 6]
  assert [row.column ?? 0 for row in rows] == [3, 3, 5]
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
}

test bare_push_is_scoped_to_default_branch { |ctx|
  let root = test.temp_dir(ctx, name: "triggers")?
  let file = fixture(root, "name: ci\non:\n  push:\n  pull_request:\njobs: {}\n")?
  let initialized = run.capture --text git -C $root init -q
  assert initialized.status.ok
  let ref = run.capture --text git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  assert ref.status.ok
  let rows = workflow_settings.check("gha-triggers", root, "acme/demo", [])?
  assert rows.len() == 1 and rows[0].fixable and rows[0].line == 3
  let updated = workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "  push:\n    branches: [main]\n  pull_request:\n" in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-triggers", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.is_empty()
}

test unknown_branch_and_flow_trigger_are_not_fixed { |ctx|
  let root = test.temp_dir(ctx, name: "manual")?
  let file = fixture(root, "on:\n  push:\n  pull_request:\n")?
  let initialized = run.capture --text git -C $root init -q
  assert initialized.status.ok
  let rows = workflow_settings.check("gha-triggers", root, "acme/demo", [])?
  assert rows.len() == 1 and ! rows[0].fixable
  assert workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.is_empty()
  file.write_atomic("on: [push, pull_request]\n")
  let flow = workflow_settings.check("gha-triggers", root, "acme/demo", [])?
  assert flow.len() == 1 and ! flow[0].fixable
}

test inline_defaults_keep_unrelated_run_fields { |ctx|
  for index, defaults in ["defaults: {run: {shell: bash, working-directory: frontend}}\n", "defaults:\n  run: {shell: bash, working-directory: frontend}\n"] {
    let root = test.temp_dir(ctx, name: f"inline-{index}")?
    let file = fixture(root, "name: ci\non: push\n" + defaults + "jobs: {}\n")?
    let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
    assert "working-directory: frontend" in updated
    assert "shell: bash -euo pipefail {0}" in updated
    file.write_atomic(updated)
    assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
    assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  }
}

test inline_anchor_is_refused_without_losing_data { |ctx|
  let root = test.temp_dir(ctx, name: "anchor")?
  let source = "defaults: {run: &build {shell: bash, working-directory: frontend}}\njobs: {}\n"
  let file = fixture(root, source)?
  let result = workflow_settings.plan("gha-settings", root, "acme/demo", [])
  assert result is Err(_)
  assert file.read_text()? == source
}
