##! Generated artifact and ignore coverage tests.

use generated_artifacts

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
  write(root, "Cargo.toml", "[package]\nname = \"demo\"\nversion = \"1.0.0\"\n")?
  write(root, "src/lib.rs", "pub fn run() {}\n")?
  Ok()
}

proc python(root: Path) {
  write(root, "pyproject.toml", "[project]\nname = \"demo\"\nversion = \"1.0.0\"\n")?
  write(root, "src/demo.py", "def run(): pass\n")?
  Ok()
}

test tracked_rust_output_and_missing_ignore [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  write(root, ".gitignore", ".DS_Store\nThumbs.db\n")?
  write(root, "target/compiled", "artifact\n")?
  let _ = run.text git -C $root add .gitignore Cargo.toml src/lib.rs target/compiled
  let rows = generated_artifacts.check(root, "acme/demo", ["tool"])?
  assert rows.len() == 2
  assert rows[0].file == "target/compiled" and rows[0].severity == "error"
  assert rows[1].file == ".gitignore" and rows[1].severity == "warning"
  assert "target/" in rows[1].message
  assert rows[1].fixable
  let planned = generated_artifacts.plan(root, "acme/demo", ["tool"])?
  assert planned.get(".gitignore")? == ".DS_Store\nThumbs.db\ntarget/\n"
  assert (root / ".gitignore").read_text()? == ".DS_Store\nThumbs.db\n"
}

test composed_ignore_and_rust_source_target_are_not_artifacts [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  write(root, ".gitignore", ".DS_Store\nThumbs.db\ntarget/\n!src/target/\n")?
  write(root, "src/target/mod.rs", "pub fn run() {}\n")?
  let _ = run.text git -C $root add .gitignore Cargo.toml src/lib.rs
  let _ = run.text git -C $root add -f src/target/mod.rs
  assert generated_artifacts.check(root, "acme/demo", ["rust"])?.is_empty()
  assert generated_artifacts.plan(root, "acme/demo", ["rust"])?.is_empty()
}

test python_fixer_preserves_existing_content [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  python(root)?
  let original = "# local\n.venv/\n*.log\n.pytest_cache"
  write(root, ".gitignore", original)?
  let rows = generated_artifacts.check(root, "acme/demo", ["python"])?
  assert rows.len() == 1 and rows[0].fixable
  let changes = generated_artifacts.plan(root, "acme/demo", ["python"])?
  assert changes.get(".gitignore")? == original + "\n.mypy_cache/\n.ruff_cache/\n.tox/\n__pycache__/\n"
  (root / ".gitignore").write_atomic(changes.get(".gitignore")?)
  assert generated_artifacts.check(root, "acme/demo", ["python"])?.is_empty()
  assert generated_artifacts.plan(root, "acme/demo", ["python"])?.is_empty()
}

test missing_gitignore_and_crlf [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  assert generated_artifacts.plan(root, "acme/demo", ["rust"])?.get(".gitignore")? == "target/\n"
  write(root, ".gitignore", "# existing\r\n*.log")?
  assert generated_artifacts.plan(root, "acme/demo", ["rust"])?.get(".gitignore")? == "# existing\r\n*.log\r\ntarget/\r\n"
}

test nested_ignore_does_not_satisfy_root_policy [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  python(root)?
  write(root, ".gitignore", "__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")?
  write(root, ".venv/.gitignore", "*\n")?
  let rows = generated_artifacts.check(root, "acme/demo", ["python"])?
  assert rows.len() == 1
  assert ".venv/" in rows[0].message
}

test gitignore_symlink_is_never_followed [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "checkout"
  root.mkdir()
  init(root)?
  python(root)?
  let outside = base / "outside.gitignore"
  outside.write_atomic("*.log\n")
  let link = root / ".gitignore"
  let _ = run.text ln -s $outside $link
  let rows = generated_artifacts.check(root, "acme/demo", ["python"])?
  assert rows.len() == 1 and ! rows[0].fixable
  let attempt = generated_artifacts.plan(root, "acme/demo", ["python"])
  if let Err(problem) = attempt { assert "cannot fix .gitignore" in problem.message } else { fail "symlinked ignore was accepted" }
  assert outside.read_text()? == "*.log\n"
}

test python_target_is_not_rust_output [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  python(root)?
  write(root, ".gitignore", ".venv/\n__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")?
  write(root, "target/metadata.txt", "maintained\n")?
  let _ = run.text git -C $root add -f target/metadata.txt
  assert generated_artifacts.check(root, "acme/demo", ["python"])?.is_empty()
}

test tracked_output_remains_manual_and_fixtures_are_exempt [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  python(root)?
  write(root, ".gitignore", ".venv/\n__pycache__/\n.pytest_cache/\n.ruff_cache/\n.mypy_cache/\n.tox/\n")?
  write(root, ".tox/log", "artifact")?
  write(root, "tests/fixture/.tox/log", "fixture")?
  let _ = run.text git -C $root add -f .tox/log tests/fixture/.tox/log
  let rows = generated_artifacts.check(root, "acme/demo", ["python"])?
  assert rows.len() == 1
  assert rows[0].file == ".tox/log" and ! rows[0].fixable
  assert generated_artifacts.plan(root, "acme/demo", ["python"])?.is_empty()
}

test repository_exclude_does_not_count_as_root_ignore [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  write(root, ".gitignore", "# root\n")?
  write(root, ".git/info/exclude", "target/\n")?
  let rows = generated_artifacts.check(root, "acme/demo", ["rust"])?
  assert rows.len() == 1
  assert rows[0].file == ".gitignore"
  assert "target/" in rows[0].message
}

test root_ignore_directory_refuses_fix [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  (root / ".gitignore").mkdir()
  let rows = generated_artifacts.check(root, "acme/demo", ["rust"])?
  assert rows.len() == 1 and ! rows[0].fixable
  let attempt = generated_artifacts.plan(root, "acme/demo", ["rust"])
  if let Err(problem) = attempt { assert "cannot fix .gitignore" in problem.message } else { fail "directory ignore was accepted" }
}

test tracked_artifacts_are_grouped_and_casefold_sorted [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  rust(root)?
  write(root, ".gitignore", "target/\n")?
  write(root, ".DS_Store", "metadata")?
  write(root, "target/sz", "artifact")?
  write(root, "target/ß", "artifact")?
  let _ = run.text git -C $root add -f .DS_Store target/sz "target/ß"
  let rows = generated_artifacts.check(root, "acme/demo", ["rust"])?
  assert rows.len() == 2
  assert rows[0].file == ".DS_Store"
  assert rows[1].file == "target/ß"
  assert rows[1].message == "2 tracked generated artifact path(s) match target; remove them from Git"
}

test typescript_only_uses_detected_language_for_tracked_outputs [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  init(root)?
  write(root, "package.json", "{}\n")?
  write(root, "src/main.ts", "export {}\n")?
  write(root, ".gitignore", "node_modules/\n")?
  write(root, "node_modules/maintained.js", "content\n")?
  let _ = run.text git -C $root add -f node_modules/maintained.js
  assert generated_artifacts.check(root, "acme/demo", ["javascript"])?.is_empty()
}
