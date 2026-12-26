##! Measure offline fleet and repomod commands with the pinned XSH runtime cached, alone or against
##! another source tree.
##!
##!   sh fleet/xsh xsh/bench/engines.xsh --runs=5
##!   sh fleet/xsh xsh/bench/engines.xsh --runs=5 --base=DIR --limit=10
##!
##! Each command uses the checked-in launcher. HOME, the XDG cache and state directories point at
##! one temporary directory, so no command sees canonical checkouts, observation caches or a GitHub
##! login. That home holds one checkout, a clone of this repository's HEAD, for the command that
##! lints, inventories and observes it. Status and lint use a loopback GitHub fixture with fresh observations
##! on every sample. Sync uses a second loopback fixture and a fresh, behind checkout of a tiny
##! local-only Git remote for every sample; seed and checkout preparation are outside the timer.
##! Fix preparation measures the production repository-fixer through its disposable test driver,
##! not the complete `repomod fix` command or publication. A fresh checkout yields one local fix
##! commit and no remote changes; the random branch name is checked but not compared.
##! Snapshot output gets a fresh temporary root for every sample, and includes both generated file
##! digests. Repeated snapshot, status, sync, fix-preparation and lint samples must agree within each tree.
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
use fleet.intent
use repomod.finding

type Workload = {name: Str, command: List[Str], accept: List[Int] = [0], snapshot: Bool = false, status: Bool = false, sync: Bool = false, fix_prepare: Bool = false, lint: Bool = false}

type Sample = {run: compare.Run, output: Str}

type SyncSeed = {base: Path, remote: Path, old: Str, tip: Str, base_refs: Str, remote_refs: Str}
type FixSeed = {remote: Path, base: Str, refs: Str}
type Fixtures = {status_origin: Str, sync_origin: Str, sync: SyncSeed, fix: FixSeed}
type GitRun = {ok: Bool, stdout: Str, stderr: Str}

const repomod = ["sh", "fleet/repomod"]
const fleet = ["sh", "fleet/fleet"]
const offline = ["--freshness", "offline"]
const checkout = "laputa-systems/stuff"
const lint_options = [
  "--rule=gha-syntax",
  "--rule=licensing",
  "--rule=python-standard",
  "--rule=registry-sources",
  "--rule=rust-project",
  "--rule=shell-portability",
]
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
    name: "repomod status (local GitHub, one repository)",
    command: [@repomod, "status", "--repo", checkout, "--refresh", "--json"],
    status: true,
  ),
  Workload(
    name: "repomod sync (local Git, one fast-forward)",
    command: [@repomod, "sync", "--json", "--keep-archived", "--workers", "1"],
    sync: true,
  ),
  Workload(
    name: "repomod fix preparation (local worktree, one rule)",
    command: ["sh", "fleet/xsh", "xsh/repomod/fix_repository_fixture.xsh"],
    fix_prepare: true,
  ),
  Workload(
    name: "repomod lint (six rules)",
    command: [
      @repomod,
      "lint",
      "--json",
      "--repo",
      checkout,
      @lint_options,
    ],
    accept: [0, 1],
    lint: true,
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

proc await_port(file: Path, log: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }
  fail f"benchmark GitHub fixture did not start: {log.read_text() ?? ""}"
}

# Exit zero alone does not prove that status obtained complete observations.
proc validate_status(output: Str) {
  let rows = json.decode(output)?.require(List[intent.Object])?
  fail "status benchmark did not observe exactly one repository" unless rows.len() == 1
  let row = rows[0]
  let pulls = intent.field(row, "open_prs").require(List[intent.Object])?
  let workflows = intent.field(row, "workflows").require(List[intent.Object])?
  let release = intent.object_at(row, "release")?
  fail "status benchmark returned incomplete or unexpected observations" unless intent.field(row, "repository") == checkout
    and intent.field(row, "local") is "clean" and intent.field(row, "origin_valid") is true
    and intent.field(row, "ci_state") is "failed" and intent.field(row, "ci_cached") is false
    and intent.field(row, "ci_error") == null and intent.field(row, "prs_error") == null
    and pulls.len() == 1 and intent.field(pulls[0], "mergeable") is "CONFLICTING"
    and workflows.len() == 1 and intent.field(workflows[0], "state") is "failed"
    and intent.field(release, "state") is "behind" and intent.field(release, "commits_since") == 12
    and intent.field(release, "error") == null and intent.field(release, "cached") is false
  Ok()
}

