##! Assemble the native application tree and its artifact manifest.

use orange_config
use ordered_json
use publication

type Row = {path: Str, sha256: Str}

type Artifact = {commit: Str, dirty: Bool, digest: Str, files: Int}

proc require_zero(status: Status) {
  let code = status.shell_code()?
  if code != 0 {
    fail f"command failed (exit {code})"
  }

  Ok()
}

proc copy_filtered(source: Path, destination: Path) {
  return when source.display().ends_with(".map")

  let metadata = fs.stat(source)?
  if metadata.kind == "dir" {
    destination.mkdir()
    let names = [child.name for child in fs.children(source)?] |> sort |> collect()
    for name in names {
      copy_filtered(fp"{source}/{name}", fp"{destination}/{name}")
    }
  } else {
    destination.parent().mkdir()
    let _ = fs.copy_file(source, destination, overwrite: true)?
  }

  Ok()
}

proc walk(directory: Path) -> Result[List[Path], Error] {
  let names = [child.name for child in fs.children(directory)?] |> sort |> collect()
  let found: List[Path] = collect {
    for name in names {
      let path = fp"{directory}/{name}"
      let metadata = fs.stat(path)?
      if metadata.kind == "dir" {
        yield @walk(path)?
      } else {
        yield path
      }
    }
  }

  Ok(found)
}

proc run_suite(name: Str, plan: Command) -> Result[Bool, Error] {
  print f"native suite: {name}"
  io.flush_stdout()
  let result = process.run(plan)
  if let Err(_) = result {
    return Ok(true)
  }

  let status = result?
  Ok(status.shell_code()? != 0)
}

## Build and describe the native application, returning a failing status for failed suites.
export proc build_native(root: Path, requested: List[Str]) -> Result[Int, Error] {
  let bundle = fp"{root}/build/orange/workers/default/bundle"
  let output = fp"{root}/build/native/app"
  let executable = applet.current_exe()?
  let build_plan = process.command_argv(
    executable,
    [executable, fp"{root}/scripts/build.xsh"],
    cwd: root,
  )
  require_zero(process.run(build_plan)?)

  output.parent().mkdir()
  let artifact = with temporary = fs.tempdir_in(output.parent())? {
    let prepared = fp"{temporary.host_path()?}/output"
    prepared.mkdir()
    let artifact = prepare_native(root, bundle, prepared)?
    publication.publish(prepared, output)
    artifact
  }?

  print ordered_json.compact_object(
    [
      ordered_json.Member(key: "event", value: ordered_json.string("native_artifact")),
      ordered_json.Member(key: "output", value: ordered_json.string(output.display())),
      ordered_json.Member(key: "sourceCommit", value: ordered_json.string(artifact.commit)),
      ordered_json.Member(key: "sourceDirty", value: ordered_json.boolean(artifact.dirty)),
      ordered_json.Member(key: "artifactSha256", value: ordered_json.string(artifact.digest)),
      ordered_json.Member(key: "files", value: ordered_json.integer(artifact.files)),
    ],
  )
  io.flush_stdout()

  var failed = false
  if "--test" in requested {
    let native_plan = process.command_argv("node", ["node", "--expose-gc", "--test", "test/native.test.mjs"], cwd: root)
    if run_suite("native", native_plan) { failed = true }
    let runtime_plan = process.command_argv(
      "node",
      ["node", "--test", "test/runtime.test.mjs"],
      cwd: root,
      env: {STUFF_WORKER_HOST: "native"},
    )
    if run_suite("runtime-on-native", runtime_plan) { failed = true }
  }

  Ok(if failed { 1 } else { 0 })
}

proc prepare_native(root: Path, bundle: Path, output: Path) -> Result[Artifact, Error] {
  for child in fs.children(bundle)? {
    if ! child.name.ends_with(".map") {
      copy_filtered(child.path, fp"{output}/{child.name}")
    }
  }

  fp"{output}/native".mkdir()
  for child in fs.children(fp"{root}/native")? {
    if child.name.ends_with(".mjs") {
      let _ = fs.copy_file(child.path, fp"{output}/native/{child.name}", overwrite: true)?
    }
  }

  fp"{output}/package.json".write("{\"type\":\"module\",\"private\":true}\n")

  let config = orange_config.configuration(root)?
  var vars = [variable for variable in config.vars if variable.name != "STUFF_RELEASE"]
  let bindings = ordered_json.compact_object(
    ordered_json.properties(
      [
        ordered_json.Member(key: bucket.binding, value: ordered_json.string(bucket.bucket_name))
        for bucket in config.r2_buckets
      ],
    ),
  )
  vars = orange_config.set_var(vars, "STUFF_S3_BUCKET_BINDINGS", bindings)
  let rendered_vars = ordered_json.pretty_object(
    0,
    ordered_json.properties(
      [
        ordered_json.Member(key: variable.name, value: ordered_json.string(variable.value))
        for variable in vars
      ],
    ),
  )
  fp"{output}/native/vars.json".write(rendered_vars + "\n")

  let files = walk(output)?
  let raw_commit = cd (root) { run.text git rev-parse HEAD }
  let commit = raw_commit.trim()
  let raw_status = cd (root) { run.text git status --porcelain --untracked-files=no }
  let dirty = raw_status.trim() != ""

  var rows: List[Row] = [{path: file.relative_to(output).display(), sha256: hash.sha256(file)?.hex()} for file in files]
  let file_members = [
    ordered_json.pretty_object(
      2,
      [
        ordered_json.Member(key: "path", value: ordered_json.string(row.path)),
        ordered_json.Member(key: "sha256", value: ordered_json.string(row.sha256)),
      ],
    )
    for row in rows
  ]
  let manifest = ordered_json.pretty_object(
    0,
    [
      ordered_json.Member(key: "schemaVersion", value: ordered_json.integer(1)),
      ordered_json.Member(key: "sourceCommit", value: ordered_json.string(commit)),
      ordered_json.Member(key: "sourceDirty", value: ordered_json.boolean(dirty)),
      ordered_json.Member(key: "node", value: ordered_json.string(">=26.13.1")),
      ordered_json.Member(key: "files", value: ordered_json.pretty_array(1, file_members)),
    ],
  ) + "\n"
  let artifact = fp"{output}/native/artifact.json"
  artifact.write(manifest)
  Ok({commit: commit, dirty: dirty, digest: hash.sha256(artifact)?.hex(), files: rows.len()})
}
