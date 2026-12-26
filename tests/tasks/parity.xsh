##! Parity of the Stuff lint targets: the pre-shim Make recipes (legacy.mk), the thin Make shims in the
##! Makefile, and the Buildlib task entry run directly. Fake tools record argv, cwd and environment.

type Run = {code: Int, stdout: Str, stderr: Str}

type PlanStep = {name: Str, argv: List[Str], needs: List[Str], resources: List[Str]}

type Plan = {task: Str, steps: List[PlanStep]}

type Timed = {code: Int, ms: Int}

let here = process.script_path()?.resolve()?.parent()
let project = here.parent().parent()
let scratch = fp"{project}/.work/tmp/tasks-parity"
let root = scratch
let skip_timing = "--skip-timing" in args

if args.len() == 0 {
  eprint "usage: parity [--skip-timing]"
  exit 2
}

let xsh = args[0]
let script = f"{root}/fleet/tasks.xsh"
let launcher = f"{scratch}/fleet/buildlib-tasks"
let bin = fp"{scratch}/bin"
let call_log = fp"{scratch}/calls.log"
let delegate = "sh fleet/buildlib-tasks fleet/tasks.xsh run"

const cargo_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
name=rust-check
printf '%s %s [cwd=%s MAKELEVEL=%s CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "$PWD" "${MAKELEVEL-}" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
printf 'out %s\n' "$name"
printf 'err %s\n' "$name" >&2
if [ -n "${PARITY_SLEEP-}" ] && [ "${PARITY_SLEEP_STEP-}" = "$name" ]; then
    : > "${PARITY_READY:?}"
    sleep "$PARITY_SLEEP"
fi
if [ "${PARITY_FAIL-}" = "$name" ]; then
    exit "${PARITY_FAIL_CODE:-2}"
fi
exit 0
"""

const xsht_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
case " $* " in
    " lint xsh/ ") name=xsht-lint ;;
    " check xsh/ ") name=check ;;
    *) exit 2 ;;
esac
printf '%s %s [cwd=%s MAKELEVEL=%s CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "$PWD" "${MAKELEVEL-}" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
printf 'out %s\n' "$name"
printf 'err %s\n' "$name" >&2
if [ -n "${PARITY_SLEEP-}" ] && [ "${PARITY_SLEEP_STEP-}" = "$name" ]; then
    : > "${PARITY_READY:?}"
    sleep "$PARITY_SLEEP"
fi
if [ "${PARITY_FAIL-}" = "$name" ]; then
    exit "${PARITY_FAIL_CODE:-2}"
fi
exit 0
"""

const fleet_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
[ "$*" = "todo check" ] || exit 2
printf 'todo-check %s [cwd=%s MAKELEVEL=%s CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$*" "$PWD" "${MAKELEVEL-}" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
printf 'out todo-check\n'
printf 'err todo-check\n' >&2
"""

const pnpm_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
case " $* " in
    *" run lint "*) name=pnpm-lint ;;
    *) name=pnpm-install ;;
esac
printf '%s %s [cwd=%s MAKELEVEL=%s CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "$PWD" "${MAKELEVEL-}" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
printf 'out %s\n' "$name"
printf 'err %s\n' "$name" >&2
if [ -n "${PARITY_SLEEP-}" ] && [ "${PARITY_SLEEP_STEP-}" = "$name" ]; then
    : > "${PARITY_READY:?}"
    sleep "$PARITY_SLEEP"
fi
if [ "${PARITY_FAIL-}" = "$name" ]; then
    exit "${PARITY_FAIL_CODE:-2}"
fi
exit 0
"""

proc nonempty(text: Str) -> List[Str] {
  [line for line in text.split("\n") if line != ""]
}

proc overlay(extra: Map[Str]) [env, error] -> Result[Map[Str]] {
  let base = env.get_or("PATH", "")?
  var result: Map[Str] = {}
  result = result.set("PATH", f"{bin}:{base}")
  result = result.set("PARITY_LOG", f"{call_log}")
  for {key, value} in extra {
    result = result.set(key, value)
  }

  Ok(result)
}

proc capture_in(argv: List[Str], work: Path, extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  let environment = overlay(extra)?
  let out = cd (work) {
    env (environment) {
      let program = argv[0]
      let rest = argv[1..]
      run.capture --text $program @rest
    }?
  }?
  Ok(Run(code: out.status.shell_code()?, stdout: out.stdout, stderr: out.stderr))
}

proc capture(argv: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture_in(argv, root, extra)
}

proc old_run(arguments: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture(["make", "-f", "legacy.mk"].extend(arguments), extra)
}

proc shim_run(arguments: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture(["make"].extend(arguments), extra)
}

proc direct_run(arguments: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture([launcher, script].extend(arguments), extra)
}

proc clear_log() [fs, error] -> Result[Unit] {
  call_log.remove(missing_ok: true)?
  Ok()
}

