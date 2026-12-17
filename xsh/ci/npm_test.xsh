##! npm setup using isolated archives and a fake node executable.
use npm

const version = "12.2.1"
const traversal = "H4sIACrBI2sA/+3OMQrCQBAF0BzFE8SsLt5njIuFTTB6f0crESsJavEeA3+YZv4U4ymObd3392nzGFPrFjakXa2PTK+Ztk973kspddOthqWLvHOdL3HO99/49Yf2cfh1BQAAAAAAAAAAAD5wAwhHQH4AKAAA"
const escaping_symlink = "H4sIACrBI2sA/+3OQQrCMBAF0BzFEzS2Vu8Ta5AiaDHt/Q26063ZvcfA/6uZWdJ0S9ccz/M95jKlJYe/21encXxn9Z2/vT8chz7shq6Ln3lsa5kvDV4LYStretbzLXYDAAAAAAAAAABAIy+kvPeqACgAAA=="
const escaping_hardlink = "H4sIACrBI2sA/+3OQQ6CMBAFUI7iCSgE8D4VG0NMkFi4vw1L3drde5nk/9XMbHF+xkcKt2UNKc9xS83fdcV1HM8svvO398PQTc2lb9tQ5nXseblX+Ot05D2+y/lK6wEAAAAAAAAAAKCGDzmuEusAKAAA"

proc fixture(root: Path) -> Result[Bytes, Error] {
  let source = root / "source"
  (source / "package" / "bin").mkdir()
  (source / "package" / "bin" / "npm-cli.js").write("fixture npm", mode: 0o777)
  (source / "package" / "bin" / "group-exec").write("fixture", mode: 0o645)
  (source / "other").mkdir()
  (source / "other" / "ignored").write("ignored")
  (source / "package2").mkdir()
  (source / "package2" / "ignored").write("also ignored")
  let packed = root / "npm.tgz"
  archive.create(packed, source, [p"package/bin/npm-cli.js", p"package/bin/group-exec", p"other/ignored", p"package2/ignored"], .Tar, compression: .Gzip)
  packed.read_bytes()
}
proc fake_node(root: Path) -> Result[Path, Error] {
  let bin = root / "fake-bin"
  bin.mkdir()
  let fake = bin / "node"
  fake.write(r"""#!/bin/sh
printf '%s' "$1" > "$NODE_ARGS_PATH"
printf '%s\n' "${NODE_VERSION:-12.2.1}"
""", mode: 0o755)
  Ok(bin)
}
pure pin(data: Bytes) -> npm.Pin { {version, integrity: "sha512-" + data.sha512().base64()} }

test pins_match_existing_dockerfile_and_reject_missing [fs, error] { |ctx|
  let contents = (ctx.core_dir.parent() / "deploy" / "musl-linux.Dockerfile").read_text()?
  let found = npm.pins(contents)?
  assert found.version.split(".").len() == 3
  assert found.integrity.starts_with("sha512-")
  assert npm.pins("ARG NPM_VERSION=1.2.3\n") is Err(_)
  assert npm.pins("ARG NPM_VERSION=1\nARG NPM_VERSION=2\nARG NPM_INTEGRITY=sha512-xyz\n")?.version == "2"
}

test launcher_exact_text_and_executable_mode [fs, error] { |ctx|
  let root = ctx.temp_root
  let package = root / "npm"
  let launcher = npm.write_launcher(package, root / "bin")?
  assert launcher.read_text()? == f"#!/bin/sh\nexec node \"{package}/bin/npm-cli.js\" \"$@\"\n"
  assert fs.stat(launcher)?.mode % 512 == 0o755
  assert npm.write_launcher(package, root / "bin") is Err(_)
}

test verify_extract_launch_and_append [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let data = fixture(root)?
  let bin = fake_node(root)?
  let args_file = root / "args"
  let destination = root / "destination with spaces"
  let github_path = root / "github-path"
  github_path.write("existing\n")
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{args_file}"}
  let installed = env (overlay) { npm.install(data, destination, pin(data), github_path)? }?
  let actual_root = destination.resolve()?
  assert installed == actual_root / "bin"
  assert (actual_root / "npm/bin/npm-cli.js").read_text()? == "fixture npm"
  assert fs.stat(actual_root / "npm/bin/npm-cli.js")?.mode % 512 == 0o755
  assert fs.stat(actual_root / "npm/bin/group-exec")?.mode % 512 == 0o644
  assert ! (actual_root / "other").exists()?
  assert ! (actual_root / "npm/ignored").exists()?
  assert args_file.read_text()? == f"{actual_root}/npm/bin/npm-cli.js"
  assert github_path.read_text()? == f"existing\n{actual_root}/bin\n"
  assert env (overlay) { npm.install(data, destination, pin(data), github_path) }? is Err(_)
  assert github_path.read_text()? == f"existing\n{actual_root}/bin\n"
}

test failures_leave_github_path_untouched [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let data = fixture(root)?
  let bin = fake_node(root)?
  let args_file = root / "args"
  let path_file = root / "github-path"
  path_file.write("original\n")
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{args_file}", NODE_VERSION: "wrong"}
  let invalid = npm.Pin(version:, integrity: "sha512-not-the-digest")
  assert npm.install(data, root / "bad-digest", invalid, path_file) is Err(_)
  assert ! (root / "bad-digest").exists()?
  let truncated = data[..data.len() / 2]
  assert npm.install(truncated, root / "bad-archive", pin(truncated), path_file) is Err(_)
  assert env (overlay) { npm.install(data, root / "bad-version", pin(data), path_file) }? is Err(_)
  assert path_file.read_text()? == "original\n"
}

