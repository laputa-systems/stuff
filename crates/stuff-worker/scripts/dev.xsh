#!/usr/bin/env xsh
##! Run a local development server that rebuilds on repository changes.

use dev_support
use fixtures_seed
use orange_config
use ordered_json
use stage_orange_runtime

let script_arguments = args
if !script_arguments.is_empty() {
  eprint "Error: configure development HOST and PORT through environment variables"
  exit 1
}

var worker: Path = p"."
var repository: Path = p"."
var scratch: Path = p"."
var dev_root: Path = p"."
var runtime: Path = p"."
var executable: Path = p"."
var port = 8787
var origin = ""
var secret = ""
var environment: Map[Str, Bytes] = {}
var puts: List[fixtures_seed.Put] = []
var watch_trees: List[Path] = []
var watch_files: List[Path] = []
var stopped = false
var building = false
var queued = false
var sequence = 0
var server_handle: ProcessHandle? = null
var server_done = false
var builder_handle: ProcessHandle? = null
var last_good: Path? = null

proc note(text: Str) {
  eprint $text
  io.flush_stderr()
  Ok()
}

proc routes_json() -> Str {
  let routes = [
    ordered_json.compact_object([
      ordered_json.Member(key: "url_prefix", value: ordered_json.string("cargo")),
      ordered_json.Member(key: "bucket_binding", value: ordered_json.string("MYCRATES")),
      ordered_json.Member(key: "key_prefix", value: ordered_json.string("")),
    ]),
    ordered_json.compact_object([
      ordered_json.Member(key: "url_prefix", value: ordered_json.string("npm")),
      ordered_json.Member(key: "bucket_binding", value: ordered_json.string("MYNPM")),
      ordered_json.Member(key: "key_prefix", value: ordered_json.string("")),
    ]),
    ordered_json.compact_object([
      ordered_json.Member(key: "url_prefix", value: ordered_json.string("pypi")),
      ordered_json.Member(key: "bucket_binding", value: ordered_json.string("PYPI")),
      ordered_json.Member(key: "key_prefix", value: ordered_json.string("")),
    ]),
    ordered_json.compact_object([
      ordered_json.Member(key: "url_prefix", value: ordered_json.string("mirror")),
      ordered_json.Member(key: "bucket_binding", value: ordered_json.string("MIRROR")),
      ordered_json.Member(key: "key_prefix", value: ordered_json.string("")),
    ]),
    ordered_json.compact_object([
      ordered_json.Member(key: "url_prefix", value: ordered_json.string("")),
      ordered_json.Member(key: "bucket_binding", value: ordered_json.string("OCI")),
      ordered_json.Member(key: "key_prefix", value: ordered_json.string("")),
    ]),
  ]
  ordered_json.compact_array(routes)
}

proc puts_json() -> Str {
  let rows = [
    "[" + ordered_json.string(item.binding) + "," + ordered_json.string(item.key) + ","
      + ordered_json.string(item.bytes) + "]"
    for item in puts
  ]
  ordered_json.compact_array(rows)
}

proc wrapper_source(original: Str, seed: Str) -> Str {
  let original_json = ordered_json.string(original)
  let secret_json = ordered_json.string(secret)
  "import worker from " + original_json + ";\n"
    + "export {PublicationCoordinator} from " + original_json + ";\n"
    + "const seed=" + seed + ";\n"
    + "export default {async fetch(req,env,ctx){\n"
    + "if(new URL(req.url).pathname===\"/__stuff_dev_seed\"){\n"
    + " if(req.method!==\"POST\"||req.headers.get(\"x-dev-secret\")!==" + secret_json
    + ")return new Response(\"forbidden\",{status:403});\n"
    + " for(const [binding,key,bytes] of seed){if(await env[binding].head(key)===null)await env[binding].put(key,Uint8Array.from(atob(bytes),char=>char.charCodeAt(0)));}\n"
    + " return new Response(null,{status:204});\n"
    + "}return worker.fetch(req,env,ctx);}};\n"
}

proc poll_server() -> Result[Bool, Error] {
  return Ok(true) when server_done
  guard let handle = server_handle else {
    return Ok(true)
  }
  let finished = process.wait_timeout([handle], 0ms)?
  if finished != null {
    server_done = true
    child_file("server").remove()
    return Ok(true)
  }
  Ok(false)
}

proc signal_group(group: Int, signal: Str) {
  let outcome = process.kill_group(group, signal:)
  let _ = outcome
}

proc child_file(name: Str) -> Path {
  fp"{dev_root}/{name}.pid"
}

