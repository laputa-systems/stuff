##! Disposable buildlib policy and repair fixtures.
use buildlib_usage

const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const other = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const wheel = "laputa_buildlib-0.2.0-py3-none-any.whl"
const header = "version = 1\n[native]\nversion = '0.17.0'\nrevision = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee'\narchive = 'buildlib-xsh.zip'\nsha256 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\nsize = 123\n[artifact]\nwheel_version = '0.2.0'\nwheel_filename = 'laputa_buildlib-0.2.0-py3-none-any.whl'\nwheel_sha256 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n"
const enrolled = "[enrolled.'acme/tool']\nentrypoints = ['build.py']\nbootstrap = false\n"

proc write(root: Path, name: Str, source: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write(source)
}

proc check(root: Path, policy: Path) -> Result[List[finding.Finding], Error] {
  buildlib_usage.check(root, "acme/tool", policy, ["acme/tool"])
}

use finding

proc uv(hash: Str) -> Str {
  f"version = 1\n[[package]]\nname = \"laputa-buildlib\"\nversion = \"0.2.0\"\nwheels = [{{ url = \"https://example.invalid/{wheel}\", hash = \"sha256:{hash}\" }}]\n"
}

test enrolled_and_repair [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + enrolled)
  let root = base / "repo"
  root.mkdir()
  write(root, "build.py", "print(1)\n")
  write(root, "pyproject.toml", "[project]\ndependencies = ['laputa-buildlib>=0.1.0']\n")
  write(root, "uv.lock", uv(other))
  let before = check(root, policy)?
  assert before.len() == 2 and before[0].fixable and before[1].fixable
  let changes = buildlib_usage.plan(root, "acme/tool", policy)?
  assert changes.len() == 2 and "laputa-buildlib==0.2.0" in changes["pyproject.toml"]
  for {key: name, value: content} in changes { write(root, name, content) }
  assert check(root, policy)?.is_empty()
  assert buildlib_usage.plan(root, "acme/tool", policy)?.is_empty()
}

test bootstrap_and_entrypoint_refusals [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  let shim = "#!/bin/sh\n"
  let sum = bytes.from_text(shim).sha256().hex()
  policy.write(
    header + f"[artifact.bootstrap_sha256]\n'buildlib-run' = '{sum}'\n" + "[enrolled.'acme/tool']\nentrypoints = ['../escape', 'link']\nbootstrap = true\n",
  )
  write(base, "buildlib-bootstrap/buildlib-run", shim)
  let root = base / "repo"
  root.mkdir()
  (root / "link").symlink(to: base / "policy.toml")
  let rows = check(root, policy)?
  assert rows.len() == 4
  assert rows[0].fixable and "missing bootstrap shim" in rows[0].message
  assert "repository-relative" in rows[2].message and "symlink" in rows[3].message
  let changes = buildlib_usage.plan(root, "acme/tool", policy)?
  assert changes["bootstrap/buildlib-run"] == shim
}

