##! Offline owned-tools image policy and generated-file fixtures.
use fleet.intent
use owned_tools_image as image

type Object = intent.Object

pure approved_tool(name: Str, full: Bool = true) -> Str {
  let prefix = f"[tools.{name}]\nrepository='example/{name}'\ntag='release-abc'\nproduct='{name}'\nversion='1.0'\n"
  let pin = "name='asset.tar.xz'\nsize=1\nsha256='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n"
  let arm = f"[tools.{name}.assets.aarch64-unknown-linux-musl]\n" + pin
  let x86 = f"[tools.{name}.assets.x86_64-unknown-linux-musl]\n" + pin
  prefix + arm + (if full { x86 } else { "" })
}

proc setup(root: Path, names: List[Str], lock: Str, packages: Str = "") [fs, error] -> Result[Path, Error] {
  let policy = root / "fleet/policy"
  (policy / "buildlib-bootstrap").mkdir()
  (policy / "buildlib-bootstrap/buildlib-tasks").write_atomic("runner\n")
  (policy / "buildlib-bootstrap/buildlib-tasks.lock").write_atomic("wheel lock\n")
  (policy / "tools-lock.toml").write_atomic("version=1\n[tools]\n" + lock)
  let quoted = ["'" + name + "'" for name in names].join(",")
  (policy / "owned-tools-image.toml").write_atomic("version=1\ntools=[" + quoted + "]\n" + packages)
  Ok(policy)
}

test generated_lock_and_bootstrap [fs, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let policy = setup(
    root,
    ["kache", "git"],
    approved_tool("git") + approved_tool("kache") + approved_tool("kache-engine"),
  )?
  assert image.image_tools(policy)? == ["git", "kache"]
  assert image.lock_tools(policy)? == ["git", "kache", "kache-engine"]
  let rendered = image.render_lock(root, policy)?
  let doc = json.decode(rendered)?.require(Object)?
  assert intent.field(doc, "schema") is 1
  let entries = intent.field(doc, "tools").require(Object)?
  assert entries.keys() == ["git", "kache", "kache-engine"]
  assert image.bootstrap_sources(policy)?.len() == 2
  let plan = image.planned_files(root, policy)?
  assert [item.path.name() for item in plan] == ["tools.lock.json", "buildlib-tasks", "buildlib-tasks.lock"]
  assert image.drift(root, policy)?.len() == 3
  for item in plan {
    item.path.parent().mkdir()
    item.path.write_atomic(item.text)
  }

  assert image.drift(root, policy)?.is_empty()
  (root / "docker/owned-tools/bootstrap/buildlib-tasks.lock").write_atomic("changed")
  let differences = image.drift(root, policy)?
  assert differences.len() == 1 and "sh fleet/xsh xsh/repomod/owned_tools_image_cli.xsh --write" in differences[0]
}

test rejects_missing_assets_and_invalid_policy [fs, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let policy = setup(root, ["kache"], approved_tool("kache"))?
  let absent_companion = image.lock_tools(policy)
  if let Err(problem) = absent_companion {
    assert "kache-engine has no approved musl asset" in problem.message
  } else {
    fail "missing companion accepted"
  }

  (policy / "tools-lock.toml").write_atomic("version=1\n[tools]\n" + approved_tool("kache", false))
  let missing_arch = image.image_tools(policy)
  if let Err(problem) = missing_arch {
    assert "kache has no approved musl asset" in problem.message
  } else {
    fail "missing architecture accepted"
  }

  (policy / "owned-tools-image.toml").write_atomic("version=1\ntools='git'\n")
  assert image.image_tools(policy) is Err(_)
  (policy / "owned-tools-image.toml").remove()
  assert image.image_policy(policy) is Err(_)
  (policy / "target.toml").write_atomic("version=1\ntools=[]\n")
  (policy / "owned-tools-image.toml").symlink(to: policy / "target.toml")
  assert image.image_policy(policy) is Err(_)
  assert image.dockerfile_text(root) is Err(_)
}

