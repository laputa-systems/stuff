##! Lint workflow findings and offline plan generation.

use actions_pins
use lint_workflow

const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit 0; fi
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""

proc write(root: Path, relative: Str, content: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(content)
}

proc git(root: Path, args: List[Str]) {
  let result = run.capture --text git -C $root @args
  fail result.stderr unless result.status.ok
}

proc setup(root: Path) {
  let repo = root / "repo"
  repo.mkdir()
  write(repo, "README.md", "fixture\n")
  git(repo, ["init", "-q"])
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  write(root, "bin/gh", fake_gh)
  let tool = root / "bin/gh"
  let chmod = run.capture --text chmod 755 $tool
  fail "chmod failed" unless chmod.status.ok
  (root / "scratch").mkdir()
}

proc fake_lock(root: Path, source: Path, names: List[Str]) [fs, error] {
  let pins = actions_pins.parse(source.read_text()?)?
  var dependencies = []
  var keys = []
  for name in names {
    let pin = pins.get(name)?
    let key = name + "@" + pin.version
    dependencies += ["  " + key + ":\n    commit: sha1-" + pin.sha]
    keys += [key]
  }

  let text = "version: v0.0.3\ndependencies:\n" + dependencies.join("\n") + "\nworkflows:\n  .github/workflows/lint.yml: [" + keys.join(
    ", ",
  ) + "]\n"
  write(root, "fake.lock", text)
}

test missing_manual_and_symlink_findings [fs, error] { |ctx|
  let root = ctx.temp_root
  let missing = lint_workflow.check(root, "acme/demo", [])?
  assert missing.len() == 1 and ! missing[0].fixable and missing[0].file == ".github/workflows/lint.yml"
  write(root, "Makefile", ".PHONY: lint\n\nlint:\n\ttrue\n")
  let fixable = lint_workflow.check(root, "acme/demo", [])?
  assert fixable.len() == 1 and fixable[0].fixable
  write(root, ".github/workflows/lint.yml", "# make lint\nrun: cargo clippy\n")
  let manual = lint_workflow.check(root, "acme/demo", [])?
  assert manual.len() == 1 and ! manual[0].fixable and manual[0].message == "lint workflow must run make lint"
  write(root, ".github/workflows/lint.yml", "run: echo okay\u{2028}# make lint\n")
  assert lint_workflow.check(root, "acme/demo", [])?.len() == 1
  write(root, ".github/workflows/lint.yml", "run: make -C sub lint\n")
  assert lint_workflow.check(root, "acme/demo", [])?.is_empty()
  let other = root / "other"
  other.write("run: make lint\n")
  let link = root / ".github/workflows/lint.yaml"
  (root / ".github/workflows/lint.yml").remove()
  link.symlink(to: other)
  let rows = lint_workflow.check(root, "acme/demo", [])?
  assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].file == ".github/workflows/lint.yaml"
}

test template_languages_and_owned_python [fs, env, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let root = ctx.temp_root
  env ({REPOMOD_CATALOG: f"{project}/fleet/catalog.toml"}) {
    let rust = lint_workflow.workflow_source(root, set.from(["rust"]), "ci", "test", "test")?
    assert "name: ci\n" in rust and "run: make test\n" in rust
    assert ! ("setup-uv" in rust) and ! ("pnpm/setup" in rust)
    assert ! ("pnpm install" in rust)
    let no_package = lint_workflow.workflow_source(root, set.from(["typescript"]), "lint", "lint", "lint")?
    assert "pnpm/setup@" in no_package and ! ("pnpm install" in no_package)
    write(root, "package.json", "{}\n")
    let unlocked = lint_workflow.workflow_source(root, set.from(["typescript"]), "lint", "lint", "lint")?
    assert "run: pnpm install\n" in unlocked and ! ("--frozen-lockfile" in unlocked)
    write(root, "pnpm-lock.yaml", "lockfileVersion: 9\n")
    let mixed = lint_workflow.workflow_source(root, set.from(["python", "typescript"]), "lint", "lint", "lint")?
    assert "astral-sh/setup-uv@" in mixed and "pnpm/setup@" in mixed
    assert "runtime: node@" in mixed and "run: make lint" in mixed
    assert "uv python install 3.15" in mixed and "pnpm install --frozen-lockfile" in mixed
    assert "group: \"\${{ github.workflow }}-\${{ github.head_ref || (github.event_name == 'push' && github.ref) || github.run_id }}\"" in mixed
    let owned = lint_workflow.workflow_source(root, set.from(["python"]), "lint", "lint", "lint", owned_python: true)?
    assert "laputa-systems/buildlib/setup@" in owned and "UV_PYTHON_DOWNLOADS: never" in owned
    assert ! ("uv python install" in owned)
  }?
}

