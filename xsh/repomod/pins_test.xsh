##! Pin refresh command behavior against a local package index.

const index_source = r"""
  use test_support.fake_http as fake

  type Context = {mode: Path}

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let current = context.require(Context)?
    let name = request.path.split("/")[2]
    let version = if name == "ty" { current.mode.read_text()? } else { "1.2" }
    let status = if version == "offline" { 503 } else { 200 }
    Ok(fake.Reply(context:, response: fake.json_response(status, {info: {name, version}})?))
  }

  cli main(port_file: Path, mode: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, Context(mode:), route)?
  }
  """

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?) when file.exists()
    time.sleep(20ms)
  }

  fail "package index did not start"
}

test refresh_checks_before_writing { |ctx|
  let root = test.temp_dir(ctx, name: "pins")?
  let server = root / "index.xsh"
  let modules = ctx.core_dir
  let port_file = root / "port"
  let mode = root / "release"
  let policy = root / "policy"
  policy.mkdir()
  let target = policy / "python-tools.toml"
  let original = "[tools]\nuv = \"1.2\"\nruff = \"1.2\"\nty = \"1.2\"\n"
  target.write(original)
  server.write(index_source)
  let process = spawn run XSH_MODULE_PATH=$modules ${ctx.xsh_bin} $server $port_file $mode ?
  defer { process.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let catalog = root / "catalog.toml"
  let cli = ctx.file.parent() / "cli.xsh"
  env ({REPOMOD_PYPI_ORIGIN: f"http://127.0.0.1:{port}"}) {
    mode.write("1.2")
    let clean = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog --only python \
      --check
    assert clean.status.ok and clean.stdout == "", clean.stderr
    mode.write("1.10")
    let drift = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog --only python \
      --check
    assert drift.status.exited_with(1) and drift.stdout == f"{target}: would change\n", drift.stderr
    assert target.read_text()? == original
    (policy / "actions.toml").write("broken = [")
    let rejected = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog
    assert rejected.status.exited_with(2) and "cannot refresh actions pins" in rejected.stderr, rejected.stderr
    assert target.read_text()? == original
    let write = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog --only python
    assert write.status.ok and write.stdout == f"{target}: updated\n", write.stderr
    let updated = target.read_text()?
    assert updated == original.replace("ty = \"1.2\"", with: "ty = \"1.10\"")
    for release in ["1.9", "2.1rc1", "offline"] {
      mode.write(release)
      let result = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog --only python
      assert result.status.exited_with(2) and "cannot refresh python pins" in result.stderr, result.stderr
      assert target.read_text()? == updated
    }
  }?
}

test refuses_unknown_group_and_symlink { |ctx|
  let root = test.temp_dir(ctx, name: "symlink")?
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let link = root / "policy/actions.toml"
  link.parent().mkdir()
  run ln -s missing $link
  for group in ["actions", "unknown"] {
    let result = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli pins refresh --catalog $catalog --only $group
    assert result.status.exited_with(2), result.stderr
    assert (if group == "actions" { "symlink" } else { "unknown pin group" }) in result.stderr, result.stderr
  }
}
