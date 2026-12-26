##! Measure offline fleet and repomod commands with the pinned XSH runtime cached, alone or against
##! another source tree.
##!
##!   sh fleet/xsh xsh/bench/engines.xsh --runs=5
##!   sh fleet/xsh xsh/bench/engines.xsh --runs=5 --base=DIR --limit=10
##!
##! Each command uses the checked-in launcher. HOME, the XDG cache and state directories point at
##! one temporary directory, so no command sees canonical checkouts, observation caches or a GitHub
##! login. That home holds one checkout, a clone of this repository's HEAD, for the command that
##! lints and inventories it. Snapshot output gets a fresh temporary root for every sample, and
##! includes both generated file digests. Repeated snapshot samples must agree within each tree.
##! Every command runs once to warm up, then repeats for the requested rounds. The table gives the
##! median, fastest and slowest wall time, the CPU time of the process tree and the peak memory of
##! its largest process, which on Linux is never below the benchmark's own. Any unexpected exit
##! status fails the run.
##!
##! With --base, each round runs every command in both trees, in alternating order and with the same
##! home and checkout. The run fails when the fastest CPU time of a command grew by more than
##! --limit percent. With two or more rounds it also names each command whose output is the
##! same in every round of a tree and differs between the trees.

use compare

type Workload = {name: Str, command: List[Str], accept: List[Int] = [0], snapshot: Bool = false}

type Sample = {run: compare.Run, output: Str}

const repomod = ["sh", "fleet/repomod"]
const fleet = ["sh", "fleet/fleet"]
const offline = ["--freshness", "offline"]
const checkout = "laputa-systems/stuff"
const workloads: List[Workload] = [
  Workload(
    name: "fleet validate --json",
    command: [
      @fleet,
      "validate",
      "--json",
    ],
  ),
  Workload(
    name: "fleet brief",
    command: [
      @fleet,
      "brief",
      @offline,
    ],
  ),
  Workload(
    name: "fleet ready --json",
    command: [
      @fleet,
      "ready",
      @offline,
      "--json",
    ],
  ),
  Workload(
    name: "fleet show --limit 10 --json",
    command: [
      @fleet,
      "show",
      @offline,
      "--limit",
      "10",
      "--json",
    ],
  ),
  Workload(
    name: "repomod upgrades validate",
    command: [
      @repomod,
      "upgrades",
      "validate",
    ],
  ),
  Workload(
    name: "repomod upgrades graph",
    command: [
      @repomod,
      "upgrades",
      "graph",
    ],
  ),
  Workload(
    name: "repomod upgrades plan",
    command: [
      @repomod,
      "upgrades",
      "plan",
    ],
  ),
  Workload(
    name: "repomod deps snapshot (one repository)",
    command: [@repomod, "deps", "snapshot", "--repo", checkout, "--strict"],
    snapshot: true,
  ),
  Workload(
    name: "repomod lint (six rules)",
    command: [
      @repomod,
      "lint",
      "--json",
      "--repo",
      checkout,
      @[
        "--rule=gha-syntax",
        "--rule=licensing",
        "--rule=python-standard",
        "--rule=registry-sources",
        "--rule=rust-project",
        "--rule=shell-portability",
      ],
    ],
    accept: [0, 1],
  ),
]

proc milliseconds(values: List[Int]) -> Result[Str] {
  let found = compare.spread([value / 1000 for value in values])?
  Ok(f"{found.median} ({found.low}–{found.high})")
}

pure steady(samples: List[Sample]) -> Bool {
  samples.len() > 1 and [sample for sample in samples if sample.output != samples[0].output].is_empty()
}

proc cells(samples: List[Sample]) -> Result[Str] {
  let peaks = compare.spread([sample.run.peak_bytes / 1048576 for sample in samples])?
  Ok(
    [
      milliseconds([sample.run.wall_us for sample in samples])?,
      milliseconds([sample.run.cpu_us for sample in samples])?,
      f"{peaks.median}",
    ].join(" | "),
  )
}

proc prepare(root: Path, source: Path) {
  let target = root / "repos" / checkout
  target.parent().mkdir()
  let url = f"https://github.com/{checkout}"
  let _ = run.text git clone --quiet --shared --no-checkout $source $target
  let _ = run.text git -C $target remote set-url origin $url
  let _ = run.text git -C $target checkout --quiet -B main HEAD
  # The fixture represents this exact source revision, even from a detached source.
  let _ = run.text git -C $target update-ref refs/remotes/origin/main HEAD
  let _ = run.text git -C $target symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  Ok()
}

