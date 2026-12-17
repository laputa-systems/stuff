##! Offline Worker readiness using fake pnpm and a disposable locked Node cache.
use tool_cache
use worker_readiness

const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const fake = r"""#!/bin/sh
set -eu
[ "${MARKER:-}" = 'project-override' ] || exit 81
if [ "$1" = check ]; then
  printf x >> "$TRACE"
  if [ "${FAIL_SECOND:-}" = yes ] && [ "$(wc -c < "$TRACE")" -ge 2 ]; then exit 42; fi
  if [ "${CHANGE_SECOND:-}" = yes ] && [ "$(wc -c < "$TRACE")" -ge 2 ]; then sed -i "s/MARKER = 'project-override'/MARKER = 'changed'/" buildlib.toml; fi
  if [ "${CHANGE_SECOND:-}" = lock ] && [ "$(wc -c < "$TRACE")" -ge 2 ]; then printf '{}' > ../../.github/tools.lock.json; fi
  exit 0
fi
[ "$*" = 'exec node -p process.execPath' ] || exit 82
printf e >> "$TRACE"
if [ -n "${OVERRIDE_NODE:-}" ]; then printf '%s\n' "$OVERRIDE_NODE"; else command -v node; fi
"""

type Fixture = {base: Path, root: Path, bin: Path, trace: Path}
proc write(root: Path, relative: Str, source: Str, executable = false) {
  let file = root / relative
  file.parent().mkdir()
  if executable { file.write(source, mode: 0o755) } else { file.write(source) }
}
proc fixture(base: Path) -> Result[Fixture, Error] {
  let root = base / "repo/crates/stuff-worker"
  root.mkdir()
  let bin = base / "bin"
  write(base, "bin/pnpm", fake, executable: true)
  write(base, f"cache/laputa-tools/node/{digest}/bin/node", "#!/bin/sh\nexit 0\n", executable: true)
  guard let target = tool_cache.native_target()? else { fail "no native tool target" }
  let lock = {schema: 1, tools: {node: {product: "node", repository: "laputa-systems/node-build", tag: "release-fixture", version: "1.0.0", assets: {[target]: {name: f"node-1.0.0-{target}.tar.xz", size: 1, sha256: digest}}}}}
  write(base, "repo/.github/tools.lock.json", json.encode(lock)?)
  write(root, "buildlib.toml", "[project]\ntools = ['node']\nlock = '../../.github/tools.lock.json'\n[project.env]\nMARKER = 'project-override'\n[profiles.dev]\nchecks = ['probe']\n[checks.probe]\ncommand = ['pnpm', 'check']\n")
  Ok({base, root, bin, trace: base / "trace"})
}
proc verify(item: Fixture, override: Str, fail_second: Str, change_second: Str) {
  let vars = {PATH: f"{item.bin}:/usr/bin:/bin", RUNNER_TEMP: f"{item.base / "cache"}", XDG_CACHE_HOME: f"{item.base / "cache"}", TRACE: f"{item.trace}", OVERRIDE_NODE: override, FAIL_SECOND: fail_second, CHANGE_SECOND: change_second}
  env (vars) { worker_readiness.verify(item.root) }
}

test selected_locked_node_runs_two_readiness_checks [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  verify(item, "", "", "")
  assert item.trace.read_text()? == "xxe"
}

test mismatched_node_is_reported [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  let result = verify(item, "/tmp/unexpected/node", "", "")
  assert result is Err(_)
  if let Err(problem) = result { assert "pnpm node does not match" in problem.message }
  assert item.trace.read_text()? == "xxe"
}

test second_readiness_failure_does_not_execute_pnpm_node [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  let result = verify(item, "", "yes", "")
  assert result is Err(_)
  if let Err(problem) = result { assert "exec --require dev failed" in problem.message }
  assert item.trace.read_text()? == "xx"
}

test retains_prepared_environment_when_config_changes [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  verify(item, "", "", "yes")
  assert item.trace.read_text()? == "xxe"
  assert "MARKER = 'changed'" in (item.root / "buildlib.toml").read_text()?
}

test first_readiness_failure_never_runs_the_child [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  (item.base / f"cache/laputa-tools/node/{digest}/bin/node").remove()
  let result = verify(item, "", "", "")
  assert result is Err(_)
  assert !(item.trace.exists() ?? false)
}

test retains_prepared_environment_when_lock_changes [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  verify(item, "", "", "lock")
  assert item.trace.read_text()? == "xxe"
  assert (item.root / "../../.github/tools.lock.json").read_text()? == "{}"
}

test cli_returns_success_and_reports_mismatch [fs, process, env, time, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  let runtime = process.which("xsh")?.parent().display()
  let program = (ctx.file.parent() / "worker_readiness_cli.xsh").resolve()?
  let vars = {PATH: f"{item.bin}:{runtime}:/usr/bin:/bin", RUNNER_TEMP: f"{item.base / "cache"}", XDG_CACHE_HOME: f"{item.base / "cache"}", TRACE: f"{item.trace}", OVERRIDE_NODE: "", FAIL_SECOND: "", CHANGE_SECOND: ""}
  let first = env (vars) { cd (item.root) { run.capture --text xsh $program }? }?
  assert first.status.ok and "\"ready\":true" in first.stdout and "pnpm node:" in first.stdout
  assert item.trace.read_text()? == "xxe"
  let wrong = env ({...vars, OVERRIDE_NODE: "/other/node"}) { cd (item.root) { run.capture --text xsh $program }? }?
  assert !wrong.status.ok and "pnpm node: /other/node" in wrong.stdout and "pnpm node does not match" in wrong.stderr
}

test project_cache_override_applies_to_both_checks_and_child [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  let file = item.root / "buildlib.toml"
  let source = file.read_text()?
  file.write(source.replace("MARKER = 'project-override'", with: f"MARKER = 'project-override'\nXDG_CACHE_HOME = '{item.base / "cache"}'"))
  let vars = {PATH: f"{item.bin}:/usr/bin:/bin", RUNNER_TEMP: f"{item.base / "cache"}", XDG_CACHE_HOME: f"{item.base / "wrong-cache"}", TRACE: f"{item.trace}", OVERRIDE_NODE: "", FAIL_SECOND: "", CHANGE_SECOND: ""}
  env (vars) { worker_readiness.verify(item.root) }
  assert item.trace.read_text()? == "xxe"
}

test missing_runner_temp_stops_after_first_check [fs, process, env, time, io, error] { |ctx|
  let item = fixture(ctx.temp_root)?
  let runtime = process.which("xsh")?.parent().display()
  let program = (ctx.file.parent() / "worker_readiness_cli.xsh").resolve()?
  let vars = {PATH: f"{item.bin}:{runtime}:/usr/bin:/bin", XDG_CACHE_HOME: f"{item.base / "cache"}", TRACE: f"{item.trace}", OVERRIDE_NODE: "", FAIL_SECOND: "", CHANGE_SECOND: ""}
  let result = env (vars) { cd (item.root) { run.capture --text env -u RUNNER_TEMP xsh $program }? }?
  assert !result.status.ok and "RUNNER_TEMP is not set" in result.stderr
  assert item.trace.read_text()? == "x"
}
