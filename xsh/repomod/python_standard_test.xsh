##! Python project and lock metadata checks.

use python_requirements
use python_standard

test compare_ranges {
  assert python_requirements.same(">=3.15,<3.16", "==3.15.*")
  assert python_requirements.same(">=3.9,<3.10", "==3.9.*")
  assert python_requirements.same("==3.15.9.*", ">=3.15.9, <3.15.10")
  assert python_requirements.same(">=3.15,>=3.14,<3.20,<3.16", "==3.15.*")
  assert ! python_requirements.same(">3.15,<3.16", "==3.15.*")
  assert ! python_requirements.same(">=3.15,<=3.16", "==3.15.*")
  assert ! python_requirements.same(">=3.15", "==3.15")
  assert ! python_requirements.same("~=3.15", "==3.15.*")
  assert python_requirements.update(">=3.10,<3.16") == ">=3.15,<3.16"
  assert python_requirements.update(">= 3.15.0, <3.17") == ">= 3.15.0, <3.17"
  assert python_requirements.update(null) == ">=3.15"
}

test a_minimum_above_the_floor_is_kept {
  for kept in [">=3.15.1", ">=3.16,<4", ">=3.16", ">3.15", "~=3.16", "==3.16.*", ">=4.0", "<4,>=3.15"] {
    assert python_requirements.has_floor(kept), kept
    assert python_requirements.update(kept) == kept
  }

  for item in [[">=3.14", ">=3.15"], [">=3.9,<4", ">=3.15,<4"], [">3.14.7", ">=3.15"], ["<4", ">=3.15"]] {
    assert ! python_requirements.has_floor(item[0]), item[0]
    assert python_requirements.update(item[0]) == item[1], item[0]
  }
}

test reject_invalid_or_stale_lock_output [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "demo"
  root.mkdir()
  let config = ctx.temp_root / "policy/python-tools.toml"
  config.parent().mkdir()
  config.write("[tools]\nuv = \"0.9.9\"\nruff = \"0.15.16\"\nty = \"0.0.90\"\n")
  let uv = ctx.temp_root / "uv"
  uv.write("#!/bin/sh\nprintf '%s' \"$LOCK_TEXT\" > uv.lock\n", mode: 493)
  let vars: Map[Str, Str] = {PATH: f"{ctx.temp_root}", REPOMOD_CATALOG: f"{ctx.temp_root}/catalog.toml"}
  let expected = ["invalid TOML", "incompatible Python metadata", "did not lock the refreshed uv version"]
  for index, text in ["[", "requires-python = '>=3.14'", "requires-python = '>=3.15'"] {
    let attempt = env (vars.set("LOCK_TEXT", text)) { python_standard.plan(root, "acme/demo", ["python"]) }?
    if let Err(problem) = attempt {
      assert expected[index] in problem.message, problem.message
    } else {
      fail "accepted invalid lock"
    }

    assert ! ((root / "pyproject.toml").exists() ?? false)
  }
}