test package_map_validation [fs, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let policy = setup(
    root,
    ["git"],
    approved_tool("git"),
    "[packages.apk]\ngit='git'\n'^git-[0-9]+$'='git'\n[packages.apt-get]\ngit='git'\n",
  )?
  let mapped = image.package_map(policy)?
  assert mapped.get("apk")?.get("git")? == "git"
  assert mapped.get("apt")?.get("git")? == "git"
  for {contents, message} in [
    {contents: "[packages.pkg]\ngit='git'\n", message: "unknown manager 'pkg'"},
    {contents: "[packages.apt-get]\n[packages.apt]\n", message: "lists manager apt more than once"},
    {contents: "[packages.apk]\ngit='missing'\n", message: "not an owned-tools image tool"},
    {contents: "[packages.apk]\ngit=3\n", message: "packages.apk.git names 3, which is not an owned-tools image tool"},
    {contents: "[packages.apk]\n'^clang[(' = 'git'\n", message: "not a valid package pattern"},
    {contents: "[packages.apk]\n'   '='git'\n", message: "must be a non-empty package name"},
  ] {
    (policy / "owned-tools-image.toml").write_atomic("version=1\ntools=['git']\n" + contents)
    let result = image.package_map(policy)
    if let Err(problem) = result {
      assert message in problem.message
    } else {
      fail f"invalid package policy accepted: {contents}"
    }
  }
}

test cli_check_and_write_only_in_scratch [fs, process, env, error] { |ctx|
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let policy = setup(root, ["git"], approved_tool("git"))?
  let entry = ctx.file.parent() / "owned_tools_image_cli.xsh"
  let before = run.capture --text ${ctx.xsh_bin} $entry --root $root
  assert before.status.exit_code()? == 1 and "cannot read" in before.stderr
  let written = run.capture --text ${ctx.xsh_bin} $entry --root $root --write
  assert written.status.ok and "wrote" in written.stdout
  let after = run.capture --text ${ctx.xsh_bin} $entry --root $root
  assert after.status.ok and "match fleet policy (1 tools)" in after.stdout
  assert image.drift(root, policy)?.is_empty()
}

test repository_policy_and_dockerfile_contract [fs, env, error] { |ctx|
  let root = if let Ok(value) = e"OWNED_TOOLS_IMAGE_ROOT" { fp"{value}" } else { ctx.core_dir.parent() }
  let policy = root / "fleet/policy"
  let names = image.image_tools(policy)?
  let lock = image.lock_tools(policy)?
  assert "kache" in names and "kache-engine" not in names and "kache-engine" in lock
  assert (root / "docker/owned-tools/tools.lock.json").read_text()? == image.render_lock(root, policy)?
  assert image.drift(root, policy)?.is_empty()
  let files = fs.children(root / "docker/owned-tools/bootstrap")? |> collect()
  assert set.from([entry.path.name() for entry in files if entry.path.is_file() ?? false]) == set.from(
    [
      item.path.name()
      for item in image.bootstrap_sources(policy)?
    ],
  )
  let mapping = image.package_map(policy)?
  let apk = mapping.get("apk")?
  for {package, tool} in [
    {package: "ffmpeg", tool: "ffmpeg-runtime"},
    {package: "git", tool: "git"},
    {package: "ccache", tool: "kache"},
    {package: "sccache", tool: "kache"},
    {package: "ripgrep", tool: "rg"},
    {package: "meson", tool: "gluon"},
    {package: "ninja", tool: "gluon"},
    {package: "ninja-build", tool: "gluon"},
    {package: "samurai", tool: "gluon"},
    {package: "clang", tool: "llvm"},
    {package: "lld", tool: "llvm"},
    {package: "llvm", tool: "llvm"},
    {package: "openssh-client", tool: "ssh"},
    {package: "openssh-client-default", tool: "ssh"},
    {package: "openssh-keygen", tool: "ssh"},
  ] { assert apk.get(package)? == tool }

  for item in apk { assert item.value in names and "python" not in item.key.lower() }
  assert "openssh-server" not in apk and "openssh-sftp-server" not in apk
  let dockerfile = image.dockerfile_text(root)?
  assert "for tool in " + names.join(" ") + "; do \\" in dockerfile
  for text in [
    r"FROM ${TOOLS_TREE} AS tree",
    "FROM scratch",
    "COPY --from=stack-smoke /opt/laputa /opt/laputa",
    "/opt/laputa/bin/kache --version",
    "/opt/laputa/bin/kache-engine --version",
    "/opt/laputa/bin/git ls-remote https://",
    "/opt/laputa/bin/ssh -V",
    "/opt/laputa/bin/oxish-server --help",
  ] { assert text in dockerfile }
}
