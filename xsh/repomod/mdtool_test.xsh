##! mdtool policy output and subprocess behavior.

use mdtool

test path_exclusions_and_ignores {
  for path in [
    "tests/upstream/expected/content.md",
    "internal/testdata/a.md",
    "tests/fixtures/a.md",
    "tests/snapshots/output.md",
    "a/golden/readme.md",
    "TODO.md",
    "docs/TODO.md",
  ] { assert mdtool.excluded(path, []) }

  for path in [
    "AGENTS.md",
    "README.md",
    "docs/rfc/PAR-1.md",
    ".github/workflows/ci.yml",
    "todo.md",
    "docs/fixtures.md",
    "expected",
  ] { assert ! mdtool.excluded(path, []) }

  assert mdtool.excluded("crates/vendor/README.md", ["crates/vendor"])
  assert ! mdtool.excluded("crates/vendor-other/README.md", ["crates/vendor"])
}

test maps_findings_and_filters_advisories {
  let lines = [
    "{\"code\":\"C001\",\"severity\":\"warn\",\"file\":\"src/main.rs\",\"message\":\"advisory\",\"target\":\"README.md\"}",
    "{\"code\":\"T003\",\"severity\":\"warn\",\"file\":\"README.md\",\"line\":1,\"col\":1,\"message\":\"heading\",\"target\":\"# demo\"}",
    "{\"code\":\"T003\",\"severity\":\"warn\",\"file\":\"README.md\",\"line\":5,\"col\":1,\"message\":\"heading\",\"target\":\"## Build\"}",
    "{\"code\":\"L001\",\"severity\":\"error\",\"file\":\"README.md\",\"line\":3,\"col\":1,\"message\":\"missing\",\"target\":\"missing.md\"}",
    "{\"code\":\"R005\",\"severity\":\"warn\",\"file\":\"README.md\",\"message\":\"ignored\",\"target\":\"x\"}",
    "{\"code\":\"L005\",\"severity\":\"error\",\"file\":\"docs/a.md\",\"message\":\"missing reference\",\"target\":\"crate::module\"}",
  ]
  let rows = mdtool.interpret("acme/demo", ["mdtool:R005"], [], lines.join("\n") + "\n", "", 1)
  assert rows.len() == 2
  assert rows[0].message == "line 5:1: T003 heading: ## Build"
  assert rows[0].severity == "warning"
  assert rows[1].message == "line 3:1: L001 missing: missing.md"
  assert rows[1].severity == "error"
}

test handles_excluded_errors_and_process_status {
  let excluded = "{\"code\":\"L001\",\"severity\":\"error\",\"file\":\"fixtures/a.md\",\"message\":\"missing\",\"target\":\"x\"}\n"
  assert mdtool.interpret("acme/demo", [], [], excluded, "", 1).is_empty()
  assert mdtool.interpret("acme/demo", [], [], "", "", 1)[0].message == "mdtool reported an error exit without an error finding"
  assert mdtool.interpret("acme/demo", [], [], "", "bad", 2)[0].message == "mdtool failed: bad"
  assert mdtool.interpret("acme/demo", [], [], "", "bad", 0)[0].message == "mdtool wrote to stderr: bad"
  assert mdtool.interpret("acme/demo", [], [], "[]\n", "", 0)[0].message == "mdtool returned a non-object finding"
}

test invokes_local_binary_and_reads_workspace_exclusions [fs, process, env, error] { |ctx|
  let home = ctx.temp_root / "home"
  let binary = home / ".local" / "bin" / "mdtool"
  binary.dirname().mkdir()
  binary.write(
    "#!/bin/sh\n[ \"$1\" = check ] && [ \"$2\" = --root ] && [ \"$4\" = --untracked ] && [ \"$5\" = --quiet ] && [ \"$6\" = --json ] || exit 7\nprintf '%s\\n' '{\"code\":\"L001\",\"severity\":\"error\",\"file\":\"crates/vendor/README.md\",\"message\":\"missing\",\"target\":\"x\"}'\nexit 1\n",
  )
  let mode = run.capture --text chmod +x $binary
  assert mode.status.ok
  let root = ctx.temp_root / "repo"
  root.mkdir()
  (root / "Cargo.toml").write("[workspace]\nexclude = [\"crates/vendor\"]\n")
  let overlay = {HOME: f"{home}", REPOMOD_MDTOOL: ""}
  let rows = env (overlay) { mdtool.check(root, "acme/demo", [], [])? }?
  assert rows.is_empty()
  let fork = env (overlay) { mdtool.check(root, "acme/demo", ["fork"], [])? }?
  assert fork.is_empty()
}

