##! Command scanner behavior and pinned ast-grep integration.

use command_scan
use command_surface as surface

test json_matches_validate_fields [error] {
  let source = "[{\"text\":\"git\",\"range\":{\"byteOffset\":{\"start\":4},\"start\":{\"column\":2}},\"lines\":\"  git status\"},{\"text\":\"ignored\",\"range\":{\"byteOffset\":{\"start\":true}}},{\"text\":\"x\",\"range\":{\"byteOffset\":{\"start\":9}}}]"
  let rows = command_scan.matches_from_json(source)?
  assert rows.len() == 2
  assert rows[0] == command_scan.RawMatch(text: "git", offset: 4, line: "  git status", column: 2)
  assert rows[1].line == "" and rows[1].column == 0
  assert command_scan.matches_from_json("{}") is Err(_)
  assert command_scan.matches_from_json("[") is Err(_)
}

test argument_lexing_and_fallback {
  assert command_scan.argument_words("'quoted word' --flag=ok | tee x") == ["quoted word", "--flag=ok"]
  assert command_scan.argument_words("a >out && next") == ["a", ">", "out"]
  assert command_scan.argument_words("'unterminated quote") == ["'unterminated", "quote"]
  assert command_scan.argument_words("x # keep") == ["x", "#", "keep"]
  assert command_scan.argument_words("a & next") == ["a"]
}

test real_shell_parse_filters_functions_and_builtins [fs, process, env, error] { |ctx|
  if e"REPOMOD_AST_GREP" is Err(_) and process.which("ast-grep") is Err(_) {
    return test.skip("requires the pinned ast-grep")
  }

  let root = ctx.file.parent().parent().parent()
  let script = "helper() {\n  rg -n pattern src\n}\nfunction other() {\n  jq . config\n}\nhelper\nother\nexternal-cmd --flag\ncd /tmp\n"
  let files: List[surface.SurfaceFile] = [surface.SurfaceFile(path: "build.sh", kind: "shell", text: script)]
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let rows = command_scan.call_sites(files)?
    assert [row.name for row in rows] == ["rg", "jq", "external-cmd"]
    assert [row.line for row in rows] == [2, 5, 9]
    assert rows[0].arguments == ["-n", "pattern", "src"]
    assert rows[2].arguments == ["--flag"]
  }?
}

test pinned_policy_and_missing_override [fs, process, env, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let policy = command_scan.policy()?
    assert policy.ast_grep_version == "0.51.3"
    assert "rm" in policy.baseline and "git" not in policy.baseline
    if e"REPOMOD_AST_GREP" is Ok(_) or process.which("ast-grep") is Ok(_) {
      assert command_scan.require_ast_grep() is Ok(_)
    }

    env ({REPOMOD_AST_GREP: "/definitely/missing/ast-grep"}) {
      assert command_scan.require_ast_grep() is Err(_)
    }
  }?
}

test parser_fixture_and_aggregate [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let source = "helper() {\n  rg -n pattern src\n}\nfunction other() {\n  jq . config\n}\nhelper\nother\nexternal-cmd --flag\n"
  let files: List[surface.SurfaceFile] = [surface.SurfaceFile(path: "build.sh", kind: "shell", text: source)]
  let assembly = surface.assemble(files)?
  let matches = command_scan.matches_from_json(
    (root / "tests/repomod/fixtures/deps_commands/functions.json").read_text()?,
  )?
  let sites = command_scan.sites(assembly, matches)
  assert [item.name for item in sites] == ["rg", "jq", "external-cmd"]
  let files_result = command_scan.file_commands(assembly, matches)?
  let data = files_result.get("build.sh")?
  assert data.counts.get("rg")? == 1
  assert "-n pattern src" in data.arguments.get("rg")?
}

