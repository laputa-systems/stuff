##! The lint command run against a fixture catalog, policy and checkout, with a loopback GitHub.

use finding

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Linted = {code: Int, rows: List[finding.Finding], stderr: Str}

const shell_policy = "version = 1\n[[rule]]\ncommands = [\"shasum\"]\nuse = \"sha256sum\"\n"
const registries = """
enforce = true
[cargo]
source = "sparse+https://cargo.example/index/"
native = "sparse+https://cargo.example/native/"
[npm]
registry = "https://npm.example/"
allowed = []
[python]
index = "https://pypi.example/simple/"
[artifacts]
mirror = "https://mirror.example/"
alpine = "https://mirror.example/alpine/"
"""
const migrated = """
version = 1
[[migrated]]
repository = "acme/demo"
paths = ["*"]
baseline = ""
reason = "XSH-first."
"""
const retained = """
version = 1
[mutation-lane]
repositories = []
[coverage-target]
repositories = []
[strict-profile."acme/demo"]
settings = ["rust.unsafe_code=forbid"]
"""
const prerelease = """
on:
  workflow_dispatch:
jobs:
  release:
    runs-on: ubuntu-latest
    steps:
      - run: cargo build --release
      - run: gh release create "release-$GITHUB_SHA" --prerelease demo.tar.xz
"""

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

proc fleet(directory: Path, policies: Map[Str], tags: List[Str] = ["tool"]) -> Result[Path] {
  let catalog = directory / "catalog.toml"
  (directory / "policy").mkdir()
  let listed = [f"\"{tag}\"" for tag in tags].join(", ")
  catalog.write(
    f"version = 3\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ndemo = [{listed}]\n",
  )
  for {key, value} in policies { (directory / "policy" / key).write(value) }
  Ok(catalog)
}

proc checkout(directory: Path, files: Map[Str]) -> Result[Path] {
  for {key, value} in files {
    let file = directory / key
    file.parent().mkdir()
    file.write(value)
  }

  cd (directory) {
    run git init -q .
    run git remote add origin "https://github.com/acme/demo.git"
    run git add -A
  }
  Ok(directory)
}

proc lint(ctx: Ctx, base: Str, ambient: Path, catalog: Path, root: Path, rules: List[Str], strict = false) -> Result[Linted] {
  let selected: List[Str] = collect { for rule in rules { yield @["--rule", rule] } }
  let strict_flag = if strict { ["--strict"] } else { [] }
  let ran = env ({REPOMOD_CATALOG: f"{ambient}", GITHUB_API_URL: base, GH_ENTERPRISE_TOKEN: "test-token"}) {
    run.capture --text --timeout=60s ${ctx.xsh_bin} ${ctx.file.parent() / "cli.xsh"} lint --json --catalog $catalog \
      --repo acme/demo --checkout $root @selected @strict_flag
  }?
  let rows = if ran.stdout == "" { [] } else { json.decode(ran.stdout)?.require(List[finding.Finding])? }
  Ok({code: ran.status.exit_code()?, rows, stderr: ran.stderr})
}

test owner_gate_is_informational_even_in_strict_lint [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-owner-gate")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(root / "demo", {"TODO.md": "- [ ] Waiting for owner approval.\n"})?
  let catalog = fleet(root / "fleet", {})?
  let result = lint(ctx, base, catalog, catalog, demo, ["owner-gate"], strict: true)?
  assert result.code == 0, result.stderr
  assert result.rows.len() == 1 and result.rows[0].severity == "info"
}

test the_policy_beside_the_selected_catalog_decides_the_findings [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-catalog")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(root / "demo", {"antt/rustfmt.toml": "edition = \"2024\"\n"})?
  let ambient = fleet(root / "ambient", {"no-formatters.toml": "version = 1\n"})?
  let exempt = "version = 1\n[[exempt]]\nrepository = \"acme/demo\"\nreason = \"upstream tree\"\npaths = [\"antt/**\"]\n"
  let selected = fleet(root / "selected", {"no-formatters.toml": exempt})?
  let strict = lint(ctx, base, selected, ambient, demo, ["no-formatters"])?
  assert strict.code == 1 and [row.severity for row in strict.rows] == ["error"], strict.stderr
  let covered = lint(ctx, base, ambient, selected, demo, ["no-formatters"])?
  assert covered.code == 0 and [row.severity for row in covered.rows] == ["info"], covered.stderr
  assert "upstream tree" in covered.rows[0].message
}

