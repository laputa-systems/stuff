##! Benchmark the native dependency dashboard workflow and its aggregate phases.
use deps_perf as perf

cli main(...arguments: List[Str]) [error, io] with {name: "deps-perf"} {
  if ! arguments.is_empty() { eprint f"deps-perf: unknown command {arguments[0]}" }
  exit 2
}

cli main workflow(mode = "both", runs = 3, machine = false) [fs, net, process, env, time, error, io] with {
  name: "deps-perf workflow",
  help: "Time the native status-enabled dashboard end to end.",
  parameters: {machine: {form: "--json"}},
} {
  let root = p".".resolve()?
  let attempted = perf.execute(root, "workflow", mode, runs)
  if let Err(problem) = attempted {
    eprint f"deps-perf: {problem.message}"
    exit 1
  }

  let outcome = attempted?
  if outcome.exit_code != 0 {
    io.write_stderr(outcome.stderr)
    exit outcome.exit_code
  }

  io.write_stdout(perf.format_records(outcome.records, ["mode", "run", "total"], machine)?)
}

cli main phases(mode = "both", runs = 3, machine = false) [fs, net, process, env, time, error, io] with {
  name: "deps-perf phases",
  help: "Time aggregate load, visibility, status, and render phases.",
  parameters: {machine: {form: "--json"}},
} {
  let root = p".".resolve()?
  let attempted = perf.execute(root, "phases", mode, runs)
  if let Err(problem) = attempted {
    eprint f"deps-perf: {problem.message}"
    exit 1
  }

  let outcome = attempted?
  if outcome.exit_code != 0 {
    io.write_stderr(outcome.stderr)
    exit outcome.exit_code
  }

  io.write_stdout(
    perf.format_records(outcome.records, ["mode", "run", "total", "load", "visibility", "status", "render"], machine)?,
  )
}

cli main measure(mode = "", number = 1) [fs, net, process, env, time, error, io] with {
  name: "deps-perf measure",
  help: "Internal: measure one native dashboard run as JSON.",
  parameters: {number: {form: "--run RUN"}},
} {
  let root = p".".resolve()?
  let attempted = perf.measure(root, mode, number)
  if let Err(problem) = attempted {
    eprint f"deps-perf: {problem.message}"
    exit 1
  }

  let result = attempted?
  print (codec.encode("json", result)?)
}
