##! Language and role classification, command shapes and entry-point extraction.

use fnmatch
use language_class as class

const workflow = """
  name: ci
  jobs:
    test:
      steps:
        - uses: actions/checkout@v4
        - run: sh fleet/xsh xsh/ci/check.xsh
        - run: cargo test
        - run: python3 scripts/check.py
        - run: |
            set -eu
            mkdir -p out
            cp a out/
  """

pure none() -> class.Context { context([]) }

pure context(tags: List[Str], exceptions: List[class.Exception] = []) -> class.Context {
  class.Context(repository: "acme/demo", tags:, exceptions:)
}

pure text_of(path: Str, text: Str) -> Map[Str, Str] {
  let empty: Map[Str, Str] = {}
  empty.set(path, text)
}

pure exception(path: Str, role: class.Role) -> class.Exception {
  class.Exception(repository: "acme/demo", path:, role:, reason: "fixture")
}

test paths_and_shebangs_name_languages {
  assert class.path_language("src/a.py") == .Python
  assert class.path_language("a.tsx") == .TypeScript
  assert class.path_language("a.mjs") == .JavaScript
  assert class.path_language("deploy/run.sh") == .Shell
  assert class.path_language("Makefile") == .Make
  assert class.path_language("rules.mk") == .Make
  assert class.path_language("tool.xsh") == .Xsh
  assert class.path_language("types.d.ts") == null
  assert class.path_language("bundle.min.js") == null
  assert class.path_language("README.md") == null
  assert class.shebang_program("#!/usr/bin/env python3.12\n") == "python"
  assert class.shebang_program("#!/usr/bin/env -S node --flag\n") == "node"
  assert class.shebang_program("#!/bin/sh\n") == "sh"
  assert class.shebang_program("echo hi\n") == null
  assert class.program_language("bash") == .Shell
  assert class.program_language("bun") == .JavaScript
  assert class.program_language("xsh") == .Xsh
  assert class.program_language("swift") == null
  assert class.interpreter_of("python3") == .Cpython
  assert class.interpreter_of("/usr/bin/node") == .Node
  assert class.interpreter_of("sh") == null
}

test command_shapes_separate_delegation_tools_and_inline_logic {
  assert class.command_shape("sh fleet/xsh xsh/ci/check.xsh --all") == .ViaXsh
  assert class.command_shape("xsht test xsh/") == .ViaXsh
  assert class.command_shape("PATH=\"$PWD/fleet:$PATH\" sh fleet/repomod lint") == .ViaXsh
  assert class.command_shape("make test") == .ViaMake
  assert class.command_shape("cargo test --workspace") == .Tool
  assert class.command_shape("python3 scripts/check.py") == .Legacy
  assert class.command_shape("node --test test/a.mjs") == .Legacy
  assert class.command_shape("sh deploy/run.sh") == .Legacy
  assert class.command_shape("deploy/run.sh --fast") == .Legacy
  assert class.command_shape("uv run python tools/x.py") == .Legacy
  assert class.command_shape("pnpm run build") == .Tool
  assert class.command_shape("cd web && pnpm build") == .Script
  assert class.command_shape("jaq -e '.a | .b' file") == .Tool
  assert class.command_shape("curl -fsS url | tar x") == .Script
  assert class.command_shape("if [ -f x ]; then echo y; fi") == .Script
  assert class.block_shape(["cargo test", "cargo clippy"]) == .Script
  assert class.block_shape([]) == .Tool
}