# Every Git command for the synthetic fixture has a fresh environment, file transport only,
# and no ambient Git configuration, hooks, credentials or repository selection.
proc fixture_git(root: Path, directory: Path, arguments: List[Str]) -> Result[GitRun] {
  let path = e"PATH" ?? "/usr/bin:/bin"
  let variables = [
    f"PATH={path}", f"HOME={root}", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
    "GIT_ALLOW_PROTOCOL=file", "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1",
    "GIT_AUTHOR_DATE=2026-01-01T00:00:00Z", "GIT_COMMITTER_DATE=2026-01-01T00:00:00Z",
  ]
  let result = run.capture --text --timeout=30s /usr/bin/env -i @variables git -c core.hooksPath=/dev/null \
    -c user.name=Benchmark -c "user.email=benchmark@example.invalid" -C $directory @arguments
  Ok({ok: result.status.ok, stdout: result.stdout.trim(), stderr: result.stderr})
}

proc local_git(root: Path, directory: Path, arguments: List[Str]) -> Result[Str] {
  let result = fixture_git(root, directory, arguments)?
  fail f"fixture git {arguments.join(" ")}: {result.stderr}" unless result.ok
  Ok(result.stdout)
}

proc seed_sync(root: Path) -> Result[SyncSeed] {
  let source = root / "sync-source"
  let base = root / "sync-base.git"
  let remote = root / "sync-remote.git"
  source.mkdir()
  let _ = local_git(root, source, ["init", "--initial-branch=main"])?
  (source / "README").write("before\n")
  let _ = local_git(root, source, ["add", "README"])?
  let _ = local_git(root, source, ["commit", "--no-gpg-sign", "-m", "base"])?
  let old = local_git(root, source, ["rev-parse", "HEAD"])?
  let _ = local_git(root, root, ["clone", "--bare", "--quiet", f"file://{source}", f"{base}"])?
  (source / "README").write("after\n")
  let _ = local_git(root, source, ["commit", "--no-gpg-sign", "-am", "advance"])?
  let tip = local_git(root, source, ["rev-parse", "HEAD"])?
  let _ = local_git(root, root, ["clone", "--bare", "--quiet", f"file://{source}", f"{remote}"])?
  let base_refs = local_git(root, base, ["show-ref"])?
  let remote_refs = local_git(root, remote, ["show-ref"])?
  Ok({base, remote, old, tip, base_refs, remote_refs})
}

# Match the existing generated-artifacts repository-fixer test fixture.
proc seed_fix(root: Path) -> Result[FixSeed] {
  let source = root / "fix-source"
  let remote = root / "fix-remote.git"
  source.mkdir()
  let _ = local_git(root, source, ["init", "--initial-branch=main"])?
  (source / "README.md").write("# Tool\n")
  (source / "pyproject.toml").write("[project]\nname = 'demo'\nversion = '1'\n")
  (source / "demo.py").write("value = 1\n")
  let _ = local_git(root, source, ["add", "."])?
  let _ = local_git(root, source, ["commit", "--no-gpg-sign", "-m", "fixture base"])?
  let base = local_git(root, source, ["rev-parse", "HEAD"])?
  let _ = local_git(root, root, ["clone", "--bare", "--quiet", f"file://{source}", f"{remote}"])?
  let refs = local_git(root, remote, ["show-ref"])?
  Ok({remote, base, refs})
}

proc validate_sync(output: Str) {
  let report = json.decode(output)?.require(intent.Object)?
  let rows = intent.field(report, "repositories").require(List[intent.Object])?
  fail "sync benchmark did not update exactly one repository" unless intent.field(report, "schema") == 1
    and intent.field(report, "dry_run") is false and intent.field(report, "failed") is false
    and rows.len() == 1 and intent.field(rows[0], "repository") == checkout
    and intent.field(rows[0], "action") is "updated" and intent.field(rows[0], "message") is "fast-forwarded"
    and intent.field(rows[0], "failed") is false
  Ok()
}

