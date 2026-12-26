##! Platform support policy on isolated Git repositories.

use fleet.intent
use path_exemptions
use platform_support

const exemption_path = "fleet/policy/x.toml"

const base = """
  version = 1
  compile_only_arch = ["wasm32", "bpfel", "bpfeb", "bpf"]
  platform_pairs = ["linux/amd64", "linux/arm64", "linux/arm64/v8", "darwin/arm64"]
  excluded_runners = '^(windows-.*|macos-.*-intel|macos-1[0-3](\\..*)?(-.*)?)$'
  skip_components = ["docs", "vendor", "fixtures"]
  skip_suffixes = [".md", ".lock", ".txt"]
  [[host]]
  arch = ["x86_64", "amd64"]
  os = ["linux"]
  abi = ["musl"]
  [[host]]
  arch = ["aarch64", "arm64"]
  os = ["linux"]
  abi = ["musl"]
  [[host]]
  arch = ["aarch64", "arm64", "arm64e"]
  os = ["darwin", "macos", "macosx"]
  abi = []
  """

proc write(root: Path, name: Str, text: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(text)
}

proc init(root: Path) {
  let result = run.capture --text git -C $root init -q
  assert result.status.ok, result.stderr
}

proc stage(root: Path) {
  let result = run.capture --text git -C $root add -A
  assert result.status.ok, result.stderr
}

# Records a second spelling in the index only: a file system that ignores case cannot hold both.
proc stage_name(root: Path, name: Str, source: Str) {
  let blob = run.capture --text git -C $root rev-parse f":{source}"
  assert blob.status.ok, blob.stderr
  let entry = f"100644,{blob.stdout.trim()},{name}"
  let result = run.capture --text git -C $root -c core.ignorecase=false update-index --add --cacheinfo $entry
  assert result.status.ok, result.stderr
}

test target_spellings_and_compile_only [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(
    root,
    "Makefile",
    "SUPPORTED := x86_64-unknown-linux-musl aarch64-unknown-linux-musl aarch64-apple-darwin\nZIG := x86_64-linux-musl aarch64-macos\nCOMPILE_ONLY := wasm32-unknown-unknown bpfel-unknown-none\nGLIBC := x86_64-unknown-linux-gnu\nWINDOWS := x86_64-pc-windows-msvc\nINTEL_MAC := x86_64-apple-darwin\nVAGUE := x86_64-linux\n",
  )
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.message for row in rows] == [
    "names excluded target 'x86_64-unknown-linux-gnu'",
    "names excluded target 'x86_64-pc-windows-msvc'",
    "names excluded target 'x86_64-apple-darwin'",
  ]
  assert [row.line ?? 0 for row in rows] == [4, 5, 6]
}

test platform_pairs_and_runners [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  let source = "jobs:\n  build:\n    strategy:\n      matrix:\n        os: [ubuntu-26.04, windows-2025, macos-15-intel, xcode-27]\n    runs-on: matrix.os\n    steps:\n      - run: docker buildx build --platform linux/amd64,linux/arm64,linux/arm/v7 .\n"
  write(root, ".github/workflows/ci.yml", source)
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.message for row in rows] == [
    "runs on excluded runner 'windows-2025'",
    "runs on excluded runner 'macos-15-intel'",
    "names excluded platform 'linux/arm/v7'",
  ]
  assert [row.line ?? 0 for row in rows] == [5, 5, 8]
}

test source_conditionals_and_platform_files [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(
    root,
    "src/lib.rs",
    "#[cfg(windows)]\nfn a() {}\n#[cfg(target_os = \"macos\")]\nfn b() {}\n#[cfg(any(target_os = \"linux\", target_os = \"freebsd\"))]\nfn c() {}\n",
  )
  write(root, "tool.py", "import sys\nif sys.platform == 'win32':\n    pass\n")
  write(root, "cli.ts", "if (process.platform === 'win32') {}\n")
  write(root, "Cargo.toml", "[target.'cfg(windows)'.dependencies]\nwindows-sys = \"0.61\"\n")
  write(root, "src/pipe_windows.rs", "pub fn open() {}\n")
  write(root, "src/pipe_unix.rs", "pub fn open() {}\n")
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.file ?? "" for row in rows] == [
    "Cargo.toml",
    "cli.ts",
    "src/lib.rs",
    "src/lib.rs",
    "src/pipe_windows.rs",
    "tool.py",
  ]
  assert [row.code ?? "" for row in rows] == ["dependency", "code", "code", "code", "code", "code"]
}

