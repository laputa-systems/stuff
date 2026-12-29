##! Pull request test workflow checks and isolated plans.
use ci_impact as impact
use ci_workflow as ci

const prefix = "on:\n  pull_request:\njobs:\n  ci:\n    runs-on: ubuntu-26.04-arm\n    steps:\n"
const impact_source = "name: ci\non: [pull_request, push]\njobs:\n  test:\n    name: Test\n    runs-on: ubuntu-26.04\n    steps:\n      - uses: actions/checkout@v1\n        with:\n          persist-credentials: false\n      - run: make test\n"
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

pure impact_render(source: Str) {
  impact.render(source, "test", "Test", ["TODO.md", "docs/roadmap.md"], "laputa-systems/buildlib/ci-filter@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "actions/checkout@v1")
}

test impact_preserves_required_check_and_fails_closed [error] {
  let result = impact_render(impact_source)?
  assert "  test:\n    name: Test\n" in result
  assert r"""  impact-test:
    name: Test (full)
    needs: changes
    if: ${{ needs.changes.outputs.build != 'false' }}
""" in result
  assert "needs: [changes, impact-test]" in result
  assert r"skippable: ${{ needs.changes.result == 'success' && needs.changes.outputs.build == 'false' && 'impact-test' || '' }}" in result
  assert impact_render(impact_source.replace("  test:\n", with: "  test:\n    if: false\n")) is Err(_)
}

test impact_full_job_runs_without_the_excluded_files [error] {
  let result = impact_render(impact_source)?
  assert "persist-credentials: false\n      - name: Remove the files that cannot select this job\n        run: rm -f -- TODO.md docs/roadmap.md\n      - run: make test\n" in result
  let checkout = "      - uses: actions/checkout@v1\n"
  assert impact_render(impact_source.replace(checkout, with: "      - run: cat TODO.md\n" + checkout)) is Err(_)
  assert impact_render(impact_source + checkout) is Err(_)
  assert impact_render(impact_source.replace("persist-credentials: false", with: "path: source")) is Err(_)
}

test impact_rejects_paths_unsafe_in_a_shell_command [error] {
  for path in ["TODO.md;true", "$" + "(id)", "a b", "../x", "docs/./x", "/etc/x", "docs/*.md", "", "work", "work/tickets/x.json"] {
    assert impact.render(impact_source, "test", "Test", [path], "filter@v1", "actions/checkout@v1") is Err(_), path
  }
  assert impact.render(impact_source, "test", "Test", [], "filter@v1", "actions/checkout@v1") is Err(_)
  assert impact.render(impact_source.replace("  test:", with: "  changes:"), "changes", "Test", ["TODO.md"], "filter@v1", "actions/checkout@v1") is Err(_)
}

test impact_rejects_ambiguous_scopes_and_linked_workflows [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = base / "repo"
  setup(root)
  let entry = "[[repository]]\nname = \"acme/demo\"\nworkflow = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\njob = \"test\"\ncheck = \"Test\"\nexcluded = [\"TODO.md\"]\n"
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    for policy in [entry + entry, entry.replace("aaaaaaaa\"", with: "main\"")] {
      write(base, "fleet/policy/ci-impact.toml", policy)
      assert impact.scope("acme/demo") is Err(_)
    }
    write(base, "fleet/policy/ci-impact.toml", entry)
    write(base, "elsewhere/ci.yml", impact_source)
    (root / ".github").mkdir()
    (root / ".github/workflows").symlink(to: base / "elsewhere")
    let linked = impact.plan(root, "acme/demo")
    assert linked is Err(_)
    if let Err(problem) = linked { assert "unsafe CI path" in problem.message, problem.message }
  }?
}

test impact_plan_replays_and_rejects_gate_drift [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = base / "repo"
  setup(root)
  write(root, ".github/workflows/ci.yml", impact_source)
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "workflow"])
  let reviewed = (run.text git -C $root rev-parse HEAD).trim()
  write(base, "fleet/policy/ci-impact.toml", f"[[repository]]\nname = \"acme/demo\"\nworkflow = \"{reviewed}\"\njob = \"test\"\ncheck = \"Test\"\nexcluded = [\"TODO.md\"]\n")
  write(base, "fleet/policy/actions.toml", "[actions.\"actions/checkout\"]\nchannel='v1'\nversion='v1'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n[actions.\"laputa-systems/buildlib/ci-filter\"]\nchannel='v0'\nversion='v0'\nsha='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n")
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    let changes = impact.plan(root, "acme/demo")?
    assert changes.len() == 2
    for item in changes { write(root, item.key, item.value) }
    assert impact.qualified(root, "acme/demo")?
    assert (impact.plan(root, "acme/demo")?).is_empty()
    write(root, "Makefile", "test:\n\tfalse\n")
    git(root, ["add", "."])
    git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "product"])
    assert (ci.check(root, "acme/demo", [])?).is_empty()
    write(root, ".github/workflows/ci.yml", changes.get(".github/workflows/ci.yml")? + "\n# drift\n")
    assert (impact.plan(root, "acme/demo")?).is_empty()
    let drift = ci.check(root, "acme/demo", [])?
    assert drift.len() == 1 and "requalify" in drift[0].message and ! drift[0].fixable
    write(root, ".github/workflows/ci.yml", changes.get(".github/workflows/ci.yml")?)
    write(root, ".github/ci-changed-paths.txt", "@groups build\n* -\n")
    assert ! impact.qualified(root, "acme/demo")?
  }?
}
