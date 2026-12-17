##! Offline mutation-lane validation and planning fixtures.
use deslop

const fake_lock = "version: v0.0.3\ndependencies:\n  actions/checkout@v4.0.0:\n    commit: sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n  taiki-e/install-action@v2.0.0:\n    commit: sha1-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\nworkflows:\n  .github/workflows/ci.yml: [actions/checkout@v4.0.0, taiki-e/install-action@v2.0.0]\n"

const workflow = "on: pull_request\njobs:\n  mutants:\n    runs-on: ubuntu-26.04-arm\n    steps:\n      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        with:\n          fetch-depth: 0\n      - uses: taiki-e/install-action@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n        with:\n          tool: cargo-mutants@27.1.0\n      - run: make mutants-diff BASE=\"origin/\$BASE_REF\"\n        env:\n          BASE_REF: \${{ github.base_ref }}\n"
const valid_config = "scope = ['src/lib.rs']\ncritical = 'parse'\nirrelevant = ['*.md']\n"

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

proc setup(base: Path) -> Result[Path, Error] {
  write(
    base,
    "fleet/catalog.toml",
    "version = 1\n[workspace]\nroot = '~/repos'\npersonal_owner = 'acme'\n[repos.acme]\ntool = ['tool', 'rust']\n",
  )
  write(
    base,
    "fleet/policy/retention.toml",
    "version = 1\n[mutation-lane]\nrepositories = ['acme/tool']\n[coverage-target]\nrepositories = []\n[strict-profile]\n",
  )
  write(base, "fleet/policy/rust-tools.toml", "[tools]\ncargo-mutants = '27.1.0'\n")
  write(
    base,
    "fleet/policy/actions.toml",
    "[actions.\"actions/checkout\"]\nchannel = 'v4'\nversion = 'v4.0.0'\nsha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n[actions.\"taiki-e/install-action\"]\nchannel = 'v2'\nversion = 'v2.0.0'\nsha = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n",
  )
  write(base, "repo/Cargo.toml", "[package]\nname = 'demo'\nversion = '1.0.0'\n")
  write(base, "repo/Makefile", "mutants-diff:\n\ttrue\n")
  write(base, "repo/.cargo/mutants-gate.toml", valid_config)
  write(base, "repo/.github/workflows/ci.yml", workflow)
  Ok(base / "repo")
}

test registration_and_exact_pin [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  let good = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert good.is_empty()
  assert (env (overlay) { deslop.check(root, "acme/tool", ["python"])? }?).is_empty()
  let file = root / ".github/workflows/ci.yml"
  file.write_atomic(workflow.replace("cargo-mutants@27.1.0", with: "cargo-mutants@27.0.0"))
  let bad = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert bad.len() == 1 and "pinned at 27.1.0" in bad[0].message and ! bad[0].fixable
  assert (env (overlay) { deslop.check(root, "acme/other", ["rust"])? }?).is_empty()
  assert (env (overlay) { deslop.check(root, "acme/tool", ["rust", "fork"])? }?).is_empty()
}

test scope_and_base_ref_findings [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  let config = root / ".cargo/mutants-gate.toml"
  for invalid in [
    "scope = ['src/']\ncritical='x'\nirrelevant=[]\n",
    "scope=['src/lib.rs']\nirrelevant=[]\n",
    "irrelevant=[]\n[[critical]]\nfile='src/*.rs'\n",
    "critical=[]\nirrelevant=[]\n",
  ] {
    config.write_atomic(invalid)
    let rows = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
    assert rows.len() == 1 and rows[0].file == ".cargo/mutants-gate.toml" and ! rows[0].fixable
  }

  config.write_atomic("irrelevant=[]\n[[critical]]\nfile='src/lib.rs'\nregex='parse'\n")
  assert (env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?).is_empty()
  (root / ".github/workflows/ci.yml").write_atomic(
    workflow.replace("          BASE_REF: \${{ github.base_ref }}", with: "          BASE_REF: main"),
  )
  let rows = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert rows.len() == 1 and "BASE_REF through env" in rows[0].message
}

const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit 0; fi
[ "$GH_TOKEN" = fixture-token ]
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""

proc git(root: Path, argv: List[Str]) {
  let result = run.capture --text git -C $root @argv
  fail result.stderr unless result.status.ok
  Ok()
}

