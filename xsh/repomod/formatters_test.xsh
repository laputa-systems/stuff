##! Formatter command and policy findings in disposable repositories.

use formatters

const empty = "version = 1\n"
const upstream = "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'upstream tree'\npaths = ['antt/**']\n"

test command_detection_matches_shell_cases {
  for item in [
    {text: "cargo fmt --all --check", expected: ["cargo fmt"]},
    {text: "cargo +nightly fmt --all", expected: ["cargo fmt"]},
    {text: "rustfmt --check src/lib.rs", expected: ["rustfmt"]},
    {text: "uv run --locked ruff format src tests", expected: ["ruff format"]},
    {text: "prettier --write .", expected: ["prettier"]},
    {text: "go fmt ./...", expected: ["go fmt"]},
    {text: "swiftformat --lint .", expected: ["swiftformat"]},
    {text: "$(ZIG_BIN) fmt --check zzz.zig", expected: ["zig fmt"]},
    {text: r"${ZIG} fmt --check .", expected: ["zig fmt"]},
    {text: "pip install black", expected: ["black"]},
  ] { assert formatters.commands(item.text) == item.expected, item.text }

  for text in [
    "$(ZIG_BIN) build test",
    "echo black",
    "complete -W 'black white' rg",
    "_describe -t $tag 'color name or r,g,b' '(\n  black blue green red cyan magenta yellow white\n)'>/dev/null",
    "colors=(\n  black\n  white\n)",
  ] {
    assert formatters.commands(text).is_empty(), text
  }

  assert formatters.commands("build() {\n  cargo fmt --check\n}") == ["cargo fmt"]
  assert formatters.commands("echo black\u{2028}cargo fmt") == ["cargo fmt"]
}

proc init(root: Path) {
  let result = run.capture --text git -C $root init -q
  assert result.status.ok, result.stderr
}

proc write(root: Path, relative: Str, text: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
}

proc stage(root: Path) {
  let result = run.capture --text git -C $root add -A
  assert result.status.ok, result.stderr
}

test swiftlint_variants_report_replacement [fs, process, error] { |ctx|
  let cases = [
    {
      path: ".swiftlint.yml",
      text: "disabled_rules: []\n",
    },
    {
      path: "macos/.swiftlint.yaml",
      text: "disabled_rules: []\n",
    },
    {
      path: "Makefile",
      text: "lint:\n\tswiftlint lint --strict\n",
    },
    {
      path: ".github/workflows/lint.yml",
      text: "jobs:\n  lint:\n    steps:\n      - run: nix develop -c swiftlint lint\n",
    },
    {
      path: "Package.swift",
      text: ".package(url: \"https://github.com/SimplyDanny/SwiftLintPlugins\", from: \"1.0.0\"),\n.package(url: \"https://github.com/realm/SwiftLint\", from: \"0.60.0\"),\n",
    },
  ]
  for index, item in cases {
    let root = ctx.temp_root / f"repo-{index}"
    root.mkdir()
    init(root)
    write(root, item.path, item.text)
    stage(root)
    let rows = formatters.check_with_policy(root, "acme/demo", ["tool"], empty)?
    assert rows.len() == 1 and rows[0].file == item.path, item.path
    assert rows[0].message == "SwiftLint is banned; use https://github.com/joshuarli/swift-bylaws"
  }
}

test approved_swift_package_is_not_reported [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(
    ctx.temp_root,
    "Package.swift",
    ".package(url: \"https://github.com/joshuarli/swift-bylaws\", branch: \"main\"),\n",
  )
  stage(ctx.temp_root)
  assert formatters.check_with_policy(ctx.temp_root, "acme/demo", ["tool"], empty)?.is_empty()
}