proc measured_sync(
  tree: Path, scratch: Path, environment: List[Str], workload: Workload, fixtures: Fixtures,
) -> Result[Sample] {
  let temp = fs.tempdir_in(scratch)?
  defer { temp.close() }
  let root = temp.host_path()?
  let repos = root / "repos"
  repos.mkdir()
  let directory = repos / "stuff"
  let seed = fixtures.sync
  let _ = local_git(root, root, ["clone", "--quiet", f"file://{seed.base}", f"{directory}"])?
  let canonical = f"https://github.com/{checkout}.git"
  let _ = local_git(root, directory, ["remote", "set-url", "origin", canonical])?
  fail "sync benchmark fixture already has the new commit" when (fixture_git(root, directory, ["cat-file", "-e", seed.tip])?).ok
  for name in ["HEAD", "refs/remotes/origin/main"] {
    fail "sync benchmark fixture starts at the wrong commit" unless local_git(root, directory, ["rev-parse", name])? == seed.old
  }
  let catalog = root / "catalog.toml"
  let contents = f"version = 4\n[workspace]\nroot = '{repos}'\npersonal_owner = 'laputa-systems'\n[repos.laputa-systems]\nstuff = ['tool']\n"
  catalog.write(contents)
  let local = [
    @environment,
    f"REPOMOD_ROOT={repos}", f"GITHUB_API_URL={fixtures.sync_origin}",
    "GH_ENTERPRISE_TOKEN=", "GITHUB_ENTERPRISE_TOKEN=", "NO_PROXY=127.0.0.1", "no_proxy=127.0.0.1",
    "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_ALLOW_PROTOCOL=file", "GIT_TERMINAL_PROMPT=0",
    "GIT_NO_LAZY_FETCH=1", "GIT_CONFIG_COUNT=2",
    f"GIT_CONFIG_KEY_0=url.file://{seed.remote}.insteadOf", f"GIT_CONFIG_VALUE_0={canonical}",
    "GIT_CONFIG_KEY_1=core.hooksPath", "GIT_CONFIG_VALUE_1=/dev/null",
  ]
  let sample = measured_command(tree, scratch, local, workload, null, ["--catalog", f"{catalog}"])?
  validate_sync(sample.output)
  for name in ["HEAD", "refs/remotes/origin/main"] {
    fail "sync benchmark did not reach the remote tip" unless local_git(root, directory, ["rev-parse", name])? == seed.tip
  }
  fail "sync benchmark changed the wrong local file or left uncommitted work" unless (directory / "README").read_text()? == "after\n"
    and local_git(root, directory, ["status", "--porcelain"])? == ""
  fail "sync benchmark changed its catalog or a fixture remote" unless catalog.read_text()? == contents
    and local_git(root, seed.base, ["show-ref"])? == seed.base_refs
    and local_git(root, seed.remote, ["show-ref"])? == seed.remote_refs
  Ok(sample)
}

