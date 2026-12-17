##! Measure native dependency dashboard workflow and aggregate phases.
use fleet.api
use fleet.cache
use fleet.intent
use fleet.views
use repomod.dependency_enrichment as enrichment
use repomod.dependency_graph as graph
use repomod.dependency_load as load
use repomod.dependency_loc_view as loc
use repomod.dependency_render as dashboard
use repomod.deps
use repomod.jsonout
use repomod.registry_policy
use repomod.selection

## Locations for an isolated cold or ordinary warm run.
export type RunPaths = {output: Path, cache: Path?}
## Aggregate wall times in monotonic nanoseconds.
export type Phases = {load: Int, visibility: Int, status: Int, render: Int}

## Expand a benchmark mode in the established cold-then-warm order.
export pure modes(mode: Str) -> Result[List[Str], Error] {
  fail f"invalid benchmark mode: {mode}" unless mode in ["cold", "warm", "both"]
  Ok(if mode == "both" { ["cold", "warm"] } else { [mode] })
}

## Construct fixed, bounded scratch paths for one run.
export pure run_paths(scratch: Path, mode: Str, number: Int) -> Result[RunPaths, Error] {
  fail f"invalid benchmark mode: {mode}" unless mode in ["cold", "warm"]
  let suffix = f"{mode}-{number}"
  Ok(RunPaths(output: scratch / "dashboard" / suffix, cache: if mode == "cold" { scratch / "cache" / suffix } else { null }))
}

proc ensure_real_directory(path: Path) {
  fail f"benchmark scratch path is a symlink: {path}" when path.is_symlink() ?? false
  path.mkdir()
  Ok()
}

## Clear only the selected dashboard and cold cache; warm cache is untouched.
export proc prepare(root: Path, mode: Str, number: Int) [fs, error] -> Result[RunPaths, Error] {
  let work = root / ".work"
  let tmp = work / "tmp"
  let scratch = tmp / "deps-perf"
  let selected = run_paths(scratch, mode, number)?
  for directory in [work, tmp, scratch] { ensure_real_directory(directory) }
  let outputs = scratch / "dashboard"
  ensure_real_directory(outputs)
  selected.output.remove()
  if selected.cache != null {
    ensure_real_directory(scratch / "cache")
    selected.cache.remove()
    selected.cache.mkdir()
  }
  Ok(selected)
}

## Native repomod command argv for the actual status-enabled dashboard workflow.
export pure workflow_argv(runtime: Path, root: Path, output: Path) -> List[Str] {
  let script = root / "xsh/repomod/cli.xsh"
  [f"{runtime}", f"{script}", "deps", "render", "--status", "--output", f"{output}"]
}

## Native child command argv for one aggregate-phase run.
export pure measure_argv(runtime: Path, root: Path, mode: Str, number: Int) -> List[Str] {
  let script = root / "xsh/ci/deps_perf_cli.xsh"
  [f"{runtime}", f"{script}", "measure", "--mode", mode, "--run", f"{number}"]
}

## Round monotonic nanoseconds to the nearest millisecond, using ties to even.
export pure seconds(ns: Int) -> Float {
  let whole = ns / 1000000
  let remainder = ns % 1000000
  let rounded = whole + (if remainder > 500000 or (remainder == 500000 and whole % 2 != 0) { 1 } else { 0 })
  rounded.float() / 1000.0
}

## Build an honest phase record without fabricated per-operation timings.
export pure phase_record(mode: Str, number: Int, spans: Phases, pages: Int, byte_count: Int) -> intent.Object {
  {mode, run: number, total: seconds(spans.load + spans.visibility + spans.status + spans.render), load: seconds(spans.load), visibility: seconds(spans.visibility), status: seconds(spans.status), render: seconds(spans.render), pages, bytes: byte_count}
}

pure shown(value: Any) -> Result[Str, Error] {
  if let Ok(text) = value.require(Str) { return Ok(text) }
  if let Ok(number) = value.require(Int) { return Ok(f"{number}") }
  if let Ok(number) = value.require(Float) { return Ok(codec.encode("json", number)?) }
  return Ok("") when value == null
  fail "unsupported benchmark table value"
}
pure pad(value: Str, width: Int) -> Str { value + [" " for _ in range(width - value.count_chars())].join("") }

pure json_scalar(value: Any) -> Result[Str, Error] {
  if let Ok(text) = value.require(Str) { return Ok(jsonout.string(text)) }
  codec.encode("json", value)
}
pure json_row(row: intent.Object) -> Result[Str, Error] {
  let parts = [jsonout.string(key) + ": " + json_scalar(intent.field(row, key))? for key in intent.sorted(row.keys())]
  Ok("{" + parts.join(", ") + "}")
}

## Format records as JSON lines or aligned table columns.
export pure format_records(records: List[intent.Object], columns: List[Str], machine: Bool) -> Result[Str, Error] {
  if machine { return Ok([json_row(item)? for item in records].join("\n") + (if records.is_empty() { "" } else { "\n" })) }
  var widths = [name.count_chars() for name in columns]
  var data = []
  for row in records {
    let values: List[Str] = collect { for name in columns { yield shown(intent.field(row, name))? } }
    widths = [if values[i].count_chars() > widths[i] { values[i].count_chars() } else { widths[i] } for i in range(columns.len())]
    data += [values]
  }
  let header = [pad(columns[i], widths[i]) for i in range(columns.len())].join("  ")
  let lines = [header, @[[pad(row[i], widths[i]) for i in range(columns.len())].join("  ") for row in data]]
  Ok(lines.join("\n") + "\n")
}