test tasks_enrollment [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  let entry = "#!/bin/sh\nentry\n"
  let lock = "archive pinned\n"
  let entry_sum = bytes.from_text(entry).sha256().hex()
  let lock_sum = bytes.from_text(lock).sha256().hex()
  let approved = header + f"[artifact.bootstrap_sha256]\n'buildlib-tasks' = '{entry_sum}'\n'buildlib-tasks.lock' = '{lock_sum}'\n"
  let row = "[enrolled.'acme/tool']\nentrypoints = ['build.xsh']\n"
  policy.write(approved + row + "tasks = true\n")
  write(base, "buildlib-bootstrap/buildlib-tasks", entry)
  write(base, "buildlib-bootstrap/buildlib-tasks.lock", lock)
  let root = base / "repo"
  root.mkdir()
  write(root, "build.xsh", "x")
  write(root, "pyproject.toml", "[project]\ndependencies = []\n")
  write(root, "bootstrap/buildlib-tasks", entry)
  write(root, "bootstrap/buildlib-tasks.lock", "archive stale\n")
  let rows = check(root, policy)?
  assert rows.len() == 1 and rows[0].fixable and rows[0].file == "bootstrap/buildlib-tasks.lock"
  let changes = buildlib_usage.plan(root, "acme/tool", policy)?
  assert changes.len() == 1 and changes["bootstrap/buildlib-tasks.lock"] == lock
  write(root, "bootstrap/buildlib-tasks.lock", lock)
  assert check(root, policy)?.is_empty()
  (root / "bootstrap/buildlib-tasks").remove()
  let missing = check(root, policy)?
  assert missing.len() == 1 and "missing bootstrap shim bootstrap/buildlib-tasks" in missing[0].message
  policy.write(approved + row + "tasks = true\nbootstrap_directory = 'nested/bootstrap'\n")
  let moved = [item.message for item in check(root, policy)?]
  assert [line for line in moved if "missing bootstrap shim nested/bootstrap/buildlib-tasks" in line].len() == 2
  write(root, "nested/bootstrap/buildlib-tasks", entry)
  write(root, "nested/bootstrap/buildlib-tasks.lock", "archive stale\n")
  let nested = buildlib_usage.plan(root, "acme/tool", policy)?
  assert nested.len() == 1 and nested["nested/bootstrap/buildlib-tasks.lock"] == lock
  write(root, "nested/bootstrap/buildlib-tasks.lock", lock)
  assert check(root, policy)?.is_empty()
  for outside in ["'../bootstrap'", "'/bootstrap'", "''", "true"] {
    policy.write(approved + row + f"tasks = true\nbootstrap_directory = {outside}\n")
    let refused = [item.message for item in check(root, policy)?]
    assert "enrolled acme/tool bootstrap_directory must be a repository-relative path" in refused
  }

  policy.write(approved + row + "tasks = true\nbootstrap = true\n")
  let both = [item.message for item in check(root, policy)?]
  assert "enrolled acme/tool must declare either tasks = true or bootstrap, not both" in both
  policy.write(approved + row + "tasks = false\n")
  let neither = [item.message for item in check(root, policy)?]
  assert "enrolled acme/tool must declare bootstrap = true or false" in neither
}

test native_tasks_reject_the_legacy_wheel [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  let entry = "entry\n"
  let lock = "archive pinned\n"
  let entry_sum = bytes.from_text(entry).sha256().hex()
  let lock_sum = bytes.from_text(lock).sha256().hex()
  policy.write(header + f"[artifact.bootstrap_sha256]\n'buildlib-tasks' = '{entry_sum}'\n'buildlib-tasks.lock' = '{lock_sum}'\n" + "[enrolled.'acme/tool']\nentrypoints = ['build.xsh']\ntasks = true\n")
  write(base, "build.xsh", "x")
  write(base, "bootstrap/buildlib-tasks", entry)
  write(base, "bootstrap/buildlib-tasks.lock", lock)
  write(base, "pyproject.toml", "[project]\ndependencies = ['laputa-buildlib==0.2.0']\n")
  write(base, "uv.lock", uv(digest))
  write(base, "sources.lock.json", f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/{wheel}\",\"sha256\":\"{other}\"}}]}}")
  let rows = check(base, policy)?
  assert rows.len() == 3 and [item for item in rows if ! item.fixable].len() == 3
  assert buildlib_usage.plan(base, "acme/tool", policy)?.is_empty()
  write(base, "pyproject.toml", "[project]\ndependencies = []\n")
  write(base, "uv.lock", "version = 1\n")
  write(base, "sources.lock.json", f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/buildlib-xsh.zip\",\"sha256\":\"{other}\",\"size\":123}}]}}")
  assert check(base, policy)?.len() == 1
  write(base, "sources.lock.json", f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/buildlib-xsh.zip\",\"sha256\":\"{digest}\",\"size\":124}}]}}")
  assert check(base, policy)?.len() == 1
  write(base, "sources.lock.json", f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/other.zip\",\"sha256\":\"{digest}\",\"size\":123}}]}}")
  assert check(base, policy)?.len() == 1
  write(base, "sources.lock.json", f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/buildlib-xsh.zip\",\"sha256\":\"{digest}\",\"size\":123}}]}}")
  assert check(base, policy)?.is_empty()
  (base / "sources.lock.json").remove()
  (base / "sources.lock.json").symlink(to: policy)
  let refused = check(base, policy)?
  assert refused.len() == 1 and refused[0].kind == "operational"
}