test vendored_and_workspace_excluded_configs_are_skipped [fs, process, error] { |ctx|
  init(ctx.temp_root)
  let hook = "repos:\n  - hooks:\n      - id: fmt\n        entry: cargo fmt --all\n"
  write(ctx.temp_root, ".pre-commit-config.yaml", hook)
  write(ctx.temp_root, "backend/vendor/rtls/.pre-commit-config.yaml", hook)
  write(ctx.temp_root, "Cargo.toml", "[workspace]\nexclude = ['upstream']\n")
  write(ctx.temp_root, "upstream/.pre-commit-config.yaml", hook)
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", ["tool"], empty)?
  assert rows.len() == 1 and rows[0].file == ".pre-commit-config.yaml"
  assert rows[0].message == "formatter commands are banned: cargo fmt"
}

test untracked_files_and_fork_workflow_scope [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(ctx.temp_root, ".github/workflows/upstream.yml", "steps:\n  - run: cargo fmt\n")
  write(ctx.temp_root, ".github/workflows/lint.yml", "steps:\n  - run: go fmt ./...\n")
  write(ctx.temp_root, "unused/.prettierrc", "{}\n")
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", ["fork"], empty)?
  assert [row.file ?? "" for row in rows] == [".github/workflows/lint.yml", "unused/.prettierrc"]
}

test manifest_dependencies_and_commands [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(
    ctx.temp_root,
    "package.json",
    "{\"devDependencies\":{\"prettier\":\"1\"},\"scripts\":{\"format\":\"ruff format src\"}}",
  )
  write(
    ctx.temp_root,
    "pyproject.toml",
    "[project]\ndependencies = ['black>=1']\n[tool.ruff.format]\nline-ending = 'lf'\n",
  )
  write(ctx.temp_root, "requirements-dev.txt", "yapf>=1 # note\n")
  write(ctx.temp_root, "ruff.toml", "[format]\nquote-style = 'single'\n")
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], empty)?
  assert [row.message for row in rows] == [
    "formatter dependencies or scripts are banned: prettier, ruff format",
    "formatter configuration or dependencies are banned: black, tool.ruff.format",
    "formatter dependencies are banned: yapf",
    "Ruff formatter configuration is banned: format",
  ]
}

test read_errors_and_invalid_documents_are_operational [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(ctx.temp_root, "package.json", "{bad")
  write(ctx.temp_root, "pyproject.toml", "[broken\n")
  let target = ctx.temp_root / "missing"
  let link = ctx.temp_root / "script.sh"
  assert (run.capture --text ln -s $target $link).status.ok
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], empty)?
  assert rows.len() == 3
  assert [row.kind for row in rows] == ["operational", "operational", "operational"]
  assert rows[2].message == "cannot read policy file: symbolic links are not followed"
}

test workflow_reads_only_run_steps_and_stops_at_dedent [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(
    ctx.temp_root,
    ".github/workflows/ci.yml",
    "name: prettier\njobs:\n  ci:\n    steps:\n      - name: rustfmt\n        run: |\n          echo gofmt\n          cargo +nightly fmt --check\n      - name: black\n        run: echo prettier\n",
  )
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], empty)?
  assert rows.len() == 1 and rows[0].message == "formatter commands are banned: cargo fmt"
}

test python_dependency_groups_and_poetry_groups [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(
    ctx.temp_root,
    "pyproject.toml",
    "[project]\nname = 'demo'\n[project.optional-dependencies]\ndev = ['black>=1']\n[dependency-groups]\ntest = ['yapf']\n[tool.poetry.group.dev.dependencies]\nprettier = '*'\n",
  )
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], empty)?
  assert rows.len() == 1 and rows[0].message == "formatter configuration or dependencies are banned: black, prettier, yapf"
}

test formatter_files_are_reported_even_as_symlinks [fs, process, error] { |ctx|
  init(ctx.temp_root)
  let target = ctx.temp_root / "missing"
  let link = ctx.temp_root / ".prettierrc"
  assert (run.capture --text ln -s $target $link).status.ok
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], empty)?
  assert rows.len() == 1 and rows[0].kind == "violation" and rows[0].message == "formatter-specific configuration files are banned"
}

