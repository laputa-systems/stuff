##! Compile cache policy, source preservation and conservative planning fixtures.
use compile_cache

test cache_debt_cannot_expand_without_workload_and_producer [error] {
  let start = "version = 1\n"
  let legacy = start + "[[exempt]]\nrepository = 'owner/repo'\nreason = 'publishes'\nreassess = 'add a dry run'\n"
  let job = legacy + "file = '.github/workflows/release.yml'\njob = 'build'\n"
  let ticket = "ticket = 'https://github.com/joshuarli/kache/issues/1'\n"
  let review = "review = 'owner review before the next release'\n"
  assert compile_cache.unreviewed_changes(legacy, legacy)?.is_empty()
  assert compile_cache.unreviewed_changes(legacy, start)?.is_empty()
  assert compile_cache.unreviewed_changes(start, legacy)? == ["owner/repo"]
  assert compile_cache.unreviewed_changes(job, legacy)? == ["owner/repo"]
  assert compile_cache.unreviewed_changes(job, job.replace("publishes", with: "manual"))?.len() == 1
  assert compile_cache.unreviewed_changes(start, job + ticket + review)?.is_empty()
  for bad in [legacy + ticket + review, job + ticket, job + review, job + ticket + "review = ' '", job + ticket.replace("github.com", with: "githubXcom") + review, job.replace("'build'", with: "'*'") + ticket + review] {
    assert compile_cache.unreviewed_changes(start, bad) is Err(_)
  }
}

const action_policy = "[actions.\"laputa-systems/buildlib\"]\nchannel = 'v1'\nversion = 'v1.2.3'\nsha = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n"
const tools_policy = """
  version = 1
  [tools.kache]
  repository = "owner/kache"
  tag = "v1"
  product = "kache"
  version = "1"
  [tools.kache.assets.x86_64]
  name = "kache"
  size = 1
  sha256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  [tools.kache-engine]
  repository = "owner/kache"
  tag = "v1"
  product = "kache-engine"
  version = "1"
  [tools.kache-engine.assets.x86_64]
  name = "engine"
  size = 1
  sha256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  """