test creates_lint_and_action_lock_in_disposable_repo [fs, process, env, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let root = ctx.temp_root
  setup(root)
  fake_lock(root, project / "fleet/policy/actions.toml", ["actions/checkout"])
  let repo = root / "repo"
  write(repo, "Makefile", ".PHONY: lint\n\nlint:\n\ttrue\n")
  let overlay = {
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    REPOMOD_CATALOG: f"{project}/fleet/catalog.toml",
  }
  env (overlay) {
    let changes = lint_workflow.plan(repo, "acme/demo", [])?
    assert changes.len() == 2 and ".github/workflows/lint.yml" in changes and ".github/workflows/actions.lock" in changes
    assert "run: make lint" in changes.get(".github/workflows/lint.yml")?
    assert ! (repo / ".github/workflows/lint.yml").exists()?
    assert ! (repo / ".github/workflows/actions.lock").exists()?
  }?
}

test existing_workflow_has_no_plan [fs, process, env, error] { |ctx|
  write(ctx.temp_root, ".github/workflows/lint.yaml", "run: cargo clippy\n")
  assert lint_workflow.plan(ctx.temp_root, "acme/demo", [])?.is_empty()
}

test plan_requires_existing_lint_target [fs, process, env, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let root = ctx.temp_root
  setup(root)
  fake_lock(root, project / "fleet/policy/actions.toml", ["actions/checkout"])
  let repo = root / "repo"
  # No Makefile at all: planning a lint workflow would emit a step that
  # fails, so the plan must stay empty.
  assert lint_workflow.plan(repo, "acme/demo", [])?.is_empty()
  write(repo, "Makefile", ".PHONY: test\n\ntest:\n\ttrue\n")
  assert lint_workflow.plan(repo, "acme/demo", [])?.is_empty()
  write(repo, "Makefile", ".PHONY: lint\n\nlint:\n\ttrue\n")
  let overlay = {
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    REPOMOD_CATALOG: f"{project}/fleet/catalog.toml",
  }
  env (overlay) {
    assert ! lint_workflow.plan(repo, "acme/demo", [])?.is_empty()
  }?
}

test python_plan_includes_cpython_and_action_locks [fs, process, env, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let root = ctx.temp_root
  setup(root)
  let repo = root / "repo"
  write(repo, "pyproject.toml", "[project]\nname = \"demo\"\nversion = \"0.1.0\"\n")
  write(repo, "demo.py", "print(1)\n")
  write(repo, "Makefile", ".PHONY: lint\n\nlint:\n\ttrue\n")
  write(repo, ".github/tools.lock.json", "{\"schema\":1,\"tools\":{\"other\":{}},\"note\":\"kept\"}\n")
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "python"])
  fake_lock(
    root,
    project / "fleet/policy/actions.toml",
    ["actions/checkout", "laputa-systems/buildlib", "astral-sh/setup-uv"],
  )
  let overlay = {
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    REPOMOD_CATALOG: f"{project}/fleet/catalog.toml",
  }
  env (overlay) {
    let changes = lint_workflow.plan(repo, "acme/demo", [])?
    assert changes.len() == 3 and ".github/tools.lock.json" in changes
    let source = changes.get(".github/workflows/lint.yml")?
    assert "buildlib/setup@" in source and "UV_PYTHON_PREFERENCE: only-system" in source
    assert ! ("uv python install" in source)
    let lock = json.decode(changes.get(".github/tools.lock.json")?)?.require(Map[Str, Any])?
    let tools = lock.get("tools")?.require(Map[Str, Any])?
    assert "cpython" in tools and "other" in tools
    assert lock.get("note")?.require(Str)? == "kept"
    assert (repo / ".github/tools.lock.json").read_text()? == "{\"schema\":1,\"tools\":{\"other\":{}},\"note\":\"kept\"}\n"
  }?
}

test malformed_python_tool_lock_refuses_plan [fs, process, env, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let root = ctx.temp_root
  write(root, "pyproject.toml", "[project]\nname = \"demo\"\nversion = \"0.1.0\"\n")
  write(root, "demo.py", "print(1)\n")
  write(root, ".github/tools.lock.json", "{bad")
  env ({REPOMOD_CATALOG: f"{project}/fleet/catalog.toml"}) {
    assert lint_workflow.plan(root, "acme/demo", [])?.is_empty()
  }?
}