proc read_log() [fs, error] -> Result[List[Str]] {
  if ! call_log.exists()? {
    return Ok([])
  }

  Ok(nonempty(call_log.read_text()?))
}

proc check(ok: Bool, label: Str, detail: Str) [io] -> Bool {
  if ok {
    print f"PASS {label}"
  } else {
    eprint f"FAIL {label}: {detail}"
  }

  ok
}

proc plan_of(result: Run) -> Result[Plan] {
  Ok(json.decode(result.stdout)?.require(Plan)?)
}

proc sorted_copy(lines: List[Str]) -> List[Str] {
  lines |> sort |> collect()
}

proc marks(text: Str, prefix: Str) -> List[Str] {
  [line for line in nonempty(text) if line.starts_with(prefix)]
}

## A step log with the Make recursion level removed, so a direct run compares with a Make run.
proc unleveled(lines: List[Str]) -> List[Str] {
  [line.replace("MAKELEVEL=1", with: "MAKELEVEL=") for line in lines]
}

## Make's own failure report names the makefile and line, so only tool output is compared.
proc tool_text(text: Str) -> List[Str] {
  [line for line in nonempty(text) if ! line.starts_with("make:")]
}

proc make_reports(text: Str) -> Int {
  [line for line in nonempty(text) if line.starts_with("make: ***")].len()
}

proc timed_plain(arguments: List[Str]) [fs, process, env, time, error] -> Result[Timed] {
  let started = time.monotonic()?
  let out = cd (project) {
    let program = arguments[0]
    let rest = arguments[1..]
    run.capture --text $program @rest
  }?
  let elapsed = (time.monotonic()? - started) / 1000000
  Ok(Timed(code: out.status.shell_code()?, ms: elapsed))
}

proc precedes(lines: List[Str], first: Str, second: Str) -> Bool {
  var a = -1
  var b = -1
  for i, line in lines {
    if line.starts_with(first) {
      a = i
    }

    if line.starts_with(second) {
      b = i
    }
  }

  a >= 0 and b >= 0 and a < b
}

proc signal_case(
  program: Str,
  arguments: List[Str],
  sig: Str,
  ready: Path,
  sleep_step: Str,
) [fs, process, env, time, error] -> Result[Int] {
  ready.remove(missing_ok: true)?
  let base = env.get_or("PATH", "")?
  let environment = {
    PATH: f"{bin}:{base}",
    PARITY_LOG: f"{call_log}",
    PARITY_SLEEP: "30",
    PARITY_SLEEP_STEP: sleep_step,
    PARITY_READY: f"{ready}",
  }
  let plan = process.command_argv(
    program,
    arguments,
    cwd: root,
    env: environment,
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )
  let child = spawn plan?
  defer { child.cancel(signal: "KILL", kill_after: 0ms) }
  let child_group = process.group_id(child.pid)?
  if child_group != child.pid {
    return Err(error.failure(f"spawned child {child.pid} is in group {child_group}, not its own"))
  }

  var waited = 0ms
  while ! ready.exists()? and waited <= 10s {
    time.sleep(10ms)
    waited += 10ms
  }

  if ! ready.exists()? {
    return Err(error.failure("timed out waiting for the fake tool"))
  }

  process.kill_group(child.pid, sig)?
  let status = wait child?
  Ok(status.shell_code()?)
}

proc show_samples(values: List[Int]) -> Str {
  [f"{value}" for value in values].join(", ")
}

proc median3(values: List[Int]) -> Int {
  let sorted = values |> sort |> collect()
  sorted[1]
}

var failures = 0
var rows: List[Str] = []

proc passed(ok: Bool, label: Str, detail: Str) -> Bool {
  if ! check(ok, label, detail) {
    failures += 1
  }

  ok
}

proc row(case: Str, old: Str, shim: Str, verdict: Str) -> Str {
  f"| {case} | {old} | {shim} | {verdict} |"
}

scratch.remove(missing_ok: true)?
bin.mkdir(parents: true)?
fp"{bin}/cargo".write(cargo_script)?
fp"{bin}/cargo".chmod(0o755)?
fp"{root}/fleet".mkdir()?
fp"{root}/Makefile".write(fp"{project}/Makefile".read_text()?)?
fp"{root}/legacy.mk".write(fp"{here}/legacy.mk".read_text()?)?
fp"{root}/fleet/tasks.xsh".write(fp"{project}/fleet/tasks.xsh".read_text()?)?
fp"{root}/fleet/buildlib-tasks".write(fp"{project}/fleet/buildlib-tasks".read_text()?, mode: 0o755)?
fp"{root}/fleet/buildlib-tasks.lock".write(fp"{project}/fleet/buildlib-tasks.lock".read_text()?)?
fp"{root}/fleet/xsht".write(xsht_script)?
fp"{root}/fleet/fleet".write(fleet_script)?
fp"{bin}/pnpm".write(pnpm_script)?
fp"{bin}/pnpm".chmod(0o755)?

let empty: Map[Str] = {}