test plans_templates_makefile_and_locked_workflow [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  let original = "on: pull_request\njobs: # keep comment\n  build:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make test\n".replace(
    "\n",
    with: "\r\n",
  )
  write(root, ".github/workflows/ci.yml", original)
  write(root, "Makefile", "test:\n\ttrue\n")
  let gate_template = p"repomod/fixers/mutants_gate.py".read_text()?
  let test_template = p"repomod/fixers/test_mutants_gate.py".read_text()?
  write(base, "repomod/fixers/mutants_gate.py", gate_template)
  write(base, "repomod/fixers/test_mutants_gate.py", test_template)
  write(base, "bin/gh", fake_gh)
  let executable = base / "bin/gh"
  let chmod = run.capture --text chmod 755 $executable
  assert chmod.status.ok
  write(base, "fake.lock", fake_lock)
  (base / "scratch").mkdir()
  git(root, ["init", "-q"])
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  let overlay = {
    REPOMOD_CATALOG: f"{base}/fleet/catalog.toml",
    PATH: f"{base}/bin:/usr/bin:/bin",
    TMPDIR: f"{base}/scratch",
    FAKE_LOCK: f"{base}/fake.lock",
    GH_TOKEN: "ignored",
  }
  let plan = cd (base) { env (overlay) { deslop.plan(root, "acme/tool", ["rust"])? }? }?
  assert plan.get("scripts/mutants_gate.py")? == gate_template
  assert plan.get("scripts/test_mutants_gate.py")? == test_template
  assert "mutants-diff: mutants-selftest" in plan.get("Makefile")?
  let updated = plan.get(".github/workflows/ci.yml")?
  assert "cargo-mutants@27.1.0" in updated and "BASE_REF: \${{ github.base_ref }}" in updated
  assert "jobs: # keep comment\r\n" in updated and "\n" not in updated.replace("\r\n", with: "")
  assert "actions/checkout@v4.0.0" in updated and ".github/workflows/actions.lock" in plan
  assert (root / ".github/workflows/ci.yml").read_text()? == original
  assert ! (root / "scripts").exists()? and (base / "scratch").glob("*")?.is_empty()
  write(root, ".github/workflows/ci.yml", "on: pull_request\r\njobs: {}\r\n")
  let flow = cd (base) { env (overlay) { deslop.plan(root, "acme/tool", ["rust"])? }? }?
  let flow_source = flow.get(".github/workflows/ci.yml")?
  assert flow_source.starts_with("on: pull_request\r\njobs:\r\n  mutants:")
  assert "\n" not in flow_source.replace("\r\n", with: "")
  write(root, ".github/workflows/ci.yml", original)
  for entry in plan { write(root, entry.key, entry.value) }
  let checked = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert checked.is_empty()
  let repeated = cd (base) { env (overlay) { deslop.plan(root, "acme/tool", ["rust"])? }? }?
  assert repeated.is_empty()
}

test missing_workflow_plans_only_tooling_and_preserves_custom_gate [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  (root / ".github/workflows/ci.yml").unlink()
  write(root, "scripts/mutants_gate.py", "# custom\n")
  write(root, "Makefile", "test:\n\ttrue\n")
  write(base, "repomod/fixers/mutants_gate.py", "# fixture gate\n")
  write(base, "repomod/fixers/test_mutants_gate.py", "# fixture test\n")
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  let plan = cd (base) { env (overlay) { deslop.plan(root, "acme/tool", ["rust"])? }? }?
  assert "scripts/mutants_gate.py" not in plan and "scripts/test_mutants_gate.py" in plan
  assert "Makefile" in plan and ".github/workflows/ci.yml" not in plan
  assert (root / "scripts/mutants_gate.py").read_text()? == "# custom\n"
}

test missing_target_workflow_and_policy_are_distinct [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  write(root, "Makefile", "test:\n\ttrue\n")
  let missing = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert missing.len() == 2 and [row.message for row in missing] == [
    "missing mutants-diff target",
    "missing mutants-diff target",
  ]
  assert missing[0].fixable and ! missing[1].fixable
  write(root, "Makefile", "mutants-diff:\n\ttrue\n")
  write(root, ".github/workflows/ci.yml", "on: pull_request\njobs: {}\n")
  let no_job = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert no_job.len() == 1 and no_job[0].fixable and "pinned at 27.1.0" in no_job[0].message
  write(base, "fleet/policy/rust-tools.toml", "[tools]\ncargo-mutants = 'latest'\n")
  let policy = env (overlay) { deslop.check(root, "acme/tool", ["rust"])? }?
  assert policy.len() == 1 and policy[0].kind == "operational" and policy[0].file == "fleet/policy/rust-tools.toml"
}

proc attempt(base: Path, root: Path) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  cd (base) { env (overlay) { deslop.plan(root, "acme/tool", ["rust"])? }? }
}

test workflow_rewrite_refuses_unsupported_jobs_and_symlink_targets [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = setup(base)?
  let overlay = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}
  write(base, "repomod/fixers/mutants_gate.py", "# gate\n")
  write(base, "repomod/fixers/test_mutants_gate.py", "# test\n")
  write(root, ".github/workflows/ci.yml", "on: pull_request\npermissions: {}\n")
  let missing = attempt(base, root)
  assert missing is Err(_)
  if let Err(problem) = missing { assert "cannot insert the mutants job" in problem.message }
  write(root, ".github/workflows/ci.yml", "on: pull_request\njobs: {build: {runs-on: ubuntu-latest}}\n")
  let flow = attempt(base, root)
  assert flow is Err(_)
  write(root, ".github/workflows/ci.yml", "on: push\njobs: {}\n")
  let scripts = root / "scripts"
  let outside = base / "outside"
  outside.mkdir()
  let link = run.capture --text ln -s $outside $scripts
  assert link.status.ok
  let unsafe = attempt(base, root)
  assert unsafe is Err(_)
  if let Err(problem) = unsafe { assert "symlink" in problem.message }
  assert (outside.glob("*")?).is_empty()
}
