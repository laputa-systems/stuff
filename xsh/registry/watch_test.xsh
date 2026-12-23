use fleet.github
use watch

const hosts = ["stuff", "crates", "npm", "pypi", "oci", "mirror"]
const dispatches = "/repos/joshuarli/stats/actions/workflows/outside-watch.yml/dispatches"

# One loopback server plays every registry hostname, by Host header, and GitHub. A file named after a
# hostname sets its fault, and a file named "issue" means that the alert issue is open.
const world_fake = r"""
  use test_support.fake_http as fake

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let root = context.require(Path)?
    let host = [line.lower() for line in request.head.split("\r\n") if line.lower().starts_with("host: ")][0][6..].split(".")[0]
    let log = root / "log"
    let prior = if log.exists()? { log.read_text()? } else { "" }
    log.write(prior + f"{host} {request.method} {request.path.split("?")[0]}\n")?
    if host == "127" {
      let response = if request.method == "GET" {
        fake.json_response(200, if (root / "issue").exists()? { [{number: 1}] } else { [] })?
      } else if request.token == "Bearer forge" {
        fake.json_response(204, null)?
      } else {
        fake.json_response(403, {message: "refused"})?
      }
      return Ok(fake.Reply(context:, response:))
    }

    let healthy: Map[Str, Str] = {
      stuff: "# stuff registries\n",
      crates: "{\n  \"schema_version\": 4,\n  \"registry\": \"cargo\",\n",
      npm: "{\n  \"schema_version\": 4,\n  \"registry\": \"npm\",\n",
      pypi: "{\n  \"schema_version\": 4,\n  \"registry\": \"pypi\",\n",
      oci: "{}",
      mirror: "720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd  alpine/key\nff",
    }
    let fault_file = root / host
    let fault = if fault_file.exists()? { fault_file.read_text()? } else { "" }
    var status = 200
    var body = healthy.get(host)?
    var headers = ["cf-ray: a1-SJC"]
    if fault == "500" {
      status = 500
    } else if fault == "once" {
      status = 502
      fault_file.remove()?
    } else if fault == "body" {
      body = "<html>welcome</html>"
    } else if fault == "replica" {
      headers += ["x-stuff-served-by: replica"]
    } else if fault == "direct" {
      headers = []
    }
    Ok(fake.Reply(context:, response: fake.Response(status:, body: bytes.from_text(body), headers:)))
  }

  cli main(root: Path) {
    let listener = fake.listen(root / "port")?
    fake.serve(listener, root, route)?
  }
  """

# Answers a TLS handshake with plain HTTP.
const plain_fake = r"""
  use test_support.fake_http as fake

  cli main(root: Path) {
    let listener = fake.listen(root / "port")?
    loop {
      let connection = listener.accept()?
      let _ = connection.recv(max_bytes: 65536)?
      connection.send(bytes.from_text("HTTP/1.1 400 Bad\r\n\r\n"))?
      connection.close()
    }
  }
  """

proc await_port(root: Path) -> Result[Int, Error] {
  let file = root / "port"
  for _ in range(500) {
    return Ok(file.read_text()?.trim() as Int) when file.exists()
    time.sleep(20ms)
  }

  fail "the fake did not start"
}

proc resolve(ctx: TestContext, name: Str, address: Str) {
  let host = f"{name}.17166969.xyz"
  test.mock(ctx, "dns.lookup", {name: host}, Ok([{name: host, record: "A", ttl: 60, value: address}]), times: 100)
}

pure edge(port: Int) -> watch.Edge {
  {scheme: "http", port, limit_s: 1}
}

pure reasons(failed: List[watch.Failure]) -> Map[Str, Str] {
  var seen: Map[Str, Str] = {}
  for row in failed {
    seen = seen.set(row.target.name, row.reason)
  }

  seen
}

proc dispatched(root: Path) -> Result[Int, Error] {
  Ok([line for line in (root / "log").read_lines()? if line == f"127 POST {dispatches}"].len())
}

