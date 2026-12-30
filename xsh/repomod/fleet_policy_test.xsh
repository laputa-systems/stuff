##! Verify the enrollment, generated workflow and event-base comparison on a consumer.
use actions_pins
use dependency_convergence
use fleet.work_reader
use fleet_policy
use stdlib.git
use workflows

const repo = "laputa-systems/freight"
const path = ".github/workflows/fleet-policy.yml"

proc init(root: Path) {
  root.mkdir()
  let initialized = run.capture --text git -C $root init -q
  assert initialized.status.ok
  let branch = run.capture --text git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
  assert branch.status.ok
}

proc in_repository(root: Path, args: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text git -C $root -c user.name=test -c "user.email=test@example.invalid" @args
  fail result.stderr unless result.status.ok
  Ok(result.stdout.trim())
}

test install_one_pinned_check_and_detect_drift [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "consumer"
  init(root)
  assert fleet_policy.check(root, repo, true)?.is_empty()
  assert fleet_policy.check(root, "acme/other", false)?.is_empty()
  assert fleet_policy.check(root, repo, false)?[0].fixable
  let files = fleet_policy.plan(root, repo, false)?
  assert files.len() == 1
  let source = files.get(path)?
  let revision = git.commit_id(p".", "HEAD")?
  assert f"ref: {work_reader.reader_commit}" in source and "FLEET_WORK_READER_PATH:" in source
  assert f"ref: {revision}" in source and "branches: [master]" in source
  assert r"ref: ${{ github.sha }}" in source and r"github.event.pull_request.base.sha || github.event.before" in source
  let file = root / path
  file.parent().mkdir()
  file.write(source)
  assert workflows.fork_names(root, repo)?.is_empty()
  assert fleet_policy.check(root, repo, false)?.is_empty()
  assert fleet_policy.plan(root, repo, false) is Err(_)
  for changed in [
    source.replace("contents: read", with: "contents: write"),
    source.replace(revision, with: "main"),
    source.replace(work_reader.reader_commit, with: "main"),
    source.replace(revision, with: "0000000000000000000000000000000000000000"),
    source.replace("  pull_request:", with: "  workflow_dispatch:"),
    source.replace("  fleet-policy:", with: "  fleet-policy:\n    if: false"),
  ] {
    file.write(changed)
    let found = fleet_policy.check(root, repo, false)?
    assert found.len() == 1 and ! found[0].fixable
    assert fleet_policy.plan(root, repo, false) is Err(_)
  }
}

test locked_consumer_requires_coverage_and_the_approved_commit [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "consumer"
  init(root)
  let pin = actions_pins.parse(p"fleet/policy/actions.toml".read_text()?)?.get("actions/checkout")?
  let source = fleet_policy.plan(root, repo, false)?.get(path)?.replace(pin.sha, with: pin.version)
  let dir = (root / path).parent()
  dir.mkdir()
  (root / path).write(source)
  let lock = dir / "actions.lock"
  let key = f"actions/checkout@{pin.version}"
  let data = f"version: v0.0.3\nworkflows:\n  {path}: ['{key}']\ndependencies:\n  '{key}':\n    commit: sha1-{pin.sha}\n"
  lock.write(data)
  assert fleet_policy.check(root, repo, false)?.is_empty()
  for bad in [data.replace(path, with: ".github/workflows/ci.yml"), data.replace(pin.sha, with: "0000000000000000000000000000000000000000")] {
    lock.write(bad)
    assert fleet_policy.check(root, repo, false)?[0].file == ".github/workflows/actions.lock"
  }
}

test refuse_conflicting_job [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "consumer"
  init(root)
  let other = root / ".github/workflows/ci.yml"
  other.parent().mkdir()
  other.write("jobs:\n  alternate:\n    name: fleet-policy\n")
  assert ! fleet_policy.check(root, repo, false)?[0].fixable
  assert fleet_policy.plan(root, repo, false) is Err(_)
}

test reserve_policy_name_across_workflows [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "consumer"
  init(root)
  let source = fleet_policy.plan(root, repo, false)?.get(path)?
  let policy = root / path
  policy.parent().mkdir()
  policy.write(source)
  let other = root / ".github/workflows/build.yaml"
  for job in [
    "  'fleet-policy': {runs-on: ubuntu-latest}",
    "  build: {name: fleet-policy, runs-on: ubuntu-latest}",
    "  build: {name: fleet-policy, strategy: {matrix: " + r"'${{ fromJSON(inputs.matrix) }}'" + "}}",
    r"""  build:
    name: ${{ matrix.label }}
    strategy:
      matrix:
        label: [build, fleet-policy]""",
  ] {
    other.write("jobs:\n" + job + "\n")
    let rows = fleet_policy.check(root, repo, false)?
    assert rows.len() == 1 and rows[0].file == ".github/workflows/build.yaml" and ! rows[0].fixable
  }
  other.write("jobs:\n  build:\n    steps:\n      - name: fleet-policy\n        run: echo ok\n")
  assert fleet_policy.check(root, repo, false)?.is_empty()
}

