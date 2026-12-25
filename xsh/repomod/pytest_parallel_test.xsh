##! Behavioral checks for the owned pytest runner rule.
use pytest_parallel

proc write(root: Path, name: Str, text: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(text)
  Ok()
}

proc manifest(root: Path, declared: Bool, extra = "") {
  let runner = if declared { ", \"joshuarli-pytest-parallel>=0.4.0\"" } else { "" }
  write(
    root,
    "pyproject.toml",
    f"[project]\nname = 'demo'\n[dependency-groups]\ndev = ['pytest==9.2.0'{runner}]\n{extra}",
  )
  Ok()
}

proc workflow(root: Path, steps: Str) {
  write(
    root,
    ".github/workflows/ci.yml",
    "on: pull_request\njobs:\n  test:\n    runs-on: ubuntu-26.04\n    steps:\n" + steps,
  )
  Ok()
}

proc check(root: Path) -> Result[List[finding.Finding], Error] { pytest_parallel.check(root, "owner/repo", ["python"]) }

use finding

test declared_and_missing_runner [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  write(root, "Makefile", "test:\n\tuv run --locked pytest\n")
  assert check(root)?.is_empty()
  manifest(root, false)
  workflow(root, "      - run: uv run pytest tests\n")
  let rows = check(root)?
  assert rows.len() == 2 and rows[0].file == ".github/workflows/ci.yml" and rows[1].file == "Makefile"
  assert rows[0].severity == "warning" and "joshuarli-pytest-parallel" in rows[0].message
}

test a_checkout_root_that_cannot_be_listed_fails_instead_of_passing [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  write(root, "Makefile", "test:\n\tuv run --locked pytest\n")
  root.chmod(0o100)
  defer { root.chmod(0o700) }
  match check(root) {
    Ok(_) => fail "passed without looking for a Makefile"
    Err(problem) => assert "cannot list the checkout root" in problem.message, problem.message
  }
}

test recognized_invocations_and_bypass [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  for pair in [
    ["uv run pytest --serial", "--serial"],
    ["uv run pytest -j 0", "-j 0"],
    ["uv run pytest -p no:parallel", "-p no:parallel"],
    ["uv run pytest -n auto", "-n/--numprocesses"],
    ["uv run coverage run -m pytest -q", ""],
    ["uv run python -m pytest", ""],
  ] {
    workflow(root, "      - run: " + pair[0] + "\n")
    let rows = check(root)?
    if pair[1] == "" {
      assert rows.is_empty()
    } else {
      assert rows.len() == 1
      assert rows[0].message == f"runs pytest with {pair[1]}, which bypasses the pytest-parallel network guard"
    }
  }
}

test addopts_and_environment [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true, "[tool.pytest.ini_options]\naddopts = '--serial'\n")
  workflow(root, "      - run: uv run pytest tests\n")
  write(root, "Makefile", "test:\n\tuv run pytest\n")
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].file == "pyproject.toml"
  manifest(root, true)
  workflow(root, "      - run: uv run pytest\n        env:\n          PYTEST_ADDOPTS: --serial\n")
  let environment = check(root)?
  assert environment.len() == 1 and environment[0].file == ".github/workflows/ci.yml"
}

test continuation_and_script [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  write(root, "Makefile", "test:\n\t@uv run pytest \\\n\t\t--serial\n")
  assert check(root)?.len() == 1
  write(root, "Makefile", "test:\n\tbash scripts/test.sh\n")
  write(root, "scripts/test.sh", "uv run pytest tests\n")
  assert check(root)?.is_empty()
  manifest(root, false)
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].file == "scripts/test.sh"
}

test subproject_and_indirection [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  write(root, "Makefile", "test:\n\tcd py && uv run pytest\n")
  write(root, "py/pyproject.toml", "[project]\nname = 'nested'\n")
  let rows = check(root)?
  assert rows.len() == 1 and "py/pyproject.toml" in rows[0].message
  write(root, "py/pyproject.toml", "[project]\nname = 'nested'\ndependencies = ['joshuarli-pytest-parallel']\n")
  assert check(root)?.is_empty()
  write(root, "Makefile", "include common.mk\ntest:\n\tuv run pytest\n")
  let indirect = check(root)?
  assert indirect.len() == 1 and indirect[0].kind == "operational"
}

test unresolved_and_producer [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  workflow(
    root,
    r"""
          - run: uv run pytest
            working-directory: ${{ matrix.directory }}
    """,
  )
  let rows = check(root)?
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert pytest_parallel.check(root, "joshuarli/pytest-parallel", ["python"])?.is_empty()
}

test outside_scripts_are_not_scanned [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "checkout"
  root.mkdir()
  let outside = base / "outside"
  outside.mkdir()
  write(outside, "test.sh", "uv run pytest --serial\n")
  workflow(root, f"      - run: ./test.sh\n        working-directory: {outside}\n")
  assert check(root)?.is_empty()
  let link = root / "linked"
  let status = run.capture --text ln -s $outside $link
  assert status.status.ok
  workflow(root, "      - run: ./test.sh\n        working-directory: linked\n")
  assert check(root)?.is_empty()
}

test unresolved_environment_and_make_prerequisites [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  manifest(root, true)
  workflow(
    root,
    r"""
          - run: pytest
            env:
              PYTEST_ADDOPTS: ${{ matrix.flags }}
    """,
  )
  let unknown = check(root)?
  assert unknown.len() == 1 and unknown[0].kind == "operational"
  workflow(root, "      - run: echo done\n")
  write(root, "Makefile", "test: unit\n\t@echo done\nunit:\n\tpytest --serial\n")
  let rows = check(root)?
  assert rows.len() == 1 and "--serial" in rows[0].message
  write(root, "Makefile", "include common.mk\ntest:\n")
  let indirect = check(root)?
  assert indirect.len() == 1 and indirect[0].kind == "operational"
}
