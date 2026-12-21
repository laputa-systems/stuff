##! Build the Worker bundle and its generated worker.config.json.

use orange_config
use ordered_json
use publication

pure module_entry(kind: Str) -> Str {
  ordered_json.compact_object([ordered_json.Member(key: "type", value: ordered_json.string(kind))])
}

proc run_build_command(command: Str, arguments: List[Str], cwd: Path) {
  let status = process.run(process.command_argv(command, [command, @arguments], cwd:))?
  let code = status.shell_code()?
  if code != 0 {
    fail f"command failed: {command} (exit {code})"
  }

  Ok()
}

proc copy_required(source: Path, destination: Path) {
  destination.parent().mkdir()
  let _ = fs.copy_file(source, destination, overwrite: true)?
  Ok()
}

## Build one Worker bundle for a validated output directory.
export proc build(root: Path, worker_directory: Path) -> Result[Unit, Error] {
  run_build_command("sh", ["scripts/build-wasm.sh"], root)
  worker_directory.parent().mkdir()
  with temporary = fs.tempdir_in(worker_directory.parent())? {
    let prepared = fp"{temporary.host_path()?}/output"
    prepared.mkdir()
    build_output(root, prepared)
    publication.publish(prepared, worker_directory)
  }?
  Ok()
}

proc build_output(root: Path, worker_directory: Path) {
  let bundle = fp"{worker_directory}/bundle"
  let tsrs = fp"{root}/node_modules/.bin/tsrs"
  run_build_command(tsrs.display(), ["-p", "tsconfig.json", "--fast", "--outDir", bundle.display()], root)

  for name in ["stuff_worker.js", "stuff_worker_bg.wasm"] {
    copy_required(fp"{root}/build/wasm/{name}", fp"{bundle}/build/wasm/{name}")
  }

  for name in ["index.js", "protocol.js", "frames.js"] {
    copy_required(fp"{root}/vendor/stats-producer/{name}", fp"{bundle}/vendor/stats-producer/{name}")
  }

  var modules: List[ordered_json.Member] = [
    ordered_json.Member(key: "entry.js", value: module_entry("esm")),
    ordered_json.Member(key: "src/coordinator.js", value: module_entry("esm")),
    ordered_json.Member(key: "src/gateway.js", value: module_entry("esm")),
    ordered_json.Member(key: "src/sigv4.js", value: module_entry("esm")),
    ordered_json.Member(key: "src/s3.js", value: module_entry("esm")),
    ordered_json.Member(key: "src/telemetry.js", value: module_entry("esm")),
    ordered_json.Member(key: "vendor/stats-producer/index.js", value: module_entry("esm")),
    ordered_json.Member(key: "vendor/stats-producer/protocol.js", value: module_entry("esm")),
    ordered_json.Member(key: "vendor/stats-producer/frames.js", value: module_entry("esm")),
    ordered_json.Member(key: "build/wasm/stuff_worker.js", value: module_entry("esm")),
    ordered_json.Member(key: "build/wasm/stuff_worker_bg.wasm", value: module_entry("wasm")),
  ]
  if fp"{bundle}/entry.js.map".exists() {
    modules += [ordered_json.Member(key: "entry.js.map", value: module_entry("sourcemap"))]
  }

  let manifest = ordered_json.compact_object(
    [
      ordered_json.Member(key: "type", value: ordered_json.string("complete")),
      ordered_json.Member(key: "mainModule", value: ordered_json.string("entry.js")),
      ordered_json.Member(key: "modules", value: ordered_json.compact_object(modules)),
    ],
  )

  let config = orange_config.configuration(root)?
  var env: List[ordered_json.Member] = []
  for variable in config.vars {
    let rendered = ordered_json.compact_object(
      [
        ordered_json.Member(key: "type", value: ordered_json.string("text")),
        ordered_json.Member(key: "value", value: ordered_json.string(variable.value)),
      ],
    )
    env += [ordered_json.Member(key: variable.name, value: rendered)]
  }

  for bucket in config.r2_buckets {
    let rendered = ordered_json.compact_object(
      [
        ordered_json.Member(key: "type", value: ordered_json.string("r2")),
        ordered_json.Member(key: "name", value: ordered_json.string(bucket.bucket_name)),
      ],
    )
    env += [ordered_json.Member(key: bucket.binding, value: rendered)]
  }

  for binding in config.durable_objects {
    let rendered = ordered_json.compact_object(
      [
        ordered_json.Member(key: "type", value: ordered_json.string("durable-object")),
        ordered_json.Member(key: "worker", value: ordered_json.string(config.name)),
        ordered_json.Member(key: "exportName", value: ordered_json.string(binding.class_name)),
      ],
    )
    env += [ordered_json.Member(key: binding.name, value: rendered)]
  }

  env = ordered_json.properties(env)

  var classes = []
  for migration in config.migrations {
    for name in migration.new_sqlite_classes {
      if ! (name in classes) {
        classes += [name]
      }
    }
  }

  let exported = ordered_json.compact_object(
    ordered_json.properties(
      [
        ordered_json.Member(
          key: name,
          value: ordered_json.compact_object(
            [
              ordered_json.Member(key: "type", value: ordered_json.string("durable-object")),
              ordered_json.Member(key: "storage", value: ordered_json.string("sqlite")),
            ],
          ),
        )
        for name in classes
      ],
    ),
  )

  let document = ordered_json.compact_object(
    [
      ordered_json.Member(key: "name", value: ordered_json.string(config.name)),
      ordered_json.Member(key: "compatibilityDate", value: ordered_json.string(config.compatibility_date)),
      ordered_json.Member(
        key: "compatibilityFlags",
        value: ordered_json.compact_array([ordered_json.string(flag) for flag in config.compatibility_flags]),
      ),
      ordered_json.Member(key: "env", value: ordered_json.compact_object(env)),
      ordered_json.Member(key: "exports", value: exported),
      ordered_json.Member(key: "manifest", value: manifest),
    ],
  )
  fp"{worker_directory}/worker.config.json".write(document)

  let entry_size = fs.stat(fp"{bundle}/entry.js")?.size
  let wasm_size = fs.stat(fp"{bundle}/build/wasm/stuff_worker_bg.wasm")?.size
  print f"built entry.js ({entry_size} B), wasm ({wasm_size} B)"
  io.flush_stdout()
  Ok()
}

## Resolve the optional workers/default output directory argument.
export proc worker_directory_argument(root: Path, arguments: List[Str]) -> Result[Path, Error] {
  if arguments.len() > 1 {
    fail "expected an optional workers/default output directory"
  }

  let worker_directory = if arguments.is_empty() {
    orange_config.default_worker_directory(root)
  } else {
    path.absolute(fp"{arguments[0]}")?
  }
  if ! worker_directory.display().ends_with("/workers/default") {
    fail "expected an optional workers/default output directory"
  }

  Ok(worker_directory)
}
