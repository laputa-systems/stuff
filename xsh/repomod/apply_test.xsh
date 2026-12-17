##! The native fix-plan apply step: path scope, unsafe paths, Git change parsing and the refusal
##! outcomes that commit nothing.

use apply
use rule

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc git(directory: Path, arguments: List[Str]) {
  let result = run.capture --text --timeout=60s git -c user.name=test -c "user.email=test@example.invalid" -C \
    $directory @arguments
  fail f"git {arguments.join(" ")}: {result.stderr.trim()}" unless result.status.ok
  Ok()
}

proc checkout(ctx: Ctx, name: Str) -> Result[Path, Error] {
  let directory = ctx.temp_root / name
  directory.mkdir()
  git(directory, ["init", "-q"])
  (directory / "README.md").write("# Tool\n")
  git(directory, ["add", "README.md"])
  git(directory, ["commit", "-q", "-m", "init"])
  Ok(directory)
}

test allowed_paths_follow_fnmatch {
  assert rule.allowed(".github/workflows/ci.yml", [".github/workflows/*.yml"])
  assert rule.allowed("Cargo.toml", ["**/Cargo.toml"])
  assert rule.allowed("crates/a/Cargo.toml", ["**/Cargo.toml"])
  assert rule.allowed("a/b", ["a/*"])
  assert rule.allowed("x1.txt", ["x[0-9].txt"])
  assert ! rule.allowed("xa.txt", ["x[0-9].txt"])
  assert rule.allowed("xa.txt", ["x[!0-9].txt"])
  assert ! rule.allowed("README.md", ["*.toml"])
  assert ! rule.allowed("a.toml", [])
}

test glob_patterns_escape_regex_characters {
  assert rule.glob_regex("a.b") == "(?s)^(?:a\\.b)$"
  assert ! rule.allowed("axb", ["a.b"])
  assert rule.allowed("a+b", ["a+b"])
}

test unsafe_and_out_of_scope_plan_paths_are_refused [fs, process, error] { |ctx|
  let directory = checkout(ctx, "paths")?
  assert apply.checked_path(directory, "../escape", ["*"]) is Err(_)
  assert apply.checked_path(directory, "/etc/passwd", ["*"]) is Err(_)
  assert apply.checked_path(directory, "a/./b", ["*"]) is Err(_)
  assert apply.checked_path(directory, "a//b", ["*"]) is Err(_)
  assert apply.checked_path(directory, "README.md", ["*.toml"]) is Err(_)
  assert apply.checked_path(directory, "Cargo.toml", ["*.toml"]) is Ok(_)
}

test plan_paths_through_symlinks_are_refused [fs, process, error] { |ctx|
  let directory = checkout(ctx, "links")?
  let link = directory / "linked.md"
  let result = run.capture --text --timeout=60s ln -s README.md $link
  assert result.status.ok
  assert apply.checked_path(directory, "linked.md", ["*.md"]) is Err(_)
}

test changed_paths_cover_modified_untracked_and_renamed_files [fs, process, error] { |ctx|
  let directory = checkout(ctx, "changes")?
  (directory / "README.md").write("# Changed\n")
  (directory / "new").mkdir()
  (directory / "new" / "file.txt").write("x\n")
  assert apply.changed_paths(directory)? == ["new/file.txt", "README.md"]
  git(directory, ["add", "-A"])
  git(directory, ["mv", "new/file.txt", "moved.txt"])
  assert apply.changed_paths(directory)? == ["moved.txt", "README.md"]
}

test manual_findings_are_reported_without_a_commit [fs, process, error] { |ctx|
  let directory = checkout(ctx, "manual")?
  let outcome = apply.apply(directory, rule.Repo("acme/tool", ["tool"]), "repo-template")?
  assert outcome.commit == null
  assert outcome.message == "policy violations need manual review: repository: add project metadata or an understandable build entry point"
  assert apply.changed_paths(directory)?.is_empty()
}

test an_unknown_rule_is_an_error [fs, process, error] { |ctx|
  let directory = checkout(ctx, "unknown")?
  assert apply.apply(directory, rule.Repo("acme/tool", []), "no-such-rule") is Err(_)
}
