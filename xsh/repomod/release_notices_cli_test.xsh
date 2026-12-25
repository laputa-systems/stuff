##! Which release the release-notices command reads.

const releases_fake = r"""
  use test_support.fake_http as fake

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    fail f"unexpected request {request.path}" unless request.path == "/repos/acme/tool/releases?per_page=20"
    let rows = [
      {tag_name: tag, draft: tag == "release-draft", prerelease: true, assets: []}
      for tag in ["release-draft", "portable-2222222", "release-1111111"]
    ]
    Ok(fake.Reply(context:, response: fake.json_response(200, rows)?))
  }

  cli main(port_file: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, {}, route)?
  }
  """

test the_newest_release_is_never_a_draft_or_a_portable_build [fs, net, process, time, error] { |ctx|
  let server = ctx.temp_root / "server.xsh"
  server.write(releases_fake)
  let port_file = ctx.temp_root / "port"
  let fake = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $server $port_file ?
  defer { fake.cancel(signal: "KILL", kill_after: 0ms) }
  for _ in range(500) {
    break when port_file.exists()
    time.sleep(20ms)
  }

  let root = ctx.file.parent().parent().parent()
  let script = root / "scripts/release_notices_cli.xsh"
  let modules = f"{root}/xsh:{root}/xsh/repomod"
  let base = f"http://127.0.0.1:{port_file.read_text()?}"
  let work = ctx.temp_root / "work"
  let ran = run.capture --text --timeout=30s XSH_MODULE_PATH=$modules GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token \
    REPOMOD_CATALOG=${root / "fleet/catalog.toml"} ${ctx.xsh_bin} $script acme/tool --work $work
  assert "release-notices: acme/tool release-1111111" in ran.stderr, ran.stderr
}