test roles_follow_paths_tags_content_and_exceptions {
  let plain = context(["tool", "rust"])
  assert class.role(plain, "deploy/run.sh", .Shell, null) == .Orchestration
  assert class.role(plain, "scripts/build.py", .Python, null) == .Orchestration
  assert class.role(plain, "src/app.ts", .TypeScript, null) == .Application
  assert class.role(plain, "tests/test_app.py", .Python, null) == .Application
  assert class.role(plain, "docs/evidence/probe.py", .Python, null) == .Application
  assert class.role(plain, "build.py", .Python, null) == .Orchestration
  assert class.role(plain, "vite.config.ts", .TypeScript, null) == .Config
  assert class.role(plain, ".envrc", .Shell, null) == .Config
  assert class.role(plain, "vendor/lib/run.sh", .Shell, null) == .Vendored
  assert class.role(plain, "crates/mycrates-oracle/check.py", .Python, null) == .Oracle
  assert class.role(plain, "Makefile", .Make, null) == .Build
  assert class.role(context(["build", "python"]), "tools/x.py", .Python, null) == .Orchestration
  assert class.role(context(["build", "python"]), "src/x.py", .Python, null) == .Orchestration
  let fork = context(["fork", "rust"])
  assert class.role(fork, "scripts/run.sh", .Shell, null) == .Vendored
  assert class.role(fork, ".github/scripts/run.sh", .Shell, null) == .Orchestration
  let marked = context([], [exception("scripts/keep/*", .Application)])
  assert class.role(marked, "scripts/keep/a.py", .Python, null) == .Application
  assert class.role(marked, "scripts/other/a.py", .Python, null) == .Orchestration
  assert class.exception_role(marked, "scripts/keep/a.py") == .Application
  assert class.exception_role(marked, "src/a.py") == null
  let elsewhere = class.Context(repository: "acme/other", tags: [], exceptions: marked.exceptions)
  assert class.exception_role(elsewhere, "scripts/keep/a.py") == null
}

test bootstrap_shell_only_acquires_and_execs_xsh {
  let launcher = "#!/bin/sh\nset -eu\nsum=$(sha256sum < \"$runtime\")\n[ \"$sum\" = \"$digest\" ] || exit 1\nexec \"$runtime\" \"$root/cli.xsh\" \"$@\"\n# xsh runtime\n"
  assert class.bootstrap(launcher)
  assert class.bootstrap("#!/bin/sh\nexec xsh \"$(dirname \"$0\")/tool.xsh\" \"$@\"\n")
  assert ! class.bootstrap("#!/bin/sh\nset -eu\necho build\nexec make all\n")
  let wide = "#!/bin/sh\n" + [f"echo step {n}\n" for n in range(30)].join("") + "exec xsh run.xsh\n"
  assert ! class.bootstrap(wide)
  assert class.role(none(), "fleet/repomod", .Shell, launcher) == .Bootstrap
  assert class.role(none(), "fleet/repomod", .Shell, "#!/bin/sh\necho hi\n") == .Orchestration
}

const makefile = """
  .PHONY: test lint build-all shim

  CARGO ?= cargo
  version := 1

  test: ## Run tests
  	cargo test
  	cargo clippy

  lint:
  	sh fleet/xsht check xsh/

  shim:
  	@python3 tools/gen.py

  build-all:
  	cargo build

  out/app: main.o util.o
  	$(CC) -o $@ $^

  %.o: %.c
  	$(CC) -c $< -o $@
  """

test make_entries_separate_task_scripts_from_graphs [error] {
  let found = class.inspect(none(), ["Makefile"], text_of("Makefile", makefile))
  assert [row.name for row in found.entries] == ["test", "lint", "shim", "build-all", "out/app", "%.o"]
  let shapes: List[class.Shape] = [.Script, .ViaXsh, .Legacy, .Tool, .Graph, .Graph]
  assert [row.shape for row in found.entries] == shapes
  let eligible = [row.name for row in found.entries if row.eligible]
  assert eligible == ["test", "shim"]
  assert found.files[0].role == .Orchestration
  assert found.files[0].language == .Make
  let declared = class.inspect(
    context([], [exception("Makefile", .Build)]),
    ["Makefile"],
    text_of("Makefile", makefile),
  )
  assert [row for row in declared.entries if row.eligible].is_empty()
  assert declared.files[0].role == .Build
  let graph = class.inspect(none(), ["Makefile"], text_of("Makefile", "out/app: main.o\n\t$(CC) -o $@ $^\n"))
  assert graph.files[0].role == .Build
}

