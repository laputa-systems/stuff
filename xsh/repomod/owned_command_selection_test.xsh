##! Owned-command workflow selection against offline fixture policies.
use fleet.intent
use jsonout
use owned_command_selection as rule
use tools_lock

const owned = "version = 1\nmaintainer = \"Tester\"\nprocedure = \"local\"\nowners = [\"laputa-systems\", \"joshuarli\"]\ninstall_manifest = \"state.json\"\n[not_applicable]\n[producers.\"laputa-systems/git-build\".commands]\ngit = { exempt = \"fixture\" }\n[producers.\"laputa-systems/python-build\".commands]\npython3 = { exempt = \"fixture\" }\n[producers.\"laputa-systems/node-build\".commands]\nnode = { exempt = \"fixture\" }\n[producers.\"joshuarli/gh\".commands]\ngh = { exempt = \"fixture\" }\n[producers.\"joshuarli/usr\"]\nbin = [\"bin\"]\n[producers.\"joshuarli/usr\".commands]\nbash = { exempt = \"fixture\" }\n"
const pins = "[actions.\"laputa-systems/buildlib\"]\nchannel = \"v0\"\nversion = \"v0.15.0\"\nsha = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n"
const tools = "version = 1\n[tools.git]\nrepository = \"laputa-systems/git-build\"\ntag = \"v1\"\nproduct = \"git\"\nversion = \"1\"\n[tools.git.assets.x86_64-unknown-linux-musl]\nname = \"git.tar\"\nsize = 1\nsha256 = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n[tools.cpython]\nrepository = \"laputa-systems/python-build\"\ntag = \"v1\"\nproduct = \"cpython\"\nversion = \"1\"\n[tools.cpython.assets.x86_64-unknown-linux-musl]\nname = \"python.tar\"\nsize = 1\nsha256 = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n[tools.node]\nrepository = \"laputa-systems/node-build\"\ntag = \"v1\"\nproduct = \"node\"\nversion = \"1\"\n[tools.node.assets.x86_64-unknown-linux-musl]\nname = \"node.tar\"\nsize = 1\nsha256 = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n"
const header = "on: pull_request\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n"
const checkout = "      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n"
const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit 0; fi
[ "$GH_ACTIONS_LOCK_REPO_ROOT" = "$PWD" ]
[ "$PWD" != "$FIXTURE_ROOT" ]
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""

proc write(root: Path, name: Str, value: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(value)
  Ok()
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text git -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok()
}

proc setup(base: Path, source: Str) {
  write(base, "fleet/policy/owned-tools.toml", owned)
  write(base, "fleet/policy/tools-lock.toml", tools)
  write(base, "fleet/policy/actions.toml", pins)
  write(base, "repo/.github/workflows/ci.yml", source)
  let root = base / "repo"
  git(root, ["init", "-q"])
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  let bin = base / "bin"
  bin.mkdir()
  (bin / "gh").write(fake_gh, mode: 0o755)
  write(
    base,
    "fake.lock",
    "version: v0.0.3\ndependencies:\n  laputa-systems/buildlib@v0.15.0:\n    commit: sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nworkflows:\n  .github/workflows/ci.yml: [laputa-systems/buildlib@v0.15.0]\n",
  )
  (base / "scratch").mkdir()
  Ok()
}

proc checked(base: Path, tags: List[Str] = []) -> Result[List[finding.Finding], Error] {
  let root = base / "repo"
  env ({
    REPOMOD_CATALOG: f"{base}/fleet/catalog.toml",
    TMPDIR: f"{base}/scratch",
    PATH: f"{base}/bin:/usr/bin:/bin",
    FAKE_LOCK: f"{base}/fake.lock",
    FIXTURE_ROOT: f"{root}",
  }) { rule.check(root, "owner/repo", tags)? }
}

use finding

proc planned(base: Path) -> Result[Map[Str, Str], Error] {
  let root = base / "repo"
  env ({
    REPOMOD_CATALOG: f"{base}/fleet/catalog.toml",
    TMPDIR: f"{base}/scratch",
    PATH: f"{base}/bin:/usr/bin:/bin",
    FAKE_LOCK: f"{base}/fake.lock",
    FIXTURE_ROOT: f"{root}",
  }) { rule.plan(root, "owner/repo", [])? }
}