test invalid_utf8_is_replaced_in_subprocess_output [fs, process, env, error] { |ctx|
  let home = ctx.temp_root / "home"
  let binary = home / ".local" / "bin" / "mdtool"
  binary.dirname().mkdir()
  binary.write("#!/bin/sh\nprintf '\\377' >&2\n")
  let mode = run.capture --text chmod +x $binary
  assert mode.status.ok
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let overlay = {HOME: f"{home}", REPOMOD_MDTOOL: ""}
  let rows = env (overlay) { mdtool.check(root, "acme/demo", [], [])? }?
  assert rows.len() == 1
  assert rows[0].message == "mdtool wrote to stderr: �"
}

test malformed_findings_do_not_suppress_exit_errors {
  let records = "{\"code\":\"L001\"}\nnot json\n[]\n"
  let rows = mdtool.interpret("acme/demo", [], [], records, "", 1)
  assert rows.len() == 4
  assert rows[0].message == "mdtool returned a finding with invalid fields"
  assert rows[1].message.starts_with("mdtool returned invalid JSON:")
  assert rows[2].message == "mdtool returned a non-object finding"
  assert rows[3].message == "mdtool reported an error exit without an error finding"
}

test absent_binary_is_an_operational_finding_and_forks_skip_it [fs, process, env, error] { |ctx|
  let home = ctx.temp_root / "home"
  let root = ctx.temp_root / "repo"
  home.mkdir()
  root.mkdir()
  let overlay = {HOME: f"{home}", REPOMOD_MDTOOL: ""}
  let rows = env (overlay) { mdtool.check(root, "acme/demo", [], [])? }?
  assert rows.len() == 1
  assert rows[0].kind == "operational"
  assert rows[0].message.starts_with(f"cannot run {home}/.local/bin/mdtool:")
  let skipped = env (overlay) { mdtool.check(root, "acme/demo", ["fork"], [])? }?
  assert skipped.is_empty()
}

test reports_signal_status [fs, process, env, error] { |ctx|
  let home = ctx.temp_root / "home"
  let binary = home / ".local" / "bin" / "mdtool"
  binary.dirname().mkdir()
  binary.write("#!/bin/sh\nkill -TERM $$\n")
  let mode = run.capture --text chmod +x $binary
  assert mode.status.ok
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let overlay = {HOME: f"{home}", REPOMOD_MDTOOL: ""}
  let rows = env (overlay) { mdtool.check(root, "acme/demo", [], [])? }?
  assert rows[0].message == "mdtool failed: exited with status -15"
  let selected = env ({HOME: "", REPOMOD_MDTOOL: f"{binary}"}) { mdtool.check(root, "acme/demo", [], [])? }?
  assert selected == rows
  let invalid = env ({HOME: f"{home}", REPOMOD_MDTOOL: "./mdtool"}) { mdtool.check(root, "acme/demo", [], [])? }?
  assert invalid[0].kind == "operational"
  assert invalid[0].message == "REPOMOD_MDTOOL must be an absolute path"
}

test rustdoc_paths_filter_only_valid_qualified_links {
  let targets = [
    "crate::résumé",
    "crate::ziparchive::from_file",
    "crate::readerat",
    "self::guide",
    "ziparchive::from_slice",
    "undefined",
    "a::",
  ]
  let lines = [
    f"{{\"code\":\"L005\",\"severity\":\"error\",\"file\":\"docs/a.md\",\"message\":\"missing\",\"target\":\"{target}\"}}"
    for target in targets
  ]
  let rows = mdtool.interpret("acme/demo", [], [], lines.join("\n"), "", 1)
  assert [row.message for row in rows] == ["L005 missing: undefined", "L005 missing: a::"]
}

test boolean_locations_are_not_numeric {
  let record = "{\"code\":\"L001\",\"severity\":\"error\",\"file\":\"README.md\",\"line\":true,\"col\":2,\"message\":\"missing\",\"target\":\"x\"}"
  let rows = mdtool.interpret("acme/demo", [], [], record, "", 1)
  assert rows.len() == 1
  assert rows[0].message == "L001 missing: x"
}

test project_title_uses_full_case_folding {
  let output = r"""{"code":"T003","severity":"warn","file":"README.md","message":"title","target":"## Straße"}"""
  assert mdtool.interpret("acme/strasse", [], [], output, "", 0).is_empty()
}