test workflow_run_blocks_have_shapes [error] {
  let path = ".github/workflows/ci.yml"
  let found = class.inspect(none(), [path], text_of(path, workflow))
  let shapes: List[class.Shape] = [.ViaXsh, .Tool, .Legacy, .Script]
  assert [row.shape for row in found.entries] == shapes
  assert [row.eligible for row in found.entries] == [false, false, true, true]
  let kinds: List[class.Kind] = [.CiRun, .CiRun, .CiRun, .CiRun]
  assert [row.kind for row in found.entries] == kinds
  assert found.entries[3].command == "mkdir -p out"
  let excused = class.inspect(context([], [exception(path, .Config)]), [path], text_of(path, workflow))
  assert [row for row in excused.entries if row.eligible].is_empty()
}

test inspection_classifies_files_and_reads_shebangs {
  let ctx = context(["tool"])
  let paths = [
    "scripts/run.py",
    "scripts/tool",
    "src/main.ts",
    "vendor/x.sh",
    "node_modules/a.js",
    "README.md",
    "bin/up.sh",
  ]
  let texts: Map[Str, Str] = {
    "scripts/run.py": "#!/usr/bin/env python3\nprint(1)\n",
    "scripts/tool": "#!/usr/bin/env node\nconsole.log(1)\n",
    "bin/up.sh": "echo up\n",
  }
  assert class.wants_text(ctx, "scripts/run.py")
  assert class.wants_text(ctx, "scripts/tool")
  assert class.wants_text(ctx, "bin/up.sh")
  assert ! class.wants_text(ctx, "src/main.ts")
  assert ! class.wants_text(ctx, "vendor/x.sh")
  assert ! class.wants_text(ctx, "node_modules/a.js")
  assert ! class.wants_text(context(["fork"]), "scripts/run.sh")
  assert class.wants_text(context(["fork"]), ".github/workflows/ci.yml")
  let found = class.inspect(ctx, paths, texts, ["scripts/run.py", "scripts/tool"])
  assert [row.path for row in found.files] == [
    "scripts/run.py",
    "scripts/tool",
    "src/main.ts",
    "vendor/x.sh",
    "bin/up.sh",
  ]
  let roles: List[class.Role] = [.Orchestration, .Orchestration, .Application, .Vendored, .Orchestration]
  let languages: List[class.Language] = [.Python, .JavaScript, .TypeScript, .Shell, .Shell]
  assert [row.role for row in found.files] == roles
  assert [row.language for row in found.files] == languages
  assert [row.executable for row in found.files] == [true, true, false, false, false]
  assert found.files[0].lines == 2
  let interpreters: List[class.Interpreter] = [.Cpython, .Node]
  assert [item.interpreter for item in found.needs] == interpreters
  assert [item.path for item in found.surfaces] == ["bin/up.sh"]
}

test bootstrap_is_posix_sh_that_execs_xsh_and_nothing_else {
  let verified = "#!/bin/sh\nset -eu\nsum=$(sha256sum < \"$runtime\")\n[ \"$sum\" = \"$digest\" ] || exit 1\nexec \"$runtime\" \"$root/cli.xsh\" \"$@\"\n"
  assert class.bootstrap(verified)
  assert class.bootstrap("#!/bin/sh\nexec sh \"$root/bootstrap/xsh-run\" \"$triple\" \"$root/tools/a.xsh\" \"$@\"\n")
  assert class.bootstrap("#!/bin/sh\nexec \"$bindir/xsh\" run.xsh \"$@\"\n")
  assert class.bootstrap("#!/bin/sh\nexec 9>\"$lock\"\nexec \"$product\" \"$@\"\n")
  assert ! class.bootstrap("#!/bin/sh\nset -eu\nsum=sha256\nexec \"$python\" \"$@\"\n# xsh runtime\n")
  assert ! class.bootstrap("#!/bin/sh\n# execs xsh\nexec python3 tool.py \"$@\"\n")
  assert ! class.bootstrap("#!/bin/sh\n# exec xsh later\necho no exec here\n")
  assert ! class.bootstrap("#!/bin/sh\nexec \"$real\" \"$@\"\n")
  assert ! class.bootstrap("#!/bin/bash\nexec xsh run.xsh\n")
  assert ! class.bootstrap("#!/bin/sh\npython3 prepare.py\nexec xsh run.xsh\n")
  assert ! class.bootstrap("#!/bin/sh\nexec xsh run.xsh\nexec python3 other.py\n")
}