test committed_tree_and_resolution [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "README", "a\n")
  write(root, "docs/Notes.txt", "a\n")
  write(root, "bad:name", "a\n")
  write(root, "pyproject.toml", "[project]\nname = 'demo'\n")
  write(root, "uv.lock", "version = 1\n")
  write(root, "web/pnpm-lock.yaml", "lockfileVersion: '9.0'\n")
  write(root, "web/pnpm-workspace.yaml", "supportedArchitectures:\n  os: [linux, darwin]\n")
  let target = root / "README"
  let link = root / "link"
  assert (run.capture --text ln -s $target $link).status.ok
  stage(root)
  stage_name(root, "docs/notes.txt", "docs/Notes.txt")
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.code ?? "" for row in rows] == ["tree", "tree", "tree", "resolution"]
  assert [row.file ?? "" for row in rows] == ["bad:name", "link", "docs/notes.txt", "pyproject.toml"]
}

test forks_and_stale_exemptions [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "src/lib.rs", "#[cfg(windows)]\nfn a() {}\n")
  stage(root)
  assert platform_support.check_with_policy(root, "acme/demo", ["fork"], base)?.is_empty()
  assert platform_support.check_with_policy(root, "acme/demo", ["fork", "fork-diverged"], base)?.len() == 1
  let policy = base + "\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'fork'\n"
  let rows = platform_support.check_with_policy(root, "acme/demo", ["fork"], policy)?
  assert rows.len() == 1 and rows[0].severity == "warning"
  assert rows[0].message == "stale exemption in the whole repository: it exempts no finding; remove it (fork)"
}

test scoped_and_fleet_exemptions_account_for_findings [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "upstream/src/lib.rs", "#[cfg(windows)]\n#[cfg(target_os = \"freebsd\")]\n")
  write(root, "src/lib.rs", "#[cfg(windows)]\n")
  write(root, "AGENTS.md", "a\n")
  let target = root / "AGENTS.md"
  let link = root / "CLAUDE.md"
  assert (run.capture --text ln -s $target $link).status.ok
  stage(root)
  let policy = base + "\n[[exempt]]\nrepository = 'ACME/demo'\nreason = 'upstream'\npaths = ['upstream/**']\n[[fleet_exempt]]\nreason = 'agent links'\npaths = ['**/CLAUDE.md']\n"
  let rows = platform_support.check_with_policy(root, "acme/demo", [], policy)?
  assert rows.len() == 3
  assert rows[0].file == "src/lib.rs" and rows[0].severity == "warning"
  assert rows[1].message == "2 findings exempted under upstream/**: upstream" and rows[1].severity == "info"
  assert rows[2].message == "1 finding exempted under fleet-wide paths: agent links" and rows[2].severity == "info"
}

test invalid_exemptions_and_unreadable_manifest [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "pyproject.toml", "[project\n")
  write(root, "uv.lock", "version = 1\n")
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].file == "pyproject.toml"
  let broken = base + "\n[[exempt]]\nrepository = 'acme/demo'\n"
  let problems = platform_support.check_with_policy(root, "acme/demo", [], broken)?
  assert problems.len() == 1 and problems[0].kind == "operational" and problems[0].file == "fleet/policy/platforms.toml"
  assert "needs a non-empty reason" in problems[0].message
}

test windows_names_need_go_or_sibling_evidence [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  for file in [
    "cloudflare/src/cli/windows.ts",
    "tests/tmux_windows.rs",
    "zig/src/core/lanes/windows.zig",
    "conn/pipe_windows.go",
    "conn/pipe_windows_amd64.go",
    "sys/windows.rs",
    "sys/unix.rs",
    "term/size_windows.zig",
    "term/size_posix.zig",
    "src/fs_freebsd.rs",
  ] { write(root, file, "\n") }

  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.file ?? "" for row in rows] == [
    "conn/pipe_windows.go",
    "conn/pipe_windows_amd64.go",
    "src/fs_freebsd.rs",
    "sys/windows.rs",
    "term/size_windows.zig",
  ]
}

