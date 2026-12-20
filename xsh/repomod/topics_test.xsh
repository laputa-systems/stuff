use fleet.github
use fleet.intent
use topics

proc can_serve() -> Bool {
  guard let fd = linux.socket(2, 1) else { return false }
  let _ = unix.close_fd(fd)
  true
}

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

test topics_apply_replaces_set_and_continues_after_refusal { |ctx|
  guard can_serve() else { return test.skip("needs Linux sockets for the fake GitHub") }
  let root = test.temp_dir(ctx, name: "topics")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/topics_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let connection = github.Client(base: f"http://127.0.0.1:{await_port(port_file)?}", token: "test-token")
  let desired: Map[Str, List[Str]] = {"acme/repo": ["tool"], "acme/denied": ["tool"]}
  assert topics.run_topics(connection, desired, true, 2)? == 1
  let reply = github.send(connection, "GET", "repos/acme/repo/topics")?
  let document: intent.Object = reply.value.require()?
  assert intent.field(document, "names").require(List[Str])? == ["tool"]
  assert topics.run_topics(connection, {"acme/repo": ["tool"]}, true, 1)? == 0
  let state: intent.Object = github.send(connection, "GET", "state")?.value.require()?
  assert intent.field(state, "writes") is 1
}

test rendered_diffs_and_graphql_failures { |ctx|
  guard can_serve() else { return test.skip("needs Linux sockets for the fake GitHub") }
  let root = test.temp_dir(ctx, name: "topics-output")?
  let port_file = root / "port"
  let entry = fp"{ctx.file.parent()}/topics_fake.xsh"
  let server = spawn run ${ctx.xsh_bin} $entry $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let base = f"http://127.0.0.1:{await_port(port_file)?}"
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let common = "version = 3\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\nrepo = [\"tool\"]\nold = [\"IGNORE\", \"tool\"]\nother = [\"IGNORE\"]\n"
  catalog.write(common)
  let diff = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    topics diff \
    --catalog $catalog
  assert diff.status.exit_code()? == 0, diff.stderr
  assert diff.stdout == "acme/repo: diff: add tool; remove old\n"
  assert diff.stderr == ""
  catalog.write(common + "bad = [\"tool\"]\n")
  let alias = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    topics \
    diff --catalog $catalog
  assert alias.status.exit_code()? == 1
  assert alias.stdout == "acme/repo: diff: add tool; remove old\n"
  assert alias.stderr == "acme/bad: failed: alias failure\n"
  catalog.write(common + "global = [\"tool\"]\n")
  let global = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} \
    $cli topics \
    diff --catalog $catalog
  assert global.status.exit_code()? == 1
  assert global.stdout == ""
  assert global.stderr == "acme/global: failed: global failure\nacme/repo: failed: global failure\n"
  catalog.write(common)
  let applied = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} \
    $cli topics \
    apply --catalog $catalog
  assert applied.status.exit_code()? == 0
  assert applied.stdout == "acme/repo: applied: add tool; remove file-browser, file-server, http-server\n"
  assert applied.stderr == ""
  let noop = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} $cli \
    topics \
    apply --catalog $catalog
  assert noop.status.exit_code()? == 0
  assert noop.stdout == "acme/repo: already compliant\n"
  assert noop.stderr == ""
  catalog.write(common + "denied = [\"tool\"]\n")
  let refusal = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} \
    $cli topics \
    apply --catalog $catalog
  assert refusal.status.exit_code()? == 1
  assert refusal.stdout == "acme/repo: already compliant\n"
  assert refusal.stderr == "acme/denied: failed: GitHub GET repos/acme/denied/topics: HTTP 403: permission denied\n"
}