test runners_and_make_variables_run_scripts {
  assert class.command_shape("npx tsx scripts/gen.ts") == .Legacy
  assert class.command_shape("pnpm exec tsx scripts/gen.ts") == .Legacy
  assert class.command_shape("pnpm dlx tsx gen.ts") == .Legacy
  assert class.command_shape("npx --yes node build.mjs") == .Legacy
  assert class.command_shape("npx prettier --check .") == .Tool
  assert class.command_shape("pnpm exec vitest run") == .Tool
  assert class.command_shape("$(PYTHON) scripts/gen.py") == .Script
  assert class.interpreter_of("$(PYTHON)") == .Cpython
  assert class.interpreter_of("\"$python\"") == .Cpython
  assert class.interpreter_of(r"${NODE}") == .Node
}

test suggested_roles_do_not_hide_scripts_in_odd_places {
  let plain = context(["tool"])
  assert class.role(plain, "deploy/run.zsh", .Shell, null) == .Orchestration
  assert class.role(plain, "scripts/oracle-sync.py", .Python, null) == .Orchestration
  assert class.role(plain, "tests/oracle/check.py", .Python, null) == .Oracle
  assert class.role(plain, "crates/x/fixture/run.sh", .Shell, null) == .Application
  assert class.role(plain, "tests/fixtures/a.py", .Python, null) == .Application
  let found = class.inspect(plain, ["crates/x/fixture/run.sh", "tests/fixtures/a.py"], text_of("a", ""))
  assert [row.path for row in found.files] == ["crates/x/fixture/run.sh", "tests/fixtures/a.py"]
  assert [row.covered for row in found.files] == [false, false]
  assert ! class.wants_text(plain, "tests/fixtures/a.py")
}

test make_graph_that_runs_a_script_is_an_entry_point [error] {
  let text = "out/gen.json: in.json\n\tpython3 scripts/gen.py $< > $@\n\nout/app: main.o\n\t$(CC) -o $@ $^\n\nout/table: in.json\n\t$(PYTHON) scripts/table.py $@\n"
  let found = class.inspect(none(), ["Makefile"], text_of("Makefile", text))
  assert [class.shape_name(row.shape) for row in found.entries] == ["legacy", "graph", "legacy"]
  assert [row.eligible for row in found.entries] == [true, false, true]
  assert [row.uncovered for row in found.entries] == [true, false, true]
}

test composite_actions_are_inspected_and_unreadable_files_are_problems [error] {
  let action = ".github/actions/setup/action.yml"
  let text = "name: setup\nruns:\n  using: composite\n  steps:\n    - run: python3 scripts/setup.py\n      shell: sh\n"
  let found = class.inspect(none(), [action], text_of(action, text))
  assert [row.path for row in found.entries] == [action]
  assert [row.eligible for row in found.entries] == [true]
  assert [item.path for item in found.surfaces] == [action]
  assert found.problems.is_empty()
  let bad = class.inspect(
    none(),
    [action, ".github/workflows/ci.yml", "Makefile"],
    text_of(action, "runs: [unclosed\n"),
  )
  let faults: List[class.Fault] = [.Malformed, .Unread, .Unread]
  assert [item.fault for item in bad.problems] == faults
  assert [item.path for item in bad.problems] == [action, ".github/workflows/ci.yml", "Makefile"]
  let duplicate = class.inspect(none(), [action], text_of(action, "runs:\n  steps: []\nruns:\n  steps: []\n"))
  assert [item.path for item in duplicate.problems] == [action]
}

