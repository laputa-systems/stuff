##! Generated artifact and ignore coverage tests.

use generated_artifacts

const empty = "version = 1\n"
const upstream = "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'upstream tree'\npaths = ['upstream/**']\n"

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

proc init(root: Path) {
  let _ = run.text git -C $root init -q
  Ok()
}

proc rust(root: Path) {
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\nversion = \"1.0.0\"\n")
  write(root, "src/lib.rs", "pub fn run() {}\n")
  Ok()
}

proc python(root: Path) {
  write(root, "pyproject.toml", "[project]\nname = \"demo\"\nversion = \"1.0.0\"\n")
  write(root, "src/demo.py", "def run(): pass\n")
  Ok()
}

test tracked_rust_output_and_missing_ignore [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", ".DS_Store\nThumbs.db\n")
  write(root, "target/compiled", "artifact\n")
  let _ = run.text git -C $root add .gitignore Cargo.toml src/lib.rs target/compiled
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 2
  assert rows[0].file == "target/compiled" and rows[0].severity == "error"
  assert rows[1].file == ".gitignore" and rows[1].severity == "warning"
  assert "target/" in rows[1].message
  assert rows[1].fixable
  let planned = generated_artifacts.plan(root)?
  assert planned.get(".gitignore")? == ".DS_Store\nThumbs.db\ntarget/\n"
  assert (root / ".gitignore").read_text()? == ".DS_Store\nThumbs.db\n"
}

test composed_ignore_and_rust_source_target_are_not_artifacts [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", ".DS_Store\nThumbs.db\ntarget/\n!src/target/\n")
  write(root, "src/target/mod.rs", "pub fn run() {}\n")
  let _ = run.text git -C $root add .gitignore Cargo.toml src/lib.rs
  let _ = run.text git -C $root add -f src/target/mod.rs
  assert generated_artifacts.check_with_policy(root, "acme/demo", empty)?.is_empty()
  assert generated_artifacts.plan(root)?.is_empty()
}

test python_fixer_preserves_existing_content [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  python(root)
  let original = "# local\n.venv/\n*.log\n.pytest_cache"
  write(root, ".gitignore", original)
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1 and rows[0].fixable
  let changes = generated_artifacts.plan(root)?
  assert changes.get(".gitignore")? == original + "\n.mypy_cache/\n.ruff_cache/\n.tox/\n__pycache__/\n"
  (root / ".gitignore").write_atomic(changes.get(".gitignore")?)
  assert generated_artifacts.check_with_policy(root, "acme/demo", empty)?.is_empty()
  assert generated_artifacts.plan(root)?.is_empty()
}

test missing_gitignore_and_crlf [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  assert generated_artifacts.plan(root)?.get(".gitignore")? == "target/\n"
  write(root, ".gitignore", "# existing\r\n*.log")
  assert generated_artifacts.plan(root)?.get(".gitignore")? == "# existing\r\n*.log\r\ntarget/\r\n"
}

test nested_ignore_does_not_satisfy_root_policy [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  python(root)
  write(root, ".gitignore", "__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")
  write(root, ".venv/.gitignore", "*\n")
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1
  assert ".venv/" in rows[0].message
}

test gitignore_symlink_is_never_followed [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "checkout"
  root.mkdir()
  init(root)
  python(root)
  let outside = base / "outside.gitignore"
  outside.write_atomic("*.log\n")
  let link = root / ".gitignore"
  let _ = run.text ln -s $outside $link
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1 and ! rows[0].fixable
  let attempt = generated_artifacts.plan(root)
  if let Err(problem) = attempt {
    assert "cannot fix .gitignore" in problem.message
  } else {
    fail "symlinked ignore was accepted"
  }

  assert outside.read_text()? == "*.log\n"
}

test python_target_is_not_rust_output [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  python(root)
  write(root, ".gitignore", ".venv/\n__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")
  write(root, "target/metadata.txt", "maintained\n")
  let _ = run.text git -C $root add -f target/metadata.txt
  assert generated_artifacts.check_with_policy(root, "acme/demo", empty)?.is_empty()
}

test tracked_output_remains_manual_and_fixtures_are_exempt [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  python(root)
  write(root, ".gitignore", ".venv/\n__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")
  write(root, ".tox/log", "artifact")
  write(root, "tests/fixture/.tox/log", "fixture")
  let _ = run.text git -C $root add -f .tox/log tests/fixture/.tox/log
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1
  assert rows[0].file == ".tox/log" and ! rows[0].fixable
  assert generated_artifacts.plan(root)?.is_empty()
}

test repository_exclude_does_not_count_as_root_ignore [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", "# root\n")
  write(root, ".git/info/exclude", "target/\n")
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1
  assert rows[0].file == ".gitignore"
  assert "target/" in rows[0].message
}

test root_ignore_directory_refuses_fix [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  (root / ".gitignore").mkdir()
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 1 and ! rows[0].fixable
  let attempt = generated_artifacts.plan(root)
  if let Err(problem) = attempt {
    assert "cannot fix .gitignore" in problem.message
  } else {
    fail "directory ignore was accepted"
  }
}

