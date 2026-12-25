##! Rust toolchain policy and source-preserving plans.

use fleet.intent
use rust_toolchain

const file = "rust-toolchain.toml"

proc write(root: Path, source: Str) { (root / file).write_atomic(source) }

test missing_config_for_cargo_repository_is_fixable [fs, process, error] { |ctx|
  (ctx.temp_root / "Cargo.toml").write_atomic("[workspace]\n")
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["tool"])?
  assert rows.len() == 1 and rows[0].fixable and rows[0].file == file
  let plan = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["tool"])?
  assert ! (ctx.temp_root / file).exists()?
  write(ctx.temp_root, plan.get(file)?)
  let parsed = codec.decode("toml", (ctx.temp_root / file).read_text()?)?.require(intent.Object)?
  let toolchain = intent.object_at(parsed, "toolchain")?
  assert intent.field(toolchain, "channel") is "nightly-2026-11-09"
  assert intent.field(toolchain, "components").require(List[Str])? == ["rust-src", "clippy"]
  assert rust_toolchain.check(ctx.temp_root, "acme/demo", ["tool"])?.is_empty()
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["tool"])? == plan
}

test preserves_unrelated_toml_and_components [fs, process, error] { |ctx|
  let source = "[toolchain]\nchannel = 'nightly' # keep\ncomponents = [\n  \"custom-component\",\n]\nprofile = \"minimal\"\ntargets = [\"x86_64-unknown-linux-musl\"]\n\n[metadata]\nname = \"demo\"\n"
  write(ctx.temp_root, source)
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].fixable
  let plan = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?
  let output = plan.get(file)?
  assert "# keep" in output and "profile = \"minimal\"" in output and "[metadata]\nname = \"demo\"" in output
  write(ctx.temp_root, output)
  let parsed = codec.decode("toml", output)?.require(intent.Object)?
  let toolchain = intent.object_at(parsed, "toolchain")?
  assert intent.field(toolchain, "components").require(List[Str])? == ["custom-component", "rust-src", "clippy"]
  assert rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?.is_empty()
}

test adds_missing_fields_without_touching_other_tables [fs, process, error] { |ctx|
  write(ctx.temp_root, "[toolchain]\nchannel = 'stable'\nprofile = \"minimal\"\n\n[other]\nvalue = true\n")
  let output = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?.get(file)?
  let parsed = codec.decode("toml", output)?.require(intent.Object)?
  let toolchain = intent.object_at(parsed, "toolchain")?
  assert intent.field(toolchain, "channel") is "nightly-2026-11-09"
  assert intent.field(toolchain, "components").require(List[Str])? == ["rust-src", "clippy"]
  assert intent.field(intent.object_at(parsed, "other")?, "value") is true
}

test moves_the_workflow_pins_that_repeat_the_old_nightly [fs, process, error] { |ctx|
  write(ctx.temp_root, "[toolchain]\nchannel = 'nightly-2026-09-15'\ncomponents = ['rust-src', 'clippy']\n")
  let directory = ctx.temp_root / ".github/workflows"
  directory.mkdir()
  let source = "jobs:\n  a:\n    strategy:\n      matrix:\n        toolchain: [nightly-2026-09-15, nightly-2025-12-17, stable]\n    steps:\n      - uses: dtolnay/rust-toolchain@master\n        with:\n          toolchain: nightly-2026-09-15 # pin\n"
  (directory / "ci.yml").write(source)
  (directory / "upstream.yml").write(source)
  (directory / "lint.yml").write("jobs: {}\n")
  let plan = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?
  assert plan.keys() == [".github/workflows/ci.yml", ".github/workflows/upstream.yml", file]
  assert plan.get(".github/workflows/ci.yml")? == source.replace("nightly-2026-09-15", with: "nightly-2026-11-09")
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust", "fork"])?.keys() == [".github/workflows/ci.yml", file]
  assert (directory / "ci.yml").read_text()? == source
  write(ctx.temp_root, "[toolchain]\nchannel = 'stable'\n")
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?.keys() == [file]
}

test reports_older_nightlies_beside_a_current_toolchain [fs, process, error] { |ctx|
  write(ctx.temp_root, "[toolchain]\nchannel = 'nightly-2026-11-09'\ncomponents = ['rust-src', 'clippy']\n")
  let directory = ctx.temp_root / ".github/workflows"
  directory.mkdir()
  (directory / "ci.yml").write_atomic(
    "jobs:\n  a:\n    steps:\n      - run: cargo +nightly-2026-08-01 test # not nightly-2026-01-01\n      - run: cargo +nightly-2026-11-09 test\n      - run: cargo +nightly-2026-12-20 test\n",
  )
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert [row.message for row in rows] == [
    "names nightly-2026-08-01, older than the approved nightly-2026-11-09; move it, or keep it if the job tests that nightly on purpose",
  ]
  assert rows[0].severity == "warning" and rows[0].line == 4 and ! rows[0].fixable
  assert rows[0].file == ".github/workflows/ci.yml"
  assert ".github/workflows/ci.yml" not in rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?
}

