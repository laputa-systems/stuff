use runners

proc fixture(root: Path, source: Str) -> Result[Path, Error] {
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  let file = directory / "ci.yml"
  file.write_atomic(source)
  Ok(file)
}

test macos_labels_and_matrix_are_repaired { |ctx|
  let root = test.temp_dir(ctx, name: "macos")?
  let source = "jobs:\n  old:\n    runs-on: macos-15\n  latest:\n    runs-on: macos-latest\n  matrix:\n    strategy:\n      matrix:\n        os: [macos-13, macos-26, macos-27]\n  large:\n    runs-on: macos-15-large\n  intel:\n    runs-on: macos-15-intel\n  xcode:\n    runs-on: xcode-26\n  accepted:\n    runs-on: xcode-27-xlarge\n"
  let file = fixture(root, source)?
  let findings = runners.check("gha-macos", root, "acme/demo", ["tool"])?
  assert [row.line ?? 0 for row in findings] == [3, 5, 9, 9, 9, 11, 15]
  assert [row.column ?? 0 for row in findings] == [14, 14, 14, 24, 34, 14, 14]
  assert [row.fixable for row in findings] == [true, true, true, true, true, true, true]
  assert findings[0].message == "macOS runner 'macos-15' is not supported; use xcode-27, or xcode-27-xlarge"
  let updated = runners.plan("gha-macos", root, "acme/demo", ["tool"])?.get(".github/workflows/ci.yml")?
  assert "[xcode-27, xcode-27, xcode-27]" in updated
  assert "runs-on: macos-15-intel\n" in updated
  assert "runs-on: xcode-27-xlarge\n" in updated
  file.write_atomic(updated)
  assert runners.check("gha-macos", root, "acme/demo", [])?.is_empty()
  assert runners.plan("gha-macos", root, "acme/demo", [])?.is_empty()
}

test ubuntu_architecture_and_forks { |ctx|
  let root = test.temp_dir(ctx, name: "ubuntu")?
  let source = "jobs:\n  linux:\n    runs-on: ubuntu-latest\n  matrix:\n    include:\n      - runner: ubuntu-26.04-arm\n        platform: linux/amd64\n      - runner: ubuntu-24.04-arm\n        platform: linux/arm64\n  custom:\n    runs-on: ubuntu-24.04-16core\n"
  let _ = fixture(root, source)?
  let rows = runners.check("gha-ubuntu", root, "acme/demo", [])?
  assert [row.line ?? 0 for row in rows] == [3, 6, 8]
  assert rows[1].message == "Ubuntu runner 'ubuntu-26.04-arm' is not supported; use ubuntu-26.04-arm, or ubuntu-26.04 for an x86-only job"
  let updated = runners.plan("gha-ubuntu", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert "runs-on: ubuntu-26.04\n" in updated
  assert "- runner: ubuntu-26.04\n" in updated
  assert "- runner: ubuntu-26.04-arm\n" in updated
  assert "ubuntu-24.04-16core" in updated
  assert runners.check("gha-ubuntu", root, "acme/demo", ["fork"])?.is_empty()
  assert runners.plan("gha-ubuntu", root, "acme/demo", ["fork"])?.is_empty()
}

test list_comments_and_crlf { |ctx|
  let root = test.temp_dir(ctx, name: "lists")?
  let source = "# runs-on: macos-14\r\njobs:\r\n  test:\r\n    name: build on macos-15\r\n    runs-on:\r\n      - macos-26-xlarge # macos-14\r\n      - macos-15-intel\r\n"
  let _ = fixture(root, source)?
  let rows = runners.check("gha-macos", root, "acme/demo", [])?
  assert [row.line ?? 0 for row in rows] == [6]
  let updated = runners.plan("gha-macos", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert updated == source.replace("macos-26-xlarge", with: "xcode-27-xlarge")
}

test unicode_columns_and_multiple_labels { |ctx|
  let root = test.temp_dir(ctx, name: "unicode")?
  let source = "jobs:\n  test:\n    os: [é, macos-14, macos-15]\n"
  let _ = fixture(root, source)?
  let rows = runners.check("gha-macos", root, "acme/demo", [])?
  assert [row.column ?? 0 for row in rows] == [13, 23]
  let updated = runners.plan("gha-macos", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert updated == "jobs:\n  test:\n    os: [é, xcode-27, xcode-27]\n"
}

test unsafe_workflow_is_reported_and_refused { |ctx|
  let root = test.temp_dir(ctx, name: "symlink")?
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  let link = directory / "ci.yml"
  let outside = root / "outside"
  outside.write_atomic("jobs: {}\n")
  let created = run.capture --text ln -s $outside $link
  assert created.status.ok
  let rows = runners.check("gha-macos", root, "acme/demo", [])?
  assert rows.len() == 1 and rows[0].kind == "operational"
  let result = runners.plan("gha-macos", root, "acme/demo", [])
  assert result is Err(_)
}

test mixed_line_endings_are_preserved { |ctx|
  let root = test.temp_dir(ctx, name: "endings")?
  let source = "jobs:\r  one:\r    runs-on: macos-14\r\n  two:\n    runs-on: macos-latest"
  let _ = fixture(root, source)?
  let rows = runners.check("gha-macos", root, "acme/demo", [])?
  assert [row.line ?? 0 for row in rows] == [3, 5]
  let updated = runners.plan("gha-macos", root, "acme/demo", [])?.get(".github/workflows/ci.yml")?
  assert updated == "jobs:\r  one:\r    runs-on: xcode-27\r\n  two:\n    runs-on: xcode-27"
}