test unsafe_archive_paths_and_links_are_rejected [fs, net, process, error] { |ctx|
  let root = ctx.temp_root
  for index, encoded in [traversal, escaping_symlink, escaping_hardlink] {
    let data = encoded.base64_decode()?
    let dest = root / f"case-{index}"
    assert npm.install(data, dest, pin(data)) is Err(_)
  }
  assert ! (root / "escape").exists()?
  assert ! (root / "outside").exists()?
}

test literal_shell_metacharacters_in_destination [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let data = fixture(root)?
  let bin = fake_node(root)?
  let args_file = root / "args"
  let destination = root / (r"a $HOME `ignored` " + "\"quote\"")
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{args_file}"}
  let _ = env (overlay) { npm.install(data, destination, pin(data))? }?
  let actual_root = destination.resolve()?
  assert args_file.read_text()? == f"{actual_root}/npm/bin/npm-cli.js"
}

test full_setup_with_mocked_https [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let data = fixture(root)?
  let bin = fake_node(root)?
  let args_file = root / "args"
  let project = root / "project"
  (project / "deploy").mkdir()
  let integrity = "sha512-" + data.sha512().base64()
  (project / "deploy" / "musl-linux.Dockerfile").write(f"ARG NPM_VERSION={version}\nARG NPM_INTEGRITY={integrity}\n")
  let url = f"https://registry.npmjs.org/npm/-/npm-{version}.tgz"
  test.mock(ctx, "net.request", {method: "GET", url}, Ok({body: data, bytes: data.len(), effective_url: url, headers: [], reason: "OK", redirect_count: 0, status: 200, truncated: false, url}))
  let github = root / "github-path"
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{args_file}"}
  let destination = root / "runner npm"
  let installed = env (overlay) { npm.setup(project, destination, github)? }?
  assert installed == destination.resolve()? / "bin"
  assert github.read_text()? == f"{installed}\n"
  assert args_file.read_text()? == f"{destination.resolve()?}/npm/bin/npm-cli.js"
}

test safe_internal_archive_links_are_kept [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let source = root / "source"
  (source / "package" / "bin").mkdir()
  (source / "package").chmod(0o777)
  (source / "package" / "bin").chmod(0o777)
  (source / "package" / "bin" / "npm-cli.js").write("script", mode: 0o755)
  (source / "package" / "bin" / "alias").symlink(to: p"npm-cli.js")
  let packed = root / "link.tgz"
  archive.create(packed, source, [p"package"], .Tar, compression: .Gzip)
  let data = packed.read_bytes()?
  let bin = fake_node(root)?
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{root / "args"}"}
  let dest = root / "dest"
  let _ = env (overlay) { npm.install(data, dest, pin(data))? }?
  assert fs.stat(dest / "npm")?.mode.bit_and(0o022) == 0
  assert fs.stat(dest / "npm/bin")?.mode.bit_and(0o022) == 0
  assert (dest / "npm/bin/alias").is_symlink()?
  assert (dest / "npm/bin/alias").read_text()? == "script"
}


test resolved_symlink_destination_and_cli_usage [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let data = fixture(root)?
  let bin = fake_node(root)?
  let physical = root / "physical"
  physical.mkdir()
  let link = root / "alias"
  link.symlink(to: physical)
  let overlay = {PATH: f"{bin}:" + (e"PATH" ?? ""), NODE_ARGS_PATH: f"{root / "args"}"}
  let installed = env (overlay) { npm.install(data, link, pin(data))? }?
  assert installed == physical.resolve()? / "bin"
  assert (root / "args").read_text()? == f"{physical.resolve()?}/npm/bin/npm-cli.js"
  let script = ctx.core_dir / "ci/npm_cli.xsh"
  let runner = ctx.xsh_bin
  let usage = run.capture --text $runner $script
  assert usage.status.exited_with(2)
  assert "missing required argument destination" in usage.stderr
}

test missing_package_entry_cannot_be_activated [fs, net, process, error] { |ctx|
  let root = ctx.temp_root
  let source = root / "empty-package"
  (source / "other").mkdir()
  (source / "other" / "npm-cli.js").write("wrong prefix")
  let packed = root / "empty.tgz"
  archive.create(packed, source, [p"other"], .Tar, compression: .Gzip)
  let data = packed.read_bytes()?
  let github = root / "github-path"
  assert npm.install(data, root / "dest", pin(data), github) is Err(_)
  assert ! github.exists()?
}

test cli_failure_exits_one_without_starting_a_fetch [fs, process, error] { |ctx|
  let root = ctx.temp_root / "project"
  (root / "xsh" / "ci").mkdir()
  (root / "deploy").mkdir()
  (root / "deploy" / "musl-linux.Dockerfile").write("ARG NPM_VERSION=1.2.3\n")
  let script = root / "xsh/ci/npm_cli.xsh"
  script.write((ctx.core_dir / "ci/npm_cli.xsh").read_text()?)
  (root / "xsh/ci/npm.xsh").write((ctx.core_dir / "ci/npm.xsh").read_text()?)
  let runner = ctx.xsh_bin
  let dest = root / "dest"
  let output = run.capture --text $runner $script $dest
  assert output.status.exited_with(1)
  assert "must pin NPM_VERSION and NPM_INTEGRITY" in output.stderr
  assert ! (root / "dest").exists()?
}