proc measured_command(
  tree: Path,
  scratch: Path,
  environment: List[Str],
  workload: Workload,
  inventory: Path?,
) -> Result[Sample] {
  let stdout = scratch / "stdout"
  let stderr = scratch / "stderr"
  let arguments = if inventory == null { workload.command } else { [@workload.command, "--root", f"{inventory}"] }
  let command = process.command_argv(
    "/usr/bin/env",
    ["/usr/bin/env", @environment, @arguments],
    cwd: tree,
    stdout:,
    stderr:,
    timeout: 600s,
  )
  let result = time.measure(command, quiet: true)?
  let code = result.status.shell_code()?
  fail f"{workload.name} exited {code} in {tree}: {stderr.read_text()?}" unless code in workload.accept
  let usage = result.status.usage()?
  var output = stdout.read_text()?
  if inventory != null {
    let directory = inventory / "fleet/dependencies/v1"
    let index = hash.sha256(directory / "index.json")?.hex()
    let repository = hash.sha256(directory / "repos" / (checkout + ".json"))?.hex()
    output += f"\n{index}\n{repository}\n"
  }
  Ok(
    Sample(
      compare.Run(
        wall_us: result.wall_ns / 1000,
        cpu_us: (result.user_ns + result.system_ns) / 1000,
        peak_bytes: usage.max_rss_bytes,
      ),
      output,
    ),
  )
}

proc measured(tree: Path, scratch: Path, environment: List[Str], workload: Workload) -> Result[Sample] {
  if workload.snapshot {
    let output = fs.tempdir()?
    defer { output.close() }
    return measured_command(tree, scratch, environment, workload, output.host_path()?)
  }
  measured_command(tree, scratch, environment, workload, null)
}

cli main(runs = 5, base = "", limit = 10) [fs, process, env, time, error, io] with {
  name: "bench-engines",
  help: "Measure fleet and repomod commands on pinned XSH, alone or against another source tree.",
} {
  fail "--runs must be at least 1" when runs < 1
  fail "--limit must be at least 0" when limit < 0
  let home = e"HOME" ?? ""
  let cache = e"XDG_CACHE_HOME" ?? f"{home}/.cache"
  let runtime = e"REPOMOD_XSH_CACHE" ?? f"{cache}/repomod/xsh"
  let here = fs.cwd()?
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "cache").mkdir()
  (root / "state").mkdir()
  prepare(root, here)
  let environment = [
    f"HOME={root}",
    f"REPOMOD_ROOT={root}/repos",
    f"XDG_CACHE_HOME={root}/cache",
    f"XDG_STATE_HOME={root}/state",
    f"REPOMOD_XSH_CACHE={runtime}",
    "GH_TOKEN=",
    "GITHUB_TOKEN=",
  ]
  let columns = "wall ms | CPU ms | peak MiB"
  print f"rounds: {runs}, after one warm-up; median (fastest–slowest)"
  print ""
  if base == "" {
    print f"| Command | {columns} |"
    print "| --- | ---: | ---: | ---: |"
    for workload in workloads {
      let _ = measured(here, root, environment, workload)?
      let samples = [measured(here, root, environment, workload)? for _ in range(runs)]
      fail f"{workload.name} generated inconsistent inventory" when workload.snapshot and runs > 1 and !steady(samples)
      print f"| `{workload.name}` | {cells(samples)?} |"
    }

    return
  }

  let other = path.absolute(fp"{base}")?
  print f"| Command | base {columns} | new {columns} | CPU |"
  print "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
  var slower = []
  var different = []
  for workload in workloads {
    for tree in [other, here] { let _ = measured(tree, root, environment, workload)? }
    var before: List[Sample] = []
    var after: List[Sample] = []
    for round in range(runs) {
      for tree in compare.order(round) {
        match tree {
          compare.Base => { before += [measured(other, root, environment, workload)?] }
          compare.New => { after += [measured(here, root, environment, workload)?] }
        }
      }
    }

    let change = compare.growth([sample.run for sample in before], [sample.run for sample in after])?
    print f"| `{workload.name}` | {cells(before)?} | {cells(after)?} | {compare.percent(change)} |"
    if compare.regressed(change, limit) { slower += [f"{workload.name} {compare.percent(change)}"] }
    fail f"{workload.name} generated inconsistent inventory" when workload.snapshot and runs > 1 and !(steady(before) and steady(after))
    if steady(before) and steady(after) and before[0].output != after[0].output { different += [workload.name] }
  }

  print ""
  print f"different output: {if different.is_empty() { "none" } else { different.join(", ") }}"
  fail f"CPU time grew by more than {limit}%: {slower.join(", ")}" unless slower.is_empty()
}
