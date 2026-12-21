##! workflow-lint selection and diagnostics on disposable fixtures.

use workflows

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc setup(ctx: Ctx) -> Result[Path] {
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let command = bin / "workflow-lint"
  command.write(
    "#!/bin/sh\nprintf '%s\\n' \"$*\" > \"$WORKFLOW_TEST_LOG\"\nprintf '%s' \"$WORKFLOW_TEST_OUTPUT\"\nexit \"$WORKFLOW_TEST_STATUS\"\n",
  )
  let mode = run.capture --text chmod +x $command
  fail "cannot make fake executable" unless mode.status.ok
  Ok(bin)
}

proc create(root: Path, name: Str) {
  let file = root / name
  file.dirname().mkdir()
  file.write("name: fixture\n")
}

test correctness_profile_blocks_errors_but_keeps_all_diagnostics [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  create(root, ".github/workflows/ci.yml")
  let bin = setup(ctx)?
  let logfile = ctx.temp_root / "log"
  let payload = "[{\"filepath\":\".github/workflows/ci.yml\",\"line\":1,\"column\":1,\"id\":\"warning\",\"severity\":\"warning\",\"message\":\"review\",\"fixable\":false},{\"filepath\":\".github/workflows/ci.yml\",\"line\":2,\"column\":3,\"id\":\"invalid-uses\",\"severity\":\"error\",\"message\":\"bad reference\",\"fixable\":true}]"
  env ({PATH: f"{bin}", WORKFLOW_TEST_LOG: f"{logfile}", WORKFLOW_TEST_OUTPUT: payload, WORKFLOW_TEST_STATUS: "1"}) {
    let rows = workflows.lint(root, "acme/demo", [".github/workflows/ci.yml"])?
    assert rows.len() == 2
    assert rows[0].severity == "warning" and rows[1].severity == "error"
    assert rows[1].line == 2 and rows[1].column == 3 and rows[1].code == "invalid-uses"
    assert ! rows[1].fixable
    assert logfile.read_text()? == "--profile=default --format=json -- .github/workflows/ci.yml\n"
    let errors = workflows.validate(root, [".github/workflows/ci.yml"])?
    assert errors == [".github/workflows/ci.yml:2: workflow-lint invalid-uses: bad reference"]
    assert logfile.read_text()? == "--profile=correctness --format=json -- .github/workflows/ci.yml\n"
  }
}

test changed_lock_selects_managed_workflows_and_changed_composites [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  for file in [
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    ".github/workflows/upstream.yml",
    ".github/workflows/ci@ref.yml",
    ".github/actions/local/action.yml",
    "action.yaml",
    "vendor/a/action.yml",
  ] { create(root, file) }

  let selected = workflows.action_files(root, "acme/demo", false)?
  assert selected.problems.is_empty()
  assert selected.paths == [
    ".github/actions/local/action.yml",
    ".github/workflows/ci.yml",
    ".github/workflows/ci@ref.yml",
    ".github/workflows/release.yml",
    ".github/workflows/upstream.yml",
    "action.yaml",
  ]
  let fork = workflows.action_files(root, "acme/demo", true)?
  assert fork.paths == [".github/workflows/ci.yml"]
  let bin = setup(ctx)?
  let logfile = ctx.temp_root / "log"
  env ({PATH: f"{bin}", WORKFLOW_TEST_LOG: f"{logfile}", WORKFLOW_TEST_OUTPUT: "[]", WORKFLOW_TEST_STATUS: "0"}) {
    assert workflows.validate(root, [".github/workflows/actions.lock", ".github/actions/local/action.yml"], true)?.is_empty()
    assert logfile.read_text()? == "--profile=correctness --format=json -- .github/actions/local/action.yml .github/workflows/ci.yml\n"
    assert workflows.validate(root, ["action.yaml"])?.is_empty()
    assert logfile.read_text()? == "--profile=correctness --format=json -- action.yaml\n"
  }
}

