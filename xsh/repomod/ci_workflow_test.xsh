##! Pull request test workflow checks and isolated plans.
use ci_impact as impact
use ci_workflow as ci

const prefix = "on:\n  pull_request:\njobs:\n  ci:\n    runs-on: ubuntu-26.04-arm\n    steps:\n"
const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit 0; fi
[ "$GH_ACTIONS_LOCK_REPO_ROOT" = "$PWD" ]
[ "$PWD" != "$FIXTURE_ROOT" ]
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""

proc write(root: Path, relative: Str, content: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text git -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok()
}

proc setup(root: Path) {
  root.mkdir()
  write(root, "Makefile", "test:\n\ttrue\n")
  git(root, ["init", "-q"])
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  Ok()
}

test single_make_command_validation {
  let targets = set.from(["test", "test-ci"])
  assert ci.make_command("make test", targets)
  assert ci.make_command("make test-ci TARGET=\"" + r"${{ matrix.target }}" + "\"", targets)
  assert ! ci.make_command("make test-ci TARGET=\"a b\"", targets)
  assert ! ci.make_command("make test-ci-extra", targets)
  assert ! ci.make_command("make test test-ci", targets)
  assert ! ci.make_command("make test #stuff", targets)
  assert ! ci.make_command("make test\necho ok", targets)
  assert ! ci.make_command("make 'test", targets)
}

test supported_and_unsupported_workflows [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  for command in ["make test", "make test-ci TARGET=x", "make test-ci TARGET=\"" + r"${{ matrix.target }}" + "\""] {
    write(root, ".github/workflows/ci.yml", prefix + f"      - run: {command}\n")
    assert ci.check(root, "acme/demo", [])?.is_empty(), command
  }

  let cases = [
    ["      - run: make test\n        if: false\n", "step-level if"],
    ["      - run: make test\n        continue-on-error: true\n", "step continue-on-error"],
    ["      - run: make test || true\n", "shell operator ||"],
    ["      - run: make -n test\n", "make flag -n"],
    ["      - run: make testing test\n", "multi-line or wrapped"],
    ["      - run: make test\n        shell: pwsh\n", "step shell"],
    ["      - run: |\n          make test\n          echo done\n", "cannot verify failure propagation"],
    ["      - run: make test-ci TARGET=\"a b\"\n", "multi-line or wrapped"],
  ]
  for row in cases {
    write(root, ".github/workflows/ci.yml", prefix + row[0])
    let issues = ci.check(root, "acme/demo", [])?
    assert issues.len() == 1 and row[1] in issues[0].message, row[1]
    assert ! issues[0].fixable and issues[0].kind == "violation"
  }
}

test path_filtered_jobs_need_a_nonempty_gate [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  let head = "on:\n  pull_request:\njobs:\n  changes:\n    runs-on: ubuntu-26.04-arm\n    steps: []\n  rust:\n    needs: changes\n"
  let filter = r"""    if: ${{ needs.changes.outputs.build == 'true' }}
"""
  let steps = "    runs-on: ubuntu-26.04-arm\n    steps:\n      - run: make test\n"
  let gate = r"""  gate:
    needs: [changes, rust]
    if: ${{ always() }}
    steps: []
"""
  write(root, ".github/workflows/ci.yml", head + filter + steps + gate)
  let empty = ci.check(root, "acme/demo", [])?
  assert empty.len() == 1 and "job-level if" in empty[0].message
  write(root, ".github/workflows/ci.yml", head + filter + steps + gate.replace("    steps: []\n", with: ""))
  assert ci.check(root, "acme/demo", [])?.len() == 1
  write(root, ".github/workflows/ci.yml", head + filter + steps + gate.replace("steps: []", with: "uses: ''"))
  assert ! ci.check(root, "acme/demo", [])?.is_empty()
  let narrowed = "always() && !inputs.mac_only && (github.event_name == 'pull_request' || github.event_name == 'push')"
  let nonempty = gate.replace("steps: []", with: "steps:\n      - run: sh scripts/ci/aggregate.sh changes=success rust=success")
  write(root, ".github/workflows/ci.yml", head + filter + steps + nonempty.replace("always()", with: narrowed))
  assert ci.check(root, "acme/demo", [])?.is_empty()
  let reusable = gate.replace("steps: []", with: "uses: acme/test/.github/workflows/gate.yml@main")
  write(root, ".github/workflows/ci.yml", head + filter + steps + reusable)
  assert ci.check(root, "acme/demo", [])?.is_empty()
  let rejected = [
    head + filter + steps,
    head + filter + steps + nonempty.replace("[changes, rust]", with: "[changes]"),
    head + filter + steps + nonempty.replace("always()", with: "success()"),
    head + filter + steps + nonempty.replace("always()", with: "!always()"),
    head + filter + steps + nonempty.replace("always()", with: "always() && github.event_name == 'push'"),
    head + filter.replace("== 'true'", with: "== 'true' || true") + steps + nonempty,
    head.replace("    needs: changes\n", with: "") + filter + steps + nonempty,
  ]
  for source in rejected {
    write(root, ".github/workflows/ci.yml", source)
    let rows = ci.check(root, "acme/demo", [])?
    assert rows.len() == 1 and "job-level if" in rows[0].message, source
  }
}

