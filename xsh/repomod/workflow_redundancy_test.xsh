##! Workflow redundancy checks against disposable repositories.

use workflow_redundancy

const lint = """
  name: lint
  on:
    pull_request:
    push:
      branches: [main]
  jobs:
    lint:
      steps:
        - run: make lint
  """

proc write(root: Path, name: Str, text: Str) {
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  (directory / name).write_atomic(text)
}

pure ci(trigger: Str, steps: Str) -> Str {
  f"name: CI\n{trigger}\njobs:\n  checks:\n    steps:\n{steps}"
}

test detects_shared_events_and_reports_message [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yml", lint)
  write(
    root,
    "ci.yml",
    ci("on:\n  push:\n    branches: [main]\n  pull_request:", "      - run: make lint\n      - run: make test\n"),
  )
  let rows = workflow_redundancy.check(root, "acme/demo", [])?
  assert rows.len() == 1
  assert rows[0].file == ".github/workflows/ci.yml"
  assert rows[0].message == "runs make lint, which .github/workflows/lint.yml already runs on pull_request, push; remove the make lint step from this workflow"
  assert ! rows[0].fixable and rows[0].kind == "violation"
}

test detects_flow_scalar_and_shell_operators [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yaml", lint)
  write(root, "a.yml", ci("on: [push, release]", "      - run: |\n          uv sync\n          make -j2 lint\n"))
  write(root, "b.yml", ci("on: pull_request", "      - run: uv sync && make lint # again\n"))
  let rows = workflow_redundancy.check(root, "acme/demo", [])?
  assert [row.file ?? "" for row in rows] == [".github/workflows/a.yml", ".github/workflows/b.yml"]
}

test ignores_different_events_and_command_lookalikes [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yml", lint)
  write(
    root,
    "nightly.yml",
    ci("on:\n  schedule:\n    - cron: '0 0 * * *'\n  workflow_dispatch:", "      - run: make lint\n"),
  )
  write(
    root,
    "ci.yml",
    ci("on: [push, pull_request]", "      - name: make lint\n        run: make lint-fix\n      - run: echo make lint\n"),
  )
  assert workflow_redundancy.check(root, "acme/demo", [])?.is_empty()
}

test requires_standard_lint_workflow [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "ci.yml", ci("on: [push]", "      - run: make lint\n"))
  assert workflow_redundancy.check(root, "acme/demo", [])?.is_empty()
  write(root, "lint.yml", lint.replace("make lint", with: "make check"))
  assert workflow_redundancy.check(root, "acme/demo", [])?.is_empty()
}

test fork_inspects_only_owned_workflows [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yml", lint)
  write(root, "ci.yml", ci("on: [push]", "      - run: make lint\n"))
  write(root, "upstream.yml", ci("on: [push]", "      - run: make lint\n"))
  let rows = workflow_redundancy.check(root, "acme/demo", ["fork"])?
  assert [row.file ?? "" for row in rows] == [".github/workflows/ci.yml"]
}

test unknown_trigger_syntax_is_not_assumed_to_overlap [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yml", lint)
  write(root, "ci.yml", ci("on: *shared", "      - run: make lint\n"))
  assert workflow_redundancy.check(root, "acme/demo", [])?.is_empty()
}

test reports_symlink_without_following_it [fs, process, error] { |ctx|
  let root = ctx.temp_root
  write(root, "lint.yml", lint)
  let link = root / ".github" / "workflows" / "ci.yml"
  let target = root / "missing"
  let made = run.capture --text ln -s $target $link
  assert made.status.ok
  let rows = workflow_redundancy.check(root, "acme/demo", [])?
  assert rows.len() == 1
  assert rows[0].file == ".github/workflows/ci.yml"
  assert rows[0].kind == "operational" and rows[0].message == "workflow symlinks are not followed"
}
