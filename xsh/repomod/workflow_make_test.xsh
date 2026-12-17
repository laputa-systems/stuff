##! Workflow make-target checks and their shell parsing boundaries.

use workflow_make

test shell_words_follow_python_shlex {
  assert workflow_make.targets("make test && make 'build docs' ; make lint # ignored") == ["test", "lint"]
  assert workflow_make.targets("echo make test; make nope") == []
  assert workflow_make.targets("make --file Makefile test") == []
  assert workflow_make.targets(r"make test TARGET=${{ matrix.target }}") == ["test"]
  assert workflow_make.targets(r"make ${{ matrix.target }}") == []
  assert workflow_make.targets("make \"$" + "{TARGET}\"") == []
  assert workflow_make.targets("make 'broken") == []
  assert workflow_make.targets("make \"quoted\"") == ["quoted"]
  assert workflow_make.targets("make foo\\ bar") == []
  assert workflow_make.targets("make a&& make b") == ["make", "b"]
}

test makefile_detection_is_conservative {
  assert workflow_make.declared(".PHONY: test lint\ntest:\n\t@echo hi\n") == ["test", "lint"]
  assert workflow_make.declared("include targets.mk\ntest:\n") == null
  assert workflow_make.declared(r"$(eval x)" + "\ntest:\n") == null
  assert workflow_make.declared(r"$(evalé x)" + "\ntest:\n") != null
  assert workflow_make.declared("ifeq (a,b)\ntest:\nendif\n") == null
  assert workflow_make.declared("ifeq (a,b)\nA = b\nendif\ntest:\n") == ["test"]
  assert workflow_make.declared("ifeq (a,b)\n  A = b\\  \nendif\n") == null
}

test checks_workflow_and_reports_missing_targets [fs, error] { |ctx|
  let root = ctx.temp_root
  let workflow = root / ".github" / "workflows" / "test.yml"
  workflow.dirname().mkdir()
  workflow.write("jobs:\n  test:\n    steps:\n      - run: make test\n      - run: make missing\n")
  (root / "Makefile").write(".PHONY: test\ntest:\n\t@echo ok\n")
  let rows = workflow_make.check(root, "acme/demo", ["tool"])?
  assert rows.len() == 1
  assert rows[0].file == ".github/workflows/test.yml"
  assert rows[0].message == "workflow runs make target 'missing', but the root Makefile does not define it"
}

test unicode_eval_word_boundaries_match_python {
  for character in ["é", "９", "𐐀", "²", "Ⅷ", "_"] {
    assert workflow_make.declared(r"$(eval" + character + " x)\ntest:\n") != null
  }
  for character in [" ", "-", "́", "\t"] {
    assert workflow_make.declared(r"$(eval" + character + "x)\ntest:\n") == null
  }
}

test shell_quotes_comments_and_explicit_operators {
  assert workflow_make.targets("make '' test") == ["test"]
  assert workflow_make.targets("make test#comment") == ["test"]
  assert workflow_make.targets("make b# comment\n\"unclosed") == []
  assert workflow_make.targets("make b# comment\n ; make c") == ["b", "c"]
  assert workflow_make.targets("make test ; make build") == ["test", "build"]
  assert workflow_make.targets("make test; make build") == ["make", "build"]
  assert workflow_make.targets("make -j 2 test") == []
  assert workflow_make.targets("make -j2 test") == ["test"]
  assert workflow_make.targets("make \\") == []
}

test missing_makefile_and_working_directory [fs, error] { |ctx|
  let root = ctx.temp_root
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  (directory / "test.yml").write("jobs:\n  test:\n    steps:\n      - run: make test\n")
  let missing = workflow_make.check(root, "acme/demo", [])?
  assert missing.len() == 1
  assert missing[0].message == "workflow runs make target 'test', but the repository has no root Makefile"
  (directory / "test.yml").write("jobs:\n  test:\n    working-directory: src\n    steps:\n      - run: make test\n")
  assert workflow_make.check(root, "acme/demo", [])?.is_empty()
}

test quoted_and_block_commands [fs, error] { |ctx|
  let root = ctx.temp_root
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  (directory / "test.yml").write("jobs:\n  test:\n    steps:\n      - run: \"make missing\"\n      - run: |\n          make ok\n          make absent\n      - run: 'make test'\n")
  (root / "Makefile").write("test:\nok:\n")
  let rows = workflow_make.check(root, "acme/demo", [])?
  assert [row.message for row in rows] == ["workflow runs make target 'missing', but the root Makefile does not define it", "workflow runs make target 'absent', but the root Makefile does not define it"]
}

test python_whitespace_boundaries {
  let separator = codec.decode("json", "\"\\u001f\"")?.require(Str)?
  assert workflow_make.declared(".PHONY: test" + separator + "lint\n") == ["test", "lint"]
  assert workflow_make.declared(separator + "test:\n") == []
}

test symlinked_makefile_is_not_followed [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let directory = root / ".github" / "workflows"
  directory.mkdir()
  (directory / "test.yml").write("- run: make test\n")
  let makefile = root / "Makefile"
  let linked = run.capture --text ln -s missing $makefile
  assert linked.status.ok
  let rows = workflow_make.check(root, "acme/demo", [])?
  assert rows.len() == 1
  assert rows[0].kind == "operational"
  assert rows[0].file == "Makefile"
  assert rows[0].message == "root makefile is a symlink and was not inspected"
}
