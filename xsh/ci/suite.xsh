##! Select and run isolated, golden-checked benchmark workloads.
use fleet.intent

const tiers = ["edit", "change", "scenario", "full"]

## The frozen golden content and its independently verified native page bytes.
export const golden_sha256 = "9242dc03372313e51d8aeb5a69bd2dbc48c159994a359f8bf03461e79d43f556"

## SHA-256 of each page from a native preview verified against golden.json.
export const page_sha256: Map[Str, Str] = {
  "alignment.html": "199ccd448b61bbacf3d8030d78d3937b3e75a8e1912010237d021e1d844623be",
  "campaigns.html": "cb17b20c46b8286027ee156659781ea5cb8d469aafc91e3bd9915ae6b624d9af",
  "changes.html": "d6a660c0bcdad5205041ed16adc6997f99469733106a836bc031a7eecb2ba979",
  "choices.html": "867c3b7d578e8f46f72acd2ad4f2ddbc87d27e02e21c260fea638bb73b2ed0d3",
  "ci.html": "5e49726bbfe30290aca0413ccac279cd288f75a3441afb8f97fd63dd64778bc3",
  "coverage.html": "aa956557c27b7e5369979f1cc83b0500b6c96c04268cbf0057915ad8e802ef62",
  "eras.html": "a032cc3dc478e42c56d71e8ae120a9d3e45f414860ce8dee3776c4347c51c1c1",
  "explore.html": "eb4e111df21b2f98be40dc9dd117edc10de5a5c4e5411bd73286abe7cbd62b0b",
  "index.html": "bd671f7937d4d43eb5943d33f75b9119fbbd791aeb3442eecfed3f90147408af",
  "licenses.html": "a1f848a8fea6fdca0d66d18a0fcab88d8fceef338bc52bfed5d2e5173c35e9da",
  "lines.html": "9a182569a7c97c4a001d88de140c34d7a53ffaf4300972ea171d95285c945b52",
  "migration.html": "505b17c9658951e1fc768591025d3dc209d454c94792b08fd99b79e7a9bf5db8",
  "outdated.html": "e9a9a686930f1a1965667f64b2c35e9dd627f587388368d6126f0306e8c73a64",
  "packages.html": "c8e3659309be1bf616cdb8f418b98c7eca63f71b30d5bb6c988b9920a4a24cd5",
  "progress.html": "4ca8786387823057e4e8a5a078e5d17058847af77c56c1b3ab344122260c067e",
  "repos/joshuarli/ctrs/index.html": "cc076a8467c149ecf705a7f67f9dda67addcb0e2c730d31783fb6afabbd05f59",
  "repos/joshuarli/extensions/index.html": "ea7b32e37da92c913a3926fe4b86974b63218ce5aa957ab2ec8f044f59529d83",
  "repos/joshuarli/gh/index.html": "aa8ceb068957e159f9e0388c10a195767e04e977168efa38f28dd5e1dd498343",
  "repos/joshuarli/img/index.html": "40e3d6800bb35c58f7579623259b4113528e97170c92e404d7240c357b4b9737",
  "repos/joshuarli/kache/index.html": "2fb5455f9240ffe46da9eab56f8a9e3d3b726d4c83995b8977e9e3d953cc384a",
  "repos/joshuarli/lz/index.html": "c63f8a3ad23d682864e0dc1983c500ef936b0afc4566815e03c20a3032bfb8fe",
  "repos/joshuarli/mactop/index.html": "a8e39cf1ebc24441a8734ecc88a0037f339296c0236c9a6e3db816d7a74439c4",
  "repos/joshuarli/pytest-parallel/index.html": "860cf37dc559a98bb28c6b1d8557e2c9d5faacea370d1e10e0f5895c029382a2",
  "repos/joshuarli/syncthing/index.html": "48613faf67ec8df268f1b0f266679412fe1e31e691d19176c2b6e470ef85aae1",
  "repos/laputa-systems/doas-rs/index.html": "aac072e2c2c96cc7b84a66887f7e0598e7e1417ea0e5f95ba8dbe07bcb450eed",
  "repos/laputa-systems/laputa-ui-dashboard/index.html": "16c42235117baa92e5f851140e431cf34d11f5c223a7fc494243451c40ccd7d7",
  "repos/laputa-systems/mdevd-rs/index.html": "0f57654254b8737a9aadc4df0fcebc4cf14a01fb02a72764f2943edaa8a7ac50",
  "repos/laputa-systems/python-build/index.html": "0657a3de2f2f52a2c6560b7927ad059c76aa098218defad285733dfa3be4fa83",
  "repos/laputa-systems/rage/index.html": "4e3ddd2d8b7371245ff64298a73509ca0753ed44b81e7637b0fb022f116be386",
  "repos/laputa-systems/srv/index.html": "d6b5d61c65f78562a839b6caf8b2e661b6efd690d79388f233653dd4ab26a3d4",
  "repos/laputa-systems/ssh-build/index.html": "90e03e3685072f597a18566e6e73b60aa8c889ef8b029a802403a0fdeae1668a",
  "repos/laputa-systems/xsh/index.html": "d965cd70ec585e88d31e039714a4f58c42e1f84e5f229d1c1217ded99daf1715",
  "repos/laputa-systems/zzz/index.html": "8b3ff618c02587b6b08361f8fcdc4cdb344e2172df3c7b5d4d2e03c92b7153e8",
  "repositories.html": "e86a70b3929634148cf84ddd7ad72c4ac3f87a74a33ecb9613c7c07bb7bcaa59",
  "security.html": "c34ddde8545dca7ef7d07c6a4c7744d7b64736c935e51085f8040e846dfb56b4",
  "stack.html": "592509f7b28907a5b0ab296ae3164c1259aee710457870ea0ca18ffa2f9f14d5",
  "tiers.html": "fc3cc064d81c45721a5978322f12684b26cfdf8f6830bd9bb00e22b40412a5a6",
  "todo.html": "e76e030c899a297bf5d3262576057c4759cd7c75342807cbcb4c20ae9fa9f7df",
  "weight.html": "cd76cb7b96199a25794657c44ebf8126076676c2fdd7cdc1eab818e3b0a0083c",
  "world.html": "e778cef731582fd3ff693b470181beb343f402e02a511b8b7e54cb5743f716db",
}

