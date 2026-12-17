##! Build validation and OCI output behavior with a fake Docker executable.

use musl

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {root: Path, bin: Path, output: Path, scratch: Path}

proc fixture(ctx: Ctx, script: Str) -> Result[Fixture] {
  let root = ctx.temp_root / "repo"
  let bin = ctx.temp_root / "bin"
  let scratch = ctx.temp_root / "scratch"
  root.mkdir()
  bin.mkdir()
  scratch.mkdir()
  (root / "docker").mkdir()
  (root / "fleet").mkdir()
  (root / "fleet" / "policy").mkdir()
  let source = ctx.core_dir.parent() / "docker" / "musl"
  let dest = root / "docker"
  let copied = run.capture --text cp -R $source $dest
  fail copied.stderr unless copied.status.ok
  let policy = ctx.core_dir.parent() / "fleet" / "policy" / "musl-toolchain.toml"
  let lock = root / "fleet" / "policy" / "musl-toolchain.toml"
  policy.copy(to: lock)
  let docker = bin / "docker"
  docker.write(script)
  let mode = run.capture --text chmod +x $docker
  fail mode.stderr unless mode.status.ok
  Ok({root, bin, output: ctx.temp_root / "output", scratch})
}

const fake = r"""
  #!/bin/sh
  for value do
    case "$value" in
      type=oci,dest=*) layout=${value#type=oci,dest=}; layout=${layout%,tar=false} ;;
    esac
  done
  /bin/mkdir -p "$layout"
  printf '%s' '{"manifests":[{"digest":"sha256:9999999999999999999999999999999999999999999999999999999999999999","platform":{"architecture":"amd64"}}]}' > "$layout/index.json"
  """

test fake_build_writes_layout [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output)? }?
  assert result == 0
  assert (f.output / "index.json").is_file()?
}

test failed_docker_preserves_output [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, "#!/bin/sh\nprintf failed >&2\nexit 1\n")?
  f.output.mkdir()
  (f.output / "old").write("keep")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert problem.message == "docker build failed: failed"
  } else {
    fail "accepted failed docker build"
  }

  assert (f.output / "old").exists()?
}

test rejects_dockerfile_package_drift [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "Dockerfile"
  let source = file.read_text()?
  file.write(source.replace("bash=5.3.9-r1", with: "bash=0"))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "bash must be bash=5.3.9-r1" in problem.message
  } else {
    fail "accepted package drift"
  }

  assert ! f.output.exists()?
}

test build_replaces_existing_layout [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  f.output.mkdir()
  (f.output / "old").write("old")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output)? }?
  assert result == 0
  assert ! (f.output / "old").exists()?
  assert (f.output / "index.json").exists()?
}

test output_symlink_is_refused [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let outside = ctx.temp_root / "outside"
  outside.mkdir()
  (outside / "keep").write("safe")
  let linked = run.capture --text ln -s $outside $f.output
  assert linked.status.ok
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert problem.message.starts_with("output path is a symlink:")
  } else {
    fail "accepted symlink output"
  }

  assert (outside / "keep").exists()?
}

test missing_docker_does_not_create_output [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  (f.bin / "docker").remove()
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert problem.message == "docker is required to build the canonical musl image"
  } else {
    fail "accepted missing docker"
  }

  assert ! f.output.exists()?
}

test malformed_or_missing_index_does_not_replace_output [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, "#!/bin/sh\nexit 0\n")?
  f.output.mkdir()
  (f.output / "old").write("keep")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert problem.message.starts_with("build did not write an OCI index")
  } else {
    fail "accepted missing index"
  }

  assert (f.output / "old").exists()?
}

test gcc_in_image_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "Dockerfile"
  let source = file.read_text()?
  file.write(source.replace("bash=5.3.9-r1", with: "gcc=15.2.0-r5"))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result { assert "puts GCC objects" in problem.message } else { fail "accepted gcc" }
  assert ! f.output.exists()?
}

test floating_rust_channel_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "rust-toolchain.toml"
  file.write("[toolchain]\nchannel = \"stable\"\ncomponents = [\"rust-src\"]\n")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "must pin a nightly channel" in problem.message
  } else {
    fail "accepted stable rust"
  }
}

test lock_schema_unknown_key_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "fleet" / "policy" / "musl-toolchain.toml"
  let source = file.read_text()?
  file.write(source.replace("version = 1", with: "version = 1\nunknown = 2"))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "unknown keys: unknown" in problem.message
  } else {
    fail "accepted unknown key"
  }
}

test invalid_manifest_does_not_replace_output [fs, process, env, error, io] { |ctx|
  let invalid = fake.replace("9999999999999999999999999999999999999999999999999999999999999999", with: "bad")
  let f = fixture(ctx, invalid)?
  f.output.mkdir()
  (f.output / "old").write("keep")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "no manifest digest for linux/amd64" in problem.message
  } else {
    fail "accepted invalid digest"
  }

  assert (f.output / "old").exists()?
}

