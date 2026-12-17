##! Time offline fleet reads and upgrade planning with the pinned XSH runtime cached.
##!
##!   xsh xsh/bench/engines.xsh --runs=5
##!
##! Each command uses the checked-in launcher. Fleet reads also run on Python. HOME, the XDG cache
##! and state directories point at one empty temporary directory, so no command sees
##! canonical checkouts, observation caches or a GitHub login. Every command runs once per engine
##! to warm up, then the engines alternate for the requested rounds. The table gives the median and
##! the fastest and slowest wall time in milliseconds per command and engine, and fails when any
##! run exits nonzero.

type Workload = {name: Str, command: List[Str], compare: Bool}

type Sample = {median: Int, low: Int, high: Int}

const repomod = ["sh", "fleet/repomod"]
const fleet = ["sh", "fleet/fleet"]
const offline = ["--freshness", "offline"]
const workloads: List[Workload] = [
  {
    name: "fleet validate --json",
    command: [
      @fleet,
      "validate",
      "--json",
    ],
    compare: true,
  },
  {
    name: "fleet brief",
    command: [
      @fleet,
      "brief",
      @offline,
    ],
    compare: true,
  },
  {
    name: "fleet ready --json",
    command: [
      @fleet,
      "ready",
      @offline,
      "--json",
    ],
    compare: true,
  },
  {
    name: "fleet show --limit 10 --json",
    command: [
      @fleet,
      "show",
      @offline,
      "--limit",
      "10",
      "--json",
    ],
    compare: true,
  },
  {
    name: "repomod upgrades validate",
    command: [
      @repomod,
      "upgrades",
      "validate",
    ],
    compare: false,
  },
  {
    name: "repomod upgrades graph",
    command: [
      @repomod,
      "upgrades",
      "graph",
    ],
    compare: false,
  },
  {
    name: "repomod upgrades plan",
    command: [
      @repomod,
      "upgrades",
      "plan",
    ],
    compare: false,
  },
]

pure summary(times: List[Int]) -> Sample {
  let sorted = times |> sort |> collect()
  let middle = sorted.len() / 2
  let median = if sorted.len() % 2 == 1 { sorted[middle] } else { (sorted[middle - 1] + sorted[middle]) / 2 }
  {median, low: sorted[0], high: sorted[-1]}
}

pure cell(sample: Sample) -> Str {
  f"{sample.median} ({sample.low}–{sample.high})"
}

## Run one command with the given environment and return its wall time in milliseconds.
proc timed(environment: List[Str], command: List[Str]) -> Result[Int] {
  let start = time.monotonic()?
  let result = run.capture --text --timeout=600s /usr/bin/env @environment @command
  let elapsed = (time.monotonic()? - start) / 1000000
  fail f"{command.join(" ")} failed: {result.stderr}" unless result.status.exited_with(0)
  Ok(elapsed)
}

cli main(runs = 5) [fs, process, env, time, error, io] with {
  name: "bench-engines",
  help: "Time fleet and repomod commands on the XSH and Python engines.",
} {
  fail "--runs must be at least 1" when runs < 1
  let home = e"HOME" ?? ""
  let cache = e"XDG_CACHE_HOME" ?? f"{home}/.cache"
  let runtime = e"REPOMOD_XSH_CACHE" ?? f"{cache}/repomod/xsh"
  let scratch = fs.tempdir()?
  let root = scratch.host_path()?
  fp"{root}/cache".mkdir()
  fp"{root}/state".mkdir()
  let base = [
    f"HOME={root}",
    f"XDG_CACHE_HOME={root}/cache",
    f"XDG_STATE_HOME={root}/state",
    f"REPOMOD_XSH_CACHE={runtime}",
    "GH_TOKEN=",
    "GITHUB_TOKEN=",
  ]

  print f"rounds: {runs}, after one warm-up per engine; wall milliseconds, median (fastest–slowest)"
  print ""
  print "| Command | XSH | Python |"
  print "| --- | ---: | ---: |"
  let native = [@base, "REPOMOD_FLEET_ENGINE=xsh", "REPOMOD_ENGINE=xsh"]
  let python = [@base, "REPOMOD_FLEET_ENGINE=python"]
  for workload in workloads {
    let _ = timed(native, workload.command)?
    if workload.compare { let _ = timed(python, workload.command)? }
    var native_times = []
    var python_times = []
    for _ in range(runs) {
      native_times += [timed(native, workload.command)?]
      if workload.compare { python_times += [timed(python, workload.command)?] }
    }

    let comparison = if workload.compare { cell(summary(python_times)) } else { "retired" }
    print f"| `{workload.name}` | {cell(summary(native_times))} | {comparison} |"
  }
}