test exempt_paths_are_not_reported_but_the_same_config_elsewhere_is [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(ctx.temp_root, "antt/rustfmt.toml", "edition = \"2024\"\n")
  write(ctx.temp_root, "antt/devloop.sh", "cargo fmt --all\n")
  write(ctx.temp_root, "tools/rustfmt.toml", "edition = \"2024\"\n")
  write(ctx.temp_root, "tools/devloop.sh", "cargo fmt --all\n")
  stage(ctx.temp_root)
  let rows = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], upstream)?
  assert [row.file ?? "" for row in rows] == [
    "tools/devloop.sh",
    "tools/rustfmt.toml",
    "fleet/policy/no-formatters.toml",
  ]
  assert rows[0].message == "formatter commands are banned: cargo fmt"
  assert rows[1].message == "formatter-specific configuration files are banned"
  assert rows[2].severity == "info" and rows[2].message == "2 findings exempted under antt/**: upstream tree"
  let other = formatters.check_with_policy(ctx.temp_root, "acme/other", [], upstream)?
  assert other.len() == 4
}

test stale_and_invalid_exemptions [fs, process, error] { |ctx|
  init(ctx.temp_root)
  write(ctx.temp_root, "tools/rustfmt.toml", "edition = \"2024\"\n")
  stage(ctx.temp_root)
  let stale = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], upstream)?
  assert [row.severity for row in stale] == ["error", "warning"]
  assert stale[1].message == "stale exemption under antt/**: it exempts no finding; remove it (upstream tree)"
  let whole = "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'fork'\n"
  let covered = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], whole)?
  assert covered.len() == 1 and covered[0].severity == "info"
  let broken = formatters.check_with_policy(ctx.temp_root, "acme/demo", [], "version = 1\n[[exempt]]\nreason = 'r'\n")?
  assert broken.len() == 1 and broken[0].kind == "operational" and broken[0].file == "fleet/policy/no-formatters.toml"
}

test check_reads_the_policy_beside_the_catalog [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "project"
  root.mkdir()
  init(root)
  write(root, "antt/rustfmt.toml", "edition = \"2024\"\n")
  stage(root)
  let catalog = ctx.temp_root / "fleet" / "catalog.toml"
  write(ctx.temp_root, "fleet/catalog.toml", "version = 4\n")
  assert env ({REPOMOD_CATALOG: f"{catalog}"}) { formatters.check(root, "acme/demo", [])? }?.len() == 1
  write(ctx.temp_root, "fleet/policy/no-formatters.toml", upstream)
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { formatters.check(root, "acme/demo", [])? }?
  assert rows.len() == 1 and rows[0].severity == "info"
}

test shipped_policy_exempts_rattle_upstream_trees_only [fs, process, error] { |ctx|
  init(ctx.temp_root)
  for path in ["antt/rustfmt.toml", "rattle/tools/.prettierrc", "x86-model/rustfmt.toml", "scripts/rustfmt.toml"] {
    write(ctx.temp_root, path, "{}\n")
  }

  write(ctx.temp_root, "antt/devloop.sh", "cargo fmt --all\n")
  stage(ctx.temp_root)
  let repo = ctx.file.parent().parent().parent()
  let policy = (repo / "fleet" / "policy" / "no-formatters.toml").read_text()?
  let rows = formatters.check_with_policy(ctx.temp_root, "laputa-systems/rattle", ["fork"], policy)?
  assert [row.file ?? "" for row in rows] == ["scripts/rustfmt.toml", "fleet/policy/no-formatters.toml"]
  assert rows[1].message.starts_with("4 findings exempted under antt/**, rattle/**, x86-model/**:")
  assert formatters.check_with_policy(ctx.temp_root, "acme/demo", ["fork"], policy)?.len() == 5
}