test ordinary_lint_preserves_historical_warnings_and_enforces_empty_baselines [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-migrated-scripting")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(root / "demo", {"old.py": "print(1)\n", Makefile: "test:\n\tpython3 old.py\n"})?
  run git -C $demo -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm baseline
  let baseline = (run.text git -C $demo rev-parse HEAD).trim()
  let policy = migrated.replace("baseline = \"\"", with: f"baseline = \"{baseline}\"")
  let catalog = fleet(root / "fleet", {"language-policy.toml": policy})?
  let clean = lint(ctx, base, catalog, catalog, demo, ["legacy-scripting"])?
  assert clean.code == 0 and clean.rows.is_empty(), clean.stderr
  (demo / "new.py").write("print(2)\n")
  (demo / "launch.sh").write("#!/bin/sh\nexec xsh \"$0.xsh\"\n")
  (demo / "Makefile").write("test:\n\tpython3 old.py\nextra:\n\tpython3 new.py\n")
  let workflow = demo / ".github/workflows/ci.yml"
  workflow.parent().mkdir()
  workflow.write("jobs:\n  test:\n    steps:\n      - run: python3 new.py\n")
  let warnings = lint(ctx, base, catalog, catalog, demo, ["legacy-scripting"])?
  assert warnings.code == 0, warnings.stderr
  assert [row.severity for row in warnings.rows] == ["warning", "warning", "warning"]
  (catalog.parent() / "policy/language-policy.toml").write(migrated)
  let rejected = lint(ctx, base, catalog, catalog, demo, ["legacy-scripting"])?
  assert rejected.code == 1, rejected.stderr
  assert [row.file ?? "" for row in rejected.rows] == [".github/workflows/ci.yml", "Makefile", "Makefile", "new.py", "old.py"]
  assert [row.severity for row in rejected.rows] == ["error", "error", "error", "error", "error"]
}

test lint_skips_the_rules_a_repository_ignores [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-ignored")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(root / "demo", {"antt/rustfmt.toml": "edition = \"2024\"\n"})?
  let catalog = fleet(root / "fleet", {"no-formatters.toml": "version = 1\n"})?
  let local = lint(ctx, base, catalog, catalog, demo, ["no-formatters"])?
  assert local.code == 1 and local.rows.len() == 1, local.stderr
  let remote = lint(ctx, base, catalog, catalog, demo, ["topics"])?
  assert remote.code != 0, remote.stderr
  catalog.write(
    catalog.read_text()? + "[overrides.\"acme/demo\"]\nignore = [\"no-formatters\", \"topics\"]\nignore_reason = \"fixture\"\n",
  )
  for name in ["no-formatters", "topics"] {
    let ignored = lint(ctx, base, catalog, catalog, demo, [name])?
    assert ignored.code == 0 and ignored.rows.is_empty(), ignored.stderr
  }
}

test a_directory_that_cannot_be_read_fails_every_rule_that_walks_the_checkout [
  fs,
  net,
  process,
  env,
  time,
  error,
] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-unreadable")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(root / "demo", {"sealed/tool.sh": "true\n", ".github/workflows/ci.yml": "on: push\njobs: {}\n"})?
  let catalog = fleet(
    root / "fleet",
    {"shell-portability.toml": shell_policy, "language-policy.toml": migrated},
  )?
  (root / "fleet/registries.toml").write(registries)
  let sealed = demo / "sealed"
  sealed.chmod(0o000)
  defer { sealed.chmod(0o700) }
  let walking = ["gha-syntax", "language-tags", "legacy-scripting", "registry-sources", "shell-portability"]
  let walked = lint(ctx, base, catalog, catalog, demo, walking)?
  assert walked.code == 2, walked.stderr
  assert [row.rule for row in walked.rows] == walking
  for row in walked.rows {
    assert row.kind == "operational" and "sealed" in row.message and "Permission denied" in row.message, row.message
  }

  let github = demo / ".github"
  github.chmod(0o000)
  defer { github.chmod(0o700) }
  let hidden = lint(ctx, base, catalog, catalog, demo, ["gha-test-workflow"])?
  assert hidden.code == 2, hidden.stderr
  assert [row.kind for row in hidden.rows] == ["operational"] and ".github" in hidden.rows[0].message
}