test rejects_wrong_manifest_architecture [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/arm64", f.output) }?
  if let Err(problem) = result {
    assert "no manifest digest for linux/arm64" in problem.message
  } else {
    fail "accepted wrong architecture"
  }

  assert ! f.output.exists()?
}

test rejects_missing_required_image_marker [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "Dockerfile"
  let source = file.read_text()?
  file.write(source.replace("musl-cargo", with: "wrong-wrapper"))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result { assert "musl-cargo" in problem.message } else { fail "accepted missing marker" }
}

test rejects_architecture_package_drift [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "fleet" / "policy" / "musl-toolchain.toml"
  let source = file.read_text()?
  let prefix = "[channels.stable.packages.aarch64]"
  let parts = source.split(prefix)
  fail "missing fixture section" unless parts.len() == 2
  file.write(parts[0] + prefix + parts[1].replace("bash = \"5.3.9-r1\"", with: "bash = \"0\""))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "one approved stable version per architecture: bash" in problem.message
  } else {
    fail "accepted package drift"
  }
}

test uses_expanded_docker_arg_defaults [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "Dockerfile"
  let source = file.read_text()?
  let original = "ARG LLVM_VERSION=23.1.5"
  let replacement = r"""
    ARG RELEASE_VERSION=23.1.5
    ARG LLVM_VERSION=${RELEASE_VERSION}
    """
  file.write(source.replace(original, with: replacement))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output)? }?
  assert result == 0
}

test cli_builds_only_local_layouts [fs, process, env, error] { |ctx|
  let f = fixture(ctx, fake)?
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = f.root / "fleet" / "catalog.toml"
  env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}", REPOMOD_CATALOG: f"{catalog}"}) {
    let refused = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli musl build --platform linux/amd64 --output \
      ${f.output} --push
    assert refused.status.exit_code()? == 2, refused.stderr
    let invalid = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli musl build --platform darwin/amd64 --output \
      ${f.output}
    assert invalid.status.exit_code()? == 2, invalid.stderr
    assert ! f.output.exists()?
    let built = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli musl build --platform linux/amd64 --output \
      ${f.output}
    assert built.status.ok, built.stderr
    assert built.stdout == f"{f.output}: sha256:9999999999999999999999999999999999999999999999999999999999999999\n", built.stdout
  }
}

test passes_build_arguments_and_never_pushes [fs, process, env, error, io] { |ctx|
  let recording = fake.replace("for value do", with: "printf '%s\\n' \"$@\" > \"$FAKE_DOCKER_LOG\"\nfor value do")
  let f = fixture(ctx, recording)?
  let log = ctx.temp_root / "arguments"
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}", FAKE_DOCKER_LOG: f"{log}"}) {
    musl.run_build(f.root, "linux/amd64", f.output)?
  }?
  assert result == 0
  let argv = log.read_text()?
  assert argv.starts_with("buildx\nbuild\n--platform\nlinux/amd64\n")
  assert "--push" not in argv
  assert "BASE_IMAGE=alpine:3.24.2@sha256:" in argv
  assert "--build-arg\nMUSL_VERSION=1.2.6\n" in argv
}

test symlinked_canonical_source_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "docker" / "musl" / "Dockerfile"
  let target = ctx.temp_root / "external"
  file.rename(to: target)
  let linked = run.capture --text ln -s $target $file
  assert linked.status.ok
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "canonical image source is missing or not a regular file" in problem.message
  } else {
    fail "accepted symlink"
  }

  assert ! f.output.exists()?
}

test malformed_index_reports_error_and_preserves_output [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake.replace("manifests", with: "bad\"json"))?
  f.output.mkdir()
  (f.output / "old").write("keep")
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "cannot read OCI index" in problem.message
  } else {
    fail "accepted invalid JSON"
  }

  assert (f.output / "old").exists()?
}

test bare_temporal_value_is_rejected [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "fleet" / "policy" / "musl-toolchain.toml"
  let source = file.read_text()?
  file.write(source.replace("released = \"2026-03-20\"", with: "released = 2026-03-20"))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output) }?
  if let Err(problem) = result {
    assert "must not contain date or time values" in problem.message
  } else {
    fail "accepted TOML date"
  }

  assert ! f.output.exists()?
}

test quoted_multiline_dates_and_comment_dates_are_accepted [fs, process, env, error, io] { |ctx|
  let f = fixture(ctx, fake)?
  let file = f.root / "fleet" / "policy" / "musl-toolchain.toml"
  let source = file.read_text()?
  let replacement = "released = \"\"\"2026-03-20\"\"\" # 2024-02-30 12:34:56\n# released = 2020-01-01"
  file.write(source.replace("released = \"2026-03-20\"", with: replacement))
  let result = env ({PATH: f"{f.bin}", TMPDIR: f"{f.scratch}"}) { musl.run_build(f.root, "linux/amd64", f.output)? }?
  assert result == 0
}