test reusable_jobs_and_supported_precedence [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  write(
    root,
    ".github/workflows/ci.yml",
    "on: pull_request\njobs:\n  ci:\n    uses: acme/demo/.github/workflows/test.yml@main\n",
  )
  let rows = ci.check(root, "acme/demo", [])?
  assert rows.len() == 1 and "reusable-workflow job uses" in rows[0].message
  write(root, ".github/workflows/other.yml", prefix + "      - run: make test\n")
  assert ci.check(root, "acme/demo", [])?.is_empty()
  write(root, ".github/workflows/broken.yml", "on: [\n")
  let broken = ci.check(root, "acme/demo", [])?
  assert broken.len() == 1 and broken[0].kind == "operational"
}

test trigger_filters_and_branch [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  for name in ["paths", "paths-ignore", "branches-ignore"] {
    let source = prefix.replace("  pull_request:\n", with: f"  pull_request:\n    {name}: [main]\n") + "      - run: make test\n"
    write(root, ".github/workflows/ci.yml", source)
    let issues = ci.check(root, "acme/demo", [])?
    assert issues.len() == 1 and f"unsupported pull_request {name}" in issues[0].message
  }

  let filtered = prefix.replace("  pull_request:\n", with: "  pull_request:\n    types: [opened, reopened]\n") + "      - run: make test\n"
  write(root, ".github/workflows/ci.yml", filtered)
  assert "pull_request types" in ci.check(root, "acme/demo", [])?[0].message
  let branches = prefix.replace("  pull_request:\n", with: "  pull_request:\n    branches: [main]\n") + "      - run: make test\n"
  write(root, ".github/workflows/ci.yml", branches)
  assert "ambiguous pull_request branches" in ci.check(root, "acme/demo", [])?[0].message
  match env ({GIT_DIR: f"{root}/absent"}) { ci.check(root, "acme/demo", []) }? {
    Ok(_) => fail "a failed git command passed as an unrecorded default branch"
    Err(problem) => assert problem.message.starts_with("cannot read the default branch: ")
  }
  git(root, ["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"])
  assert ci.check(root, "acme/demo", [])?.is_empty()
}

test direct_errors_and_missing_target [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  write(root, ".github/workflows/a.yml", prefix + "      - run: cargo test --locked\n")
  write(root, ".github/workflows/z.yml", prefix + "      - run: pnpm run test\n")
  let direct = ci.check(root, "acme/demo", ["fork"])?
  assert direct.len() == 2 and direct[0].file == ".github/workflows/a.yml" and direct[1].file == ".github/workflows/z.yml"
  assert "runs tests directly" in direct[0].message
  assert (ci.plan(root, "acme/demo", [])?).is_empty()
  write(root, ".github/workflows/a.yml", prefix + "      - run: make test\n")
  write(root, ".github/workflows/z.yml", "on: [\n")
  let errors = ci.check(root, "acme/demo", [])?
  assert errors.len() == 1 and errors[0].kind == "operational" and "cannot parse workflow YAML" in errors[0].message
  (root / ".github/workflows/a.yml").unlink()
  (root / ".github/workflows/z.yml").unlink()
  (root / "Makefile").write_atomic("lint:\n\ttrue\n")
  let missing = ci.check(root, "acme/demo", [])?
  assert missing.len() == 1 and missing[0].file == "Makefile" and ! missing[0].fixable
}

test plans_locked_workflow_without_touching_repository [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = base / "repo"
  setup(root)
  let policy = "[actions.\"actions/checkout\"]\nchannel = \"v4\"\nversion = \"v4.4.0\"\nsha = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n"
  write(base, "fleet/policy/actions.toml", policy)
  write(base, "fleet/policy/ci-impact.toml", "repository = []\n")
  write(
    base,
    "fake.lock",
    "version: v0.0.3\ndependencies:\n  actions/checkout@v4.4.0:\n    commit: sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nworkflows:\n  .github/workflows/ci.yml: [actions/checkout@v4.4.0]\n",
  )
  let bin = base / "bin"
  bin.mkdir()
  (bin / "gh").write(fake_gh, mode: 0o755)
  (base / "scratch").mkdir()
  let findings = ci.check(root, "acme/demo", [])?
  assert findings.len() == 1 and findings[0].fixable
  let result = env ({
    PATH: f"{bin}:/usr/bin:/bin",
    REPOMOD_CATALOG: f"{base}/fleet/catalog.toml",
    TMPDIR: f"{base}/scratch",
    FAKE_LOCK: f"{base}/fake.lock",
    FIXTURE_ROOT: f"{root}",
  }) { ci.plan(root, "acme/demo", [])? }?
  assert "run: make test\n" in result.get(".github/workflows/ci.yml")?
  assert "actions/checkout@v4.4.0" in result.get(".github/workflows/actions.lock")?
  assert ! (root / ".github/workflows/ci.yml").exists()?
  assert ! (root / ".github/workflows/actions.lock").exists()?
  assert (base / "scratch").glob("*")?.is_empty()
}

