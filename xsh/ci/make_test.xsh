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