test shell_that_execs_an_interpreter_needs_it [error] {
  let path = "tools/launch"
  let text = "#!/bin/sh\nset -eu\nexec \"$python\" \"$@\"\n"
  let found = class.inspect(none(), [path], text_of(path, text))
  assert found.files[0].role == .Orchestration
  assert ! found.files[0].covered
  let origins: List[class.Origin] = [.Exec]
  assert [item.origin for item in found.needs] == origins
  let interpreters: List[class.Interpreter] = [.Cpython]
  assert [item.interpreter for item in found.needs] == interpreters
}

test glob_fast_paths_agree_with_the_regex_translation {
  let patterns = [
    "*",
    "dir/*",
    "a/b.sh",
    "*.py",
    "x/*/y",
    "a?c",
    "[ab]/*",
    "dir/*.sh",
    "tools/atlas-vendor/*",
    "nested/dir/file",
  ]
  let paths = [
    "dir/a",
    "dir/sub/a.sh",
    "a/b.sh",
    "xa/b.sh",
    "t.py",
    "d/t.py",
    "x/q/y",
    "x/q/r/y",
    "abc",
    "a/c",
    "b/z",
    "dir",
    "tools/atlas-vendor/a/b.ts",
    "nested/dir/file",
    "",
  ]
  for pattern in patterns {
    let expression = regex.compile(fnmatch.glob_regex(pattern))?
    for path in paths {
      assert class.any_match([pattern], path) == expression.matches(path), f"{pattern} on {path}"
    }
  }
}

test executable_is_the_file_mode_not_the_shebang [error] {
  let text = "#!/usr/bin/env python3\nprint(1)\n"
  let found = class.inspect(
    none(),
    ["scripts/a.py", "scripts/b.py", "scripts/c"],
    text_of("scripts/a.py", text),
    ["scripts/b.py", "scripts/c"],
  )
  assert [row.executable for row in found.files] == [false, true]
  let interpreters: List[class.Interpreter] = [.Cpython]
  assert [item.interpreter for item in found.needs] == interpreters
}

test handoffs_to_the_pinned_xsh_are_not_scripts [error] {
  let launch = ["ci/xsh-release"]
  assert class.command_shape("sh ci/xsh-release pins", launch) == .ViaXsh
  assert class.command_shape("./ci/xsh-release pins", launch) == .ViaXsh
  assert class.command_shape("sh ci/other pins", launch) == .Legacy
  assert class.command_shape("sh ci/xsh-release pins") == .Legacy
  let xsh = "dev/bootstrap/xsh-run aarch64-unknown-linux-musl dev/bootstrap/xsh-runtime.lock dev/ci.xsh -- test"
  assert class.block_shape([xsh, "sh fleet/xsh y.xsh"]) == .ViaXsh
  assert class.block_shape([xsh, "echo done"]) == .Script
  let text = "#!/bin/sh\nset -eu\nsum=$(sha256sum < \"$runtime\")\nexec \"$runtime\" \"$@\"\n"
  let jobs = "jobs:\n  a:\n    steps:\n      - run: sh ci/xsh-release build\n      - run: sh ci/other build\n"
  let paths = ["ci/xsh-release", ".github/workflows/ci.yml", "Makefile"]
  let texts: Map[Str, Str] = {
    "ci/xsh-release": text,
    ".github/workflows/ci.yml": jobs,
    Makefile: "pins:\n\tsh ci/xsh-release pins\n\nother:\n\tsh ci/other pins\n",
  }
  let found = class.inspect(none(), paths, texts)
  assert [row.name for row in found.entries if row.eligible] == ["run", "other"]
  assert [row.name for row in found.entries if ! row.eligible] == ["run", "pins"]
  assert found.files[0].role == .Bootstrap
}