test unsafe_lock_stops_before_invoking_validator [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  create(root, ".github/workflows/ci.yml")
  (root / ".github/workflows/actions.lock").symlink(to: ctx.temp_root / "missing")
  let selected = workflows.action_files(root, "acme/demo", false)?
  assert selected.problems.len() == 1 and selected.problems[0].kind == "operational"
  let errors = workflows.validate(root, [".github/workflows/actions.lock"])?
  assert selected.paths.is_empty()
  assert errors == [".github/workflows/actions.lock: GitHub Actions lockfile symlinks are not followed"]
}

test rejects_invalid_output_status_and_targets [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  create(root, ".github/workflows/ci.yml")
  let bin = setup(ctx)?
  let logfile = ctx.temp_root / "log"
  for pair in [
    [
      "2",
      "",
    ],
    [
      "1",
      "{}",
    ],
    [
      "1",
      "[]",
    ],
    [
      "0",
      "not JSON",
    ],
    [
      "0",
      "[{\"filepath\":\"foreign.yml\",\"line\":1,\"column\":1,\"id\":\"x\",\"severity\":\"error\",\"message\":\"x\",\"fixable\":false}]",
    ],
  ] {
    env ({PATH: f"{bin}", WORKFLOW_TEST_LOG: f"{logfile}", WORKFLOW_TEST_OUTPUT: pair[1], WORKFLOW_TEST_STATUS: pair[0]}) {
      let rows = workflows.lint(root, "acme/demo", [".github/workflows/ci.yml"])?
      assert rows.len() == 1 and rows[0].kind == "operational" and ! rows[0].fixable
    }
  }

  env ({PATH: f"{ctx.temp_root}/empty"}) {
    let rows = workflows.lint(root, "acme/demo", [".github/workflows/ci.yml"])?
    assert rows[0].message == "workflow-lint is required on PATH"
    assert workflows.validate(root, ["README.md"])?.is_empty()
  }
}

test real_workflow_lint_reports_invalid_yaml [fs, process, env, error] { |ctx|
  guard let _ = process.which("workflow-lint") else { return test.skip("workflow-lint is unavailable") }
  let root = ctx.temp_root / "repo"
  root.mkdir()
  create(root, ".github/workflows/ci.yml")
  (root / ".github/workflows/ci.yml").write("name: [\n")
  let rows = workflows.lint(root, "acme/demo", [".github/workflows/ci.yml"], true)?
  assert rows.len() == 1 and rows[0].code == "yaml-syntax" and rows[0].severity == "error"
  assert rows[0].kind == "violation"
}

test composite_scan_skips_symlinks_and_excluded_trees [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  for file in [
    "src/action.yml",
    ".hidden/action.YAML",
    "node_modules/a/action.yml",
    "testdata/b/action.yml",
    ".work/c/action.yml",
  ] { create(root, file) }

  (root / "linked").symlink(to: root / "src")
  (root / "linked-action.yaml").symlink(to: root / "src/action.yml")
  let found = workflows.action_files(root, "acme/demo", false)?
  assert found.problems.is_empty()
  assert found.paths == [".hidden/action.YAML", "src/action.yml"]
}

test composite_scan_skips_git_ignored_directories [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / ".gitignore").write("/work/\ncache/\n")
  for file in ["src/action.yml", "work/other/action.yml", "tools/cache/a/action.yml", "tools/keep/action.yml"] {
    create(root, file)
  }

  let init = run.capture --text git -C $root init -q
  assert init.status.ok
  let found = workflows.action_files(root, "acme/demo", false)?
  assert found.problems.is_empty()
  assert found.paths == ["src/action.yml", "tools/keep/action.yml"]
}

test changed_lock_preserves_enumeration_errors [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / ".github").symlink(to: ctx.temp_root / "missing")
  let found = workflows.action_files(root, "acme/demo", false)?
  assert found.problems.len() == 1 and found.problems[0].file == ".github"
  assert workflows.validate(root, [".github/workflows/actions.lock"])? == [
    ".github: workflow parent directory is a symlink",
  ]
}