test dispositions_and_policy_errors [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + "[assess.'acme/tool']\n")
  let info = check(base, policy)?
  assert info.len() == 1 and info[0].severity == "info" and "assessment pending" in info[0].message
  policy.write(header + "[exempt.'acme/tool']\nreason = 'native'\nreassess = 'when needed'\n")
  assert check(base, policy)?.is_empty()
  policy.write("version = 5\n")
  assert check(base, policy)?[0].kind == "operational"
}

test source_lock_and_symlink [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + enrolled)
  let root = base / "repo"
  root.mkdir()
  write(root, "build.py", "x")
  write(root, "pyproject.toml", "[project]\ndependencies = ['laputa-buildlib==0.2.0']\n")
  write(root, "uv.lock", uv(digest))
  write(
    root,
    "sources.lock.json",
    f"{{\"inputs\":[{{\"name\":\"laputa-buildlib\",\"url\":\"https://example.invalid/{wheel}\",\"sha256\":\"{other}\"}}]}}",
  )
  let before = check(root, policy)?
  assert before.len() == 1 and before[0].fixable
  let changes = buildlib_usage.plan(root, "acme/tool", policy)?
  write(root, "sources.lock.json", changes["sources.lock.json"])
  assert check(root, policy)?.is_empty()
  (root / "sources.lock.json").remove()
  (root / "sources.lock.json").symlink(to: policy)
  let rows = check(root, policy)?
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert buildlib_usage.plan(root, "acme/tool", policy)?.is_empty()
}

test workflow_adoption_and_stale_exemption [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + "[exempt.'acme/tool']\nreason = 'native'\nreassess = 'later'\n")
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  write(
    base,
    "actions.toml",
    f"[actions.'laputa-systems/buildlib']\nchannel = 'v0'\nversion = 'v0.3.1'\nsha = '{sha}'\n",
  )
  let root = base / "repo"
  root.mkdir()
  write(root, ".github/tools.lock.json", "{}")
  write(
    root,
    ".github/workflows/ci.yml",
    f"name: ci\non: [push]\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: laputa-systems/buildlib/setup@{sha}\n",
  )
  let rows = check(root, policy)?
  assert rows.len() == 1 and "stale exempt" in rows[0].message
  policy.write(header)
  assert check(root, policy)?.is_empty()
  write(
    root,
    ".github/workflows/ci.yml",
    "name: ci\non: [push]\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: laputa-systems/buildlib/setup@v0.3.1\n",
  )
  let missing = check(root, policy)?
  assert missing.len() == 1 and missing[0].code == "missing-lock-pin" and missing[0].line == 7 and missing[0].fixable
  write(root, ".github/workflows/ci.yml", "broken: [\n")
  let invalid = check(root, policy)?
  assert invalid.len() == 2 and invalid[0].kind == "operational"
}

test duplicate_missing_and_local_shim [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  let local = "locally approved\n"
  let sum = bytes.from_text(local).sha256().hex()
  policy.write(header + enrolled + "[assess.'acme/tool']\n")
  let duplicate = check(base, policy)?
  assert duplicate.len() == 1 and "classified more than once" in duplicate[0].message
  policy.write(
    header + "[enrolled.'acme/tool']\nentrypoints = ['build.py']\nbootstrap = true\n" + f"[enrolled.'acme/tool'.bootstrap_sha256]\n'buildlib-run' = '{sum}'\n",
  )
  write(base, "build.py", "x")
  write(base, "bootstrap/buildlib-run", local)
  let missing = check(base, policy)?
  assert missing.len() == 1 and "missing bootstrap shim bootstrap/python.lock" in missing[0].message
  assert ! missing[0].fixable and buildlib_usage.plan(base, "acme/tool", policy)?.is_empty()
}

