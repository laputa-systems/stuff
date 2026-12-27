##! Select and run isolated, golden-checked benchmark workloads.
use fleet.intent

const tiers = ["edit", "change", "scenario", "full"]

## The frozen golden content and its independently verified native page bytes.
export const golden_sha256 = "a6147ab67201073821aca693baf63eab6dd579c4251c9fb3dc1ce2cace272a5b"

## SHA-256 of each page from a native preview verified against golden.json.
export const page_sha256: Map[Str, Str] = {
  "alignment.html": "c18a183854ad8034d8711029dea492f786556ea8aa3f5fc875b85cee730158da",
  "campaigns.html": "a68cbc1359721a0b37407709ae7b2eaf706b4276cafc6ac910f52e7f6b618f35",
  "changes.html": "3b07db0ec82e01da2ab94cab6a4cabaac986dda48e8c13606d1e2d2db1944aaa",
  "choices.html": "b19526d5a80cb9deacd4b36096ae0e1098ea1f36b659b4100ce87204840accbf",
  "ci.html": "88ae9e28a5a8957228098ca4114530f84a9e6b5763c873d4f5e36dd00343b968",
  "coverage.html": "2f3169d7fee847b54b949d749191d1cee3ee967c8ba996e0de29eb3cd006bbc3",
  "eras.html": "91bdc68533f4a5d8c3fdd20777cbeba2eaf576971e80e329513372d03c71d30b",
  "explore.html": "41e905c2c72fe16afca5aef95336c44d66a37b839e851767726fce61788a4e11",
  "index.html": "aeca542140bffe6b02df7f9c11bebf03c3a0e50a6ebf3af03f5fd7c0b01b2a82",
  "lines.html": "6809bb6faf27e150fdb4a967c6bd9e0d79344e826c3bc67833faee0e8b90922d",
  "migration.html": "fdcf8a7ceb1badc168b57c10ac06bad517aeb70f3a788bc03986a393ed82a86d",
  "outdated.html": "eca3ac36b42199efbf7aa7ad91d3f355a005a212aefb993ec66dba32e45bdba9",
  "packages.html": "19b746ce081163ae284f197e650d1fd2a8a322b20e51acbeb3c273045093d560",
  "progress.html": "aafd630824e29492ab262462af0217b400ec7d0c7a91a3dfd76ebe41c7dfd59f",
  "repos/joshuarli/ctrs/index.html": "4d551766929d842ecdc06711e6852f153870d007db28dfa5049c25fe00673607",
  "repos/joshuarli/extensions/index.html": "d6abd3e2a329a3599a39d5c2fc08cfe2addc321838d4308df88c2f22e314db06",
  "repos/joshuarli/gh/index.html": "44bc6a6b6669ff6b258d9a3d036335a4022209acdb0c6317936580e3e4e908e3",
  "repos/joshuarli/img/index.html": "09da7c2e09dfbbf0568a51b949ba6a771ae18dc116488b83e8ea0b79aa36a37d",
  "repos/joshuarli/kache/index.html": "ce8a3a20701998f13f49a895e66f9b4a0dd269328fac4f0abf2e6e7e839cd944",
  "repos/joshuarli/lz/index.html": "d432f34c3e549a81655aaa04917a5b5561b1299395c45ca3bec76eb02c2c9873",
  "repos/joshuarli/mactop/index.html": "b590b89e7cf4eac9d79b1a4295ce1163d552a049a16268c905b722ac1c8fe2aa",
  "repos/joshuarli/pytest-parallel/index.html": "e86d8fa8ba52bd78e5a86e836b23c2c2f5f6de1a40713e75bf708672e00a0d4e",
  "repos/joshuarli/syncthing/index.html": "c72f922f09e9f1e68ddd6d53dd9309f25d08e5c15c63561121ec3b82a8ba5391",
  "repos/laputa-systems/doas-rs/index.html": "578e8f864808c66a907d6e7f2caf83a54b9802f006d0f879e80f465aa7526a6b",
  "repos/laputa-systems/laputa-ui-dashboard/index.html": "1d3dfee6e5f53f6151cd3697dce10a24f6e1672cd1a250729305220bc45daa2c",
  "repos/laputa-systems/mdevd-rs/index.html": "58e57ec6479dc423571089d7c71a3e026f6a4905812967cd5ae23f25a1b37a25",
  "repos/laputa-systems/python-build/index.html": "b7daa983c9bf6cd1e6e88bce1154bbc25e10065dad0a5e546256ac28fefca5c0",
  "repos/laputa-systems/rage/index.html": "ad7490601a18cc3f5aad488718b8a2e1e62d177f60fe668a93b21350092ff559",
  "repos/laputa-systems/srv/index.html": "239f4be108f20f286fb147901ae5d07d9d735d27021ed0cbd23cac626c3e42e1",
  "repos/laputa-systems/ssh-build/index.html": "5aac25af488dd713ce7862dc49cfbce61baf0078c0c9a01f24f8f87633a2437f",
  "repos/laputa-systems/xsh/index.html": "eafeef5d964dfa4f0d2f16cb6f22b759bc3c8a38fe42195828fb66870baef8b9",
  "repos/laputa-systems/zzz/index.html": "3f25b0f96c86724ff2ada32fef1d87b76d3ea315d93539ec777052b4c086dadf",
  "repositories.html": "bb573a14ec342265a7811be307b705ae11ca3b12e9941bc5e5fa6d884e82bff3",
  "security.html": "ddf2fdde69e3d2caea51fc7b1faee413e383444aa4ace3efced7b750bb35d503",
  "stack.html": "c959c33d714c5cda05b6f7447ae1a2f0a6c1776f7b02393eacec5e158ec0cf02",
  "tiers.html": "e57b1f1b7152bcea70ca97f0af0a370222a49a55b8d9c66bcc9d0a8e19a25b58",
  "todo.html": "75d5a916823a90393b192a684ccc20b3542c35c10789726528bffed1d0ca49a9",
  "weight.html": "bd40a01f53846795546f70061efe3f67353ec37cc86cb3fb6c7fa242b4f72a5c",
  "world.html": "c74b8e85f6b2c3360091f81d0b1e831c462b4cb6c0729dfbc6e0d294a58261df",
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

      for name in ["app.css", "app.js", "weight.js", "stack.js", "atlas.js", "atlas.css"] {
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