proc child_alive(pid: Int) -> Bool {
  if fp"/proc/self/stat".exists() {
    let read = try { fp"/proc/{pid}/stat".read_text()? }
    if let Ok(text) = read {
      let parts = text.split(")")
      if let Ok(tail) = parts.get(parts.len() - 1) {
        let state = tail.trim()
        return !state.starts_with("Z")
      }
    }
    return false
  }

  let outcome = try { run.capture --text ps -p $pid -o stat= }
  if let Ok(captured) = outcome {
    let state = captured.stdout.trim()
    return state != "" and !state.starts_with("Z")
  }
  false
}

proc wait_stop(handles: List[ProcessHandle]) {
  return when handles.is_empty()
  for handle in handles {
    signal_group(handle.pid, "TERM")
  }
  var live = handles
  let started = time.monotonic()?
  var killed = false
  while !live.is_empty() {
    let elapsed = time.monotonic()? - started
    if elapsed >= 15000000000 {
      eprint "development child did not close"
      exit 1
    }
    if !killed and elapsed >= 5000000000 {
      for handle in live {
        signal_group(handle.pid, "KILL")
      }
      killed = true
    }
    let finished = process.wait_timeout(live, 100ms)?
    if let result = finished {
      let remaining: List[ProcessHandle] = collect {
        for index, handle in live {
          yield handle when index != result.index
        }
      }
      live = remaining
    }
  }
  Ok()
}

proc stop_server() {
  return when server_done
  guard let handle = server_handle else {
    return
  }
  let finished = process.wait_timeout([handle], 0ms)?
  if finished != null {
    server_done = true
    child_file("server").remove()
    return
  }
  wait_stop([handle])
  server_done = true
  child_file("server").remove()
  Ok()
}

proc hook_shutdown() {
  let pids: List[Int] = collect {
    for name in ["server", "builder"] {
      let read = try { child_file(name).read_text()? }
      if let Ok(text) = read {
        let parsed = text.trim().parse_uint()
        if let Ok(pid) = parsed {
          yield pid when pid > 0 and child_alive(pid)
        }
      }
    }
  }
  return when pids.is_empty()
  for pid in pids {
    signal_group(pid, "TERM")
  }
  let started = time.monotonic()?
  var killed = false
  loop {
    let alive = [pid for pid in pids if child_alive(pid)]
    return when alive.is_empty()
    let elapsed = time.monotonic()? - started
    if elapsed >= 15000000000 {
      eprint "development child did not close"
      exit 1
    }
    if !killed and elapsed >= 5000000000 {
      for pid in alive {
        signal_group(pid, "KILL")
      }
      killed = true
    }
    time.sleep(50ms)
  }
}

proc readiness_probe() -> Result[Bool, Error] {
  let response = net.request({
    method: "GET",
    url: origin + "/",
    timeout: 2s,
    fail_status: false,
  })?
  let decoded = response.body.utf8()
  let text = if let Ok(value) = decoded { value } else { "" }
  return Ok(true) when response.status == 200 and text.find("stuff") != null
  let seeded = net.request({
    method: "POST",
    url: origin + "/__stuff_dev_seed",
    headers: [{name: "x-dev-secret", value: secret}],
    timeout: 2s,
    fail_status: false,
  })?
  let _ = seeded
  Ok(false)
}

proc start(application: Path) {
  let _ = fs.copy_tree(application, runtime, overwrite: true)?
  let plan = process.command_argv(
    "node",
    [
      "node",
      fp"{worker}/orange/node_modules/open-orange/dist/bin.js",
      "dev",
      "--ip",
      "127.0.0.1",
      "--port",
      f"{port}",
      "--config",
      fp"{runtime}/stuff.jsonc",
    ],
    cwd: runtime,
    env: environment,
    env_clear: true,
  )
  let handle = spawn plan?
  server_handle = handle
  server_done = false
  child_file("server").write_atomic(f"{handle.pid}\n")
  let deadline = time.now() + 60000
  loop {
    if stopped {
      stop_server()
      fail "development server stopped"
    }
    if poll_server() {
      fail "Orange development process exited"
    }
    let probe = try { readiness_probe()? }
    let ready = if let Ok(value) = probe { value } else { false }
    return when ready
    if time.now() > deadline {
      stop_server()
      fail "Orange development readiness timed out"
    }
    time.sleep(100ms)
  }
}