proc measure_inner(root: Path, mode: Str, number: Int, output: Path) -> Result[intent.Object] {
  let start = time.monotonic()?
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let data = api.load_catalog(catalog)?
  let metadata = views.inventory(data)?
  let filters = selection.Filters(repos: [], owners: [], tags: [], rules: [], include_private: false)
  let selected = selection.repositories(metadata, filters)?
  let loaded = load.load_inventory(root / "fleet/dependencies/v1")?
  let config = registry_policy.current()?
  var catalog_tags: Map[Str, List[Str]] = {}
  for {key, value} in metadata { catalog_tags = catalog_tags.set(key, intent.field(value, "tags").require()?) }
  let _ = graph.build_graph(loaded, catalog_tags, set.from([config.cargo_native]))?
  let after_load = time.monotonic()?

  let names = set.from(deps.visible(selected, filters)?)
  let hidden = set.from([name for name in selected if name not in names])
  let after_visibility = time.monotonic()?

  let visible_names = [name for name in loaded.repositories.keys() if name in names]
  let observed = deps.dashboard_status(data, visible_names)?
  let after_status = time.monotonic()?

  let excluded = set.from([name for name in loaded.repositories.keys() if name not in names])
  let allowed = load.excluding(loaded, excluded)
  var visible_tags: Map[Str, List[Str]] = {}
  for name in names { visible_tags = visible_tags.set(name, intent.field(metadata.get(name)?, "tags").require()?) }
  let visible_graph = graph.build_graph(allowed, visible_tags, set.from([config.cargo_native]))?
  let changes = deps.dashboard_diff(root, allowed, null)?
  let cache_value = enrichment.load_cache(cache.file("deps-enrichment.json"))?
  let counts = loc.load(root / "fleet/loc/v1")?
  let lines = loc.Data([row for row in counts.repositories if row.name in names or row.name in hidden], counts.version, counts.missing)
  let now = time.now().float() / 1000.0
  let result = dashboard.render(root, output, allowed, visible_graph, cache_value, lines, now, changes, observed, hidden)?
  let finish = time.monotonic()?
  Ok(phase_record(mode, number, Phases(load: after_load - start, visibility: after_visibility - after_load, status: after_status - after_visibility, render: finish - after_status), result.pages.len(), result.bytes))
}

## Run one aggregate-phase measurement; cold mode confines caches to scratch.
export proc measure(root: Path, mode: Str, number: Int) [fs, net, process, env, time, error] -> Result[intent.Object, Error] {
  let paths = run_paths(root / ".work/tmp/deps-perf", mode, number)?
  if let cache_dir = paths.cache {
    env ({XDG_CACHE_HOME: f"{cache_dir}"}) { measure_inner(root, mode, number, paths.output)? }
  } else {
    measure_inner(root, mode, number, paths.output)
  }
}

## One benchmark loop result, including an unsuccessful child's exit status.
export type Outcome = {records: List[intent.Object], exit_code: Int, stderr: Str}

## Run a benchmark using the supplied interpreter; fixtures may supply a fake worker.
export proc execute_using(root: Path, operation: Str, mode: Str, runs: Int, runtime: Path) [fs, net, process, env, time, error] -> Result[Outcome, Error] {
  fail f"invalid benchmark operation: {operation}" unless operation in ["workflow", "phases"]
  let selected = modes(mode)?
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  var records: List[intent.Object] = []
  for label in selected {
    for number in range(1, runs + 1) {
      let paths = prepare(root, label, number)?
      if operation == "workflow" {
        let stdout = base / "stdout"
        let stderr = base / "stderr"
        let command = process.command_argv(runtime, workflow_argv(runtime, root, paths.output), cwd: root, stdout:, stderr:)
        let measured = if let cache_dir = paths.cache {
          env ({XDG_CACHE_HOME: f"{cache_dir}"}) { time.measure(command, quiet: true)? }?
        } else { time.measure(command, quiet: true)? }
        let code = measured.status.shell_code()?
        let error_text = stderr.read_text() ?? ""
        return Ok(Outcome(records:, exit_code: code, stderr: error_text)) unless code == 0
        let output_text = stdout.read_text() ?? ""
        let row: intent.Object = {mode: label, run: number, total: seconds(measured.wall_ns), returncode: code, stdout: output_text.trim()}
        records += [row]
      } else {
        let command = measure_argv(runtime, root, label, number)
        let arguments = command[1..]
        let result = cd (root) {
          if let cache_dir = paths.cache {
            env ({XDG_CACHE_HOME: f"{cache_dir}"}) { run.capture --text $runtime @arguments }?
          } else { run.capture --text $runtime @arguments }
        }?
        let code = result.status.shell_code()?
        return Ok(Outcome(records:, exit_code: code, stderr: result.stderr)) unless code == 0
        records += [codec.decode("json", result.stdout)?.require(intent.Object)?]
      }
    }
  }
  Ok(Outcome(records:, exit_code: 0, stderr: ""))
}

## Run the current native CLI or phase worker, isolating each cold cache.
export proc execute(root: Path, operation: Str, mode: Str, runs: Int) [fs, net, process, env, time, error] -> Result[Outcome, Error] {
  execute_using(root, operation, mode, runs, applet.current_exe()?)
}