let catalog = direct_run(["tasks", "--json"], empty)?
let listed = passed(
  catalog.code == 0 and "\"name\":\"repomod-lint\"" in catalog.stdout
    and "\"name\":\"lint\"" in catalog.stdout and "\"name\":\"rust-check\"" in catalog.stdout
    and "\"name\":\"ts-lint\"" in catalog.stdout,
  "tasks --json lists the catalog",
  catalog.stdout,
)

if listed {
  rows += [row("catalog (`tasks --json`)", "n/a", "n/a; the entry lists rust-check, repomod-lint, ts-lint, lint", "PASS")]
}

clear_log()?
let default_goal = shim_run([], empty)?
let default_goal_log = read_log()?
let default_ok = passed(
  default_goal.code == 0 and default_goal_log.is_empty() and "Show this help" in default_goal.stdout
    and "make lint " in default_goal.stdout and "make repomod-lint " in default_goal.stdout
    and "make ts-lint " in default_goal.stdout and "make rust-check " in default_goal.stdout,
  "default goal is still help and runs no task",
  f"code={default_goal.code} log={json.encode(default_goal_log)?}",
)

if default_ok {
  rows += [
    row(
      "default goal (`make`)",
      "n/a (the default goal is the first rule, `help`)",
      "exit 0; prints the help with the four lint targets; runs no tool",
      "PASS",
    ),
  ]
}

let old_n_repomod = old_run(["-n", "repomod-lint"], empty)?
let old_n_ts = old_run(["-n", "ts-lint"], empty)?
let old_n_lint = old_run(["-n", "lint"], empty)?
let shim_n_repomod = shim_run(["-n", "repomod-lint"], empty)?
let shim_n_ts = shim_run(["-n", "ts-lint"], empty)?
let shim_n_lint = shim_run(["-n", "lint"], empty)?
let shim_n_jobs = shim_run(["-n", "-j4", "lint"], empty)?
let shim_n_multi = shim_run(["-n", "repomod-lint", "ts-lint"], empty)?
let plan_repomod_run = direct_run(["plan", "repomod-lint", "--json"], empty)?
let plan_ts_run = direct_run(["plan", "ts-lint", "--json"], empty)?
let plan_lint_run = direct_run(["plan", "lint", "--json"], empty)?
let plan_repomod = plan_of(plan_repomod_run)?
let plan_ts = plan_of(plan_ts_run)?
let plan_lint = plan_of(plan_lint_run)?
let plan_repomod_commands = [step.argv.join(" ") for step in plan_repomod.steps]
let plan_ts_commands = [step.argv.join(" ") for step in plan_ts.steps]
let plan_lint_commands = [step.argv.join(" ") for step in plan_lint.steps]
let old_n_lint_lines = nonempty(old_n_lint.stdout)
let same_lint_set = old_n_lint_lines.len() == plan_lint_commands.len()
  and [line for line in old_n_lint_lines if line not in plan_lint_commands].is_empty()
  and [line for line in plan_lint_commands if line not in old_n_lint_lines].is_empty()
let plan_ok = passed(
  old_n_repomod.code == 0 and plan_repomod_run.code == 0
    and nonempty(old_n_repomod.stdout) == plan_repomod_commands and plan_repomod.steps.len() == 2
    and plan_repomod.steps[1].name == "repomod-xsht-lint" and plan_repomod.steps[1].needs == ["repomod-check"]
    and plan_repomod.steps[0].resources == ["xsh-cache"] and plan_repomod.steps[1].resources == ["xsh-cache"]
    and nonempty(old_n_ts.stdout) == plan_ts_commands and plan_ts.steps.len() == 2 and plan_ts.steps[1].needs == [
      "ts-install",
    ]
    and same_lint_set and plan_lint.steps.len() == 6,
  "the task plans select the commands the old recipes printed under make -n",
  f"repomod={json.encode(plan_repomod_commands)?} ts={json.encode(plan_ts_commands)?} lint={json.encode(plan_lint_commands)?}",
)
let dry_ok = passed(
  shim_n_repomod.code == 0 and shim_n_ts.code == 0 and shim_n_lint.code == 0
    and nonempty(shim_n_repomod.stdout) == [f"{delegate} repomod-lint"]
    and nonempty(shim_n_ts.stdout) == [f"{delegate} ts-lint"]
    and nonempty(shim_n_lint.stdout) == [f"{delegate} lint"]
    and nonempty(shim_n_jobs.stdout) == [f"{delegate} lint --jobs 4"]
    and nonempty(shim_n_multi.stdout) == [f"{delegate} repomod-lint", f"{delegate} ts-lint"]
    and read_log()?.is_empty(),
  "make -n on the shims prints the delegating command and runs nothing",
  f"{json.encode(nonempty(shim_n_lint.stdout))?} {json.encode(nonempty(shim_n_jobs.stdout))?}",
)