## Return the ordered workloads enabled by the requested tier and filter.
export pure select(tier: Str, workload: Str, allow_full: Bool) -> Result[List[Str], Error] {
  fail f"unknown tier: {tier}" when tier not in tiers
  fail "full tier requires ALLOW_FULL=1" when tier == "full" and ! allow_full
  fail f"unknown workload: {workload}" when workload != "" and workload not in ["selection", "preview-render"]
  var selected = ["selection"]
  if tier != "edit" { selected += ["preview-render"] }
  if workload != "" { selected = [name for name in selected if name == workload] }
  fail "empty workload selection" when selected.is_empty()
  Ok(selected)
}

proc is_file(file: Path) -> Bool {
  guard let resolved = file.resolve() else { return false }
  resolved.is_file() ?? false
}

## Confirm tracked workload inputs exist before starting any workload.
export proc preflight(root: Path, selected: List[Str]) [fs, process, env, error] -> Result[Unit, Error] {
  let paths: List[Str] = collect {
    yield "xsh/ci/suite_test.xsh" when "selection" in selected
    if "preview-render" in selected {
      for name in ["styles.css", "tokens.css", "layout.css", "data.css"] {
        yield f"crates/stuff-catalog/assets/ui-dashboard/{name}"
      }

      for name in ["app.css", "app.js", "lines.js", "weight.js", "stack.js", "atlas.js", "atlas.css"] {
        yield f"repomod/dependencies/assets/{name}"
      }

      yield @[
        "xsh/repomod/preview.xsh",
        "tests/fixtures/dashboard/golden.json",
        "tests/fixtures/dashboard/meta.json",
        "tests/fixtures/dashboard/fleet.json",
        "tests/fixtures/dashboard/fleet/catalog.toml",
        "tests/fixtures/dashboard/status.json",
        "tests/fixtures/dashboard/enrichment.json",
        "tests/fixtures/dashboard/inventory/index.json",
        "tests/fixtures/dashboard/loc/index.json",
      ]
    }
  }
  let missing = [f"{root / name}" for name in paths if ! is_file(root / name)]
  fail f"missing inputs for {selected.join(", ")}: {missing.join(", ")}; restore tracked fixtures" unless missing.is_empty()
  if "selection" in selected { guard let _ = process.which("xsht") else { fail "selection needs xsht on PATH" } }
  Ok(())
}