test inserts_setup_and_lock_without_live_edits [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let source = header + checkout + "      # The tests\n      - run: git status\n      - run: python3 -V\n"
  setup(base, source)
  let before = checked(base)?
  assert before.len() == 2 and before[0].fixable and before[1].fixable
  assert before[0].message == "job 'verify' runs git before buildlib/setup selects the approved release from laputa-systems/git-build"
  assert before[1].message == "job 'verify' runs python3 before buildlib/setup selects the approved release from laputa-systems/python-build"
  let changes = planned(base)?
  assert changes.len() == 3
  # Python _analyze output for this exact offline fixture.
  assert bytes.from_text(changes[".github/workflows/ci.yml"]).sha256().hex() == "c7caf6a51ea6f7380abd2dc82283f52f8c2037a39e370deacaef54a4458c3f2d"
  assert bytes.from_text(changes[".github/tools.lock.json"]).sha256().hex() == "479c98fe3464b9542749070355f0f3cb96b5cfda381ba0ad30301ce52bd008da"
  let expected = "      - uses: laputa-systems/buildlib/setup@v0.15.0\n        with:\n          tools: cpython git\n          lock: .github/tools.lock.json\n      # The tests\n"
  assert expected in changes[".github/workflows/ci.yml"]
  assert (base / "repo/.github/workflows/ci.yml").read_text()? == source
  assert ! (base / "repo/.github/tools.lock.json").exists()?
  assert (base / "scratch").glob("*")?.is_empty()
  for change in changes { write(base / "repo", change.key, change.value) }
  assert checked(base)?.is_empty()
  assert planned(base)?.is_empty()
}

test rejects_unprovable_or_unpinned_workflows [fs, process, env, error] {
  for entry in [
    [
      header + "      - run: git status\n",
      "no unconditional actions/checkout",
    ],
    [
      header.replace("on: pull_request", with: "on: workflow_dispatch") + checkout + "      - run: git status\n",
      "does not run on pull_request",
    ],
    [
      header.replace("runs-on: ubuntu-26.04", with: "runs-on: ubuntu-latest") + checkout + "      - run: git status\n",
      "runs-on is not one literal runner",
    ],
    [
      header.replace("  verify:\n", with: "  verify:\n    if: false\n") + checkout + "      - run: git status\n",
      "job is conditional",
    ],
    [
      header + checkout + "      - run: gh pr list\n",
      "buildlib has no gh tool",
    ],
  ] {
    let temp = fs.tempdir()?
    defer { temp.close() }
    let base = temp.host_path()?
    setup(base, entry[0])
    let rows = checked(base)?
    assert rows.len() == 1 and ! rows[0].fixable and entry[1] in rows[0].message, entry[1]
    assert planned(base)?.is_empty()
  }
}

test selected_pinned_setup_and_command_scanning [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let source = header + "      - uses: laputa-systems/buildlib/setup@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        with:\n          tools: git cpython\n          lock: .github/tools.lock.json\n      - run: |\n          env FOO=bar git status\n          python3 -V\n          echo 'git status'\n          ./git --help\n          bash -c true\n"
  setup(base, source)
  let approved = tools_lock.read_policy(base / "fleet/policy/tools-lock.toml")?
  let document: intent.Object = {schema: 1, tools: approved}
  write(base / "repo", ".github/tools.lock.json", jsonout.sorted_value(document, 0)? + "\n")
  assert checked(base)?.is_empty()
}

test malformed_workflow_refuses_other_changes [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  setup(base, header + checkout + "      - run: git status\n")
  write(base / "repo", ".github/workflows/broken.yml", "jobs: [\n")
  let rows = checked(base)?
  assert rows.len() == 2 and rows[0].kind == "operational"
  assert ! rows[1].fixable and "refuses to plan any change" in rows[1].message
  assert planned(base)?.is_empty()
}

test extends_existing_setup_and_normalizes_action_pin [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let old = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let source = header + checkout + f"      - uses: laputa-systems/buildlib/setup@{old} # v0.1.0\n        with:\n          tools: cpython\n          lock: .github/tools.lock.json\n      - run: git status\n"
  setup(base, source)
  let rows = checked(base)?
  assert rows.len() == 1 and rows[0].fixable
  let changes = planned(base)?
  assert "laputa-systems/buildlib/setup@v0.15.0" in changes[".github/workflows/ci.yml"]
  assert "tools: cpython git\n" in changes[".github/workflows/ci.yml"]
  assert "v0.1.0" not in changes[".github/workflows/ci.yml"]
}

