##! Offline lock refresh fixtures and safety checks.
use python_lock

type Fixture = {root: Path, bin: Path}

proc fixture(base: Path, script: Str) -> Result[Fixture, Error] {
  let root = base / "project"
  let bin = base / "bin"
  root.mkdir()
  bin.mkdir()
  (root / "pyproject.toml").write("old project\n")
  (root / ".python-version").write("3.14\n")
  (root / "uv.lock").write("old lock\n")
  let executable = bin / "uv"
  executable.write("#!/bin/sh\n" + script, mode: 0o755)
  Ok(Fixture(root:, bin:))
}

proc no_scratch(root: Path) -> Result[Bool, Error] {
  Ok((fs.children(root / ".work/tmp")? |> collect()).is_empty())
}

test disposable_copy_and_arguments [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let script = """
    [ "$*" = 'lock --upgrade-package uv --upgrade-package ruff --upgrade-package ty' ] || exit 21
    [ -d "$UV_CACHE_DIR" ] || exit 22
    [ -d "$TMPDIR" ] || exit 23
    [ ! -e .git ] || exit 24
    [ ! -e nested/target ] || exit 25
    [ -L linked ] || exit 26
    IFS= read -r ver < .python-version
    IFS= read -r project < pyproject.toml
    printf '%s:%s\n' "$ver" "$project" > uv.lock
    """
  let f = fixture(base, script)?
  (f.root / ".git").mkdir()
  (f.root / "nested/target").mkdir()
  (f.root / "linked").symlink(to: p"missing")
  let refreshed = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new project\n", "3.15\n")? }?
  assert refreshed == "3.15:new project\n"
  assert (f.root / ".python-version").read_text()? == "3.14\n"
  assert (f.root / "pyproject.toml").read_text()? == "old project\n"
  assert (f.root / "uv.lock").read_text()? == "old lock\n"
  assert no_scratch(f.root)?
}

test failure_and_missing_output_cleanup [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let f = fixture(temp.host_path()?, "printf 'lock failed\\n' >&2\nexit 5\n")?
  let failure = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem) = failure {
    assert problem.message == "uv lock failed while refreshing Python standards: lock failed"
  } else {
    fail "expected uv failure"
  }

  assert no_scratch(f.root)?
  (f.bin / "uv").write("#!/bin/sh\n/bin/rm uv.lock\n")
  let missing = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(absent) = missing {
    assert absent.message == "uv lock did not produce a regular uv.lock file"
  } else {
    fail "expected missing lock failure"
  }

  assert no_scratch(f.root)?
}

test symlink_refusals [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let f = fixture(base, "exit 0\n")?
  let outside = base / "outside"
  outside.mkdir()
  (f.root / ".work").symlink(to: outside)
  let bad_scratch = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem) = bad_scratch {
    assert "temporary path is a symlink" in problem.message
  } else {
    fail "expected symlink refusal"
  }

  (f.root / ".work").remove()
  (f.root / "pyproject.toml").remove()
  (f.root / "pyproject.toml").symlink(to: outside / "project")
  let bad_project = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem2) = bad_project {
    assert problem2.message == "pyproject.toml is a symlink and is not followed"
  } else {
    fail "expected project refusal"
  }

  assert no_scratch(f.root)?
  (f.root / "pyproject.toml").remove()
  (f.root / ".python-version").remove()
  (f.root / ".python-version").symlink(to: outside / "version")
  let bad_version = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", "3.15") }?
  if let Err(problem3) = bad_version {
    assert problem3.message == ".python-version is a symlink and is not followed"
  } else {
    fail "expected version refusal"
  }

  assert no_scratch(f.root)?
  assert ! (outside / "version").exists()?
}

test output_decoding_and_missing_uv [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let f = fixture(temp.host_path()?, "printf 'bad \\377\\342\\202!\\n' >&2\nexit 7\n")?
  let failed = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem) = failed {
    assert problem.message == "uv lock failed while refreshing Python standards: bad ��!"
  } else {
    fail "accepted failed command"
  }

  assert no_scratch(f.root)?
  let absent = temp.host_path()? / "absent"
  let missing = env ({REPOMOD_UV: f"{absent}"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem) = missing {
    assert problem.message == f"REPOMOD_UV is not an executable file: {absent}"
  } else {
    fail "accepted missing uv"
  }

  assert no_scratch(f.root)?
}

test rejects_symlink_lock [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let f = fixture(temp.host_path()?, "/bin/rm uv.lock\n/bin/ln -s missing uv.lock\n")?
  let failed = env ({REPOMOD_UV: f"{f.bin}/uv"}) { python_lock.refresh(f.root, "new", null) }?
  if let Err(problem) = failed {
    assert problem.message == "uv lock did not produce a regular uv.lock file"
  } else {
    fail "accepted symlink lock"
  }

  assert no_scratch(f.root)?
}
