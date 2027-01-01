##! The Makefile targets a person types: `make help` lists every documented one, `make deps` commits its own snapshots
##! only, and `make install` installs what Cargo built. The last two run in a scratch directory with stand-in tools.

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

const repomod_text = r"""
  #!/bin/sh
  case "$1 $2" in
    *' snapshot') echo new >> "fleet/$(case "$1" in deps) echo dependencies ;; *) echo "$1" ;; esac)/v1/index.json" ;;
  esac
  """

const cargo_text = r"""
  #!/bin/sh
  out=${CARGO_TARGET_DIR:-target}/release
  mkdir -p "$out"
  printf '#!/bin/sh\necho built\n' > "$out/stuff"
  chmod 755 "$out/stuff"
  """

const identity: Map[Str, Str] = {
  GIT_CONFIG_GLOBAL: "/dev/null",
  GIT_AUTHOR_NAME: "test",
  GIT_AUTHOR_EMAIL: "test@example.invalid",
  GIT_COMMITTER_NAME: "test",
  GIT_COMMITTER_EMAIL: "test@example.invalid",
}

pure checkout(ctx: Ctx) -> Path {
  ctx.file.parent().parent().parent()
}

## Runs make outside the make that may have started the tests.
proc make(dir: Path, args: List[Str], path: Str, target_dir: Str = "") -> Result[Str] {
  let ran = cd (dir) {
    env (identity) {
      env ({PATH: path, MAKEFLAGS: "", MAKELEVEL: "", CARGO_TARGET_DIR: target_dir}) {
        run.capture --text --timeout=60s make --no-print-directory @args
      }?
    }
  }?
  fail ran.stderr unless ran.status.ok
  Ok(ran.stdout)
}

proc git(dir: Path, args: List[Str]) -> Result[Str] {
  let ran = env (identity) { run.capture --text --timeout=60s git -C ${dir} @args }?
  fail ran.stderr unless ran.status.ok
  Ok(ran.stdout)
}

test rust_workspace_keeps_the_runner_and_admission_between_build_and_test { |ctx|
  let dir = test.temp_dir(ctx, name: "rust-runner")?
  let script = checkout(ctx) / "xsh/ci/rust_tests.xsh"
  let fake = r"""
    #!/bin/sh
    set -eu
    printf '%s|%s|%s\n' "${0##*/}" "$CARGO_INCREMENTAL" "$*"
    """
  (dir / "cargo").write(fake, mode: 0o755)
  (dir / "our freight").write(fake, mode: 0o755)
  env ({FREIGHT: "", CARGO_INCREMENTAL: "1", PATH: f"{dir}:{e"PATH"?}"}) {
    let build = run.text $ctx.xsh_bin $script -- --build
    let tests = run.text $ctx.xsh_bin $script
    assert build.trim() == "cargo|1|build --locked --workspace --tests", build
    assert tests.trim() == "cargo|1|test --locked --workspace", tests
  }
  let bounded = "our freight|0|test --workspace --no-fail-fast --memory-mib 8192 --job-memory-mib 2048"
  env ({FREIGHT: f"{dir}/our freight", RUSTC_WRAPPER: "cache"}) {
    let build = run.text $ctx.xsh_bin $script -- --build
    let tests = run.text $ctx.xsh_bin $script
    let wrapped = bounded + " --wrapper cache"
    assert build.trim() == wrapped + " --no-run", build
    assert tests.lines() == [wrapped, wrapped + " --doc"], tests
  }
  env ({FREIGHT: f"{dir}/our freight", RUSTC_WRAPPER: ""}) {
    let tests = run.text $ctx.xsh_bin $script
    assert tests.lines() == [bounded, bounded + " --doc"], tests
  }
}

test rust_workspace_does_not_fall_back_after_a_runner_failure { |ctx|
  let dir = test.temp_dir(ctx, name: "rust-failure")?
  let script = checkout(ctx) / "xsh/ci/rust_tests.xsh"
  (dir / "fail").write("#!/bin/sh\nset -eu\necho failed\nexit 1\n", mode: 0o755)
  (dir / "cargo").write("#!/bin/sh\nset -eu\necho fallback\n", mode: 0o755)
  let ran = env ({FREIGHT: f"{dir}/fail", PATH: f"{dir}:{e"PATH"?}"}) {
    run.capture --text $ctx.xsh_bin $script
  }?
  assert !ran.status.ok and ran.stdout.trim() == "failed", ran.stdout + ran.stderr
}

test help_lists_every_documented_target { |ctx|
  let documented = [
    line.split(":")[0]
    for line in fp"{checkout(ctx)}/Makefile".read_lines()?
    if ":" in line and " ## " in line and ! line.starts_with("\t")
  ]
  let listed = [line.split(" ")[3] for line in make(checkout(ctx), ["help"], e"PATH"?)?.lines()]
  assert "install" in documented
  assert [name for name in documented if name not in listed] == []
}

test deps_commits_its_snapshots_and_leaves_staged_work_alone { |ctx|
  let root = test.temp_dir(ctx, name: "make-deps")?
  for name in ["dependencies", "loc", "languages"] {
    fp"{root}/fleet/{name}/v1".mkdir()
    fp"{root}/fleet/{name}/v1/index.json".write("old\n")
  }

  fp"{root}/fleet/repomod".write(repomod_text, mode: 0o755)
  fp"{root}/bin".mkdir()
  fp"{root}/bin/srv".write("#!/bin/sh\n", mode: 0o755)
  fp"{root}/Makefile".write(fp"{checkout(ctx)}/Makefile".read_text()?)
  fp"{root}/work.txt".write("before\n")
  let _ = git(root, ["init", "-q"])?
  let _ = git(root, ["add", "-A"])?
  let _ = git(root, ["commit", "-q", "-m", "start"])?
  fp"{root}/work.txt".write("half finished\n")
  let _ = git(root, ["add", "work.txt"])?

  let path = e"PATH" ?? "/usr/bin:/bin"
  let _ = make(root, ["deps"], f"{root}/bin:{path}")?
  let committed = git(root, ["show", "--name-only", "--format=%s", "HEAD"])?.lines()
  assert committed[0] == "chore(deps): snapshot fleet dependencies, line counts and languages"
  assert committed.len() == 5 and "work.txt" not in committed, committed.join("\n")
  assert git(root, ["diff", "--cached", "--name-only"])? == "work.txt\n"
}

test install_takes_the_binary_from_cargos_target_directory { |ctx|
  let path = e"PATH" ?? "/usr/bin:/bin"
  for target_dir in ["", "shared"] {
    let root = test.temp_dir(ctx, name: f"make-install-{target_dir}")?
    fp"{root}/bin".mkdir()
    fp"{root}/bin/cargo".write(cargo_text, mode: 0o755)
    fp"{root}/target/release".mkdir()
    fp"{root}/target/release/stuff".write("#!/bin/sh\necho old\n", mode: 0o755)
    fp"{root}/Makefile".write(fp"{checkout(ctx)}/Makefile".read_text()?)
    let _ = make(root, ["install", f"PREFIX={root}/prefix"], f"{root}/bin:{path}", target_dir:)?
    let installed = run.text --timeout=10s ${fp"{root}/prefix/bin/stuff"}
    assert installed? == "built\n", target_dir
  }
}