test refuses_conflicting_locks_aliases_and_path_filters [fs, process, env, error] {
  for entry in [
    [
      "on:\n  pull_request:\n    paths: ['src/**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters skip",
    ],
    [
      "on:\n  pull_request:\n    paths-ignore: ['.github/**/[x-b!a&]*']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters skip",
    ],
    [
      "on:\n  pull_request:\n    paths-ignore: ['.github/**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters skip",
    ],
    [
      "on:\n  pull_request:\n    paths: ['.github/[^x]**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters skip",
    ],
    [
      "on:\n  pull_request:\n    paths: ['/.github/**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters skip",
    ],
    [
      "on:\n  pull_request:\n    paths: ['!src/**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n",
      "path filters cannot be evaluated",
    ],
    [
      header + checkout + "      - run: git status\n        env: &shared {X: 1}\n",
      "cannot be rewritten safely",
    ],
    [
      header + checkout + "      - uses: laputa-systems/buildlib/setup@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        if: false\n        with:\n          tools: git\n          lock: .github/tools.lock.json\n      - run: git status\n",
      "conditional, invalid",
    ],
  ] {
    let temp = fs.tempdir()?
    defer { temp.close() }
    let base = temp.host_path()?
    setup(base, entry[0])
    let rows = checked(base)?
    assert rows.len() == 1 and ! rows[0].fixable and entry[1] in rows[0].message, entry[1]
    assert planned(base)?.is_empty()
  }

  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  setup(base, header + checkout + "      - run: git status\n")
  let approved = tools_lock.read_policy(base / "fleet/policy/tools-lock.toml")?
  var pin = approved.get("git")?.require(intent.Object)?
  pin = pin.set("tag", "other")
  let document: intent.Object = {schema: 1, tools: {git: pin}}
  write(base / "repo", ".github/tools.lock.json", jsonout.sorted_value(document, 0)? + "\n")
  let rows = checked(base)?
  assert rows.len() == 1 and ! rows[0].fixable and "pins another git release" in rows[0].message
  assert planned(base)?.is_empty()
}

test permits_workflow_path_globs_and_preserves_crlf [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let source = ("on:\n  pull_request:\n    paths: ['.github/**']\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + checkout + "      - run: git status\n").replace(
    "\n",
    with: "\r\n",
  )
  setup(base, source)
  let rows = checked(base)?
  assert rows.len() == 1 and rows[0].fixable
  let changes = planned(base)?
  assert "tools: git\r\n" in changes[".github/workflows/ci.yml"]
  assert "\n" not in changes[".github/workflows/ci.yml"].replace("\r\n", with: "")
}

test rejects_missing_runner_asset_and_late_setup [fs, process, env, error] {
  for entry in [
    [
      header.replace("ubuntu-26.04", with: "ubuntu-26.04-arm") + checkout + "      - run: git status\n",
      "no aarch64-unknown-linux-musl asset",
    ],
    [
      header + checkout + "      - run: git status\n      - uses: laputa-systems/buildlib/setup@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        with:\n          tools: git\n          lock: .github/tools.lock.json\n",
      "setup step runs after the command",
    ],
    [
      header + checkout + "      - uses: laputa-systems/buildlib/setup@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        with:\n          tools: git\n          lock: tools.lock.json\n      - run: git status\n",
      "reads tools.lock.json, not .github/tools.lock.json",
    ],
  ] {
    let temp = fs.tempdir()?
    defer { temp.close() }
    let base = temp.host_path()?
    setup(base, entry[0])
    let rows = checked(base)?
    assert rows.len() == 1 and ! rows[0].fixable and entry[1] in rows[0].message, entry[1]
    assert planned(base)?.is_empty()
  }
}

test unrelated_workflow_and_heredoc_do_not_trigger [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  setup(base, header + "      - run: |\n          cat <<END\n          git status\n          END\n")
  assert checked(base)?.is_empty()
  assert planned(base)?.is_empty()
}

test node_is_manual_after_a_javascript_package_install [fs, process, env, error] {
  for entry in [
    {steps: "      - run: pnpm install --frozen-lockfile\n      - run: node -v\n", fixable: false},
    {steps: "      - run: node -v\n      - run: |\n          cd web && npm ci\n", fixable: false},
    {steps: "      - run: pnpm --dir web run build\n      - run: node -v\n", fixable: true},
  ] {
    let temp = fs.tempdir()?
    defer { temp.close() }
    let base = temp.host_path()?
    setup(base, header + checkout + entry.steps)
    let rows = checked(base)?
    assert rows.len() == 1 and rows[0].fixable == entry.fixable, entry.steps
    assert entry.fixable or "installs JavaScript packages" in rows[0].message, entry.steps
    assert planned(base)?.is_empty() != entry.fixable, entry.steps
  }
}

test buildlib_local_setup_counts_but_cannot_be_autofixed [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let setup_step = "      - uses: ./setup\n        with:\n          tools: git\n          lock: .github/tools.lock.json\n"
  setup(base, header + setup_step + "      - run: git status\n")
  let approved = tools_lock.read_policy(base / "fleet/policy/tools-lock.toml")?
  let document: intent.Object = {schema: 1, tools: approved}
  write(base / "repo", ".github/tools.lock.json", jsonout.sorted_value(document, 0)? + "\n")
  let root = base / "repo"
  let initial = env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    rule.check(root, "laputa-systems/buildlib", [])?
  }?
  assert initial.is_empty()
  write(root, ".github/workflows/ci.yml", header + "      - run: git status\n")
  let rows = env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) { rule.check(root, "laputa-systems/buildlib", [])? }?
  assert rows.len() == 1 and ! rows[0].fixable and "buildlib's own workflows" in rows[0].message
}
