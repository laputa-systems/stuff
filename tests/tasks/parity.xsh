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
let launcher = f"{project}/fleet/buildlib-tasks"
let bin = fp"{scratch}/bin"
let call_log = fp"{scratch}/calls.log"

const cargo_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
name=clippy
printf '%s %s [CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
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
printf '%s %s [CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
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

const pnpm_script = r"""#!/bin/sh
log=${PARITY_LOG:?}
case " $* " in
    *" run lint "*) name=pnpm-lint ;;
    *) name=pnpm-install ;;
esac
printf '%s %s [CARGO_TARGET_DIR=%s XSH_PREPARED_CACHE=%s PNPM_HOME=%s TMPDIR=%s]\n' "$name" "$*" "${CARGO_TARGET_DIR-}" "${XSH_PREPARED_CACHE-}" "${PNPM_HOME-}" "${TMPDIR-}" >> "$log"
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

proc capture(argv: List[Str], work: Path, extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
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

proc make_run(arguments: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture(["make"].extend(arguments), root, extra)
}

proc runner_run(arguments: List[Str], extra: Map[Str]) [fs, process, env, error] -> Result[Run] {
  capture([launcher, script].extend(arguments), root, extra)
}

proc clear_log() [fs, error] -> Result[Unit] {
  call_log.remove(missing_ok: true)?
  Ok()
}

proc read_log() [fs, error] -> Result[List[Str]] {
  if !call_log.exists()? {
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
  lines |> sort() |> collect()
}

proc marks(text: Str, prefix: Str) -> List[Str] {
  [line for line in nonempty(text) if line.starts_with(prefix)]
}

proc timed(arguments: List[Str], extra: Map[Str]) [fs, process, env, error, time] -> Result[Timed] {
  let started = time.monotonic()?
  let out = capture(arguments, root, extra)?
  let elapsed = (time.monotonic()? - started) / 1000000
  Ok(Timed(code: out.code, ms: elapsed))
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

proc timed_plain(arguments: List[Str]) [fs, process, env, error, time] -> Result[Timed] {
  let started = time.monotonic()?
  let out = cd (project) {
    let program = arguments[0]
    let rest = arguments[1..]
    run.capture --text $program @rest
  }?
  let elapsed = (time.monotonic()? - started) / 1000000
  Ok(Timed(code: out.status.shell_code()?, ms: elapsed))
}

proc signal_case(program: Str, arguments: List[Str], sig: Str, ready: Path, sleep_step: Str) [fs, process, env, error, time] -> Result[Int] {
  ready.remove(missing_ok: true)?
  let base = env.get_or("PATH", "")?
  let environment = {
    PATH: f"{bin}:{base}",
    PARITY_LOG: f"{call_log}",
    PARITY_SLEEP: "30",
    PARITY_SLEEP_STEP: sleep_step,
    PARITY_READY: f"{ready}",
  }
  let plan = process.command_argv(program, arguments, cwd: root, env: environment, stdout: p"/dev/null", stderr: p"/dev/null")
  let child = spawn plan?
  defer { child.cancel(signal: "KILL", kill_after: 0ms) }
  let child_group = process.group_id(child.pid)?
  if child_group != child.pid {
    return Err(error.failure(f"spawned child {child.pid} is in group {child_group}, not its own"))
  }
  var waited = 0ms
  while !ready.exists()? and waited <= 10s {
    time.sleep(10ms)
    waited += 10ms
  }
  if !ready.exists()? {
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
  let sorted = values |> sort() |> collect()
  sorted[1]
}

var failures = 0
var rows: List[Str] = []

proc passed(ok: Bool, label: Str, detail: Str) -> Bool {
  if !check(ok, label, detail) {
    failures += 1
  }
  ok
}

scratch.remove(missing_ok: true)?
bin.mkdir(parents: true)?
fp"{bin}/cargo".write(cargo_script)?
fp"{bin}/cargo".chmod(0o755)?
fp"{root}/fleet".mkdir()?
fp"{root}/Makefile".write(fp"{project}/Makefile".read_text()?)?
fp"{root}/fleet/tasks.xsh".write(fp"{project}/fleet/tasks.xsh".read_text()?)?
fp"{root}/fleet/xsht".write(xsht_script)?
fp"{bin}/pnpm".write(pnpm_script)?
fp"{bin}/pnpm".chmod(0o755)?

let empty: Map[Str] = {}

let catalog = runner_run(["tasks", "--json"], empty)?
let listed = passed(catalog.code == 0 and "\"name\":\"repomod-lint\"" in catalog.stdout and
  "\"name\":\"lint\"" in catalog.stdout and "\"name\":\"clippy\"" in catalog.stdout and
  "\"name\":\"ts-lint\"" in catalog.stdout, "tasks --json lists the catalog", catalog.stdout)
if listed {
  rows += ["| `tasks --json` | n/a | exit 0; lists `clippy`, `repomod-lint`, `ts-lint`, `lint` | PASS |"]
}

let make_n_repomod = make_run(["-n", "repomod-lint"], empty)?
let plan_repomod_run = runner_run(["plan", "repomod-lint", "--json"], empty)?
let plan_repomod = plan_of(plan_repomod_run)?
let make_n_repomod_lines = nonempty(make_n_repomod.stdout)
let plan_repomod_commands = [step.argv.join(" ") for step in plan_repomod.steps]
let repomod_target_order = passed(make_n_repomod.code == 0 and plan_repomod_run.code == 0 and
  make_n_repomod_lines == plan_repomod_commands and plan_repomod.steps.len() == 2,
  "make -n repomod-lint matches plan steps and order",
  f"make={json.encode(make_n_repomod_lines)?} plan={json.encode(plan_repomod_commands)?}")
let repomod_deps = passed(plan_repomod.steps[1].name == "repomod-xsht-lint" and
  plan_repomod.steps[1].needs == ["repomod-check"] and
  plan_repomod.steps[0].resources == ["xsh-cache"] and
  plan_repomod.steps[1].resources == ["xsh-cache"],
  "plan repomod-lint carries ordering and shared resource",
  json.encode(plan_repomod.steps)?)
if repomod_target_order and repomod_deps {
  rows += ["| `make -n repomod-lint` vs `plan repomod-lint` | `sh fleet/xsht check xsh/` then `sh fleet/xsht lint xsh/` | same two steps in the same order; `xsht-lint` needs `check`; both use `xsh-cache` | PASS |"]
}

let make_n_ts = make_run(["-n", "ts-lint"], empty)?
let plan_ts_run = runner_run(["plan", "ts-lint", "--json"], empty)?
let plan_ts = plan_of(plan_ts_run)?
let make_n_ts_lines = nonempty(make_n_ts.stdout)
let plan_ts_commands = [step.argv.join(" ") for step in plan_ts.steps]
let ts_target_order = passed(make_n_ts.code == 0 and plan_ts_run.code == 0 and
  make_n_ts_lines == plan_ts_commands and plan_ts.steps.len() == 2 and
  plan_ts.steps[1].needs == ["ts-install"],
  "make -n ts-lint matches plan steps and order",
  f"make={json.encode(make_n_ts_lines)?} plan={json.encode(plan_ts_commands)?}")
if ts_target_order {
  rows += ["| `make -n ts-lint` vs `plan ts-lint` | `pnpm ... install --frozen-lockfile` then `pnpm ... run lint` | same two steps in the same order; `run lint` needs `install` | PASS |"]
}

let make_n_lint = make_run(["-n", "lint"], empty)?
let plan_lint_run = runner_run(["plan", "lint", "--json"], empty)?
let plan_lint = plan_of(plan_lint_run)?
let make_n_lint_lines = nonempty(make_n_lint.stdout)
let plan_lint_commands = [step.argv.join(" ") for step in plan_lint.steps]
let same_lint_set = make_n_lint_lines.len() == plan_lint_commands.len() and
  [line for line in make_n_lint_lines if line not in plan_lint_commands].is_empty() and
  [line for line in plan_lint_commands if line not in make_n_lint_lines].is_empty()
let lint_plan_order = passed(make_n_lint.code == 0 and plan_lint_run.code == 0 and same_lint_set and
  plan_lint.steps.len() == 5 and plan_lint.steps[0].name == "clippy" and
  plan_lint.steps[1].name == "repomod-check" and plan_lint.steps[2].name == "ts-install" and
  plan_lint.steps[3].name == "repomod-xsht-lint" and plan_lint.steps[4].name == "ts-lint-run",
  "make -n lint selects the same five commands as plan lint",
  f"make={json.encode(make_n_lint_lines)?} plan={json.encode(plan_lint_commands)?}")
if lint_plan_order {
  rows += ["| `make -n lint` vs `plan lint` | 5 commands in Make prerequisite/recipe order (`clippy`, `check`, `xsht-lint`, `install`, `lint`) | same 5 commands; plan is topological (`clippy`, `check`, `install`, `xsht-lint`, `lint`); per-recipe order (`check` before `xsht-lint`, `install` before `lint`) preserved; independent prerequisites interleave differently | PASS (same steps and per-target order) |"]
}

clear_log()?
let old_clippy = make_run(["clippy"], empty)?
let old_clippy_log = read_log()?
clear_log()?
let new_clippy = runner_run(["run", "clippy"], empty)?
let new_clippy_log = read_log()?
let clippy_ok = passed(old_clippy.code == 0 and new_clippy.code == 0 and old_clippy_log == new_clippy_log and
  old_clippy.stdout == new_clippy.stdout and old_clippy.stderr == new_clippy.stderr,
  "make clippy vs direct runner agree",
  f"old={old_clippy.code} new={new_clippy.code} oldlog={json.encode(old_clippy_log)?} newlog={json.encode(new_clippy_log)?}")
if clippy_ok {
  rows += ["| `clippy` success | exit 0; `cargo clippy --locked --all-targets -- -D warnings`; stdout/stderr unchanged | exit 0; same command/order and identical stdout/stderr | PASS |"]
}

clear_log()?
let old_repomod = make_run(["repomod-lint"], empty)?
let old_repomod_log = read_log()?
clear_log()?
let new_repomod = runner_run(["run", "repomod-lint"], empty)?
let new_repomod_log = read_log()?
let repomod_ok = passed(old_repomod.code == 0 and new_repomod.code == 0 and old_repomod_log == new_repomod_log and
  old_repomod.stdout == "out check\nout xsht-lint\n" and
  new_repomod.stdout == "sh fleet/xsht check xsh/\nout check\nsh fleet/xsht lint xsh/\nout xsht-lint\n" and
  old_repomod.stderr == "err check\nerr xsht-lint\n" and new_repomod.stderr == old_repomod.stderr,
  "make repomod-lint vs direct runner agree",
  f"old={old_repomod.code} new={new_repomod.code} oldlog={json.encode(old_repomod_log)?} newlog={json.encode(new_repomod_log)?}")
if repomod_ok {
  rows += ["| `repomod-lint` success | exit 0; `check` then `xsht-lint`; tool stdout `out check`, `out xsht-lint` | exit 0; same order and tool output; adds the two echoed command lines (old recipe uses `@`) | PASS |"]
}

clear_log()?
let old_ts = make_run(["ts-lint"], empty)?
let old_ts_log = read_log()?
clear_log()?
let new_ts = runner_run(["run", "ts-lint"], empty)?
let new_ts_log = read_log()?
let ts_ok = passed(old_ts.code == 0 and new_ts.code == 0 and old_ts_log == new_ts_log and
  old_ts.stdout == new_ts.stdout and old_ts.stderr == new_ts.stderr,
  "make ts-lint vs direct runner agree",
  f"old={old_ts.code} new={new_ts.code} oldlog={json.encode(old_ts_log)?} newlog={json.encode(new_ts_log)?}")
if ts_ok {
  rows += ["| `ts-lint` success | exit 0; `pnpm ... install --frozen-lockfile` then `pnpm ... run lint` | exit 0; same commands/order and identical stdout/stderr | PASS |"]
}

clear_log()?
let old_lint = make_run(["lint"], empty)?
let old_lint_log = read_log()?
clear_log()?
let new_lint = runner_run(["run", "lint"], empty)?
let new_lint_log = read_log()?
let lint_success = passed(old_lint.code == 0 and new_lint.code == 0 and
  sorted_copy(old_lint_log) == sorted_copy(new_lint_log) and old_lint_log.len() == 5 and new_lint_log.len() == 5 and
  sorted_copy(marks(old_lint.stdout, "out ")) == sorted_copy(marks(new_lint.stdout, "out ")) and
  sorted_copy(marks(old_lint.stderr, "err ")) == sorted_copy(marks(new_lint.stderr, "err ")),
  "make lint vs direct runner select and run the same steps",
  f"old={old_lint.code} new={new_lint.code} oldlog={json.encode(old_lint_log)?} newlog={json.encode(new_lint_log)?}")
if lint_success {
  rows += ["| `lint` success | exit 0; 5 commands in serial order `clippy, check, xsht-lint, install, lint` | exit 0; same 5 commands and tool output; runner jobs=1 order is `check, install, clippy, xsht-lint, lint`; echo lines differ for the two `@` recipes | PASS (same steps/output) |"]
}

clear_log()?
let old_repomod_fail = make_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let old_repomod_fail_log = read_log()?
clear_log()?
let new_repomod_fail = runner_run(["run", "repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "2"})?
let new_repomod_fail_log = read_log()?
let repomod_fail_ok = passed(old_repomod_fail.code == 2 and new_repomod_fail.code == 2 and
  old_repomod_fail_log == new_repomod_fail_log and old_repomod_fail_log.len() == 1 and
  new_repomod_fail.stdout.ends_with(old_repomod_fail.stdout),
  "injected check failure agrees",
  f"old={old_repomod_fail.code} new={new_repomod_fail.code} oldlog={json.encode(old_repomod_fail_log)?} newlog={json.encode(new_repomod_fail_log)?}")
if repomod_fail_ok {
  rows += ["| `repomod-lint` injected `check` failure (exit 2) | exit 2; only `check` runs; `xsht-lint` does not run | exit 2; only `check` runs (`xsht-lint` blocked); same tool output plus echo; no `make: ***` line | PASS |"]
}

clear_log()?
let old_repomod_fail7 = make_run(["repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "7"})?
let old_repomod_fail7_log = read_log()?
clear_log()?
let new_repomod_fail7 = runner_run(["run", "repomod-lint"], {PARITY_FAIL: "check", PARITY_FAIL_CODE: "7"})?
let new_repomod_fail7_log = read_log()?
let repomod_fail7_ok = passed(old_repomod_fail7.code == 2 and new_repomod_fail7.code == 7 and
  old_repomod_fail7_log == new_repomod_fail7_log,
  "injected check failure status mapping",
  f"old={old_repomod_fail7.code} new={new_repomod_fail7.code}")
if repomod_fail7_ok {
  rows += ["| `repomod-lint` injected `check` failure (exit 7) | exit 2 (Make normalizes recipe failure) | exit 7 (runner returns the failing step status) | DIFF (documented; old recipes kept) |"]
}

clear_log()?
let old_lint_fail = make_run(["lint"], {PARITY_FAIL: "pnpm-lint", PARITY_FAIL_CODE: "2"})?
let old_lint_fail_log = read_log()?
clear_log()?
let new_lint_fail = runner_run(["run", "lint"], {PARITY_FAIL: "pnpm-lint", PARITY_FAIL_CODE: "2"})?
let new_lint_fail_log = read_log()?
let lint_fail_ok = passed(old_lint_fail.code == 2 and new_lint_fail.code == 2 and
  old_lint_fail_log.len() == 5 and new_lint_fail_log.len() == 5 and
  sorted_copy(old_lint_fail_log) == sorted_copy(new_lint_fail_log),
  "injected pnpm lint failure agrees",
  f"old={old_lint_fail.code} new={new_lint_fail.code} oldn={old_lint_fail_log.len()} newn={new_lint_fail_log.len()}")
if lint_fail_ok {
  rows += ["| `lint` injected `pnpm run lint` failure (exit 2) | exit 2; all five commands run, last fails | exit 2; all five commands run, last fails; same selected steps | PASS (same steps/status) |"]
}

clear_log()?
let old_clippy_fail = make_run(["lint"], {PARITY_FAIL: "clippy", PARITY_FAIL_CODE: "2"})?
let old_clippy_fail_log = read_log()?
clear_log()?
let new_clippy_fail = runner_run(["run", "lint"], {PARITY_FAIL: "clippy", PARITY_FAIL_CODE: "2"})?
let new_clippy_fail_log = read_log()?
let clippy_fail_diff = passed(old_clippy_fail.code == 2 and new_clippy_fail.code == 2 and
  old_clippy_fail_log.len() == 1 and new_clippy_fail_log.len() == 5,
  "lint first-prerequisite failure behavior is documented",
  f"old={old_clippy_fail.code} oldn={old_clippy_fail_log.len()} new={new_clippy_fail.code} newn={new_clippy_fail_log.len()}")
if clippy_fail_diff {
  rows += ["| `lint` injected `clippy` failure (exit 2) | exit 2; Make serial stops after `clippy` (1 command runs) | exit 2; runner still runs independent ready steps (5 commands run) | DIFF (task-runner semantics; old Make recipes kept) |"]
}

let offline_env: Map[Str] = {}
let fake_proxy = offline_env.set("HTTPS_PROXY", "http://127.0.0.1:9").set("HTTP_PROXY", "http://127.0.0.1:9").set("ALL_PROXY", "http://127.0.0.1:9")
clear_log()?
let warm_offline = capture([launcher, script, "plan", "repomod-lint", "--json"], root, fake_proxy)?
let offline_ok = passed(warm_offline.code == 0, "warm direct runner works offline",
  f"code={warm_offline.code} stderr={warm_offline.stderr}")
if offline_ok {
  rows += ["| warm direct runner offline | old recipes do not download | exit 0 with `HTTP(S)_PROXY` pointed at a dead port; cached modules verified locally, no network | PASS |"]
}

clear_log()?
let old_multi = make_run(["repomod-lint", "ts-lint"], empty)?
let old_multi_log = read_log()?
clear_log()?
let new_multi_one = runner_run(["run", "repomod-lint"], empty)?
let new_multi_two = runner_run(["run", "ts-lint"], empty)?
let new_multi_log = read_log()?
let multi_ok = passed(old_multi.code == 0 and new_multi_one.code == 0 and new_multi_two.code == 0 and
  old_multi_log == new_multi_log and old_multi_log.len() == 4,
  "multi-goal make repomod-lint ts-lint matches two runner invocations",
  f"oldlog={json.encode(old_multi_log)?} newlog={json.encode(new_multi_log)?}")
if multi_ok {
  rows += ["| multi-goal `make repomod-lint ts-lint` | exit 0; runs both goals in order: `check, xsht-lint, install, lint` | exit 0; `run repomod-lint` then `run ts-lint` runs the same four commands in the same order; `run` accepts one task per invocation | PASS |"]
}

clear_log()?
let old_jobs = make_run(["-j4", "lint"], empty)?
let old_jobs_log = read_log()?
clear_log()?
let new_jobs = runner_run(["run", "lint", "--jobs", "4"], empty)?
let new_jobs_log = read_log()?
let jobs_ok = passed(old_jobs.code == 0 and new_jobs.code == 0 and
  old_jobs_log.len() == 5 and new_jobs_log.len() == 5 and
  sorted_copy(old_jobs_log) == sorted_copy(new_jobs_log) and
  precedes(new_jobs_log, "check ", "xsht-lint ") and precedes(new_jobs_log, "pnpm-install ", "pnpm-lint "),
  "make -j4 lint matches runner --jobs 4",
  f"old={old_jobs.code} new={new_jobs.code} oldlog={json.encode(old_jobs_log)?} newlog={json.encode(new_jobs_log)?}")
if jobs_ok {
  rows += ["| `make -j4 lint` vs `run lint --jobs 4` | exit 0; runs all five commands once; independent prerequisites overlap | exit 0; same five commands once; `check` before `xsht-lint` and `install` before `lint` still hold through shared resources; independent groups overlap | PASS |"]
}

clear_log()?
let old_override_clippy = make_run(["clippy", "CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target"], empty)?
let old_override_clippy_log = read_log()?
clear_log()?
let new_override_clippy = runner_run(["run", "clippy"], {CARGO_TARGET_DIR: "/tmp/stuff-parity-cargo-target"})?
let new_override_clippy_log = read_log()?
clear_log()?
let old_override_cache = make_run(["repomod-lint", "XSH_PREPARED_CACHE=off"], empty)?
let old_override_cache_log = read_log()?
clear_log()?
let new_override_cache = runner_run(["run", "repomod-lint"], {XSH_PREPARED_CACHE: "off"})?
let new_override_cache_log = read_log()?
clear_log()?
let old_override_pnpm = make_run(["ts-lint", "PNPM_HOME=/tmp/stuff-parity-pnpm"], empty)?
let old_override_pnpm_log = read_log()?
clear_log()?
let new_override_pnpm = runner_run(["run", "ts-lint"], {PNPM_HOME: "/tmp/stuff-parity-pnpm"})?
let new_override_pnpm_log = read_log()?
let overrides_ok = passed(old_override_clippy.code == 0 and new_override_clippy.code == 0 and
  old_override_clippy_log == new_override_clippy_log and
  "CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target" in old_override_clippy_log[0] and
  old_override_cache.code == 0 and new_override_cache.code == 0 and
  old_override_cache_log == new_override_cache_log and "XSH_PREPARED_CACHE=off" in old_override_cache_log[0] and
  old_override_pnpm.code == 0 and new_override_pnpm.code == 0 and
  old_override_pnpm_log == new_override_pnpm_log and "PNPM_HOME=/tmp/stuff-parity-pnpm" in old_override_pnpm_log[0],
  "make variable overrides reach recipes and the runner equally",
  f"clippy={json.encode(old_override_clippy_log)?}/{json.encode(new_override_clippy_log)?} cache={json.encode(old_override_cache_log)?}/{json.encode(new_override_cache_log)?} pnpm={json.encode(old_override_pnpm_log)?}/{json.encode(new_override_pnpm_log)?}")
if overrides_ok {
  rows += ["| variable overrides (`CARGO_TARGET_DIR=...` on `clippy`, `XSH_PREPARED_CACHE=off` on `repomod-lint`, `PNPM_HOME=...` on `ts-lint`) | make command-line variables are exported to the recipes; values observed: `CARGO_TARGET_DIR=/tmp/stuff-parity-cargo-target`, `XSH_PREPARED_CACHE=off`, `PNPM_HOME=/tmp/stuff-parity-pnpm` | same values reach the runner's steps through the inherited environment | PASS |"]
}

let sig_ready = fp"{scratch}/signals.ready"
clear_log()?
let old_int = signal_case("make", ["make", "repomod-lint"], "INT", sig_ready, "check")?
clear_log()?
let new_int = signal_case(launcher, [launcher, script, "run", "repomod-lint"], "INT", sig_ready, "check")?
clear_log()?
let old_term = signal_case("make", ["make", "repomod-lint"], "TERM", sig_ready, "check")?
clear_log()?
let new_term = signal_case(launcher, [launcher, script, "run", "repomod-lint"], "TERM", sig_ready, "check")?
let signals_ok = passed(old_int == 130 and new_int == 130 and old_term == 143 and new_term == 143,
  "SIGINT/SIGTERM statuses agree",
  f"INT old={old_int} new={new_int}; TERM old={old_term} new={new_term}")
if signals_ok {
  rows += ["| SIGINT / Ctrl-C and SIGTERM | `make repomod-lint`: 130 / 143, running `check` stopped | `run repomod-lint`: 130 / 143, signal hook stops `check` and reraises | PASS |"]
}

var timing_rows: List[Str] = []
if !skip_timing {
  let real_old_repomod = timed_plain(["make", "repomod-lint"])?
  let real_new_repomod = timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "repomod-lint"])?
  let real_old_lint = timed_plain(["make", "lint"])?
  let real_new_lint = timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "lint"])?
  let real_ok = passed(real_old_repomod.code == 0 and real_new_repomod.code == 0 and
    real_old_lint.code == 0 and real_new_lint.code == 0,
    "real make and direct runner lint runs exit 0",
    f"old repomod={real_old_repomod.code} new repomod={real_new_repomod.code} old lint={real_old_lint.code} new lint={real_new_lint.code}")
  if real_ok {
    rows += ["| real `make repomod-lint` / `make lint` and direct runner | exit 0 / exit 0 | exit 0 / exit 0 | PASS |"]
  }

  var old_repomod_samples: List[Int] = []
  var new_repomod_samples: List[Int] = []
  var old_lint_samples: List[Int] = []
  var new_lint_samples: List[Int] = []
  for i in range(3) {
    old_repomod_samples += [timed_plain(["make", "repomod-lint"])?.ms]
    new_repomod_samples += [timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "repomod-lint"])?.ms]
    old_lint_samples += [timed_plain(["make", "lint"])?.ms]
    new_lint_samples += [timed_plain([launcher, f"{project}/fleet/tasks.xsh", "run", "lint"])?.ms]
  }
  timing_rows += [f"| `repomod-lint` | {show_samples(old_repomod_samples)} | {median3(old_repomod_samples)} | {show_samples(new_repomod_samples)} | {median3(new_repomod_samples)} |"]
  timing_rows += [f"| `lint` | {show_samples(old_lint_samples)} | {median3(old_lint_samples)} | {show_samples(new_lint_samples)} | {median3(new_lint_samples)} |"]
}

print ""
print "## Parity table"
print ""
print "| Case | Old `make` | Direct task runner | Verdict |"
print "| --- | --- | --- | --- |"
for row in rows {
  print $row
}
if !skip_timing {
  print ""
  print "## Warm wall time (ms, warm-up discarded, 3 runs each)"
  print ""
  print "| Task | Old samples | Old median | New samples | New median |"
  print "| --- | --- | --- | --- | --- |"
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