test byte_offsets_and_argument_column_fallback [error] {
  let contents = bytes.from_text("écho start\n  git --flag 'hello world'\n")
  let assembly = surface.Assembly(
    data: contents,
    spans: [surface.Span(path: "test.sh", kind: "shell", start: 0, end: contents.len())],
    marks: [surface.Mark(offset: 0, line: 9)],
  )
  let matches = [command_scan.RawMatch(text: "git", offset: 14, line: "  git --flag 'hello world'", column: 99)]
  let sites = command_scan.sites(assembly, matches)
  assert sites.len() == 1
  assert sites[0].line == 10
  assert sites[0].arguments == ["--flag", "hello world"]
  assert command_scan.sites(assembly, [command_scan.RawMatch(text: "git", offset: contents.len(), line: "", column: 0)])
    .is_empty()
}

test parse_each_file_independently [fs, process, env, error] { |ctx|
  if e"REPOMOD_AST_GREP" is Err(_) and process.which("ast-grep") is Err(_) {
    return test.skip("requires the pinned ast-grep")
  }

  let root = ctx.file.parent().parent().parent()
  let make_source = """
    release:
    \tRUSTFLAGS=\"\$(if \$(findstring -linux-musl,\$(TARGET)),-C link-arg=-fuse-ld=mold,\$(RUSTFLAGS))\" cargo build

    """
  let shell_source = """
    if command -v shasum >/dev/null 2>&1; then
        hash() { shasum -a 256 \"\$1\" | cut -d ' ' -f 1; }
    fi

    """
  let files: List[surface.SurfaceFile] = [
    surface.SurfaceFile(path: "Makefile", kind: "makefile", text: make_source),
    surface.SurfaceFile(path: "bootstrap/buildlib-run", kind: "shell", text: shell_source),
  ]
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let rows = command_scan.call_sites(files)?
    let found = [row for row in rows if row.path == "bootstrap/buildlib-run" and row.name == "shasum"]
    assert found.len() == 1
    assert found[0].line == 2
    assert found[0].arguments == ["-a", "256", r"$1"]
  }?
}

test real_workflow_makefile_and_dockerfile_sites [fs, process, env, error] { |ctx|
  if e"REPOMOD_AST_GREP" is Err(_) and process.which("ast-grep") is Err(_) {
    return test.skip("requires the pinned ast-grep")
  }

  let root = ctx.file.parent().parent().parent()
  let files: List[surface.SurfaceFile] = [
    surface.SurfaceFile(
      path: ".github/workflows/ci.yml",
      kind: "workflow",
      text: "jobs:\n  test:\n    steps:\n      - run: echo inline\n      - run: |\n          curl -fsSL example | sh\n",
    ),
    surface.SurfaceFile(path: "Makefile", kind: "makefile", text: "all:\n\t@make all\n\t-./scripts/build.sh --fast\n"),
    surface.SurfaceFile(
      path: "Dockerfile",
      kind: "dockerfile",
      text: "FROM alpine\nRUN apk add make\nRUN [\"echo\", \"ignored\"]\n",
    ),
  ]
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let rows = command_scan.call_sites(files)?
    assert [row.name for row in rows] == ["echo", "curl", "sh", "apk", "make", "build.sh"]
    assert [row.line for row in rows] == [4, 6, 6, 2, 2, 3]
    assert rows[-1].arguments == ["--fast"]
  }?
}

test empty_inputs_do_not_require_the_tool [fs, process, env, error] {
  env ({REPOMOD_AST_GREP: "/missing/ast-grep"}) {
    let empty: List[surface.SurfaceFile] = []
    assert command_scan.call_sites(empty)?.is_empty()
  }?
}

test rejects_wrong_version_and_scan_failures [fs, process, env, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let executable = ctx.temp_root / "fake-ast-grep"
  executable.write("#!/bin/sh\nprintf 'ast-grep 1.2.3\\n'\n", mode: 0o755)
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml", REPOMOD_AST_GREP: f"{executable}"}) {
    let checked = command_scan.require_ast_grep()
    assert checked is Err(_)
  }
  executable.write("#!/bin/sh\nprintf 'bad result'\n")
  assert command_scan.scan(bytes.from_text("echo x\n"), executable) is Err(_)
  executable.write("#!/bin/sh\nprintf 'bad scan' >&2\nexit 7\n")
  assert command_scan.scan(bytes.from_text("echo x\n"), executable) is Err(_)
}