const source = "on: pull_request\njobs:\n  compile:\n    runs-on: ubuntu-26.04\n    steps:\n      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n      - run: cargo test --locked\n"
const workflow = ".github/workflows/ci.yml"
const fake_gh = r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit 0; fi
[ "$GH_TOKEN" = fixture-token ]
cat "$FAKE_LOCK" > .github/workflows/actions.lock
"""
const action_lock = """
  version: v0.0.3
  dependencies:
    laputa-systems/buildlib@v1.2.3:
      commit: sha1-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  workflows:
    .github/workflows/ci.yml: [laputa-systems/buildlib@v1.2.3]
    .github/workflows/other.yml: [laputa-systems/buildlib@v1.2.3]
  """

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

proc fixture(root: Path) {
  write(root, "policy/compile-cache.toml", "version = 1\n")
  write(root, "policy/actions.toml", action_policy)
  write(root, "policy/tools-lock.toml", tools_policy)
  write(root, "repo/Cargo.toml", "")
  write(root, "repo/" + workflow, source)
  Ok()
}

test detects_and_exempts_compilation [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let results = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) {
    compile_cache.check(root / "repo", "owner/repo")?
  }?
  assert results.len() == 1
  assert results[0].severity == "warning" and results[0].file == workflow and results[0].fixable
  let exemption = "version = 1\n[[exempt]]\nrepository = 'OWNER/REPO'\nfile = '.github/workflows/ci.yml'\njob = 'compile'\nreason = 'manual'\nreassess = 'later'\n"
  write(root, "policy/compile-cache.toml", exemption)
  let exempt = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert exempt.is_empty()
  write(root, "policy/compile-cache.toml", exemption.replace("job = 'compile'", with: "job = 'elsewhere'"))
  let stale = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert stale.len() == 2 and "stale exemption" in stale[1].message
}

test malformed_policy_and_unconditional_cache [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  for policy in [
    "version = 2\n",
    "version = 1\n[[exempt]]\nrepository = 'owner/repo'\njob = 'j'\nreason = 'r'\nreassess = 'r'\n",
    "broken [",
  ] {
    write(root, "policy/compile-cache.toml", policy)
    let results = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) {
      compile_cache.check(root / "repo", "owner/repo")?
    }?
    assert results.len() == 1 and results[0].kind == "operational"
  }

  write(root, "policy/compile-cache.toml", "version = 1\n")
  let restore = "      - uses: laputa-systems/buildlib/kache-restore@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n"
  let save = "      - uses: laputa-systems/buildlib/kache-save@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n"
  let cached = source.replace(
    "      - run: cargo test --locked\n",
    with: restore + "      - run: cargo test --locked\n" + save,
  )
  write(root, "repo/" + workflow, cached)
  let results = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) {
    compile_cache.check(root / "repo", "owner/repo")?
  }?
  assert results.is_empty()
  write(root, "repo/" + workflow, cached + "        if: false\n")
  let conditional = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) {
    compile_cache.check(root / "repo", "owner/repo")?
  }?
  assert conditional.len() == 1
}

test make_prerequisites_and_scripts [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  write(root, "repo/Makefile", "test: build\nbuild:\n\t./build.sh\n")
  write(root, "repo/build.sh", "cargo build\n")
  write(root, "repo/" + workflow, source.replace("cargo test --locked", with: "make test"))
  let rows = env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}"}) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert rows.len() == 1 and ! rows[0].fixable
}

proc git(root: Path, argv: List[Str]) {
  let result = run.capture --text git -C $root @argv
  fail result.stderr unless result.status.ok
  Ok()
}

test plans_preserve_workflow_and_refuse_unsafe_jobs [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let repo = root / "repo"
  let original = (source.replace(
    "      - run: cargo test --locked",
    with: "      # compile comment\n      - run: cargo test --locked",
  ) + "  unrelated:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n").replace("\n", with: "\r\n")
  write(repo, workflow, original)
  let other_path = ".github/workflows/other.yml"
  let other_source = "on: push\njobs:\n  other:\n    runs-on: ubuntu-26.04\n    steps:\n      - uses: laputa-systems/buildlib/setup@cccccccccccccccccccccccccccccccccccccccc # v1.0.0\n"
  write(repo, other_path, other_source)
  git(repo, ["init", "-q"])
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  write(root, "bin/gh", fake_gh)
  let executable = root / "bin/gh"
  let chmod = run.capture --text chmod 755 $executable
  assert chmod.status.ok
  write(root, "fake.lock", action_lock)
  (root / "scratch").mkdir()
  let overlay = {
    REPOMOD_CATALOG: f"{root / "catalog.toml"}",
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOCK: f"{root / "fake.lock"}",
    GH_TOKEN: "ignored",
  }
  let plan = env (overlay) { compile_cache.plan(repo, "owner/repo")? }?
  assert workflow in plan and other_path in plan and ".github/tools.lock.json" in plan and ".github/workflows/actions.lock" in plan
  assert "setup@v1.2.3" in plan.get(other_path)? and ! ("# v1.0.0" in plan.get(other_path)?)
  let changed = plan.get(workflow)?
  assert "# compile comment" in changed and "kache-restore@v1.2.3" in changed and "kache-save@v1.2.3" in changed
  assert "\n" not in changed.replace("\r\n", with: "")
  let inserted = "      - uses: laputa-systems/buildlib/setup@v1.2.3\r\n        with:\r\n          tools: kache\r\n          lock: .github/tools.lock.json\r\n      - id: repomod-kache\r\n        uses: laputa-systems/buildlib/kache-restore@v1.2.3\r\n        with:\r\n          target: native\r\n"
  let appended = "      - uses: laputa-systems/buildlib/kache-save@v1.2.3\r\n        with:\r\n          key: \${{ steps.repomod-kache.outputs.key }}\r\n          cache-hit: \${{ steps.repomod-kache.outputs.cache-hit }}\r\n"
  assert changed.replace(inserted, with: "").replace(appended, with: "") == original
  assert (repo / workflow).read_text()? == original
  let _ = yaml.decode(changed)?
  assert (changed.find("kache-save@v1.2.3") ?? -1) < (changed.find("  unrelated:") ?? -1)
  for entry in plan { write(repo, entry.key, entry.value) }
  let after = env (overlay) { compile_cache.check(repo, "owner/repo")? }?
  assert after.is_empty()
  let repeated = env (overlay) { compile_cache.plan(repo, "owner/repo")? }?
  assert repeated.is_empty()
  assert (root / "scratch").glob("*")?.is_empty()
  write(repo, workflow, original.replace("cargo test --locked", with: "cargo test --target x86_64-unknown-linux-musl"))
  let refused = env (overlay) { compile_cache.plan(repo, "owner/repo")? }?
  assert refused.is_empty()
}

test coverage_order_and_make_help_comments [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  write(root, "repo/Makefile", "build: ## Build the package\n\tcargo build\ntest: build ## Run tests\n\tprintf done\n")
  let overlay = {REPOMOD_CATALOG: f"{root / "catalog.toml"}"}
  for command in ["cargo fmt --check", "cargo fetch", "make other"] {
    write(root, "repo/" + workflow, source.replace("cargo test --locked", with: command))
    let result = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
    assert result.is_empty(), command
  }

  write(root, "repo/" + workflow, source.replace("cargo test --locked", with: "make test"))
  let results = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert results.len() == 1
  let restore = "      - uses: laputa-systems/buildlib/kache-restore@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n"
  let save = "      - uses: laputa-systems/buildlib/kache-save@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n"
  let early = source.replace("      - run: cargo test --locked\n", with: "      - run: cargo build\n" + restore + save)
  write(root, "repo/" + workflow, early)
  let uncovered = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert uncovered.len() == 1
}

test duplicate_and_symlinked_policy_are_operational [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let overlay = {REPOMOD_CATALOG: f"{root / "catalog.toml"}"}
  let entry = "[[exempt]]\nrepository = 'owner/repo'\nreason = 'r'\nreassess = 'later'\n"
  write(root, "policy/compile-cache.toml", "version = 1\n" + entry + entry.replace("owner/repo", with: "OWNER/REPO"))
  let duplicate = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert duplicate.len() == 1 and duplicate[0].kind == "operational" and "repeats" in duplicate[0].message
  let file = root / "policy/compile-cache.toml"
  file.unlink()
  write(root, "other.toml", "version = 1\n")
  let other = root / "other.toml"
  let linked = run.capture --text ln -s $other $file
  assert linked.status.ok
  let result = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
  assert result.len() == 1 and result[0].kind == "operational" and "symlink" in result[0].message
}

test only_safe_jobs_are_fixable [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let overlay = {REPOMOD_CATALOG: f"{root / "catalog.toml"}"}
  let variants = [
    source.replace("pull_request", with: "push"),
    source.replace("ubuntu-26.04", with: "ubuntu-latest"),
    source.replace("cargo test --locked", with: "cargo test --target x86_64-unknown-linux-musl"),
    source.replace("    steps:\n", with: "    container: rust:latest\n    steps:\n"),
    source.replace("      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n", with: ""),
    source.replace("      - run: cargo test", with: "      - if: always()\n        run: cargo test"),
    source.replace("runs-on: ubuntu-26.04", with: "runs-on: &runner ubuntu-26.04"),
  ]
  for variant in variants {
    write(root, "repo/" + workflow, variant)
    let rows = env (overlay) { compile_cache.check(root / "repo", "owner/repo")? }?
    assert rows.len() == 1 and ! rows[0].fixable, variant
  }
}

test tag_coverage_and_conflicting_tool_lock [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let repo = root / "repo"
  let overlay = {REPOMOD_CATALOG: f"{root / "catalog.toml"}"}
  let restore = "      - uses: laputa-systems/buildlib/kache-restore@v1.2.3\n"
  let save = "      - uses: laputa-systems/buildlib/kache-save@v1.2.3\n"
  let cached = source.replace(
    "      - run: cargo test --locked\n",
    with: restore + "      - run: cargo test --locked\n" + save,
  )
  write(repo, workflow, cached)
  let uncovered = env (overlay) { compile_cache.check(repo, "owner/repo")? }?
  assert uncovered.len() == 1
  write(repo, ".github/workflows/actions.lock", action_lock)
  let approved = env (overlay) { compile_cache.check(repo, "owner/repo")? }?
  assert approved.is_empty()
  write(
    repo,
    ".github/workflows/actions.lock",
    action_lock.replace("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", with: "cccccccccccccccccccccccccccccccccccccccc"),
  )
  let wrong = env (overlay) { compile_cache.check(repo, "owner/repo")? }?
  assert wrong.len() == 1
  write(repo, workflow, source)
  write(repo, ".github/tools.lock.json", "{\"schema\":1,\"tools\":{\"kache\":{\"tag\":\"different\"}}}")
  let conflict = env (overlay) { compile_cache.check(repo, "owner/repo")? }?
  assert conflict.len() == 1 and ! conflict[0].fixable
}