test impact_preserves_required_check_and_fails_closed [error] {
  let source = "name: ci\non: [pull_request, push]\njobs:\n  test:\n    name: Test\n    runs-on: ubuntu-26.04\n    steps:\n      - run: make test\n"
  let action = "laputa-systems/buildlib/ci-filter@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let checkout = "actions/checkout@cccccccccccccccccccccccccccccccccccccccc"
  let result = impact.render(source, "test", "Test", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", ["TODO.md"], action, checkout)?
  assert "  test:\n    name: Test\n" in result
  assert "  impact-test:\n    name: Test (full)\n" in result
  assert "needs: [changes, impact-test]" in result
  assert "needs.changes.result == 'success'" in result
  assert "needs.changes.outputs.clean == 'true'" in result
  assert "needs.changes.outputs.build == 'false'" in result
  assert "needs.impact-test.result != 'success'" in result
  assert "needs.impact-test.result == 'skipped'" in result
  assert "fetch-depth: 0" in result
  assert impact.render(source.replace("  test:\n", with: "  test:\n    if: false\n"), "test", "Test", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", ["TODO.md"], action, checkout) is Err(_)
}

test impact_plan_replays_and_rejects_gate_drift [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = base / "repo"
  setup(root)
  let source = "name: ci\non: [pull_request, push]\njobs:\n  test:\n    name: Test\n    runs-on: ubuntu-26.04\n    steps:\n      - run: make test\n"
  write(root, ".github/workflows/ci.yml", source)
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "workflow"])
  let baseline = (run.text git -C $root rev-parse HEAD).trim()
  let policy = f"[[repository]]\nname = \"acme/demo\"\nbaseline = \"{baseline}\"\nworkflow = \"{baseline}\"\njob = \"test\"\ncheck = \"Test\"\nexcluded = [\"TODO.md\"]\n"
  write(base, "fleet/policy/ci-impact.toml", policy)
  write(base, "fleet/policy/actions.toml", "[actions.\"actions/checkout\"]\nchannel='v1'\nversion='v1'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n[actions.\"laputa-systems/buildlib/ci-filter\"]\nchannel='v0'\nversion='v0'\nsha='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n")
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    let changes = impact.plan(root, "acme/demo")?
    assert changes.len() == 2
    for item in changes { write(root, item.key, item.value) }
    assert impact.qualified(root, "acme/demo")?
    assert (impact.plan(root, "acme/demo")?).is_empty()
    git(root, ["add", "."])
    git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "generated"])
    write(root, "Makefile", "test:\n\tfalse\n")
    git(root, ["add", "."])
    git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "product"])
    assert impact.stale(root, "acme/demo")?
    let stale = ci.check(root, "acme/demo", [])?
    assert stale.len() == 1 and "re-review" in stale[0].message and ! stale[0].fixable
    let reviewed = (run.text git -C $root rev-parse HEAD).trim()
    write(base, "fleet/policy/ci-impact.toml", policy.replace(f"baseline = \"{baseline}\"", with: f"baseline = \"{reviewed}\""))
    let refreshed = impact.plan(root, "acme/demo")?
    assert refreshed.len() == 1
    write(root, ".github/workflows/ci.yml", refreshed.get(".github/workflows/ci.yml")?)
    assert impact.qualified(root, "acme/demo")?
    assert ! impact.stale(root, "acme/demo")?
    write(root, ".github/workflows/ci.yml", refreshed.get(".github/workflows/ci.yml")? + "\n# drift\n")
    assert (impact.plan(root, "acme/demo")?).is_empty()
    write(root, ".github/ci-changed-paths.txt", "@groups build\n* -\n")
    assert ! impact.qualified(root, "acme/demo")?
  }?
}

test impact_boundary_detects_product_inputs_with_reviewed_records [fs, process, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()? / "repo"
  setup(root)
  for item in ["docs/north-star.md", "docs/roadmap.md", "docs/stack.md", "fleet/catalog.toml"] { write(root, item, "before\n") }
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "baseline"])
  let baseline = (run.text git -C $root rev-parse HEAD).trim()
  for item in ["docs/north-star.md", "docs/roadmap.md", "docs/stack.md"] { write(root, item, "after\n") }
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "records"])
  let exclusions = [":(exclude)docs/north-star.md", ":(exclude)docs/roadmap.md", ":(exclude)docs/stack.md"]
  let clean = run.status git -C $root diff --quiet $baseline HEAD -- . @exclusions
  assert clean.ok
  write(root, "fleet/catalog.toml", "after\n")
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "product"])
  let dirty = run.status git -C $root diff --quiet $baseline HEAD -- . @exclusions
  assert ! dirty.ok
}
