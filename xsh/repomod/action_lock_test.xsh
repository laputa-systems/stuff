##! Approved action policy and lockfile coverage.

use action_lock
use actions_pins

const approved = """
  [actions."actions/checkout"]
  channel = "v4"
  version = "v4.4.0"
  sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  [actions."dtolnay/rust-toolchain"]
  channel = "v1"
  version = "v1.2"
  sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  """
const lock = """
  version: v0.0.3
  dependencies:
    actions/checkout@v4.4.0:
      commit: sha1-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
    dtolnay/rust-toolchain@v1.2:
      commit: sha1-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  workflows:
    .github/workflows/ci.yml:
      - actions/checkout@v4.4.0
      - dtolnay/rust-toolchain@v1.2
  """

proc write(root: Path, relative: Str, source: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(source)
  Ok()
}

test parse_references_and_policy {
  assert action_lock.parse_action_ref(42, true) == null
  for raw in [
    r"$/owner/action@local",
    "./action@v1",
    "docker://image@v1",
    r"actions/checkout@${{ env.VERSION }}",
    "owner/action",
    "owner/action@",
    "owner/action@x y",
    "é/action@v1",
  ] {
    assert action_lock.parse_action_ref(raw, true) == null, raw
  }

  guard let parsed = action_lock.parse_action_ref("Actions/Checkout/sub/path@v4.4.0", true) else {
    fail "invalid reference"
  }
  assert parsed.name == "Actions/Checkout/sub/path" and parsed.ref == "v4.4.0"
  assert action_lock.action_name(parsed) == "actions/checkout"
  assert action_lock.lock_key(parsed) == "actions/checkout@v4.4.0"
  assert action_lock.parse_action_ref("owner/action@v1\u{a0}tag", true) != null
  assert action_lock.parse_action_ref("owner/action@v1\n", true) == null
  let pins = actions_pins.parse(approved)?
  let release = pins.get("actions/checkout")?
  let moving = pins.get("dtolnay/rust-toolchain")?
  let unicode = actions_pins.parse(
    "[actions.\"Straße/Tool\"]\nchannel='v1'\nversion='v1'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n",
  )?
  assert "strasse/tool" in unicode
  assert actions_pins.lock_policy(release) == "release-tag"
  assert actions_pins.lock_policy(moving) == "inline-sha"
  assert action_lock.pinned(parsed, release) == "Actions/Checkout/sub/path@v4.4.0"
  let inline = action_lock.ActionRef(name: parsed.name, ref: parsed.ref, lockable: false)
  assert action_lock.pinned(inline, release) == "Actions/Checkout/sub/path@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert actions_pins.action_ref("dtolnay/rust-toolchain", moving, true) == "dtolnay/rust-toolchain@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
}

test approved_tags_inline_and_mismatches [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "actions.toml", approved)
  write(root, ".github/workflows/actions.lock", lock)
  let pins = action_lock.read(root, root / "actions.toml")?
  let path = ".github/workflows/ci.yml"
  guard let valid = action_lock.parse_action_ref("actions/checkout@v4.4.0", true) else { fail "invalid reference" }
  assert action_lock.issue(pins, valid, path) == null
  assert action_lock.approves_step(pins, "actions/checkout@v4.4.0", "actions/checkout", path)
  assert ! action_lock.approves_step(pins, "actions/checkout@v4.4.0", "actions/checkout", "other.yml")
  assert action_lock.direct_keys(pins.lock) == set.from(["actions/checkout@v4.4.0", "dtolnay/rust-toolchain@v1.2"])
  guard let inline = action_lock.parse_action_ref("actions/checkout@AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", false) else {
    fail "invalid reference"
  }
  assert action_lock.issue(pins, inline, path) == null
  let missing = action_lock.issue(pins, valid, "other.yml")
  assert missing != null and missing.kind == "missing-lock-pin" and "has no lock pin" in missing.message
  guard let wrong = action_lock.parse_action_ref("actions/checkout@cccccccccccccccccccccccccccccccccccccccc", true) else {
    fail "invalid reference"
  }
  let mismatch = action_lock.issue(pins, wrong, path)
  assert mismatch != null and mismatch.kind == "mismatched-pin" and "expected approved SHA" in mismatch.message
  guard let unknown = action_lock.parse_action_ref("unknown/action@v1", true) else { fail "invalid reference" }
  let unavailable = action_lock.issue(pins, unknown, path)
  assert unavailable != null and unavailable.kind == "unknown-action"
  guard let moving = action_lock.parse_action_ref("dtolnay/rust-toolchain@v1.2", true) else { fail "invalid reference" }
  let issue = action_lock.issue(pins, moving, path)
  assert issue != null and issue.kind == "missing-lock-pin" and "requires an inline SHA" in issue.message
  guard let nested = action_lock.parse_action_ref("actions/checkout@v4.4.0", false) else { fail "invalid reference" }
  guard let nested_issue = action_lock.issue(pins, nested, path) else { fail "missing issue" }
  assert nested_issue.message == "actions/checkout@v4.4.0 requires an inline SHA"
}