test each_failure_class_names_its_own_hostname [fs, net, process, time, error] { |ctx|
  let root = ctx.temp_root
  let program = root / "world.xsh"
  program.write(world_fake)
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $program $root ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(root)?
  for host in hosts {
    resolve(ctx, host, "127.0.0.1")
  }

  assert watch.failures(edge(port), 1ms)?.is_empty()
  let faults: Map[Str, Str] = {stuff: "500", crates: "body", npm: "replica", pypi: "direct", oci: "once"}
  for {key: host, value: fault} in faults {
    (root / host).write(fault)
  }

  let seen = reasons(watch.failures(edge(port), 1ms)?)
  assert seen.len() == 4
  assert seen.get("stuff")? == "HTTP 500"
  assert seen.get("crates")? == "unexpected body"
  assert seen.get("npm")? == "the failover replica answered because the origin did not"
  assert seen.get("pypi")? == "answered outside Cloudflare, so this was not the public path"
}

test names_timeouts_refusals_and_tls_are_failures [fs, net, process, time, error] { |ctx|
  let root = ctx.temp_root
  let program = root / "plain.xsh"
  program.write(plain_fake)
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $program $root ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(root)?
  let silent = net.listen("127.0.0.2", port)?
  defer { silent.close() }
  let nothing: Result[List[DnsLookup], Error] = Ok([])
  test.mock(ctx, "dns.lookup", {name: "stuff.17166969.xyz"}, nothing, times: 100)
  resolve(ctx, "crates", "127.0.0.2")
  resolve(ctx, "npm", "127.0.0.3")
  resolve(ctx, "pypi", "127.0.0.1")
  let seen = reasons(watch.failures({...edge(port), scheme: "https"}, 1ms)?)
  assert seen.get("stuff")? == "DNS: no A record"
  assert seen.get("oci")?.starts_with("DNS: ")
  assert seen.get("crates")?.starts_with("curl: (28)")
  assert seen.get("npm")?.starts_with("curl: (7)")
  assert seen.get("pypi")?.starts_with("curl: (35)")
}

test one_outage_asks_once_and_recovery_asks_once [fs, net, process, time, error, io] { |ctx|
  let root = ctx.temp_root
  let program = root / "world.xsh"
  program.write(world_fake)
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $program $root ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(root)?
  for host in hosts {
    resolve(ctx, host, "127.0.0.1")
  }

  let state = root / "state.json"
  let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "forge")
  assert watch.watch(state, edge(port), connection, 1ms)? == 0
  assert "127 " not in (root / "log").read_text()?

  let fault = root / "mirror"
  fault.write("500")
  assert watch.watch(state, edge(port), {...connection, token: "wrong"}, 1ms)? == 3
  assert ! state.exists()?
  let refused = dispatched(root)?
  assert watch.watch(state, edge(port), connection, 1ms)? == 1
  assert watch.watch(state, edge(port), connection, 1ms)? == 1
  assert dispatched(root)? == refused + 1

  # The outside watch opened no issue, so the request is repeated once it is old enough.
  state.write("{\"down\": true, \"at\": 0}")
  assert watch.watch(state, edge(port), connection, 1ms)? == 1
  assert dispatched(root)? == refused + 2
  let issue = root / "issue"
  issue.write("")
  assert watch.watch(state, edge(port), connection, 1ms)? == 1
  assert dispatched(root)? == refused + 2

  fault.remove()
  assert watch.watch(state, edge(port), connection, 1ms)? == 0
  assert watch.watch(state, edge(port), connection, 1ms)? == 0
  assert dispatched(root)? == refused + 3
  issue.remove()
  assert watch.watch(state, edge(port), connection, 1ms)? == 0
  assert ! state.exists()?
}

test every_hostname_down_is_an_outage_only_when_github_answers [fs, net, process, time, error, io] { |ctx|
  let root = ctx.temp_root
  let program = root / "world.xsh"
  program.write(world_fake)
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $program $root ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(root)?
  let nothing: Result[List[DnsLookup], Error] = Ok([])
  test.mock(ctx, "dns.lookup", {name: "no-name-resolves.invalid"}, nothing)
  let state = root / "state.json"
  let unreachable = github.Client(base: "http://127.0.0.3:9", token: "forge")
  assert watch.watch(state, edge(port), unreachable, 1ms)? == 3
  assert ! state.exists()?
  assert watch.watch(state, edge(port), {...unreachable, base: f"http://127.0.0.1:{port}"}, 1ms)? == 1
  assert dispatched(root)? == 1
}