test tracked_artifacts_are_grouped_and_casefold_sorted [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", "target/\n")
  write(root, ".DS_Store", "metadata")
  write(root, "target/sz", "artifact")
  write(root, "target/ß", "artifact")
  let _ = run.text git -C $root add -f .DS_Store target/sz "target/ß"
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", empty)?
  assert rows.len() == 2
  assert rows[0].file == ".DS_Store"
  assert rows[1].file == "target/ß"
  assert rows[1].message == "2 tracked generated artifact path(s) match target; remove them from Git"
}

test typescript_only_uses_detected_language_for_tracked_outputs [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  write(root, "package.json", "{}\n")
  write(root, "src/main.ts", "export {}\n")
  write(root, ".gitignore", "node_modules/\n")
  write(root, "node_modules/maintained.js", "content\n")
  let _ = run.text git -C $root add -f node_modules/maintained.js
  assert generated_artifacts.check_with_policy(root, "acme/demo", empty)?.is_empty()
}

test exempt_paths_are_not_reported_but_the_same_artifact_elsewhere_is [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  write(root, "upstream/Thumbs.db", "a\n")
  write(root, "upstream/deep/.DS_Store", "b\n")
  write(root, "app/Thumbs.db", "c\n")
  let _ = run.text git -C $root add -A
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", upstream)?
  assert rows.len() == 2
  assert rows[0].file == "app/Thumbs.db" and rows[0].severity == "error"
  assert rows[0].message == "1 tracked generated artifact path(s) match Thumbs.db; remove them from Git"
  assert rows[1].file == "fleet/policy/generated-artifacts.toml" and rows[1].severity == "info"
  assert rows[1].message == "2 findings exempted under upstream/**: upstream tree"
  let other = generated_artifacts.check_with_policy(root, "acme/other", upstream)?
  assert [row.file ?? "" for row in other] == ["upstream/deep/.DS_Store", "app/Thumbs.db"]
  assert other[1].message == "2 tracked generated artifact path(s) match Thumbs.db; remove them from Git"
}

test exemption_covers_the_ignore_finding_only_for_the_whole_repository [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", ".DS_Store\nThumbs.db\n")
  let _ = run.text git -C $root add -A
  let scoped = generated_artifacts.check_with_policy(root, "acme/demo", upstream)?
  assert scoped.len() == 2 and scoped[0].file == ".gitignore" and scoped[0].severity == "warning"
  assert scoped[1].severity == "warning" and scoped[1].message == "stale exemption under upstream/**: it exempts no finding; remove it (upstream tree)"
  let whole = "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'fork'\n"
  let rows = generated_artifacts.check_with_policy(root, "acme/demo", whole)?
  assert rows.len() == 1 and rows[0].severity == "info"
  assert rows[0].message == "1 finding exempted in the whole repository: fork"
}

test invalid_exemption_policy_is_operational [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  for source in [
    "[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\n",
    "version = 1\n[[exempt]]\nrepository = 'acme/demo'\nreason = 'r'\npaths = ['/abs/**']\n",
    "version = 1\n[[rule]]\n",
  ] {
    let rows = generated_artifacts.check_with_policy(root, "acme/demo", source)?
    assert rows.len() == 1 and rows[0].kind == "operational", source
    assert rows[0].file == "fleet/policy/generated-artifacts.toml", source
  }
}

test check_reads_the_policy_beside_the_catalog [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "project"
  root.mkdir()
  init(root)
  write(root, "upstream/Thumbs.db", "a\n")
  let _ = run.text git -C $root add -A
  let catalog = base / "fleet" / "catalog.toml"
  write(base, "fleet/catalog.toml", "version = 4\n")
  assert env ({REPOMOD_CATALOG: f"{catalog}"}) { generated_artifacts.check(root, "acme/demo")? }?.len() == 1
  write(base, "fleet/policy/generated-artifacts.toml", upstream)
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { generated_artifacts.check(root, "acme/demo")? }?
  assert rows.len() == 1 and rows[0].severity == "info"
  write(base, "fleet/policy/generated-artifacts.toml", "version = 2\n")
  let broken = env ({REPOMOD_CATALOG: f"{catalog}"}) { generated_artifacts.check(root, "acme/demo")? }?
  assert broken.len() == 1 and broken[0].kind == "operational"
}

test shipped_policy_exempts_rattle_upstream_trees_only [fs, process, error] { |ctx|
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)
  rust(root)
  write(root, ".gitignore", ".DS_Store\nThumbs.db\ntarget/\n")
  let carried = "rattle/compiler/backend/codegen/optimizing/x86/target/mod.rs"
  write(root, carried, "pub fn run() {}\n")
  write(root, "tools/target/built", "artifact\n")
  let _ = run.text git -C $root add .gitignore Cargo.toml src/lib.rs
  let _ = run.text git -C $root add -f $carried tools/target/built
  let repo = ctx.file.parent().parent().parent()
  let policy = (repo / "fleet" / "policy" / "generated-artifacts.toml").read_text()?
  let rows = generated_artifacts.check_with_policy(root, "laputa-systems/rattle", policy)?
  assert rows.len() == 2
  assert rows[0].file == "tools/target/built" and rows[0].severity == "error"
  assert rows[1].severity == "info" and rows[1].message.starts_with(
    "1 finding exempted under antt/**, rattle/**, x86-model/**:",
  )
  let elsewhere = generated_artifacts.check_with_policy(root, "acme/demo", policy)?
  assert elsewhere.len() == 1 and elsewhere[0].file == carried
  assert elsewhere[0].message == "2 tracked generated artifact path(s) match target; remove them from Git"
}