proc build_attempt() {
  sequence += 1
  let id = sequence
  let directory = fp"{dev_root}/build-{id}"
  let worker_directory = fp"{directory}/workers/default"
  let builder_plan = process.command_argv(
    executable,
    [executable, fp"{worker}/scripts/build.xsh", worker_directory],
    cwd: worker,
    env: environment,
    env_clear: true,
  )
  let handle = spawn builder_plan?
  builder_handle = handle
  child_file("builder").write_atomic(f"{handle.pid}\n")
  let waited = try { process.wait_any([handle])? }
  builder_handle = null
  child_file("builder").remove()
  let finished = waited?
  let code = finished.status.shell_code()?
  if code != 0 {
    note("[stuff dev] build failed; the last successful build is still serving")
    return
  }
  return when stopped

  let application = fp"{directory}/app"
  stage_orange_runtime.stage(worker, application, f"development-{id}", worker_directory)
  let descriptor = fp"{application}/stuff.jsonc"
  var config = orange_config.decode_config(descriptor.read_text()?, strict: false)?
  let original = config.main
  config = orange_config.with_main(config, "./dev-wrapper.mjs")
  config = orange_config.with_var(config, "STUFF_UNIFIED_HOST", "127.0.0.1")
  config = orange_config.with_var(config, "STUFF_OCI_HOST", "127.0.0.1")
  config = orange_config.with_var(config, "STUFF_CARGO_BLOB_HOST", "crates-blobs.localhost")
  config = orange_config.with_var(config, "STUFF_OCI_BLOB_HOST", "oci-blobs.localhost")
  config = orange_config.with_var(config, "STUFF_OCI_BLOB_ORIGIN", f"http://oci-blobs.localhost:{port}")
  config = orange_config.with_var(config, "STUFF_COORDINATOR_ENABLED", "false")
  config = orange_config.with_var(config, "STUFF_ROUTES", routes_json())
  descriptor.write(orange_config.render_compact(config))
  fp"{application}/dev-wrapper.mjs".write(wrapper_source(original, puts_json()))

  stop_server()
  let started = try { start(application)? }
  match started {
    Ok(_) => {
      last_good = application
    }
    Err(problem) => {
      return when stopped
      note(f"[stuff dev] new runtime failed: {problem.message}")
      stop_server()
      if let previous = last_good {
        let _ = start(previous)?
      } else {
        return Err(problem)
      }
    }
  }
  print f"[stuff dev] ready {origin} build={id}"
  io.flush_stdout()
  Ok()
}

proc build() {
  return when stopped
  if building {
    queued = true
    return
  }
  building = true
  let outcome = try { build_attempt()? }
  if let Err(problem) = outcome {
    note(f"[stuff dev] {problem.message}")
  }
  building = false
  while queued and !stopped {
    queued = false
    building = true
    let next = try { build_attempt()? }
    if let Err(problem) = next {
      note(f"[stuff dev] {problem.message}")
    }
    building = false
  }
  Ok()
}

proc dev_init() {
  worker = orange_config.worker_root()?
  repository = worker.parent().parent()
  scratch = fp"{repository}/.work/tmp"
  scratch.mkdir()
  dev_root = dev_support.create_dev_root(scratch)?
  runtime = fp"{dev_root}/runtime"
  runtime.mkdir()

  let raw_port = env.get_or("PORT", "8787")?
  guard let selected_port = dev_support.port_value(raw_port) else {
    fail "PORT must be an integer from 0 to 65535"
  }
  port = selected_port
  let host = env.get_or("HOST", "")?
  if host != "" and host != "127.0.0.1" and host != "localhost" {
    fail "development HOST must be loopback"
  }

  secret = dev_support.random_hex(32)?
  environment = dev_support.build_environment(scratch)?
  puts = fixtures_seed.seed_puts(repository)?
  executable = applet.current_exe()?

  let front = net.listen("127.0.0.1", port)?
  port = front.port
  let _ = front.close()?
  origin = f"http://127.0.0.1:{port}"

  let targets = dev_support.watch_targets(repository, worker)?
  watch_trees = targets.trees
  watch_files = targets.files
  Ok()
}

proc run_watches(changes: Stream[Bool]) {
  var dirty = false
  for changed in changes {
    if changed {
      dirty = true
    } else if dirty {
      dirty = false
      build()
    }
  }
  Ok()
}

proc dev_run() {
  let changes = fs.watch(watch_trees, watch_files, 150ms)?
  build()
  let watched = try { run_watches(changes)? }
  if let Err(problem) = watched {
    note(f"[stuff dev] watcher failed: {problem.message}")
    loop {
      time.sleep(1s)
    }
  }
  Ok()
}

match dev_init() {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}

on SIGINT --pre-cancel=30s [fs, process, time, error] {
  let outcome = try { hook_shutdown()? }
  if let Err(problem) = outcome {
    eprint f"Error: {problem.message}"
  }
  exit 0
}

on SIGTERM --pre-cancel=30s [fs, process, time, error] {
  let outcome = try { hook_shutdown()? }
  if let Err(problem) = outcome {
    eprint f"Error: {problem.message}"
  }
  exit 0
}

match dev_run() {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
