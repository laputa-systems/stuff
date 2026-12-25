##! Python syntax validation using an actual pinned Ruff and isolated fake tools.
use python_syntax

test valid_python_and_new_type_syntax [fs, net, process, env, error] {
  python_syntax.validate("def test_ok():\n    assert 1 == 1\n")
  python_syntax.validate("type Point = tuple[int, int]\ndef identify[T](x: T) -> T: return x\n")
}

test invalid_source_has_typed_syntax_error [fs, net, process, env, error] {
  let result = python_syntax.validate("def test_broken(:\n")
  if let Err(problem) = result {
    assert problem is python_syntax.ValidationError.Invalid
    assert "invalid Python syntax at 1:" in problem.message
  } else {
    fail "invalid Python must fail"
  }
}

test missing_tool_is_infrastructure_error [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  env ({REPOMOD_RUFF: f"{root}/ruff"}) {
    let result = python_syntax.validate("pass\n")
    if let Err(problem) = result {
      assert ! (problem is python_syntax.ValidationError.Invalid)
      assert problem.message == f"REPOMOD_RUFF is not an executable file: {root}/ruff"
    } else {
      fail "missing Ruff must fail"
    }
  }
}

test wrong_version_and_malformed_output_fail_closed [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let fake = root / "ruff"
  fake.write_atomic("#!/bin/sh\nprintf 'ruff 0.0.0\\n'\n")
  run chmod +x $fake
  env ({REPOMOD_RUFF: f"{root}/ruff"}) {
    let result = python_syntax.validate("pass\n")
    if let Err(problem) = result {
      assert ! (problem is python_syntax.ValidationError.Invalid)
      assert "Ruff version must be" in problem.message
    } else {
      fail "wrong Ruff version must fail"
    }
  }
  fake.write_atomic("#!/bin/sh\nif [ \"$1\" = --version ]; then printf 'ruff 0.17.5\\n'; else printf 'not json'; fi\n")
  run chmod +x $fake
  env ({REPOMOD_RUFF: f"{root}/ruff"}) {
    let result = python_syntax.validate("pass\n")
    if let Err(problem) = result {
      assert ! (problem is python_syntax.ValidationError.Invalid)
      assert "Ruff returned invalid syntax diagnostics" in problem.message
    } else {
      fail "malformed Ruff output must fail"
    }
  }
}
