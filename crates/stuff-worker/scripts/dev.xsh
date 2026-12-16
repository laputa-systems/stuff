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
var sequence = 0
var server_handle: ProcessHandle? = null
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

proc child_file(name: Str) -> Path {
  fp"{dev_root}/{name}.pid"
}

proc signal_group(group: Int, signal: Str) -> Bool {
  match process.kill_group(group, signal:) {
    Ok(_) => true,
    Err(_) => false,
  }
}

proc stop_server() {
  guard let handle = server_handle else {
    return
  }
  let cancelled = handle.cancel(signal: "TERM", kill_after: 5s)
  server_handle = null
  let _ = child_file("server").remove()
  cancelled
}

proc shutdown_children() {
  let records: List[dev_support.ChildRecord] = collect {
    for name in ["server", "builder"] {
      let read = child_file(name).read_text()
      if let Ok(text) = read {
        if let record = dev_support.parse_child_record(text) {
          yield record
        }
      }
    }
  }
  let check = dev_support.inspect_child_records(records)?
  let groups = [group for group in check.groups if signal_group(group, "TERM")]
  return when groups.is_empty()
  let started = time.monotonic()?
  var killed = false
  loop {
    let live = dev_support.live_members(groups)?
    return when live.is_empty()
    let elapsed = time.monotonic()? - started
    if elapsed >= 15000000000 {
      eprint "development child did not close"
      exit 1
    }
    if !killed and elapsed >= 5000000000 {
      for group in live {
        let _ = signal_group(group, "KILL")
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
  let record = dev_support.child_record(handle.pid)?
  child_file("server").write_atomic(dev_support.render_child_record(record))
  let deadline = time.now() + 60000
  loop {
    let finished = process.wait_timeout([handle], 0ms)?
    if finished != null {
      let _ = child_file("server").remove()
      fail "Orange development process exited"
    }
    let probe = try { readiness_probe()? }
    let ready = if let Ok(value) = probe { value } else { false }
    if ready {
      server_handle = handle
      return
    }
    if time.now() > deadline {
      let _ = child_file("server").remove()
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
  let record = dev_support.child_record(handle.pid)?
  child_file("builder").write_atomic(dev_support.render_child_record(record))
  errdefer { let _ = child_file("builder").remove() }
  let status = wait handle?
  let _ = child_file("builder").remove()
  let code = status.shell_code()?
  if code != 0 {
    note("[stuff dev] build failed; the last successful build is still serving")
    return
  }

  let application = fp"{directory}/app"
  let config = stage_orange_runtime.stage(worker, application, f"development-{id}", worker_directory)?
  let original = config.main
  var updated = orange_config.with_main(config, "./dev-wrapper.mjs")
  updated = orange_config.with_var(updated, "STUFF_UNIFIED_HOST", "127.0.0.1")
  updated = orange_config.with_var(updated, "STUFF_OCI_HOST", "127.0.0.1")
  updated = orange_config.with_var(updated, "STUFF_CARGO_BLOB_HOST", "crates-blobs.localhost")
  updated = orange_config.with_var(updated, "STUFF_OCI_BLOB_HOST", "oci-blobs.localhost")
  updated = orange_config.with_var(updated, "STUFF_OCI_BLOB_ORIGIN", f"http://oci-blobs.localhost:{port}")
  updated = orange_config.with_var(updated, "STUFF_COORDINATOR_ENABLED", "false")
  updated = orange_config.with_var(updated, "STUFF_ROUTES", routes_json())
  fp"{application}/stuff.jsonc".write(orange_config.render_compact(updated))
  fp"{application}/dev-wrapper.mjs".write(wrapper_source(original, puts_json()))

  stop_server()
  let started = try { start(application)? }
  match started {
    Ok(_) => {
      last_good = application
    }
    Err(problem) => {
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
  let outcome = try { build_attempt()? }
  if let Err(problem) = outcome {
    note(f"[stuff dev] {problem.message}")
  }
  Ok()
}

proc dev_init() -> Result[FsRoot, Error] {
  worker = orange_config.worker_root()?
  repository = worker.parent().parent()
  scratch = fp"{repository}/.work/tmp"
  scratch.mkdir()
  let dev_root_handle = dev_support.create_dev_root(scratch)?
  dev_root = dev_root_handle.host_path()?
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
  Ok(dev_root_handle)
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

proc trees_present(trees: List[Path]) -> Result[Bool, Error] {
  for tree in trees {
    guard tree.exists() else {
      return Ok(false)
    }
  }
  Ok(true)
}

proc wait_for_watch_trees(trees: List[Path], timeout_ns: Int) -> Result[Bool, Error] {
  let started = time.monotonic()?
  loop {
    return Ok(true) when trees_present(trees)
    return Ok(false) when time.monotonic()? - started >= timeout_ns
    time.sleep(50ms)
  }
}

proc dev_run() {
  var consecutive_failures = 0
  var last_failure_at = null
  loop {
    let changes = fs.watch(watch_trees, watch_files, 150ms)?
    build()
    let outcome = run_watches(changes)
    match outcome {
      Ok(_) => return,
      Err(problem) => {
        note(f"[stuff dev] watcher failed: {problem.message}")
        let now = time.monotonic()?
        if let previous = last_failure_at {
          if now - previous > 60000000000 {
            consecutive_failures = 0
          }
        }
        last_failure_at = now
        consecutive_failures += 1
        time.sleep(dev_support.watch_retry_delay(consecutive_failures))
        let returned = wait_for_watch_trees(watch_trees, 5000000000)?
        if !returned {
          fail "watched source trees did not return"
        }
        let fresh = dev_support.watch_targets(repository, worker)?
        let merged = dev_support.merge_watch_targets(
          dev_support.WatchTargets(trees: watch_trees, files: watch_files),
          fresh,
        )
        watch_trees = merged.trees
        watch_files = merged.files
      }
    }
  }
}

let _dev_root_handle = dev_init() ?? {
  eprint f"Error: {.message}"
  exit 1
}

on SIGINT --pre-cancel=30s [fs, process, time, error] {
  let outcome = try { shutdown_children()? }
  if let Err(problem) = outcome {
    eprint f"Error: {problem.message}"
    exit 1
  }
  exit 0
}

on SIGTERM --pre-cancel=30s [fs, process, time, error] {
  let outcome = try { shutdown_children()? }
  if let Err(problem) = outcome {
    eprint f"Error: {problem.message}"
    exit 1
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