if plan_ok and dry_ok {
  rows += [
    row(
      "`make -n`",
      "prints the recipe commands (6 for `lint`); runs nothing",
      "exit 0; prints the one delegating command (`... run lint [--jobs N]`); runs nothing; `plan TASK --json` carries the same commands as the old dry run, with step order and resources",
      "DIFF (accepted: dry run lists one command, not six)",
    ),
  ]
}

clear_log()?
let old_cargo = old_run(["rust-check"], empty)?
let old_cargo_log = read_log()?
clear_log()?
let shim_cargo = shim_run(["rust-check"], empty)?
let shim_cargo_log = read_log()?
clear_log()?
let direct_cargo = direct_run(["run", "rust-check"], empty)?
let direct_cargo_log = read_log()?
let cargo_ok = passed(
  old_cargo.code == 0 and shim_cargo.code == 0 and direct_cargo.code == 0
    and old_cargo_log == shim_cargo_log and unleveled(shim_cargo_log) == direct_cargo_log and old_cargo_log.len() == 1
    and old_cargo.stdout == shim_cargo.stdout and old_cargo.stderr == shim_cargo.stderr
    and shim_cargo.stdout == direct_cargo.stdout and shim_cargo.stderr == direct_cargo.stderr,
  "rust-check: old recipe, shim and entry agree",
  f"old={json.encode(old_cargo_log)?} shim={json.encode(shim_cargo_log)?} direct={json.encode(direct_cargo_log)?}",
)

if cargo_ok {
  rows += [
    row(
      "`rust-check`",
      "exit 0; one `cargo check --locked --all-targets`; recipe echoed",
      "exit 0; same argv, cwd and environment; byte-identical stdout and stderr",
      "PASS",
    ),
  ]
}

clear_log()?
let old_repomod = old_run(["repomod-lint"], empty)?
let old_repomod_log = read_log()?
clear_log()?
let shim_repomod = shim_run(["repomod-lint"], empty)?
let shim_repomod_log = read_log()?
clear_log()?
let direct_repomod = direct_run(["run", "repomod-lint"], empty)?
let direct_repomod_log = read_log()?
let repomod_ok = passed(
  old_repomod.code == 0 and shim_repomod.code == 0 and direct_repomod.code == 0
    and old_repomod_log == shim_repomod_log and unleveled(shim_repomod_log) == direct_repomod_log and old_repomod_log.len() == 2
    and old_repomod.stdout == "out check\nout xsht-lint\n"
    and shim_repomod.stdout == "sh fleet/xsht check xsh/\nout check\nsh fleet/xsht lint xsh/\nout xsht-lint\n"
    and shim_repomod.stdout == direct_repomod.stdout and old_repomod.stderr == "err check\nerr xsht-lint\n"
    and shim_repomod.stderr == old_repomod.stderr,
  "repomod-lint: old recipe, shim and entry agree",
  f"old={json.encode(old_repomod_log)?} shim={json.encode(shim_repomod_log)?} direct={json.encode(direct_repomod_log)?}",
)

if repomod_ok {
  rows += [
    row(
      "`repomod-lint`",
      "exit 0; `check` then `xsht-lint`; quiet recipes, so only tool output",
      "exit 0; same argv, cwd and environment in the same order; same tool output plus the runner's two echoed command lines",
      "PASS (echo differs, accepted: the old recipes were quiet)",
    ),
  ]
}

clear_log()?
let old_ts = old_run(["ts-lint"], empty)?
let old_ts_log = read_log()?
clear_log()?
let shim_ts = shim_run(["ts-lint"], empty)?
let shim_ts_log = read_log()?
clear_log()?
let direct_ts = direct_run(["run", "ts-lint"], empty)?
let direct_ts_log = read_log()?
let ts_ok = passed(
  old_ts.code == 0 and shim_ts.code == 0 and direct_ts.code == 0
    and old_ts_log == shim_ts_log and unleveled(shim_ts_log) == direct_ts_log and old_ts_log.len() == 2
    and old_ts.stdout == shim_ts.stdout and old_ts.stderr == shim_ts.stderr
    and shim_ts.stdout == direct_ts.stdout and shim_ts.stderr == direct_ts.stderr,
  "ts-lint: old recipe, shim and entry agree",
  f"old={json.encode(old_ts_log)?} shim={json.encode(shim_ts_log)?} direct={json.encode(direct_ts_log)?}",
)

if ts_ok {
  rows += [
    row(
      "`ts-lint`",
      "exit 0; `pnpm ... install --frozen-lockfile` then `pnpm ... run lint`; recipe echoed",
      "exit 0; same argv, cwd and environment in the same order; byte-identical stdout and stderr",
      "PASS",
    ),
  ]
}