test new_consumer_compares_against_its_actual_base [fs, process, env, error] { |ctx|
  let prior = ctx.temp_root / "previous"
  let root = ctx.temp_root / "current"
  for directory in [prior, root] {
    init(directory)
    (directory / "old.py").write("print(1)\n")
    let added = run.capture --text git -C $directory add old.py
    assert added.status.ok
  }
  let files = fleet_policy.plan(root, repo, false)?
  (root / path).parent().mkdir()
  (root / path).write(files.get(path)?)
  let added = run.capture --text git -C $root add $path
  assert added.status.ok
  let rows = dependency_convergence.source_regressions(repo, prior, root)?
  assert rows.is_empty(), [row.message for row in rows].join(", ")
  (root / "new.py").write("print(2)\n")
  let extra = run.capture --text git -C $root add new.py
  assert extra.status.ok
  assert dependency_convergence.source_regressions(repo, prior, root)?[0].file == "new.py"
}

test raise_a_pin_older_than_the_minimum [fs, process, env, error] { |ctx|
  let stuff = ctx.temp_root / "stuff"
  (stuff / "fleet").mkdir()
  let _ = fs.copy_tree(p"fleet/policy", stuff / "fleet/policy")?
  (stuff / "xsh/fleet").mkdir()
  (stuff / "xsh/fleet/work_reader.xsh").write(p"xsh/fleet/work_reader.xsh".read_text()?)
  let _ = in_repository(stuff, ["init", "-q"])?
  let revisions = collect {
    for name in ["old", "minimum", "newer"] {
      (stuff / name).write(name)
      let _ = in_repository(stuff, ["add", "."])?
      let _ = in_repository(stuff, ["commit", "-qm", name])?
      yield in_repository(stuff, ["rev-parse", "HEAD"])?
    }
  }
  (stuff / "fleet/policy/fleet-policy.minimum").write(revisions[1] + "\n")
  let root = ctx.temp_root / "consumer"
  init(root)
  let file = root / path
  file.parent().mkdir()
  env ({REPOMOD_CATALOG: f"{stuff}/fleet/catalog.toml"}) {
    let current = fleet_policy.plan(root, repo, false)?.get(path)?
    assert f"ref: {revisions[2]}" in current
    for revision in revisions[1..] {
      file.write(current.replace(revisions[2], with: revision))
      assert fleet_policy.check(root, repo, false)?.is_empty()
    }
    file.write(current.replace(revisions[2], with: revisions[0]))
    let rows = fleet_policy.check(root, repo, false)?
    assert rows.len() == 1 and rows[0].fixable and "older than" in rows[0].message
    assert fleet_policy.plan(root, repo, false)?.get(path)? == current
    for bad in ["main", "0000000000000000000000000000000000000000"] {
      (stuff / "fleet/policy/fleet-policy.minimum").write(bad + "\n")
      assert try { fleet_policy.check(root, repo, false)? } is Err(_), bad
    }

    # A pin stays upgradable after the template, the checkout action or the reader moves.
    (stuff / "fleet/policy/fleet-policy.minimum").write(revisions[1] + "\n")
    let template = stuff / "fleet/policy/fleet-policy.yml"
    template.write(template.read_text()?.replace("timeout-minutes: 10", with: "timeout-minutes: 12"))
    let _ = in_repository(stuff, ["commit", "-qam", "template"])?
    for revision in revisions {
      let drifted = current.replace(revisions[2], with: revision)
      file.write(drifted)
      let moved = fleet_policy.check(root, repo, false)?
      assert moved.len() == 1 and moved[0].fixable, revision
      assert "timeout-minutes: 12" in fleet_policy.plan(root, repo, false)?.get(path)?
      file.write(drifted.replace("contents: read", with: "contents: write"))
      assert ! fleet_policy.check(root, repo, false)?[0].fixable
    }
  }
}

test upgrade_only_the_exact_pre_reader_workflow [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "consumer"
  init(root)
  let file = root / path
  file.parent().mkdir()
  let revision = git.commit_id(p".", "HEAD")?
  let pin = actions_pins.parse(p"fleet/policy/actions.toml".read_text()?)?.get("actions/checkout")?
  let old = p"fleet/policy/fleet-policy.pre-reader".read_text()?.replace("DEFAULT_BRANCH", with: "master").replace("STUFF_REVISION", with: revision).replace("CHECKOUT_REVISION", with: pin.sha)
  file.write(old)
  assert fleet_policy.check(root, repo, false)?[0].fixable
  let current = fleet_policy.plan(root, repo, false)?.get(path)?
  assert "FLEET_WORK_READER_PATH:" in current
  assert f"ref: {revision}" in current and f"ref: {work_reader.reader_commit}" in current
  file.write(current)
  assert fleet_policy.check(root, repo, false)?.is_empty()
  for changed in [
    old.replace("contents: read", with: "contents: write"),
    old.replace(revision, with: "0000000000000000000000000000000000000000"),
    old.replace("branches: [master]", with: "branches: [main]"),
  ] {
    file.write(changed)
    assert ! fleet_policy.check(root, repo, false)?[0].fixable
    assert fleet_policy.plan(root, repo, false) is Err(_)
  }
  let key = f"actions/checkout@{pin.version}"
  let lock = file.parent() / "actions.lock"
  file.write(old.replace(pin.sha, with: pin.version))
  let data = f"version: v0.0.3\nworkflows:\n  {path}: ['{key}']\ndependencies:\n  '{key}':\n    commit: sha1-{pin.sha}\n"
  lock.write(data)
  assert fleet_policy.check(root, repo, false)?[0].fixable
  lock.write(data.replace(pin.sha, with: "0000000000000000000000000000000000000000"))
  assert ! fleet_policy.check(root, repo, false)?[0].fixable
  assert fleet_policy.plan(root, repo, false) is Err(_)
}