pure commented_workflow(old: Str, pin: Str) -> Str {
  f"# {old} was the first with the fix.\r\njobs:\r\n  a:\r\n    steps:\r\n      - uses: dtolnay/rust-toolchain@683b588c487a69d01f6c6ddf40f036ff682cc2c8 # {old}\r\n        with:\r\n          toolchain: '{pin}' # not {old}\r\n      - run: cargo +{pin} test a#{pin}\r\n"
}

test keeps_the_old_nightly_in_workflow_comments [fs, process, error] { |ctx|
  let old = "nightly-2026-09-15"
  write(ctx.temp_root, f"[toolchain]\nchannel = '{old}'\ncomponents = ['rust-src', 'clippy']\n")
  let directory = ctx.temp_root / ".github/workflows"
  directory.mkdir()
  (directory / "ci.yml").write(commented_workflow(old, old))
  (directory / "notes.yml").write(f"# {old}\njobs:\n")
  let plan = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?
  assert plan.keys() == [".github/workflows/ci.yml", file]
  assert plan.get(".github/workflows/ci.yml")? == commented_workflow(old, "nightly-2026-11-09")
}

test refuses_invalid_or_non_table_config [fs, process, error] { |ctx|
  for source in ["[toolchain\n", "toolchain = \"nightly\"\n", "[toolchain]\ncomponents = 2\n"] {
    write(ctx.temp_root, source)
    let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
    assert rows.len() == 1 and ! rows[0].fixable
    assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"]) is Err(_)
    assert (ctx.temp_root / file).read_text()? == source
  }
}

test refuses_symlink_without_modifying_target [fs, process, error] { |ctx|
  let target = ctx.temp_root / "target.toml"
  target.write_atomic("[toolchain]\nchannel = 'stable'\n")
  let link = ctx.temp_root / file
  let made = run.capture --text ln -s $target $link
  assert made.status.ok
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].message == "rust-toolchain.toml is a symlink" and ! rows[0].fixable
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"]) is Err(_)
  assert target.read_text()? == "[toolchain]\nchannel = 'stable'\n"
}

test non_rust_repository_is_ignored [fs, process, error] { |ctx|
  assert rust_toolchain.check(ctx.temp_root, "acme/demo", ["python"])?.is_empty()
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["python"])?.is_empty()
}

test preserves_unicode_multiline_strings_and_crlf [fs, process, error] { |ctx|
  let source = "[metadata]\r\nmessage = \"\"\"café\r\n[toolchain]\r\nchannel = not-a-field\"\"\"\r\n[toolchain]\r\n'channel' = 'stable' # retained\r\ncomponents = [\r\n  \"custom-é\", # retained list\r\n]\r\n[other]\r\nvalue = true\r\n"
  write(ctx.temp_root, source)
  let plan = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?
  let output = plan.get(file)?
  assert "message = \"\"\"café\r\n[toolchain]\r\nchannel = not-a-field\"\"\"" in output
  assert "'channel' = \"nightly-2026-11-09\" # retained\r\n" in output
  assert "[other]\r\nvalue = true\r\n" in output
  assert "custom-é" in output
  let parsed = codec.decode("toml", output)?.require(intent.Object)?
  let values = intent.field(intent.object_at(parsed, "toolchain")?, "components").require(List[Str])?
  assert values == ["custom-é", "rust-src", "clippy"]
}

test refuses_inline_toolchain_but_fixes_missing_table [fs, process, error] { |ctx|
  write(ctx.temp_root, "toolchain = { channel = 'stable' }\n")
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and ! rows[0].fixable
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"]) is Err(_)
  write(ctx.temp_root, "[metadata]\nname = 'demo'\n")
  let result = rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"])?.get(file)?
  assert result == "[metadata]\nname = 'demo'\n\n[toolchain]\nchannel = \"nightly-2026-11-09\"\ncomponents = [\"rust-src\", \"clippy\"]\n"
}

test refuses_broken_symlink [fs, process, error] { |ctx|
  let target = ctx.temp_root / "missing"
  let link = ctx.temp_root / file
  let made = run.capture --text ln -s $target $link
  assert made.status.ok
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].message == "rust-toolchain.toml is a symlink" and ! rows[0].fixable
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"]) is Err(_)
}

test non_regular_config_is_reported_without_reading [fs, process, error] { |ctx|
  let target = ctx.temp_root / file
  let made = run.capture --text mkfifo $target
  assert made.status.ok
  let rows = rust_toolchain.check(ctx.temp_root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and rows[0].message == "rust-toolchain.toml is not a regular file" and ! rows[0].fixable
  assert rust_toolchain.plan(ctx.temp_root, "acme/demo", ["rust"]) is Err(_)
}
