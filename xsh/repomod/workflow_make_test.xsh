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
  assert workflow_make.declared("$(eval x)\ntest:\n") == null
  assert workflow_make.declared("$(evalé x)\ntest:\n") != null
  assert workflow_make.declared("ifeq (a,b)\ntest:\nendif\n") == null
  assert workflow_make.declared("ifeq (a,b)\nA = b\nendif\ntest:\n") == ["test"]
  assert workflow_make.declared("ifeq (a,b)\n  A = b\\  \nendif\n") == null
}

test literal_runtime_guard_preserves_target_detection {
  let runtime_guard = "ifeq ($(filter xsh zxsh,$(RUNTIME)),)\n$(error RUNTIME must be xsh or zxsh)\nendif\n"
  assert workflow_make.declared(runtime_guard + "coverage:\n", include_phony: false) == ["coverage"]
  assert workflow_make.declared("ifeq (a,b)\n$(error another failure)\nendif\ntest:\n") == ["test"]
  for bad in [
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "$(error RUNTIME must be xsh or zxsh) extra"),
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "$(error bad) # trailing"),
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "$(error $(RUNTIME))"),
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "$(error bad#message)"),
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "$(error bad\\message)"),
    runtime_guard.replace("$(error RUNTIME must be xsh or zxsh)", with: "\t$(error bad)"),
    runtime_guard.replace("endif\n", with: "endif extra\n"),
    runtime_guard.replace("endif\n", with: ""),
    runtime_guard.replace("endif\n", with: "coverage:\nendif\n"),
    runtime_guard.replace("ifeq ($(filter xsh zxsh,$(RUNTIME)),)", with: "ifeq bad"),
  ] {
    assert workflow_make.declared(bad + "coverage:\n", include_phony: false) == null
  }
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
    assert workflow_make.declared("$(eval" + character + " x)\ntest:\n") != null
  }

  for character in [" ", "-", "́", "\t"] {
    assert workflow_make.declared("$(eval" + character + "x)\ntest:\n") == null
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
  (directory / "test.yml").write(
    "jobs:\n  test:\n    steps:\n      - run: \"make missing\"\n      - run: |\n          make ok\n          make absent\n      - run: 'make test'\n",
  )
  (root / "Makefile").write("test:\nok:\n")
  let rows = workflow_make.check(root, "acme/demo", [])?
  assert [row.message for row in rows] == [
    "workflow runs make target 'missing', but the root Makefile does not define it",
    "workflow runs make target 'absent', but the root Makefile does not define it",
  ]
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

test required_targets_follow_make_precedence [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let repo = "acme/demo"
  for name in ["lint", "test", "clean"] {
    let missing = workflow_make.required(root, repo, name)?
    assert missing.len() == 1 and missing[0].file == "Makefile" and ! missing[0].fixable
  }

  (root / "Makefile").write("lint:\ntest:\nclean:\n\trm -rf ./dist\n")
  assert workflow_make.required(root, repo, "clean")?.is_empty()
  let preferred = root / "GNUmakefile"
  preferred.write(".PHONY: test clean lint\n")
  assert workflow_make.required(root, repo, "lint")?.is_empty()
  for name in ["test", "clean"] {
    let phony = workflow_make.required(root, repo, name)?
    assert phony.len() == 1 and phony[0].file == "GNUmakefile" and ! phony[0].fixable
  }

  preferred.remove()
  preferred.symlink(to: root / "Makefile")
  let linked = workflow_make.required(root, repo, "test")?
  assert linked[0].kind == "operational" and linked[0].file == "GNUmakefile"
}

test dynamic_makefiles_still_need_literal_targets [fs, process, error] { |ctx|
  let root = ctx.temp_root
  (root / "Makefile").write("include rules.mk\nall:\ntest :\nclean:\n")
  assert workflow_make.required(root, "acme/demo", "test")?.is_empty()
  assert workflow_make.required(root, "acme/demo", "clean")?.is_empty()
  let missing = workflow_make.required(root, "acme/demo", "lint")?
  assert "does not define a lint target" in missing[0].message
}

test lint_follows_prerequisites_once_and_ignores_unrelated_recipes [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "Makefile"
  (root / "Cargo.toml").write("[package]\nname = \"demo\"\n")
  (root / "package.json").write("{}")
  (root / "pyproject.toml").write("[project]\nname = \"demo\"\n")
  (root / "src").mkdir()
  (root / "src/main.rs").write("fn main() {}\n")
  (root / "main.py").write("pass\n")
  (root / "src/main.ts").write("export {};\n")
  file.write("lint: rules\nrules: lint\n\tflake8 --fix\n")
  let rows = workflow_make.required(root, "acme/demo", "lint")?
  assert rows.len() == 5
  assert "--fix" in rows[0].message and "cargo check" in rows[1].message
  assert "ruff" in rows[2].message and "flake8" in rows[3].message and "oxlint" in rows[4].message
  for js in ["pnpm run lint", "npm run check", "yarn run lint", "pnpm lint", "oxlint"] {
    file.write(f"lint: rs py js\nrs: lint\n\tcargo check\npy:\n\truff check .\njs:\n\t{js}\nfix:\n\tflake8 --fix\n")
    assert workflow_make.required(root, "acme/demo", "lint")?.is_empty()
  }

  file.write("lint:\n\tcargo check\n\tcargo clippy\n\truff check .\n\toxlint\n")
  let banned = workflow_make.required(root, "acme/demo", "lint")?
  assert [row.message for row in banned] == ["lint target must not run Clippy; use cargo check with warnings denied"]
}

test literal_lint_command_reference [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "Makefile"
  (root / "Cargo.toml").write("[package]\nname = \"demo\"\n")
  (root / "src").mkdir()
  (root / "src/main.rs").write("fn main() {}\n")
  let command = "LINT = CARGO_BUILD_WARNINGS=deny cargo check --all-targets\n"
  file.write(command + "lint:\n\t$(LINT)\n")
  assert workflow_make.required(root, "acme/demo", "lint")?.is_empty()
  file.write("CHECK := cargo check --all-targets\nlint:\n\t@$(CHECK)\n")
  assert workflow_make.required(root, "acme/demo", "lint")?.is_empty()
  for source in [
    command + "lint:\n\t@echo absent\n",
    "ifeq (a,b)\n" + command + "endif\nlint:\n\t$(LINT)\n",
    command + "LINT = echo absent\nlint:\n\t$(LINT)\n",
    command + "lint: LINT = echo absent\nlint:\n\t$(LINT)\n",
    "LINT = $(shell cargo check)\nlint:\n\t$(LINT)\n",
    command + "include other.mk\nlint:\n\t$(LINT)\n",
    command + "lint:\n\t@echo $(LINT)\n",
    command + "lint:\n  $(LINT)\n",
    command + "lint:\n\t@echo \\\n\t$(LINT)\n",
    "LINT = echo cargo check\nlint:\n\t$(LINT)\n",
    command + "lint:\n\t$(eval LINT=echo absent)\n\t$(LINT)\n",
  ] {
    file.write(source)
    assert ! workflow_make.required(root, "acme/demo", "lint")?.is_empty()
  }
}