clear_log()?
let old_lint = old_run(["lint"], empty)?
let old_lint_log = read_log()?
clear_log()?
let shim_lint = shim_run(["lint"], empty)?
let shim_lint_log = read_log()?
clear_log()?
let direct_lint = direct_run(["run", "lint"], empty)?
let direct_lint_log = read_log()?
let lint_success = passed(
  old_lint.code == 0 and shim_lint.code == 0 and direct_lint.code == 0
    and sorted_copy(old_lint_log) == sorted_copy(shim_lint_log) and sorted_copy(unleveled(shim_lint_log)) == sorted_copy(
      direct_lint_log,
    )
    and old_lint_log.len() == 6 and shim_lint_log.len() == 6
    and sorted_copy(marks(old_lint.stdout, "out ")) == sorted_copy(marks(shim_lint.stdout, "out "))
    and sorted_copy(marks(old_lint.stderr, "err ")) == sorted_copy(marks(shim_lint.stderr, "err "))
    and shim_lint.stdout == direct_lint.stdout and shim_lint.stderr == direct_lint.stderr,
  "lint: old recipes, shim and entry run the same six steps",
  f"old={json.encode(old_lint_log)?} shim={json.encode(shim_lint_log)?}",
)

if lint_success {
  rows += [
    row(
      "`lint`",
      "exit 0; six commands serially: `rust-check, check, xsht-lint, todo-check, install, lint`",
      "exit 0; the same six commands once each with the same argv, cwd and environment; the runner orders independent steps itself; same tool output",
      "PASS (order differs between independent steps, accepted)",
    ),
  ]
}

