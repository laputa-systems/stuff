##! Offline dependency benchmark control-flow and report fixtures.
use deps_perf as perf
use fleet.intent

test modes_paths_and_native_commands [error] {
  assert perf.modes("both")? == ["cold", "warm"]
  assert perf.modes("warm")? == ["warm"]
  if let Ok(_) = perf.modes("invalid") { fail "invalid mode must fail" }
  let cold = perf.run_paths(p"/tmp/scratch", "cold", 2)?
  assert f"{cold.output}" == "/tmp/scratch/dashboard/cold-2" and cold.cache == p"/tmp/scratch/cache/cold-2"
  assert perf.run_paths(p"/tmp/scratch", "warm", 2)?.cache == null
  assert perf.workflow_argv(p"/bin/xsh", p"/repo", p"/tmp/out") == [
    "/bin/xsh",
    "/repo/xsh/repomod/cli.xsh",
    "deps",
    "render",
    "--status",
    "--output",
    "/tmp/out",
  ]
  assert perf.measure_argv(p"/bin/xsh", p"/repo", "cold", 3) == [
    "/bin/xsh",
    "/repo/xsh/ci/deps_perf_cli.xsh",
    "measure",
    "--mode",
    "cold",
    "--run",
    "3",
  ]
}

test prepares_only_selected_scratch_and_never_warm_cache [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let first = perf.prepare(root, "cold", 1)?
  assert first.cache != null and first.cache.is_dir()?
  first.output.mkdir()
  (first.output / "old.html").write_atomic("old")
  (first.cache / "old.json").write_atomic("old")
  let untouched = perf.prepare(root, "cold", 2)?
  assert untouched.cache != null
  (untouched.cache / "kept").write_atomic("kept")
  let refreshed = perf.prepare(root, "cold", 1)?
  assert ! (refreshed.output.exists() ?? false)
  assert ! ((refreshed.cache ?? root / "missing") / "old.json").exists()?
  assert (untouched.cache / "kept").is_file()?
  assert perf.prepare(root, "warm", 1)?.cache == null
}

test refuses_symlinked_scratch_parent [fs, process, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let outside = root / "outside"
  outside.mkdir()
  (outside / "kept").write_atomic("kept")
  let linked = root / ".work"
  run ln -s $outside $linked
  if let Ok(_) = perf.prepare(root, "cold", 1) { fail "symlinked scratch must fail" }
  assert (outside / "kept").is_file()?
}

test phase_rounding_and_output_use_real_aggregate_values [error] {
  assert perf.seconds(1000500000) == 1.0
  assert perf.seconds(1001500000) == 1.002
  let spans = perf.Phases(load: 1000000000, visibility: 210000000, status: 345000000, render: 678000000)
  let row = perf.phase_record("cold", 1, spans, 31, 9000)
  assert intent.field(row, "total") == 2.233
  assert intent.field(row, "status") == 0.345
  assert "work_ci_status" not in row and "work_checkouts" not in row
  let table = perf.format_records([row], ["mode", "run", "total"], false)?
  assert table == "mode  run  total\ncold  1    2.233\n"
  let encoded = perf.format_records([row], ["mode", "run", "total"], true)?
  let decoded = codec.decode("json", encoded.trim())?.require(intent.Object)?
  assert intent.field(decoded, "pages") == 31 and intent.field(decoded, "bytes") == 9000
  let sample: intent.Object = {mode: "cold", run: 1, total: 1.0, stdout: "café", returncode: 0}
  assert perf.format_records([sample], [], true)? == "{\"mode\": \"cold\", \"returncode\": 0, \"run\": 1, \"stdout\": \"caf\\u00e9\", \"total\": 1.0}\n"
}

test phase_controller_uses_fake_worker_and_isolated_scratch [fs, net, process, env, time, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let fake = root / "fake-xsh"
  fake.write_atomic(
    "#!/bin/sh\nprintf '%s\\n' '{\"mode\":\"fixture\",\"run\":1,\"load\":1.0,\"visibility\":2.0,\"status\":3.0,\"render\":4.0,\"total\":10.0,\"pages\":2,\"bytes\":42}'\n",
  )
  run chmod +x $fake
  let result = perf.execute_using(root, "phases", "both", 1, fake)?
  assert result.exit_code == 0 and result.records.len() == 2
  assert intent.field(result.records[0], "mode") == "fixture" and intent.field(result.records[1], "pages") == 2
  assert (root / ".work/tmp/deps-perf/cache/cold-1").is_dir()?
  assert ! (root / ".work/tmp/deps-perf/cache/warm-1").exists()?
  fake.write_atomic("#!/bin/sh\nprintf 'fixture failure\\n' >&2\nexit 7\n")
  run chmod +x $fake
  let failure = perf.execute_using(root, "phases", "cold", 1, fake)?
  assert failure.exit_code == 7 and "fixture failure" in failure.stderr and failure.records.is_empty()
}

test cli_dry_zero_runs_and_invalid_mode [fs, process, env, error] { |ctx|
  let cli = ctx.file.parent() / "deps_perf_cli.xsh"
  let runtime = ctx.xsh_bin
  let table = run.capture --text $runtime $cli phases --mode both --runs 0
  assert table.status.ok and table.stdout == "mode  run  total  load  visibility  status  render\n"
  let json_empty = run.capture --text $runtime $cli workflow --runs 0 --json
  assert json_empty.status.ok and json_empty.stdout == ""
  let invalid = run.capture --text $runtime $cli workflow --mode wrong --runs 0
  assert ! invalid.status.ok and "invalid benchmark mode: wrong" in invalid.stderr
}