# Exercise the same repository-fixer preparation as fix_repository_test, without invoking
# repomod fix's publication, policy guard, mirror, or remote branch paths.
proc measured_fix(
  tree: Path, scratch: Path, environment: List[Str], workload: Workload, fixtures: Fixtures,
) -> Result[Sample] {
  let temp = fs.tempdir_in(scratch)?
  defer { temp.close() }
  let root = temp.host_path()?
  let directory = root / "tool"
  let seed = fixtures.fix
  let canonical = "https://github.com/acme/tool.git"
  let _ = local_git(root, root, ["clone", "--quiet", f"file://{seed.remote}", f"{directory}"])?
  let _ = local_git(root, directory, ["remote", "set-url", "origin", canonical])?
  let before = local_git(root, directory, ["show-ref"])?
  fail "fix preparation fixture did not start clean at its base" unless local_git(root, directory, ["rev-parse", "HEAD"])? == seed.base
    and local_git(root, directory, ["status", "--porcelain"])? == ""
    and ! ((directory / ".gitignore").exists() ?? false)
  let output = root / "fix.json"
  let local = [
    @environment,
    f"REPOMOD_ROOT={root}", "GITHUB_API_URL=http://127.0.0.1:1",
    "GH_ENTERPRISE_TOKEN=", "GITHUB_ENTERPRISE_TOKEN=", "NO_PROXY=127.0.0.1", "no_proxy=127.0.0.1",
    "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_ALLOW_PROTOCOL=file", "GIT_TERMINAL_PROMPT=0",
    "GIT_NO_LAZY_FETCH=1", "GIT_CONFIG_COUNT=2",
    f"GIT_CONFIG_KEY_0=url.file://{seed.remote}.insteadOf", f"GIT_CONFIG_VALUE_0={canonical}",
    "GIT_CONFIG_KEY_1=core.hooksPath", "GIT_CONFIG_VALUE_1=/dev/null",
    "GIT_AUTHOR_NAME=Benchmark", "GIT_COMMITTER_NAME=Benchmark",
    "GIT_AUTHOR_EMAIL=benchmark@example.invalid", "GIT_COMMITTER_EMAIL=benchmark@example.invalid",
    "GIT_AUTHOR_DATE=2026-01-01T00:00:00Z", "GIT_COMMITTER_DATE=2026-01-01T00:00:00Z",
  ]
  let sample = measured_command(tree, scratch, local, workload, null, [f"{root}", seed.base, f"{output}"])?
  let report = json.decode(output.read_text()?)?.require(intent.Object)?
  fail "fix preparation did not produce one clean local commit" unless sample.output == ""
    and intent.field(report, "commits") == 1 and intent.field(report, "failures") == 0
  let branch = intent.field(report, "branch").require(Str)?
  fail "fix preparation returned an invalid branch" unless rx"^repomod/fix/[0-9a-f]{32}$".matches(branch)
  let ref = f"refs/heads/{branch}"
  let head = local_git(root, directory, ["rev-parse", ref])?
  let commit_tree = local_git(root, directory, ["rev-parse", f"{head}^{{tree}}"])?
  let expected = root / "expected.ignore"
  expected.write(".mypy_cache/\n.pytest_cache/\n.ruff_cache/\n.tox/\n.venv/\n__pycache__/\n")
  let ignore_blob = local_git(root, root, ["hash-object", f"{expected}"])?
  fail "fix preparation changed more than the expected ignored artifacts" unless local_git(root, directory, ["rev-parse", f"{head}^"])? == seed.base
    and local_git(root, directory, ["diff", "--name-only", seed.base, head])? == ".gitignore"
    and local_git(root, directory, ["rev-parse", f"{head}:.gitignore"])? == ignore_blob
    and local_git(root, directory, ["log", "-1", "--format=%s", head])? == "chore(repomod): ignore generated artifact directories"
  let refs = local_git(root, directory, ["show-ref"])?.split("\n")
  let proposed = f"{head} {ref}"
  let worktrees = local_git(root, directory, ["worktree", "list", "--porcelain"])?.split("\n")
  fail "fix preparation changed its canonical checkout, left a worktree or changed its remote" unless proposed in refs
    and [line for line in refs if line != proposed].join("\n") == before
    and [line for line in worktrees if line.starts_with("worktree ")].len() == 1
    and local_git(root, directory, ["rev-parse", "HEAD"])? == seed.base
    and local_git(root, directory, ["status", "--porcelain"])? == ""
    and ! ((directory / ".gitignore").exists() ?? false)
    and local_git(root, seed.remote, ["show-ref"])? == seed.refs
  # Keep the entire fixture-specific commit identity and tree, not the random branch label.
  let steady_output = json.encode({base: seed.base, head, tree: commit_tree, ignore_blob, commits: 1, failures: 0})?
  Ok({run: sample.run, output: steady_output})
}

# Policy violations are valid measurement output; missing or operational observations are not.
proc validate_lint(output: Str, code: Int) {
  let rows = json.decode(output)?.require(List[finding.Finding])?
  let invalid = [row for row in rows if row.repository != checkout or f"--rule={row.rule}" not in lint_options
    or row.kind != "violation" or row.severity not in ["error", "warning", "info"]]
  fail "lint benchmark returned an unexpected or incomplete finding" unless invalid.is_empty()
  let errors = [row for row in rows if row.severity == "error"]
  fail "lint benchmark exit status does not agree with its findings" unless code == (if errors.is_empty() { 0 } else { 1 })
  Ok()
}