test unicode_columns_and_lossy_utf8 [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  let file = root / "data"
  let contents = bytes.concat(
    [bytes.from_text("é "), bytes.from_ints([255])?, bytes.from_text(" x86_64-unknown-linux-gnu\n")],
  )
  file.write(contents)
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert rows.len() == 1 and rows[0].code == "target" and rows[0].column == 5
}

test disabled_or_binary_content_is_not_scanned [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "docs/example.rs", "#[cfg(windows)]\n")
  let binary = root / "binary.rs"
  binary.write(bytes.concat([bytes.from_ints([0])?, bytes.from_text("#[cfg(windows)]\n")]))
  write(root, "note.md", "x86_64-unknown-linux-gnu\n")
  stage(root)
  assert platform_support.check_with_policy(root, "acme/demo", [], base)?.is_empty()
}

test missing_git_repository_is_operational [fs, process, env, error] { |ctx|
  env ({GIT_CEILING_DIRECTORIES: f"{ctx.temp_root.parent()}"}) {
    let rows = platform_support.check_with_policy(ctx.temp_root, "acme/demo", [], base)?
    assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].file == null
  }
}

test exemption_policy_rejects_invalid_scopes [fs, process, error] { |ctx|
  let samples = [
    "[[exempt]]\nrepository = 'acme/demo'\n",
    "[[exempt]]\nrepository = 'acme/demo'\nreason = ' '\n",
    "[[fleet_exempt]]\npaths = ['**/CLAUDE.md']\n",
    "[[exempt]]\nreason = 'r'\n",
    "[[exempt]]\nrepository = 'acme'\nreason = 'r'\n",
    "[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npath = ['src/**']\n",
    "[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npaths = []\n",
    "[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npaths = ['/src/**']\n",
    "[[fleet_exempt]]\nreason = 'r'\n",
  ]
  for sample in samples {
    let rows = platform_support.check_with_policy(ctx.temp_root, "acme/demo", [], base + "\n" + sample)?
    assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].file == "fleet/policy/platforms.toml", sample
  }
}

test conditionals_across_supported_languages [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "build.zig", "if (os.tag == .windows) {}\n")
  write(root, "app.swift", "#if os(iOS)\n#endif\n")
  write(root, "lib.c", "#ifdef _WIN32\n#endif\n")
  write(root, "main.go", "//go:build windows\npackage main\n")
  write(root, "requirements.txt", "pkg; sys_platform == 'win32'\n")
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert [row.file ?? "" for row in rows] == ["app.swift", "build.zig", "lib.c", "main.go"]
  assert [row.code ?? "" for row in rows] == ["code", "code", "code", "code"]
}

test shipped_policy_applies_on_disposable_checkout [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "Makefile", "target = x86_64-unknown-linux-gnu\n")
  stage(root)
  let repo = ctx.file.parent().parent().parent()
  let policy = (repo / "fleet" / "policy" / "platforms.toml").read_text()?
  let rows = platform_support.check_with_policy(root, "acme/demo", [], policy)?
  assert rows.len() == 1 and rows[0].message == "names excluded target 'x86_64-unknown-linux-gnu'"
}

test whole_repository_exemption_keeps_operational_findings [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "src/lib.rs", "#[cfg(windows)]\n")
  write(root, "pyproject.toml", "[project\n")
  write(root, "uv.lock", "version = 1\n")
  let target = root / "src" / "lib.rs"
  let link = root / "link"
  assert (run.capture --text ln -s $target $link).status.ok
  stage(root)
  let policy = base + "\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'upstream fork'\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'gone'\npaths = ['old/**']\n"
  let rows = platform_support.check_with_policy(root, "acme/demo", [], policy)?
  assert rows.len() == 3 and rows[0].kind == "operational"
  assert rows[1].message == "2 findings exempted in the whole repository: upstream fork" and rows[1].severity == "info"
  assert rows[2].message == "stale exemption under old/**: it exempts no finding; remove it (gone)" and rows[2].severity == "warning"
}

test unicode_case_collisions_use_casefold [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "Straße", "a\n")
  stage(root)
  stage_name(root, "STRASSE", "Straße")
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert rows.len() == 1 and rows[0].file == "Straße"
  assert rows[0].message == "differs from 'STRASSE' only by case; apfs and exfat see one file"
}

