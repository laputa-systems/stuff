##! Prove Worker readiness and pnpm's use of the locked Node executable.
use check_config
use readiness
use tool_cache

type Object = Map[Str, Any]

proc target_path(root: Path, target: Str) -> Result[Path, Error] {
  let file = root / "../../.github/tools.lock.json"
  let doc = json.read(file)?.require(Object)?
  let tools = doc.get("tools")?.require(Object)?
  let node = tools.get("node")?.require(Object)?
  let assets = node.get("assets")?.require(Object)?
  let asset = assets.get(target)?.require(Object)?
  let digest = asset.get("sha256")?.require(Str)?
  guard let temp = e"RUNNER_TEMP" else { fail "RUNNER_TEMP is not set" }
  Ok(fp"{temp}/laputa-tools/node/{digest}/bin/node")
}

## Run readiness twice and verify the Node process selected by pnpm.
export proc verify(root: Path, capture_interrupts = false) [fs, process, env, time, io, error] -> Result[Unit, Error] {
  let first = readiness.check("dev", root, capture_interrupts:)?
  fail "buildlib check dev failed" unless first.ready
  io.write_stdout(json.encode(first)? + "\n")
  guard let target = first.target.tool_target else { fail "buildlib returned no tool target" }
  let expected = target_path(root, target)?
  let config_file = root / "buildlib.toml"
  let config_before = config_file.read_bytes()?
  let config = check_config.load("dev", root)?
  let selected_lock = if fp"{config.lock}".starts_with(p"/") { fp"{config.lock}" } else { root / config.lock }
  let lock_before = if config.tools.is_empty() { null } else { selected_lock.read_bytes()? }
  let expected_lock = root / "../../.github/tools.lock.json"
  let expected_before = expected_lock.read_bytes()?
  let selected_path = env (config.overrides) {
    if config.tools.is_empty() { e"PATH" ?? "" } else { tool_cache.search_path(config.tools, selected_lock, target)? }
  }?
  let second = readiness.check("dev", root, capture_interrupts:)?
  fail "buildlib exec --require dev failed" unless second.ready
  fail "buildlib configuration changed during readiness checks" unless config_file.read_bytes()? == config_before
  if let contents = lock_before {
    fail "buildlib tool lock changed during readiness checks" unless selected_lock.read_bytes()? == contents
  }
  fail "Worker tool lock changed during readiness checks" unless expected_lock.read_bytes()? == expected_before
  let result = env (config.overrides) {
    env ({PATH: selected_path}) {
      cd (root) { run.capture --text pnpm exec node -p "process.execPath" }
    }?
  }?
  if result.stderr != "" { io.write_stderr(result.stderr) }
  fail f"pnpm exec node failed with exit status {result.status.shell_code()?}" unless result.status.ok
  let actual = result.stdout.trim()
  io.write_stdout(f"pnpm node: {actual}\n")
  fail f"pnpm node does not match {expected}" unless actual == f"{expected}"
  Ok(())
}
