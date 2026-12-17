use topics
use fleet.github
use fleet.intent

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }
  fail "fake GitHub did not start"
}

test topics_apply_replaces_set_and_continues_after_refusal { |ctx|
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

test topics_diff_reads_graphql { |ctx|
  let root = test.temp_dir(ctx, name: "topics-diff")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/topics_fake.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let connection = github.Client(base: f"http://127.0.0.1:{await_port(port_file)?}", token: "test-token")
  assert topics.run_topics(connection, {"acme/repo": ["tool"]}, false, 1)? == 0
}

test rendered_diffs_and_graphql_failures { |ctx|
  let root = test.temp_dir(ctx, name: "topics-output")?
  let port_file = root / "port"
  let entry = fp"{ctx.file.parent()}/topics_fake.xsh"
  let server = spawn run ${ctx.xsh_bin} $entry $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let _ = await_port(port_file)?
  let diff = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode diff
  assert diff.status.exit_code()? == 0, diff.stderr
  assert diff.stdout == "acme/repo: diff: add tool; remove old\n"
  assert diff.stderr == ""
  let alias = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode alias
  assert alias.status.exit_code()? == 1
  assert alias.stdout == "acme/repo: diff: add tool; remove old\n"
  assert alias.stderr == "acme/bad: failed: alias failure\n"
  let global = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode global
  assert global.status.exit_code()? == 1
  assert global.stdout == ""
  assert global.stderr == "acme/global: failed: global failure\nacme/repo: failed: global failure\n"
  let applied = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode apply
  assert applied.status.exit_code()? == 0
  assert applied.stdout == "acme/repo: applied: add tool; remove file-browser, file-server, http-server\n"
  assert applied.stderr == ""
  let noop = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode apply
  assert noop.status.exit_code()? == 0
  assert noop.stdout == "acme/repo: already compliant\n"
  assert noop.stderr == ""
  let refusal = run.capture --text ${ctx.xsh_bin} $entry $port_file --mode refusal
  assert refusal.status.exit_code()? == 1
  assert refusal.stdout == "acme/repo: already compliant\n"
  assert refusal.stderr == "acme/denied: failed: GitHub GET repos/acme/denied/topics: HTTP 403: permission denied\n"
}