test unsupported_rewrites_and_wrong_versions [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + enrolled)
  write(base, "build.py", "x")
  write(base, "pyproject.toml", "[project]\ndependencies = [\"laputa-buildlib>=0.1.0\"]\n")
  write(base, "uv.lock", uv(digest) + "\n[[package]]\nname = \"laputa-buildlib\"\nversion = \"0.1.0\"\n")
  let rows = check(base, policy)?
  assert rows.len() == 2 and rows[0].fixable and rows[1].fixable
  write(base, "pyproject.toml", "invalid [toml\n")
  let malformed = check(base, policy)?
  assert malformed[0].kind == "operational" and ! malformed[0].fixable
  assert "pyproject.toml" not in buildlib_usage.plan(base, "acme/tool", policy)?
}

test workflow_plan_locks_without_live_mutation [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "fleet/policy/buildlib.toml"
  policy.parent().mkdir()
  policy.write(header)
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  write(
    base,
    "fleet/policy/actions.toml",
    f"[actions.'laputa-systems/buildlib']\nchannel = 'v0'\nversion = 'v0.3.1'\nsha = '{sha}'\n",
  )
  let root = base / "repo"
  root.mkdir()
  write(root, ".github/tools.lock.json", "{}")
  let original = "name: ci\non: [push]\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: laputa-systems/buildlib/setup@v0.2.0\n"
  write(root, ".github/workflows/ci.yml", original)
  for arguments in [
    ["init", "-q"],
    ["add", "."],
    ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"],
  ] {
    let output = run.capture --text git -C $root @arguments
    assert output.status.ok
  }

  write(
    base,
    "fake.lock",
    f"version: v0.0.3\ndependencies:\n  laputa-systems/buildlib@v0.3.1:\n    commit: sha1-{sha}\nworkflows:\n  .github/workflows/ci.yml: [laputa-systems/buildlib@v0.3.1]\n",
  )
  write(
    base,
    "bin/gh",
    "#!/bin/sh\nif [ \"$*\" = 'auth token' ]; then echo token; exit 0; fi\ncat \"$FAKE_LOCK\" > .github/workflows/actions.lock\n",
  )
  (base / "bin/gh").chmod(0o755)
  (base / "scratch").mkdir()
  let overlay = {
    PATH: f"{base / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{base / "scratch"}",
    FAKE_LOCK: f"{base / "fake.lock"}",
    REPOMOD_CATALOG: f"{base / "fleet/catalog.toml"}",
  }
  let changes = env (overlay) { buildlib_usage.plan(root, "acme/tool", policy)? }?
  assert "@v0.3.1" in changes[".github/workflows/ci.yml"]
  assert "laputa-systems/buildlib@v0.3.1" in changes[".github/workflows/actions.lock"]
  assert (root / ".github/workflows/ci.yml").read_text()? == original
  assert ! (root / ".github/workflows/actions.lock").exists()?
  assert (base / "scratch").glob("*")?.is_empty()
}

test exemption_dates_and_unknown_order [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + "[exempt.'acme/tool']\nreason = 'native'\nreassess = '2000-02-30'\n")
  let bad = check(base, policy)?
  assert bad.len() == 1 and "not a valid date" in bad[0].message
  policy.write(header + "[exempt.'acme/tool']\nreason = 'native'\nreassess = '2000-02-29'\n")
  let expired = check(base, policy)?
  assert expired.len() == 1 and "expired on 2000-02-29" in expired[0].message
  policy.write(header + "[assess.'zz/one']\n[assess.'aa/two']\n")
  let unknown = check(base, policy)?
  assert unknown.len() == 3 and "zz/one" in unknown[0].message and "aa/two" in unknown[1].message
}

test requirement_whitespace_and_crlf [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = base / "policy.toml"
  policy.write(header + enrolled)
  write(base, "build.py", "x")
  write(
    base,
    "pyproject.toml",
    "[project]\r\ndependencies = ['laputa-buildlib[cli]  ==  0.2.0 ; python_version > \"3\"']\r\n",
  )
  write(base, "uv.lock", uv(other).replace("\n", with: "\r\n"))
  let before = check(base, policy)?
  assert before.len() == 1 and before[0].file == "uv.lock"
  let changes = buildlib_usage.plan(base, "acme/tool", policy)?
  assert "\r\n" in changes["uv.lock"] and changes["uv.lock"].replace("\r\n", with: "").find("\n") == null
}