test absent_malformed_and_unsafe_lock [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let empty = action_lock.read_lock(root)?
  assert empty.commits.is_empty() and empty.workflows.is_empty()
  for source in [
    "version: v0.0.2\n",
    "version: v0.0.3\ndependencies: []\n",
    "version: v0.0.3\ndependencies:\n  a/b@v1: {commit: sha1-bad}\n",
    "version: v0.0.3\nworkflows:\n  ci.yml: [missing]\n",
    "version: v0.0.3\nworkflows:\n  ci.yml: invalid\n",
    "version: [\n",
  ] {
    write(root, ".github/workflows/actions.lock", source)
    let result = action_lock.read_lock(root)
    assert result is Err(_), source
    if let Err(problem) = result { assert problem.message.starts_with("cannot read .github/workflows/actions.lock:") }
  }

  let lockfile = root / ".github/workflows/actions.lock"
  lockfile.unlink()
  let outside = root / "outside"
  outside.write_atomic(lock)
  let link = run.capture --text ln -s $outside $lockfile
  assert link.status.ok
  let linked = action_lock.read_lock(root)
  assert linked is Err(_)
  if let Err(problem) = linked { assert "symlink" in problem.message }
}

test lock_entry_diagnostics_and_coverage_are_exact [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let path = ".github/workflows/actions.lock"
  write(root, path, "version: v0.0.3\ndependencies: {}\nworkflows:\n  ci.yml: [17]\n")
  let invalid = action_lock.read_lock(root)
  assert invalid is Err(_)
  if let Err(problem) = invalid {
    assert problem.message == "cannot read .github/workflows/actions.lock: invalid dependency in 'ci.yml': 17"
  }

  let altered = lock.replace(
    "sha1-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
    with: "sha1-cccccccccccccccccccccccccccccccccccccccc",
  )
  write(root, path, altered)
  let pins: action_lock.ActionPins = action_lock.ActionPins(
    pins: actions_pins.parse(approved)?,
    lock: action_lock.read_lock(root)?,
  )
  guard let reference = action_lock.parse_action_ref("actions/checkout@v4.4.0", true) else { fail "invalid reference" }
  guard let issue = action_lock.issue(pins, reference, ".github/workflows/ci.yml") else { fail "missing mismatch" }
  assert issue.kind == "mismatched-pin"
  assert issue.message == "actions/checkout@v4.4.0 resolves to cccccccccccccccccccccccccccccccccccccccc, expected approved SHA aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
}

test policy_failure_and_empty_lock [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  assert action_lock.read(root, root / "missing.toml") is Err(_)
  write(root, "actions.toml", "[actions]\nbroken = 1\n")
  let invalid = action_lock.read(root, root / "actions.toml")
  assert invalid is Err(_)
  if let Err(problem) = invalid { assert problem.message == "actions.toml contains an invalid action entry" }
  write(root, "actions.toml", approved)
  let pins = action_lock.read(root, root / "actions.toml")?
  assert pins.lock.workflows.is_empty() and pins.pins.len() == 2
}

test reviewed_subaction_pin_is_exact [error] {
  let source = "[actions.\"laputa-systems/buildlib\"]\nchannel='v0'\nversion='v0.17.0'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n[actions.\"laputa-systems/buildlib/ci-filter\"]\nchannel='v0'\nversion='v0'\nsha='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n"
  let pins = action_lock.ActionPins(pins: actions_pins.parse(source)?, lock: action_lock.ActionLock(commits: {}, workflows: {}))
  let filter = action_lock.ActionRef(name: "laputa-systems/buildlib/ci-filter", ref: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", lockable: true)
  assert action_lock.issue(pins, filter, "ci.yml") == null
  let wrong = action_lock.ActionRef(name: filter.name, ref: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", lockable: true)
  assert action_lock.issue(pins, wrong, "ci.yml") != null
  let other = action_lock.ActionRef(name: "laputa-systems/buildlib/setup", ref: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", lockable: true)
  assert action_lock.issue(pins, other, "ci.yml") != null
}
