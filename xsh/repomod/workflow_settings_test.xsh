use workflow_settings
use workflows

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
  assert r"""cancel-in-progress: ${{ github.event_name == 'pull_request' }}""" in updated
  assert "shell: bash -euo pipefail {0}\n" in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
}

test wrong_settings_point_to_keys { |ctx|
  let root = test.temp_dir(ctx, name: "settings-wrong")?
  let file = fixture(
    root,
    "concurrency:\n  group: wrong\n  cancel-in-progress: false\ndefaults:\n  run:\n    shell: sh\n",
  )?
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

test prose_and_work_records_skip_product_ci { |ctx|
  let root = test.temp_dir(ctx, name: "light")?
  let source = "name: ci\non:\n  pull_request:\n  push:\n    branches: [main]\njobs: {}\n"
  let file = fixture(root, source)?
  assert workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?.is_empty()

  # Without the policy workflow nothing would check a work record. A repository without tickets
  # needs the filter too, or filing its first ticket would run the product.
  # The same holds while its pin predates the work reader; prose needs no reader.
  (file.parent() / "fleet-policy.yml").write_atomic(source)
  assert workflow_settings.check("gha-triggers", root, "acme/demo", [])?.is_empty()
  assert "    paths-ignore: [AGENTS.md, TODO.md, docs/**]\n" in workflow_settings.plan("gha-triggers", root, "joshuarli/lz", [])?.get(".github/workflows/ci.yml")?
  (file.parent() / "fleet-policy.yml").write_atomic(source + "env:\n  FLEET_WORK_READER_PATH: reader\n")
  (file.parent() / "lint.yml").write_atomic(source)
  assert workflow_settings.check("gha-triggers", root, "joshuarli/ghostty", [])?.is_empty()
  let rows = workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?
  assert [row.file ?? "" for row in rows] == [".github/workflows/ci.yml", ".github/workflows/lint.yml"]
  assert rows[0].fixable and rows[0].line == 3
  let plan = workflow_settings.plan("gha-triggers", root, "joshuarli/lz", [])?
  assert plan.keys() == [".github/workflows/ci.yml", ".github/workflows/lint.yml"]
  let light = "  pull_request:\n    paths-ignore: [AGENTS.md, TODO.md, docs/**, work/**, .github/workflows/fleet-policy.yml]\n  push:\n    branches: [main]\n"
  assert light in plan.get(".github/workflows/ci.yml")?
  assert "    paths-ignore: [work/**]\n" in plan.get(".github/workflows/lint.yml")?
  assert "    paths-ignore: [work/**, .github/workflows/fleet-policy.yml]\n" in workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  for entry in plan { (root / entry.key).write_atomic(entry.value) }
  assert workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?.is_empty()
  # A filter the fixer wrote earlier grows with the policy.
  let grown = file.read_text()?
  file.write_atomic(grown.replace(", .github/workflows/fleet-policy.yml", with: ""))
  assert workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?[0].fixable
  let regrown = workflow_settings.plan("gha-triggers", root, "joshuarli/lz", [])?
  assert regrown.keys() == [".github/workflows/ci.yml"] and regrown.get(".github/workflows/ci.yml")? == grown
  file.write_atomic(grown)
  # A required check must run, and prose may be skipped only where nothing reads it.
  assert workflow_settings.check("gha-triggers", root, "joshuarli/ghostty", [])?.len() == 2
  assert [row.file ?? "" for row in workflow_settings.check("gha-triggers", root, "acme/demo", [])?] == [".github/workflows/ci.yml"]

  file.write_atomic("on:\n  pull_request:\n    paths: [src/**]\n")
  assert workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?.is_empty()
  for name in ["paths-ignore", "\"paths-ignore\""] {
    file.write_atomic(f"on:\n  pull_request:\n    {name}: [boxes/**]\n")
    let partial = workflow_settings.check("gha-triggers", root, "joshuarli/lz", [])?
    assert partial.len() == 1 and ! partial[0].fixable
    assert workflow_settings.plan("gha-triggers", root, "joshuarli/lz", [])?.is_empty()
  }
  for ignored in ["work/**", "[work/*]", "['**']", "[boxes/**]"] {
    file.write_atomic(f"on:\n  pull_request:\n    paths-ignore: {ignored}\n")
    assert ".github/workflows/ci.yml" in [row.file ?? "" for row in workflow_settings.check("gha-triggers", root, "joshuarli/ghostty", [])?], ignored
  }
}

test roadmap_only_does_not_exempt_all_docs_or_lint { |ctx|
  let root = test.temp_dir(ctx, name: "roadmap")?
  let source = "on:\n  pull_request:\n    paths-ignore: [work/**, .github/workflows/fleet-policy.yml]\n  push:\n    branches: [main]\n"
  let file = fixture(root, source)?
  (file.parent() / "fleet-policy.yml").write_atomic("env:\n  FLEET_WORK_READER_PATH: reader\n")
  (file.parent() / "lint.yml").write_atomic("on:\n  pull_request:\n    paths-ignore: [work/**]\n")
  let plan = workflow_settings.plan("gha-triggers", root, "joshuarli/ctrs", [])?
  assert plan.keys() == [".github/workflows/ci.yml"]
  let result = plan.get(".github/workflows/ci.yml")?
  assert result == source.replace("[work/**,", with: "[docs/roadmap.md, work/**,")
  file.write_atomic(result)
  assert workflow_settings.check("gha-triggers", root, "joshuarli/ctrs", [])?.is_empty()
  let refused = workflow_settings.check("gha-triggers", root, "acme/other", [])?
  assert refused.len() == 1 and refused[0].file == ".github/workflows/ci.yml"
  assert "only docs/roadmap.md skip this workflow" in refused[0].message and ! refused[0].fixable
}

test nonrelease_push_requires_the_audited_pair_and_matching_branch { |ctx|
  let root = test.temp_dir(ctx, name: "nonrelease")?
  let source = "on:\n  push:\n    branches: [main]\n  pull_request:\n  workflow_dispatch:\njobs: {}\n"
  let file = fixture(root, source)?
  let policy = file.parent() / "fleet-policy.yml"
  let reader = source + "env:\n  FLEET_WORK_READER_PATH: reader\n"
  policy.write_atomic(reader)
  (root / "policy").mkdir()
  (root / "policy/ci-paths.toml").write_atomic("""
docs = []
required = ["acme/required"]
[nonrelease]
"acme/demo" = ".github/workflows/ci.yml"
"acme/required" = ".github/workflows/ci.yml"
""")
  assert (run.capture --text git -C $root init -q).status.ok
  assert (run.capture --text git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main).status.ok
  env ({REPOMOD_CATALOG: f"{root}/catalog.toml"}) {
    let path = ".github/workflows/ci.yml"
    let push = "  push:\n    paths-ignore: [work/**, .github/workflows/fleet-policy.yml]\n    branches: [main]\n"
    let plan = workflow_settings.plan("gha-triggers", root, "acme/demo", [])?
    assert plan.keys() == [path] and push in plan.get(path)?
    assert workflow_settings.check("gha-triggers", root, "acme/demo", [])?.len() == 2
    file.write_atomic(plan.get(path)?)
    assert workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.is_empty()
    assert workflow_settings.check("gha-triggers", root, "acme/demo", [])?.is_empty()
    file.write_atomic(source)
    assert workflow_settings.plan("gha-triggers", root, "acme/required", [])?.is_empty()
    assert push not in workflow_settings.plan("gha-triggers", root, "acme/other", [])?.get(path)?
    for altered in [reader.replace("[main]", with: "[other]"), reader.replace("push:", with: "push:\n    paths-ignore: [work/**]")] {
      policy.write_atomic(altered)
      assert push not in workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.get(path)?
    }
    policy.write_atomic(reader)
    (file.parent() / "release.yml").write_atomic("on: workflow_dispatch\n")
    assert push not in workflow_settings.plan("gha-triggers", root, "acme/demo", [])?.get(path)?
    file.write_atomic(plan.get(path)?)
    let findings = workflow_settings.check("gha-triggers", root, "acme/demo", [])?
    assert findings.len() == 1 and "on.push.paths-ignore" in findings[0].message and ! findings[0].fixable
  }?
}

test inline_defaults_keep_unrelated_run_fields { |ctx|
  for index, defaults in [
    "defaults: {run: {shell: bash, working-directory: frontend}}\n",
    "defaults:\n  run: {shell: bash, working-directory: frontend}\n",
  ] {
    let root = test.temp_dir(ctx, name: f"inline-{index}")?
    let file = fixture(root, "name: ci\non: push\n" + defaults + "jobs: {}\n")?
    let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
    assert "working-directory: frontend" in updated
    assert "shell: \"bash -euo pipefail {0}\"" in updated
    file.write_atomic(updated)
    assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
    assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  }
}

test reusable_workflow_keeps_a_prefixed_group { |ctx|
  let root = test.temp_dir(ctx, name: "reusable")?
  let settings = r"""concurrency:
  group: "ci-${{ github.workflow }}-${{ github.head_ref || github.run_id }}"
  cancel-in-progress: true
defaults:
  run:
    shell: bash -euo pipefail {0}
jobs: {}
"""
  let reusable = "on:\n  pull_request:\n  workflow_call:\n    inputs: {}\n" + settings
  let _ = fixture(root, reusable)?
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  let _ = fixture(root, "on:\n  pull_request:\n" + settings)?
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G001", "G002"]
}

test repaired_reusable_workflows_get_their_own_groups { |ctx|
  let root = test.temp_dir(ctx, name: "called")?
  let rest = "defaults:\n  run:\n    shell: bash -euo pipefail {0}\njobs: {}\n"
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  let called = "on:\n  workflow_dispatch:\n  workflow_call:\n"
  let stale = r"""concurrency:
  group: "lint-${{ github.head_ref || github.run_id }}"
  cancel-in-progress: true
"""
  (directory / "lint.yml").write(called + stale + rest)
  (directory / "unit.test.yml").write(called + rest)
  (directory / "scalar.yml").write("on: workflow_call\n" + rest)
  let changes = workflow_settings.plan("gha-settings", root, "acme/demo", [])?
  assert "group: \"lint-" + r"""${{ github.workflow }}-""" in changes.get(".github/workflows/lint.yml")?
  assert "group: \"unit-test-" + r"""${{ github.workflow }}-""" in changes.get(".github/workflows/unit.test.yml")?
  assert "group: \"scalar-" in changes.get(".github/workflows/scalar.yml")?
  for {key: file, value: text} in changes { (root / file).write(text) }
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
}

test pushes_that_share_a_group_are_not_cancelled { |ctx|
  let root = test.temp_dir(ctx, name: "shared")?
  let rest = "defaults:\n  run:\n    shell: bash -euo pipefail {0}\njobs: {}\n"
  let shared = r"""concurrency:
  group: "${{ github.workflow }}-${{ github.head_ref || (github.event_name == 'push' && github.ref) || github.run_id }}"
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
"""
  let file = fixture(root, "on: push\n" + shared + rest)?
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  let cancelled = shared.replace(r"""${{ github.event_name == 'pull_request' }}""", with: "true")
  file.write_atomic("on: push\n" + cancelled + rest)
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G002"]
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert updated == "on: push\n" + shared + rest
}

test inline_anchor_is_preserved { |ctx|
  let root = test.temp_dir(ctx, name: "anchor")?
  let source = "defaults: {run: &build {shell: bash, working-directory: frontend}}\njobs: {}\n"
  let file = fixture(root, source)?
  let result = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "&build" in result
  assert "working-directory: frontend" in result
  assert file.read_text()? == source
}

test inline_plan_passes_workflow_validator { |ctx|
  let root = test.temp_dir(ctx, name: "validate")?
  let source = "name: CI\non: push\ndefaults: {run: {shell: bash, working-directory: frontend}} # keep\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "defaults: {run: {shell: \"bash -euo pipefail {0}\", working-directory: frontend}} # keep" in updated
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test tagged_shell_and_unrelated_inline_fields_are_preserved { |ctx|
  let root = test.temp_dir(ctx, name: "tagged")?
  let source = "name: CI\non: push\ndefaults: {run: {shell: !!str bash, working-directory: frontend}} # keep\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "shell: !!str \"bash -euo pipefail {0}\", working-directory: frontend}} # keep" in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test shared_anchored_run_does_not_change_environment { |ctx|
  let root = test.temp_dir(ctx, name: "shared")?
  let source = "name: CI\non: push\ndefaults: {run: &build {shell: bash, working-directory: frontend}} # keep\nenv: *build\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "&build" in updated and "# keep" in updated
  let document = yaml.decode(updated)?.require(Map[Str, Any])?
  let envs = document.get("env")?.require(Map[Str, Any])?
  assert envs.get("shell")? is "bash"
  let defaults = document.get("defaults")?.require(Map[Str, Any])?
  let runner = defaults.get("run")?.require(Map[Str, Any])?
  assert runner.get("shell")? is "bash -euo pipefail {0}"
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test run_alias_is_detached_without_changing_anchor { |ctx|
  let root = test.temp_dir(ctx, name: "alias")?
  let source = "name: CI\non: push\nenv: &build {shell: bash, working-directory: frontend}\ndefaults: {run: *build} # keep\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "env: &build {shell: bash, working-directory: frontend}" in updated
  assert "# keep" in updated
  let document = yaml.decode(updated)?.require(Map[Str, Any])?
  let defaults = document.get("defaults")?.require(Map[Str, Any])?
  let runner = defaults.get("run")?.require(Map[Str, Any])?
  assert runner.get("shell")? is "bash -euo pipefail {0}"
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test missing_inline_shell_is_inserted_without_disturbing_comment { |ctx|
  let root = test.temp_dir(ctx, name: "insert")?
  let source = "name: CI\non: push\ndefaults: {run: {working-directory: frontend}} # keep\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "{working-directory: frontend, shell: \"bash -euo pipefail {0}\"}} # keep" in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test nested_anchor_refuses_shared_mapping_without_writing { |ctx|
  let root = test.temp_dir(ctx, name: "nested")?
  let source = "defaults: {run: &build {shell: bash, working-directory: &dir frontend}}\nenv: *build\njobs: {}\n"
  let file = fixture(root, source)?
  let result = workflow_settings.plan("gha-settings", root, "acme/demo", [])
  assert result is Err(_)
  assert file.read_text()? == source
}

test shared_tagged_anchor_keeps_tag_and_unrelated_alias { |ctx|
  let root = test.temp_dir(ctx, name: "shared-tag")?
  let source = "name: CI\non: push\ndefaults: {run: &build !!map {shell: bash, working-directory: frontend}} # keep\nenv: *build\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "!!map" in updated and "&build" in updated and "# keep" in updated
  let document = yaml.decode(updated)?.require(Map[Str, Any])?
  let envs = document.get("env")?.require(Map[Str, Any])?
  assert envs.get("shell")? is "bash"
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test insert_missing_inline_run_and_shell { |ctx|
  for index, defaults in ["defaults: {} # empty", "defaults: {run: {}} # empty"] {
    let root = test.temp_dir(ctx, name: f"empty-{index}")?
    let source = "name: CI\non: push\n" + defaults + "\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
    let file = fixture(root, source)?
    let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
    assert "defaults: {run: {shell: \"bash -euo pipefail {0}\"}} # empty" in updated
    file.write_atomic(updated)
    assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
    assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
  }
}

test shell_alias_detaches_without_changing_original { |ctx|
  let root = test.temp_dir(ctx, name: "shell-alias")?
  let source = "name: CI\non: push\nenv: {BASE: &base bash}\ndefaults: {run: {shell: *base}} # keep\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "env: {BASE: &base bash}" in updated
  assert "shell: \"bash -euo pipefail {0}\"" in updated
  assert "# keep" in updated
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test shared_shell_anchor_moves_to_unrelated_alias { |ctx|
  let root = test.temp_dir(ctx, name: "shell-anchor")?
  let source = "name: CI\non: push\ndefaults: {run: {shell: &base bash}}\nenv: {BASE: *base}\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n"
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "env: {BASE: &base bash}" in updated
  assert "shell:  \"bash -euo pipefail {0}\"" in updated
  file.write_atomic(updated)
  assert workflows.validate(root, [".github/workflows/ci.yml"])?.is_empty()
}

test defaults_alias_is_detached_without_modifying_definition { |ctx|
  let root = test.temp_dir(ctx, name: "defaults-alias")?
  let source = "template: &settings {run: {shell: bash, working-directory: frontend}}\ndefaults: *settings # keep\njobs: {}\n"
  let _ = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "template: &settings {run: {shell: bash, working-directory: frontend}}" in updated
  assert "shell: \"bash -euo pipefail {0}\"" in updated
  assert "# keep" in updated
}

test block_scalar_values_are_replaced_whole { |ctx|
  let root = test.temp_dir(ctx, name: "block-scalar")?
  let source = r"""
    concurrency:
      group: >-
        ${{ github.workflow }}-${{ github.ref ||
        # folded text, not a comment
        github.run_id }}
      # keep this
      cancel-in-progress: ${{ true &&
        false }}
    defaults:
      run:
        shell: >-
          bash
          -e {0}
    jobs: {}
    """
  let expected = r"""
    concurrency:
      group: "${{ github.workflow }}-${{ github.head_ref || (github.event_name == 'push' && github.ref) || github.run_id }}"
      # keep this
      cancel-in-progress: ${{ github.event_name == 'pull_request' }}
    defaults:
      run:
        shell: bash -euo pipefail {0}
    jobs: {}
    """
  let file = fixture(root, source)?
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert updated.trim() == expected.trim()
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
}

test release_concurrency_preserves_commit_serialization { |ctx|
  let root = test.temp_dir(ctx, name: "release-group")?
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  let file = directory / "release.yml"
  let events = "on:\n  workflow_dispatch:\n  workflow_run:\n    types: [completed]\n"
  let group = r"""release-${{ github.event.workflow_run.head_sha || github.sha }}"""
  let concurrency = "concurrency:\n  group: " + group + "\n  cancel-in-progress: false\n"
  file.write_atomic(events + concurrency)
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G003"]
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/release.yml")?
  assert concurrency in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  file.write_atomic(updated.replace("  workflow_dispatch:\n", with: ""))
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  for invalid in [
    updated.replace("on:\n", with: "on:\n  push:\n"),
    updated.replace("workflow_dispatch:", with: "pull_request:"),
    updated.replace("workflow_run:", with: "push:"),
    updated.replace(group, with: "release"),
    updated.replace("cancel-in-progress: false", with: "cancel-in-progress: true"),
  ] {
    file.write_atomic(invalid)
    let findings = workflow_settings.check("gha-settings", root, "acme/demo", [])?
    assert ! findings.is_empty()
    assert [row for row in findings if row.fixable].is_empty()
    assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  }
}

test scheduled_serialization_is_preserved_and_invalid_concurrency_is_manual { |ctx|
  let root = test.temp_dir(ctx, name: "scheduled")?
  let file = fixture(root, "")?
  let defaults = "defaults:\n  run:\n    shell: bash -euo pipefail {0}\njobs: {}\n"
  let events = "on:\n  schedule:\n    - cron: '0 * * * *'\n  workflow_dispatch:\n"
  let concurrency = "concurrency:\n  group: ci\n  cancel-in-progress: false\n"
  file.write_atomic(events + concurrency + defaults)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  for invalid in [
    events + concurrency.replace("group: ci", with: "group: other"),
    events + concurrency.replace("cancel-in-progress: false", with: "cancel-in-progress: true"),
    events.replace("on:\n", with: "on:\n  push:\n") + concurrency,
    events + concurrency.replace("group: ci", with: r"group: ${{ github.workflow }}"),
    events + concurrency.replace("cancel-in-progress: false", with: "cancel-in-progress: 'false'"),
    events + "anchor: &group ci\nconcurrency:\n  group: *group\n  cancel-in-progress: false\n",
  ] {
    file.write_atomic(invalid + defaults)
    let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
    assert ! rows.is_empty()
    assert [row for row in rows if row.fixable].is_empty()
    assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  }
  file.write_atomic(events + concurrency)
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G003"]
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert concurrency in updated
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
}

test missing_scheduled_concurrency_gets_standard_settings { |ctx|
  let root = test.temp_dir(ctx, name: "scheduled-missing")?
  let file = fixture(root, "on: [schedule, workflow_dispatch]\njobs: {}\n")?
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert [row.code ?? "" for row in rows] == ["G001", "G002", "G003"]
  assert [row for row in rows if ! row.fixable].is_empty()
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  file.write_atomic(updated)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
}

test scheduled_flow_and_aliases_remain_safe { |ctx|
  let root = test.temp_dir(ctx, name: "scheduled-flow")?
  let file = fixture(root, "")?
  let defaults = "defaults: {run: {shell: 'bash -euo pipefail {0}'}}\njobs: {}\n"
  for events in [
    "on: [schedule, workflow_dispatch]\n",
    "events: &events [schedule, workflow_dispatch]\non: *events\n",
    "events: &events {schedule: [{cron: '0 * * * *'}]}\non: {<<: *events, workflow_dispatch: null}\n",
  ] {
    file.write_atomic(events + "concurrency: {group: ci, cancel-in-progress: false}\n" + defaults)
    assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
    assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  }
  let standard = r"""on: [schedule]
concurrency: {group: "${{ github.workflow }}-${{ github.head_ref || github.run_id }}", cancel-in-progress: true}
""" + defaults
  file.write_atomic(standard)
  assert workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  let source = "on: [schedule]\nconcurrency: {group: wrong, cancel-in-progress: false}\njobs: {}\n"
  file.write_atomic(source)
  let updated = workflow_settings.plan("gha-settings", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "concurrency: {group: wrong, cancel-in-progress: false}" in updated
  file.write_atomic(updated)
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  let rows = workflow_settings.check("gha-settings", root, "acme/demo", [])?
  assert ! rows.is_empty() and [row for row in rows if row.fixable].is_empty()
  let merged = "template: &settings {concurrency: {group: wrong, cancel-in-progress: false}}\n<<: *settings\non: [schedule]\n" + defaults
  file.write_atomic(merged)
  assert workflow_settings.plan("gha-settings", root, "acme/demo", [])?.is_empty()
  assert ! workflow_settings.check("gha-settings", root, "acme/demo", [])?.is_empty()
}