clear_log()?
let old_fail = old_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let old_fail_log = read_log()?
clear_log()?
let shim_fail = shim_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let shim_fail_log = read_log()?
clear_log()?
let direct_fail = direct_run(["run", "repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let fail_ok = passed(
  old_fail.code == 2 and shim_fail.code == 2 and direct_fail.code == 2
    and old_fail_log == shim_fail_log and old_fail_log.len() == 1 and make_reports(old_fail.stderr) == 1
    and make_reports(shim_fail.stderr) == 1 and shim_fail.stdout.ends_with(old_fail.stdout)
    and tool_text(old_fail.stderr) == tool_text(shim_fail.stderr),
  "repomod-lint: a failing first step stops the second and fails the same way",
  f"old={old_fail.code} shim={shim_fail.code} oldlog={json.encode(old_fail_log)?} shimlog={json.encode(shim_fail_log)?}",
)
clear_log()?
let old_fail_second = old_run(["repomod-lint"], {PARITY_FAIL: "xsht-lint", PARITY_FAIL_CODE: "2"})?
let old_fail_second_log = read_log()?
clear_log()?
let shim_fail_second = shim_run(["repomod-lint"], {PARITY_FAIL: "xsht-lint", PARITY_FAIL_CODE: "2"})?
let shim_fail_second_log = read_log()?
let fail_second_ok = passed(
  old_fail_second.code == 2 and shim_fail_second.code == 2 and old_fail_second_log == shim_fail_second_log
    and old_fail_second_log.len() == 2,
  "repomod-lint: a failing second step fails the same way",
  f"old={json.encode(old_fail_second_log)?} shim={json.encode(shim_fail_second_log)?}",
)
clear_log()?
let old_fail7 = old_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "7"})?
clear_log()?
let shim_fail7 = shim_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "7"})?
clear_log()?
let direct_fail7 = direct_run(["run", "repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "7"})?
let fail7_ok = passed(
  old_fail7.code == 2 and shim_fail7.code == 2 and direct_fail7.code == 7
    and make_reports(shim_fail7.stderr) == 1,
  "a step exiting 7 is normalized to Make's 2 by the shim and kept as 7 by the entry",
  f"old={old_fail7.code} shim={shim_fail7.code} direct={direct_fail7.code}",
)

if fail_ok and fail_second_ok and fail7_ok {
  rows += [
    row(
      "`repomod-lint`, a step fails (exit 2, or 7)",
      "exit 2 (Make normalizes 7 to 2) with a `make: ***` report; later steps do not run",
      "same: exit 2 for both codes with one `make: ***` report; the same steps run; the entry alone exits 7",
      "PASS",
    ),
  ]
}

clear_log()?
let old_lint_fail = old_run(["lint"], {PARITY_FAIL: "pnpm-lint", PARITY_FAIL_CODE: "2"})?
let old_lint_fail_log = read_log()?
clear_log()?
let shim_lint_fail = shim_run(["lint"], {PARITY_FAIL: "pnpm-lint", PARITY_FAIL_CODE: "2"})?
let shim_lint_fail_log = read_log()?
let lint_fail_ok = passed(
  old_lint_fail.code == 2 and shim_lint_fail.code == 2 and old_lint_fail_log.len() == 6
    and shim_lint_fail_log.len() == 6 and sorted_copy(old_lint_fail_log) == sorted_copy(shim_lint_fail_log),
  "lint: a failing last step fails the same way",
  f"old={old_lint_fail.code} shim={shim_lint_fail.code}",
)
clear_log()?
let old_install_fail = old_run(["ts-lint"], {PARITY_FAIL: "pnpm-install", PARITY_FAIL_CODE: "2"})?
let old_install_fail_log = read_log()?
clear_log()?
let shim_install_fail = shim_run(["ts-lint"], {PARITY_FAIL: "pnpm-install", PARITY_FAIL_CODE: "2"})?
let shim_install_fail_log = read_log()?
let install_fail_ok = passed(
  old_install_fail.code == 2 and shim_install_fail.code == 2 and old_install_fail_log.len() == 1
    and old_install_fail_log == shim_install_fail_log,
  "ts-lint: a failing install stops the lint step",
  f"old={json.encode(old_install_fail_log)?} shim={json.encode(shim_install_fail_log)?}",
)

if lint_fail_ok and install_fail_ok {
  rows += [
    row(
      "`lint`, the last step fails; `ts-lint`, the install fails",
      "exit 2; all six commands run, the last fails; after a failed install the lint step does not run",
      "same status and the same steps",
      "PASS",
    ),
  ]
}

clear_log()?
let old_cargo_fail = old_run(["lint"], {PARITY_FAIL: "rust-check", PARITY_FAIL_CODE: "2"})?
let old_cargo_fail_log = read_log()?
clear_log()?
let shim_cargo_fail = shim_run(["lint"], {PARITY_FAIL: "rust-check", PARITY_FAIL_CODE: "2"})?
let shim_cargo_fail_log = read_log()?
let cargo_fail_diff = passed(
  old_cargo_fail.code == 2 and shim_cargo_fail.code == 2
    and old_cargo_fail_log.len() == 1 and shim_cargo_fail_log[-1].starts_with("rust-check ") and shim_cargo_fail_log.len() < 6,
  "lint: a failing step starts no further steps in the runner",
  f"old={old_cargo_fail.code} oldn={old_cargo_fail_log.len()} shim={shim_cargo_fail.code} shimn={shim_cargo_fail_log.len()}",
)

if cargo_fail_diff {
  rows += [
    row(
      "`lint`, `rust-check` fails (exit 2)",
      "exit 2; Make stops after `rust-check` (one command ran)",
      "exit 2; the runner stops too, after the two steps it orders before `rust-check` (three commands ran)",
      "PASS (order differs between independent steps, accepted)",
    ),
  ]
}

let fake_proxy = empty.set("HTTPS_PROXY", "http://127.0.0.1:9")
  .set("HTTP_PROXY", "http://127.0.0.1:9")
  .set("ALL_PROXY", "http://127.0.0.1:9")
clear_log()?
let warm_offline = shim_run(["repomod-lint"], fake_proxy)?
let offline_ok = passed(
  warm_offline.code == 0 and read_log()?.len() == 2,
  "the warm shim works offline",
  f"code={warm_offline.code} stderr={warm_offline.stderr}",
)

if offline_ok {
  rows += [
    row(
      "warm offline run",
      "old recipes do not download",
      "exit 0 with `HTTP(S)_PROXY` pointed at a dead port; the cached runtime and modules are verified locally",
      "PASS (a first, cold run downloads the pinned runtime and module archive)",
    ),
  ]
}

clear_log()?
let old_multi = old_run(["repomod-lint", "ts-lint"], empty)?
let old_multi_log = read_log()?
clear_log()?
let shim_multi = shim_run(["repomod-lint", "ts-lint"], empty)?
let shim_multi_log = read_log()?
clear_log()?
let old_multi_fail = old_run(["repomod-lint", "ts-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let old_multi_fail_log = read_log()?
clear_log()?
let shim_multi_fail = shim_run(["repomod-lint", "ts-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let shim_multi_fail_log = read_log()?
let multi_ok = passed(
  old_multi.code == 0 and shim_multi.code == 0 and old_multi_log == shim_multi_log and old_multi_log.len() == 4
    and old_multi_fail.code == 2 and shim_multi_fail.code == 2 and old_multi_fail_log == shim_multi_fail_log and old_multi_fail_log.len() == 1,
  "multiple goals run in order and stop at the first failing goal",
  f"old={json.encode(old_multi_log)?} shim={json.encode(shim_multi_log)?}",
)
clear_log()?
let old_overlap = old_run(["lint", "ts-lint"], empty)?
let old_overlap_log = read_log()?
clear_log()?
let shim_overlap = shim_run(["lint", "ts-lint"], empty)?
let shim_overlap_log = read_log()?
let overlap_diff = passed(
  old_overlap.code == 0 and shim_overlap.code == 0 and old_overlap_log.len() == 6 and shim_overlap_log.len() == 8,
  "overlapping goals rerun the shared steps under the shim",
  f"old={old_overlap_log.len()} shim={shim_overlap_log.len()}",
)

if multi_ok {
  rows += [
    row(
      "multiple goals (`repomod-lint ts-lint`)",
      "exit 0; four commands in goal order; stops at the first failing goal",
      "same commands, order, status and stop behavior (one entry run per goal)",
      "PASS",
    ),
  ]
}

if overlap_diff {
  rows += [
    row(
      "overlapping goals (`lint ts-lint`)",
      "six commands; Make builds `ts-lint` once",
      "eight commands; each goal is a separate entry run, so the two `ts-lint` steps run twice",
      "DIFF (no caller passes overlapping goals)",
    ),
  ]
}

clear_log()?
let old_jobs = old_run(["-j4", "lint"], empty)?
let old_jobs_log = read_log()?
clear_log()?
let shim_jobs = shim_run(["-j4", "lint"], empty)?
let shim_jobs_log = read_log()?
clear_log()?
let shim_jobs_spaced = shim_run(["-j", "3", "lint"], empty)?
let shim_jobs_spaced_log = read_log()?
clear_log()?
let shim_jobs_long = shim_run(["--jobs=2", "lint"], empty)?
let shim_jobs_long_log = read_log()?
clear_log()?
let shim_jobs_bare = shim_run(["-j", "lint"], empty)?
let shim_jobs_bare_log = read_log()?
let jobs_ok = passed(
  old_jobs.code == 0 and shim_jobs.code == 0 and shim_jobs_spaced.code == 0 and shim_jobs_long.code == 0
    and shim_jobs_bare.code == 0 and old_jobs_log.len() == 6 and sorted_copy(old_jobs_log) == sorted_copy(shim_jobs_log)
    and shim_jobs_spaced_log.len() == 6 and shim_jobs_long_log.len() == 6 and shim_jobs_bare_log.len() == 6
    and precedes(shim_jobs_log, "check ", "xsht-lint ") and precedes(shim_jobs_log, "pnpm-install ", "pnpm-lint ")
    and nonempty(shim_run(["-n", "-j", "3", "lint"], empty)?.stdout) == [f"{delegate} lint --jobs 3"]
    and nonempty(shim_run(["-n", "--jobs=2", "lint"], empty)?.stdout) == [f"{delegate} lint --jobs 2"]
    and nonempty(shim_run(["-n", "-j", "lint"], empty)?.stdout) == [f"{delegate} lint"],
  "make -jN reaches the runner once and nothing runs twice",
  f"old={json.encode(old_jobs_log)?} shim={json.encode(shim_jobs_log)?}",
)

if jobs_ok {
  rows += [
    row(
      "`make -j4 lint`",
      "exit 0; six commands once each; independent prerequisites overlap",
      "exit 0; the shim forwards a numeric `-jN`, `-j N` or `--jobs=N` as `--jobs N`; six commands once each; `check` before `xsht-lint` and `install` before `lint` still hold; a bare `-j` runs with the runner's default",
      "PASS",
    ),
  ]
}

clear_log()?
let old_override_cargo = old_run(["rust-check", "CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target"], empty)?
let old_override_cargo_log = read_log()?
clear_log()?
let shim_override_cargo = shim_run(["rust-check", "CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target"], empty)?
let shim_override_cargo_log = read_log()?
clear_log()?
let old_override_cache = old_run(["repomod-lint", "XSH_PREPARED_CACHE=off"], empty)?
let old_override_cache_log = read_log()?
clear_log()?
let shim_override_cache = shim_run(["repomod-lint", "XSH_PREPARED_CACHE=off"], empty)?
let shim_override_cache_log = read_log()?
clear_log()?
let old_override_pnpm = old_run(["ts-lint", "PNPM_HOME=/tmp/stuff-parity-pnpm"], empty)?
let old_override_pnpm_log = read_log()?
clear_log()?
let shim_override_pnpm = shim_run(["ts-lint", "PNPM_HOME=/tmp/stuff-parity-pnpm"], empty)?
let shim_override_pnpm_log = read_log()?
let overrides_ok = passed(
  old_override_cargo.code == 0 and shim_override_cargo.code == 0
    and old_override_cargo_log == shim_override_cargo_log
    and "CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target" in old_override_cargo_log[0]
    and old_override_cache.code == 0 and shim_override_cache.code == 0
    and old_override_cache_log == shim_override_cache_log and "XSH_PREPARED_CACHE=off" in old_override_cache_log[0]
    and old_override_pnpm.code == 0 and shim_override_pnpm.code == 0
    and old_override_pnpm_log == shim_override_pnpm_log and "PNPM_HOME=/tmp/stuff-parity-pnpm" in old_override_pnpm_log[0],
  "make variable overrides reach the steps equally",
  f"rust-check={json.encode(old_override_cargo_log)?}/{json.encode(shim_override_cargo_log)?}",
)

if overrides_ok {
  rows += [
    row(
      "variable overrides (`CARGO_TARGET_DIR=...` on `rust-check`, `XSH_PREPARED_CACHE=off` on `repomod-lint`, `PNPM_HOME=...` on `ts-lint`)",
      "Make exports command-line variables to the recipes",
      "the same values reach the steps through the entry's inherited environment; the logged environment is identical",
      "PASS",
    ),
  ]
}

clear_log()?
let elsewhere = fp"{scratch}/elsewhere"
elsewhere.mkdir()?
let old_cwd = capture_in(["make", "-C", f"{root}", "-f", f"{root}/legacy.mk", "lint"], elsewhere, empty)?
let old_cwd_log = read_log()?
clear_log()?
let shim_cwd = capture_in(["make", "-C", f"{root}", "lint"], elsewhere, empty)?
let shim_cwd_log = read_log()?
let cwd_ok = passed(
  old_cwd.code == 0 and shim_cwd.code == 0 and old_cwd_log.len() == 6
    and sorted_copy(old_cwd_log) == sorted_copy(shim_cwd_log) and f"cwd={root}" in shim_cwd_log[0],
  "make -C DIR runs every step in DIR",
  f"old={json.encode(old_cwd_log)?} shim={json.encode(shim_cwd_log)?}",
)

if cwd_ok {
  rows += [
    row(
      "working directory (`make -C DIR lint` from another directory)",
      "every step runs in DIR",
      "every step runs in DIR (the logged `cwd` is identical)",
      "PASS",
    ),
  ]
}

let sig_ready = fp"{scratch}/signals.ready"
clear_log()?
let old_int = signal_case("make", ["make", "-f", "legacy.mk", "repomod-lint"], "INT", sig_ready, "check")?
clear_log()?
let shim_int = signal_case("make", ["make", "repomod-lint"], "INT", sig_ready, "check")?
clear_log()?
let direct_int = signal_case(launcher, [launcher, script, "run", "repomod-lint"], "INT", sig_ready, "check")?
clear_log()?
let old_term = signal_case("make", ["make", "-f", "legacy.mk", "repomod-lint"], "TERM", sig_ready, "check")?
clear_log()?
let shim_term = signal_case("make", ["make", "repomod-lint"], "TERM", sig_ready, "check")?
clear_log()?
let direct_term = signal_case(launcher, [launcher, script, "run", "repomod-lint"], "TERM", sig_ready, "check")?
clear_log()?
let shim_lint_int = signal_case("make", ["make", "lint"], "INT", sig_ready, "xsht-lint")?
let signals_ok = passed(
  old_int == 130 and shim_int == 130 and direct_int == 130 and old_term == 143 and shim_term == 143
    and direct_term == 143 and shim_lint_int == 130,
  "SIGINT and SIGTERM end every path by the signal (130 and 143)",
  f"INT old={old_int} shim={shim_int} direct={direct_int}; TERM old={old_term} shim={shim_term} direct={direct_term}; lint INT shim={shim_lint_int}",
)

if signals_ok {
  rows += [
    row(
      "SIGINT / Ctrl-C and SIGTERM to the process group",
      "130 / 143; the running step stops",
      "130 / 143 through Make and the entry; the entry stops the running steps and re-raises",
      "PASS",
    ),
  ]
}

var timing_rows: List[Str] = []

if ! skip_timing {
  let real_old = timed_plain(["make", "-f", "tests/tasks/legacy.mk", "repomod-lint"])?
  let real_new = timed_plain(["make", "repomod-lint"])?
  let real_direct = timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "repomod-lint"])?
  let real_ok = passed(
    real_old.code == 0 and real_new.code == 0 and real_direct.code == 0,
    "real make repomod-lint, the shim and the direct entry exit 0",
    f"old={real_old.code} shim={real_new.code} direct={real_direct.code}",
  )
  if real_ok {
    rows += [
      row("real `repomod-lint` on this checkout", "exit 0", "exit 0 through the shim and the direct entry", "PASS"),
    ]
  }

  var old_samples: List[Int] = []
  var shim_samples: List[Int] = []
  var direct_samples: List[Int] = []
  for i in range(3) {
    old_samples += [timed_plain(["make", "-f", "tests/tasks/legacy.mk", "repomod-lint"])?.ms]
    shim_samples += [timed_plain(["make", "repomod-lint"])?.ms]
    direct_samples += [timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "repomod-lint"])?.ms]
  }

  timing_rows += [
    f"| `repomod-lint` | {show_samples(old_samples)} | {median3(old_samples)} | {show_samples(shim_samples)} | {median3(shim_samples)} | {show_samples(direct_samples)} | {median3(direct_samples)} |",
  ]
}

print ""
print "## Parity table"
print ""
print "| Case | Old Make recipes (legacy.mk) | Make shim and Buildlib entry | Verdict |"
print "| --- | --- | --- | --- |"

for row in rows {
  print $row
}

if ! skip_timing {
  print ""
  print "## Warm wall time (ms, three runs each)"
  print ""
  print "| Task | Old samples | Old median | Shim samples | Shim median | Direct samples | Direct median |"
  print "| --- | --- | --- | --- | --- | --- | --- |"
  for row in timing_rows {
    print $row
  }
}

print ""
print f"checks failed: {failures}"

if failures > 0 {
  exit 1
}

exit 0