test a_directory_that_cannot_be_read_fails_every_rule_that_searches_for_manifests [
  fs,
  net,
  process,
  env,
  time,
  error,
] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-unsearchable")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(
    root / "demo",
    {
      "Cargo.toml": "[workspace]\nmembers = [\"sealed/*\"]\n",
      "package.json": "{\"name\": \"demo\", \"private\": true, \"workspaces\": [\"sealed/*\"]}\n",
      "package-lock.json": "{\"lockfileVersion\": 3, \"packages\": {}}\n",
      "sealed/demo/keep": "",
      ".github/workflows/release.yml": prerelease,
    },
  )?
  var policies: Map[Str] = {}
  for entry in fs.children(ctx.file.parent().parent().parent() / "fleet/policy")? {
    if entry.path.name().ends_with(".toml") { policies = policies.set(entry.path.name(), entry.path.read_text()?) }
  }
  policies = policies.set("retention.toml", retained)
  let catalog = fleet(root / "fleet", policies, ["tool", "rust", "crates-io", "npm", "python"])?
  (root / "fleet/registries.toml").write(registries)
  let sealed = demo / "sealed"
  sealed.chmod(0o000)
  defer { sealed.chmod(0o700) }
  let searching = [
    "audit-banned",
    "binary-release-tags",
    "cargo-release",
    "linux-musl-toolchain",
    "npm-release",
    "owned-tool-substitution",
    "python-network-tests",
    "strict-profile",
  ]
  let searched = lint(ctx, base, catalog, catalog, demo, searching)?
  assert searched.code == 2, searched.stderr
  let failed = [row for row in searched.rows if row.kind == "operational" and "sealed" in row.message and "Permission denied" in row.message]
  assert [row.rule for row in failed] == searching, [f"{row.rule}: {row.message}" for row in searched.rows].join("; ")
}

test a_file_that_cannot_be_reached_is_not_reported_as_absent [fs, net, process, env, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lint-unreachable")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${ctx.file.parent() / "lint_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let demo = checkout(
    root / "demo",
    {
      "Cargo.toml": "[workspace]\nmembers = [\"crates/a\"]\n[package]\nname = \"demo\"\nversion = \"0.1.0\"\n",
      Makefile: "test:\n\tsh scripts/test.sh\n\t$(MAKE) -C sub test\n",
      ".cargo/mutants-gate.toml": "scope = []\n",
      ".github/tools.lock.json": "{\"schema\": 1, \"tools\": {}}\n",
      ".github/workflows/ci.yml": "on: pull_request\njobs:\n  test:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: make test\n      - run: sh scripts/test.sh\n",
      ".github/workflows/release.yml": prerelease,
      "crates/a/Cargo.toml": "[package]\nname = \"a\"\nversion = \"0.1.0\"\n",
      "scripts/test.sh": "cargo test\npytest\n",
      "src/main.rs": "fn main() {}\n",
      "sub/Makefile": "test:\n\tcargo test\n",
      "tools/sync/tools.lock.json": "{\"schema\": 1, \"tools\": {}}\n",
    },
  )?
  var policies: Map[Str] = {}
  for entry in fs.children(ctx.file.parent().parent().parent() / "fleet/policy")? {
    if entry.path.name().ends_with(".toml") { policies = policies.set(entry.path.name(), entry.path.read_text()?) }
  }
  policies = policies.set(
    "retention.toml",
    retained.replace("[mutation-lane]\nrepositories = []", with: "[mutation-lane]\nrepositories = [\"acme/demo\"]"),
  )
  let catalog = fleet(root / "fleet", policies, ["tool", "rust", "crates-io", "python"])?
  (root / "fleet/registries.toml").write(registries)
  (root / "mirror").symlink(to: (ctx.file.parent().parent().parent() / "mirror").resolve()?)
  for row in [
    {sealed: ".cargo", rules: ["mutants-diff-lane"]},
    {
      sealed: ".github",
      rules: ["alpine-apk-repository", "buildlib-usage", "gha-lint-workflow", "platform-support", "tools-lock"],
    },
    {sealed: ".github/workflows", rules: ["alpine-apk-repository", "gha-lint-workflow"]},
    {sealed: "crates", rules: ["cargo-release", "strict-profile"]},
    {sealed: "scripts", rules: ["cargo-release", "compile-cache", "pytest-parallel", "test-network-isolation"]},
    {
      sealed: "src",
      rules: ["binary-release-notes", "binary-release-static", "binary-release-tags", "rust-release-profiles"],
    },
    {sealed: "sub", rules: ["test-network-isolation"]},
    {sealed: "tools/sync", rules: ["tools-lock"]},
  ] {
    let sealed = demo / row.sealed
    sealed.chmod(0o000)
    let ran = lint(ctx, base, catalog, catalog, demo, row.rules)
    sealed.chmod(0o700)
    let linted = ran?
    assert linted.code == 2, f"{row.sealed}: {linted.stderr}"
    let failed = [item for item in linted.rows if item.kind == "operational" and row.sealed in item.message and "Permission denied" in item.message]
    assert [item.rule for item in failed] == row.rules, f"{row.sealed}: " + [f"{item.rule}: {item.message}" for item in linted.rows].join("; ")
  }
}