proc measured_command(
  tree: Path,
  scratch: Path,
  environment: List[Str],
  workload: Workload,
  inventory: Path?,
  extra: List[Str] = [],
) -> Result[Sample] {
  let stdout = scratch / "stdout"
  let stderr = scratch / "stderr"
  let arguments = if inventory == null { workload.command } else { [@workload.command, "--root", f"{inventory}"] }
  let variables = if workload.sync or workload.fix_prepare { ["-i", f"PATH={e"PATH" ?? "/usr/bin:/bin"}", @environment] } else { environment }
  let command = process.command_argv(
    "/usr/bin/env",
    ["/usr/bin/env", @variables, @arguments, @extra],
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
  if workload.status { validate_status(output) }
  if workload.lint { validate_lint(output, code) }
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

proc measured(tree: Path, scratch: Path, environment: List[Str], workload: Workload, fixtures: Fixtures) -> Result[Sample] {
  if workload.snapshot {
    let output = fs.tempdir()?
    defer { output.close() }
    return measured_command(tree, scratch, environment, workload, output.host_path()?)
  }
  if workload.status or workload.lint {
    let local = [
      @environment,
      f"GITHUB_API_URL={fixtures.status_origin}",
      "GH_ENTERPRISE_TOKEN=",
      "GITHUB_ENTERPRISE_TOKEN=",
      "NO_PROXY=127.0.0.1",
      "no_proxy=127.0.0.1",
      "GIT_ALLOW_PROTOCOL=file",
    ]
    return measured_command(tree, scratch, local, workload, null)
  }
  return measured_sync(tree, scratch, environment, workload, fixtures) when workload.sync
  return measured_fix(tree, scratch, environment, workload, fixtures) when workload.fix_prepare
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
  let port_file = root / "status-port"
  let sha = (run.text git -C $here rev-parse HEAD).trim()
  let fixture = here / "xsh/repomod/lint_fake.xsh"
  let fixture_log = root / "status-fixture.log"
  let server = spawn run sh fleet/xsh $fixture $port_file --status-sha=$sha 2> $fixture_log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let status_origin = f"http://127.0.0.1:{await_port(port_file, fixture_log)?}"
  let sync = seed_sync(root)?
  let sync_port = root / "sync-port"
  let sync_log = root / "sync-fixture.log"
  let sync_server = spawn run sh fleet/xsh $fixture $sync_port --status-sha=${sync.tip} 2> $sync_log ?
  defer { sync_server.cancel(signal: "KILL", kill_after: 0ms) }
  let sync_origin = f"http://127.0.0.1:{await_port(sync_port, sync_log)?}"
  let fix = seed_fix(root)?
  let fixtures = Fixtures(status_origin:, sync_origin:, sync:, fix:)
  let columns = "wall ms | CPU ms | peak MiB"
  print f"rounds: {runs}, after one warm-up; median (fastest–slowest)"
  print ""
  if base == "" {
    print f"| Command | {columns} |"
    print "| --- | ---: | ---: | ---: |"
    for workload in workloads {
      let _ = measured(here, root, environment, workload, fixtures)?
      let samples = [measured(here, root, environment, workload, fixtures)? for _ in range(runs)]
      fail f"{workload.name} generated inconsistent output" when (workload.snapshot or workload.status or workload.sync or workload.fix_prepare or workload.lint) and runs > 1 and !steady(samples)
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
    for tree in [other, here] { let _ = measured(tree, root, environment, workload, fixtures)? }
    var before: List[Sample] = []
    var after: List[Sample] = []
    for round in range(runs) {
      for tree in compare.order(round) {
        match tree {
          compare.Base => { before += [measured(other, root, environment, workload, fixtures)?] }
          compare.New => { after += [measured(here, root, environment, workload, fixtures)?] }
        }
      }
    }

    let change = compare.growth([sample.run for sample in before], [sample.run for sample in after])?
    print f"| `{workload.name}` | {cells(before)?} | {cells(after)?} | {compare.percent(change)} |"
    if compare.regressed(change, limit) { slower += [f"{workload.name} {compare.percent(change)}"] }
    fail f"{workload.name} generated inconsistent output" when (workload.snapshot or workload.status or workload.sync or workload.fix_prepare or workload.lint) and runs > 1 and !(steady(before) and steady(after))
    if steady(before) and steady(after) and before[0].output != after[0].output { different += [workload.name] }
  }

  print ""
  print f"different output: {if different.is_empty() { "none" } else { different.join(", ") }}"
  fail f"CPU time grew by more than {limit}%: {slower.join(", ")}" unless slower.is_empty()
}
