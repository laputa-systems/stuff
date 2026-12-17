##! Offline benchmark selection, preflight and golden verification tests.
use suite

pure expect_error(result: Result[List[Str], Error], message: Str) -> Result[Unit, Error] {
  if let Err(problem) = result { assert message in problem.message } else { fail f"expected {message}" }
  Ok(())
}

test selects_workloads_and_guards_full [error] {
  assert suite.select("edit", "", false)? == ["selection"]
  assert suite.select("change", "", false)? == ["selection", "preview-render"]
  assert suite.select("scenario", "preview-render", false)? == ["preview-render"]
  assert suite.select("full", "", true)? == ["selection", "preview-render"]
  expect_error(suite.select("full", "", false), "full tier requires ALLOW_FULL=1")
  expect_error(suite.select("edit", "missing", false), "unknown workload: missing")
  expect_error(suite.select("edit", "preview-render", false), "empty workload selection")
  expect_error(suite.select("missing", "", true), "unknown tier: missing")
}

test preflight_rejects_missing_inputs_before_creating_files [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let result = suite.preflight(root, ["preview-render"])
  if let Err(problem) = result {
    assert "missing inputs for preview-render" in problem.message
  } else {
    fail "missing inputs must fail"
  }

  let entries = fs.children(root)? |> collect()
  assert entries.is_empty()
}

test verifies_the_complete_html_set_and_bytes [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let first = root / "index.html"
  first.write_atomic("one")
  let folder = root / "repos"
  folder.mkdir()
  let second = folder / "second.html"
  second.write_atomic("two")
  let expected: Map[Str, Str] = {
    "index.html": hash.sha256(bytes.from_text("one")).hex(),
    "repos/second.html": hash.sha256(bytes.from_text("two")).hex(),
  }
  suite.verify_pages(root, expected)
  first.write_atomic("changed")
  if let Ok(_) = suite.verify_pages(root, expected) { fail "changed content must fail" }
  first.write_atomic("one")
  (root / "extra.html").write_atomic("extra")
  if let Ok(_) = suite.verify_pages(root, expected) { fail "extra page must fail" }
  (root / "extra.html").remove()
  second.remove()
  if let Ok(_) = suite.verify_pages(root, expected) { fail "missing page must fail" }
}

test frozen_preview_has_golden_verified_page_manifest [fs, env, error] {
  let root = fp"{e"SUITE_REPO_ROOT" ?? "."}"
  let golden = root / "tests/fixtures/dashboard/golden.json"
  assert hash.sha256(golden)?.hex() == suite.golden_sha256
  assert suite.page_sha256.len() == 31
}

test refuses_an_empty_test_run [fs, process, env, error, io] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let fake = root / "xsht"
  fake.write_atomic(
    "#!/bin/sh\n[ \"$2\" = xsh/ci/suite_test.xsh ] || { echo 'running 1 test'; exit 1; }\nprintf 'running 0 tests\\ntest result: ok. 0 passed\\n'\n",
  )
  run chmod +x $fake
  env ({PATH: f"{root}"}) {
    let result = suite.run_selection()
    if let Err(problem) = result {
      assert problem.message == "selection tests did not run"
    } else {
      fail "zero tests must fail"
    }
  }
}