test control_character_path_is_escaped_in_tree_diagnostic [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(root, "bad\u{1}name", "data\n")
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  assert rows.len() == 1 and rows[0].code == "tree"
  assert rows[0].message == "path component 'bad\\x01name' is invalid on exfat"
}

test parse_reads_scoped_and_fleet_entries {
  let rows = path_exemptions.parse(
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = ' r '\npaths = ['a/**']\n[[fleet_exempt]]\nreason = 'f'\npaths = ['**/x']\n",
    exemption_path,
  )?
  assert rows.len() == 2
  assert rows[0].repository == "acme/demo" and rows[0].reason == "r" and rows[0].paths == ["a/**"]
  assert rows[1].repository == null and rows[1].paths == ["**/x"]
  assert path_exemptions.parse("version = 1\n", exemption_path)?.is_empty()
}

test parse_rejects_malformed_policy {
  for source in [
    "",
    "version = 2\n",
    "version = 1\n[other]\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\n",
    "version = 1\n[[exempt]]\nreason = 'r'\n",
    "version = 1\n[[exempt]]\nrepository = 'acme'\nreason = 'r'\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npaths = []\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npaths = ['/a']\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\nfile = 'a'\n",
    "version = 1\n[[fleet_exempt]]\nreason = 'r'\n",
  ] { assert path_exemptions.parse(source, exemption_path) is Err(_), source }
}

test globs_keep_single_star_within_a_component {
  assert path_exemptions.covers(["antt/**"], "antt/devloop.sh")?
  assert path_exemptions.covers(["antt/**"], "antt/a/b/rustfmt.toml")?
  assert path_exemptions.covers(["**/rustfmt.toml"], "rustfmt.toml")?
  assert path_exemptions.covers(["src/*.rs"], "src/lib.rs")?
  assert ! path_exemptions.covers(["src/*.rs"], "src/a/lib.rs")?
  assert ! path_exemptions.covers(["antt/**"], "tools/antt/devloop.sh")?
  assert ! path_exemptions.covers(["antt/**"], "antt")?
}

test shipped_exemption_policies_name_active_catalog_repositories [fs, error] { |ctx|
  let repo = ctx.file.parent().parent().parent()
  let catalog = codec.decode("toml", (repo / "fleet" / "catalog.toml").read_text()?)?.require(intent.Object)?
  let owners = intent.field(catalog, "repos").require(intent.Object)?
  for name in ["generated-artifacts.toml", "no-formatters.toml"] {
    let rows = path_exemptions.parse((repo / "fleet" / "policy" / name).read_text()?, name)?
    for row in rows {
      guard let key = row.repository else { continue }
      let parts = key.split("/")
      let owner = (owners.get(parts[0]) ?? {}).require(intent.Object) ?? {}
      let tags = intent.field(owner, parts[1]).require(List[Str]) ?? ["IGNORE"]
      assert "IGNORE" not in tags, f"{name}: {key} is not an active catalog repository"
    }
  }
}

test separator_prefilters_and_workflow_comments [fs, process, error] { |ctx|
  let root = ctx.temp_root
  init(root)
  write(
    root,
    "Makefile",
    "ordinary words\nx86_64 linux musl\nlinux amd64\né x86_64-pc-windows-msvc linux/arm/v7\n",
  )
  write(
    root,
    ".github/workflows/ci.yml",
    "jobs:\n  # runs-on: windows-2025\n  build:\n    runs-on: windows-2025 # macos-15-intel\n",
  )
  stage(root)
  let rows = platform_support.check_with_policy(root, "acme/demo", [], base)?
  let targets = [row for row in rows if row.file == "Makefile"]
  assert [row.message for row in targets] == [
    "names excluded target 'x86_64-pc-windows-msvc'",
    "names excluded platform 'linux/arm/v7'",
  ]
  assert [row.line ?? 0 for row in targets] == [4, 4]
  assert [row.column ?? 0 for row in targets] == [3, 26]
  let runners = [row for row in rows if row.file == ".github/workflows/ci.yml"]
  assert [row.message for row in runners] == ["runs on excluded runner 'windows-2025'"]
  assert [row.line ?? 0 for row in runners] == [4]
  assert [row.column ?? 0 for row in runners] == [14]
  assert rows.len() == 3
}