## Verify the exact generated HTML page set and SHA-256 bytes.
export proc verify_pages(output: Path, expected: Map[Str, Str]) [fs, error] -> Result[Unit, Error] {
  let entries = fs.walk(output, gitignore: false, hidden: true)? |> collect()
  var seen: Set[Str] = set.from([])
  for entry in entries {
    continue unless entry.name.ends_with(".html")
    let relative = f"{entry.path.relative_to(output)}"
    fail f"preview has unexpected page: {relative}" unless relative in expected
    fail f"preview page is not a regular file: {relative}" unless entry.kind == "file"
    let digest = hash.sha256(entry.path)?
    fail f"preview page differs from golden-verified bytes: {relative}" unless digest.hex() == expected[relative]
    seen = seen.add(relative)
  }

  let missing = [name for name in intent.sorted(expected.keys()) if name not in seen]
  fail f"preview is missing pages: {missing.join(", ")}" unless missing.is_empty()
  Ok(())
}

## Verify the pinned golden and the independently verified native page bytes.
export proc verify_preview(root: Path, output: Path) [fs, error] -> Result[Unit, Error] {
  let digest = hash.sha256(root / "tests/fixtures/dashboard/golden.json")?
  fail "preview golden.json changed; refresh the independently verified page digests" unless digest.hex() == golden_sha256
  verify_pages(output, page_sha256)
}

## Execute the native selection tests and reject a zero-test discovery.
export proc run_selection() [process, env, error, io] -> Result[Unit, Error] {
  guard let executable = process.which("xsht") else { fail "selection needs xsht on PATH" }
  let result = run.capture --text $executable test xsh/ci/suite_test.xsh
  let count = rx"(?m)^running ([0-9]+) tests?\s*$".captures(result.stdout)
  fail "selection tests did not run" when count.is_empty() or count[1] as Int == 0
  let detail = if result.stderr.trim() == "" { result.stdout.trim() } else { result.stderr.trim() }
  fail f"selection tests failed: {detail}" unless result.status.ok
  print $result.stdout
  Ok(())
}

## Render the frozen native preview in a child and measure its process usage.
export proc run_preview(root: Path) [fs, process, env, time, error, io] -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let output = base / "dashboard"
  let stdout = base / "preview.stdout"
  let stderr = base / "preview.stderr"
  let runtime = applet.current_exe()?
  let script = root / "xsh/repomod/preview.xsh"
  let command = process.command_argv(
    runtime,
    [f"{runtime}", f"{script}", "--out", f"{output}"],
    cwd: root,
    stdout:,
    stderr:,
  )
  let measured = time.measure(command, quiet: true)?
  if ! measured.status.ok {
    let detail = stderr.read_text() ?? ""
    fail f"preview render failed: {detail.trim()}"
  }

  verify_preview(root, output)
  let usage = measured.status.usage()?
  print "preview-render: golden content check passed"
  let report = {
    workload: "preview-render",
    wall_seconds: measured.wall_ns.float() / 1000000000.0,
    cpu_seconds: (measured.user_ns + measured.system_ns).float() / 1000000000.0,
    peak_rss_raw: usage.max_rss_bytes,
    peak_rss_unit: "bytes",
    timing_validity: "operability only; no performance verdict; includes child interpreter startup; Linux peak RSS may include parent high-water mark",
  }
  print (codec.encode("json", report)?)
  Ok(())
}
