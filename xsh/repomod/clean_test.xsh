##! Artifact removal preserves tracked content and checkout boundaries.

use clean
use fleet.intent

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {data: intent.Object, directory: Path}

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s git -c user.name=test -c "user.email=test@example.invalid" -C \
    $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc fixture(ctx: Ctx) -> Result[Fixture] {
  let directory = ctx.temp_root / "tool"
  directory.mkdir()
  let _ = git(directory, ["init", "-b", "main"])?
  let _ = git(directory, ["remote", "add", "origin", "https://github.com/acme/tool.git"])?
  (directory / ".gitignore").write(
    "target\nnode_modules\n.venv\nvenv\n__pycache__\n.pytest_cache\n.mypy_cache\n.ruff_cache\n",
  )
  let _ = git(directory, ["add", ".gitignore"])?
  let _ = git(directory, ["commit", "-m", "initial"])?
  let data: intent.Object = {
    workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"},
    repos: {acme: {tool: ["rust", "python", "typescript"]}},
  }
  Ok({data, directory})
}

test removes_tagged_artifacts_without_following_links [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  (target / "debug").mkdir()
  (target / "debug" / "app").write("binary")
  let outside = ctx.temp_root / "outside"
  outside.mkdir()
  (outside / "keep").write("keep")
  let link = target / "link"
  let linked = run.capture --text ln -s $outside $link
  assert linked.status.ok
  (f.directory / "node_modules").mkdir()
  assert clean.run_clean(f.data, ["acme/tool"], false, 2)? == 0
  assert ! target.exists()?
  assert ! (f.directory / "node_modules").exists()?
  assert (outside / "keep").exists()?
}

test dry_run_and_dirty_checkout_preserve_artifacts [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  assert clean.run_clean(f.data, ["acme/tool"], true, 1)? == 0
  assert target.exists()?
  (f.directory / "untracked").write("dirty")
  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 0
  assert target.exists()?
}

test tracked_symlink_and_nested_checkout_are_preserved [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  (target / "tracked").write("tracked")
  let _ = git(f.directory, ["add", "-f", "target/tracked"])?
  let _ = git(f.directory, ["commit", "-m", "tracked"])?
  let outside = ctx.temp_root / "outside"
  outside.mkdir()
  (outside / "keep").write("keep")
  let link = f.directory / "node_modules"
  let linked = run.capture --text ln -s $outside $link
  assert linked.status.ok
  (f.directory / ".venv").mkdir()
  (f.directory / ".venv" / ".git").mkdir()
  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 0
  assert (target / "tracked").exists()?
  assert (outside / "keep").exists()?
  assert (f.directory / ".venv" / ".git").exists()?
  assert link.is_symlink()?
}

test unverified_checkout_is_never_cleaned [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  let _ = git(f.directory, ["remote", "set-url", "origin", "https://github.com/acme/other.git"])?
  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 1
  assert target.exists()?
}

test missing_and_non_artifact_checkouts_are_noops [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 0
  assert clean.run_clean(f.data, [], false, 1)? == 0
  assert clean.run_clean(f.data, [], false, 0) is Err(_)
}

test replaced_candidate_fails_identity_check [fs, process, error] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  let top = fs.open_root(f.directory)?
  defer { top.close() }
  let held = top.open_root(p"target")?
  defer { held.close() }
  let before = held.stat(p".")?
  assert clean.unchanged(top, p"target", before.dev, before.ino)?
  target.rename(to: f.directory / "old-target")
  target.mkdir()
  (target / "keep").write("replacement")
  assert ! clean.unchanged(top, p"target", before.dev, before.ino)?
  assert (target / "keep").exists()?
}

test zig_and_swift_artifacts_follow_tags [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  (f.directory / ".zig-cache").mkdir()
  (f.directory / "zig-cache").mkdir()
  (f.directory / ".build").mkdir()
  let _ = git(f.directory, ["config", "core.excludesFile", f"{ctx.temp_root}/ignore"])?
  (ctx.temp_root / "ignore").write(".zig-cache\nzig-cache\n.build\n")
  let data: intent.Object = {
    workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"},
    repos: {acme: {tool: ["zig", "swift"]}},
  }
  assert clean.run_clean(data, ["acme/tool"], false, 1)? == 0
  assert ! (f.directory / ".zig-cache").exists()?
  assert ! (f.directory / "zig-cache").exists()?
  assert ! (f.directory / ".build").exists()?
}

test regular_file_candidate_is_preserved [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.write("keep")
  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 0
  assert target.exists()?
}

test removes_artifact_larger_than_one_enumeration_batch [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx)?
  let target = f.directory / "target"
  target.mkdir()
  for index in range(65537) {
    (target / f"{index}").write("")
  }

  assert clean.run_clean(f.data, ["acme/tool"], false, 1)? == 0
  assert ! target.exists()?
}

test failed_removal_reports_the_entry_that_failed [fs, process, env, error] { |ctx|
  let f = fixture(ctx)?
  let catalog = ctx.temp_root / "catalog.toml"
  catalog.write(
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\", \"rust\"]\n[policy.'acme/tool']\nstanding = 'continuous'\ntier = 1\n",
  )
  let locked = f.directory / "target" / "locked"
  locked.mkdir()
  (locked / "kept").write("kept")
  locked.chmod(0o500)
  let applied = run.capture --text --timeout=30s REPOMOD_ROOT=${ctx.temp_root} ${ctx.xsh_bin} ${ctx.file.parent() / "cli.xsh"} \
    clean --repo acme/tool --catalog $catalog
  locked.chmod(0o700)
  assert applied.status.exited_with(1)
  assert "ermission denied" in applied.stderr, applied.stderr
  assert (locked / "kept").exists()?
}

test clean_cli_honors_repo_and_tag_filters [fs, process, env, error] { |ctx|
  let f = fixture(ctx)?
  let catalog = ctx.temp_root / "catalog.toml"
  catalog.write(
    "version = 4\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\", \"rust\"]\nother = [\"tool\", \"zig\"]\n[policy.'acme/tool']\nstanding = 'continuous'\ntier = 1\n[policy.'acme/other']\nstanding = 'continuous'\ntier = 1\n",
  )
  let cli = ctx.file.parent() / "cli.xsh"
  let target = f.directory / "target"
  target.mkdir()
  let ignored = run.capture --text --timeout=30s REPOMOD_ROOT=${ctx.temp_root} ${ctx.xsh_bin} $cli clean --tag zig \
    --catalog $catalog
  assert ignored.status.ok, ignored.stderr
  assert ignored.stdout == "no cached build artifacts\n"
  let preview = run.capture --text --timeout=30s REPOMOD_ROOT=${ctx.temp_root} ${ctx.xsh_bin} $cli clean --tag rust \
    --dry-run --catalog $catalog
  assert preview.stdout == "acme/tool: planned: target: generated build artifact\n", preview.stderr
  assert target.is_dir()?
  let applied = run.capture --text --timeout=30s REPOMOD_ROOT=${ctx.temp_root} ${ctx.xsh_bin} $cli clean --repo \
    acme/tool --catalog $catalog
  assert applied.status.ok, applied.stderr
  assert applied.stdout == "acme/tool: removed: target: generated build artifact\n"
  assert ! target.exists()?
}
