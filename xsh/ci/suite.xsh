##! Select and run isolated, golden-checked benchmark workloads.
use fleet.intent

const tiers = ["edit", "change", "scenario", "full"]

## The frozen golden content and its independently verified native page bytes.
export const golden_sha256 = "1907d23c7e1281c51b11846aa8307e6520ce05d1433182a63a617db7419b5e60"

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
  "index.html": "23a44736d6f7810445830aa3a3dcc286d582ab29b7517355b03a01dc93ea931d",
  "lines.html": "5d54390e53b357c751ff6cdea812ab20dd1ea0d45b54de38ab60feeeacb1a329",
  "migration.html": "fdcf8a7ceb1badc168b57c10ac06bad517aeb70f3a788bc03986a393ed82a86d",
  "outdated.html": "eca3ac36b42199efbf7aa7ad91d3f355a005a212aefb993ec66dba32e45bdba9",
  "packages.html": "19b746ce081163ae284f197e650d1fd2a8a322b20e51acbeb3c273045093d560",
  "progress.html": "cac2e94f11b029919e069063ae2e74ee4c4b1e5d366156af8b309e5282205d22",
  "repos/joshuarli/ctrs/index.html": "a6b70cb4037cfae19981f53aef0115924a724d8cff11223e990c53aa06bffdd9",
  "repos/joshuarli/extensions/index.html": "2954d0829834c9e353e78e3ea4fbfa3bf66eab9d709842a3a2defdec38cd1b81",
  "repos/joshuarli/gh/index.html": "7457e87a38c29501c6663481b8d326266167ba6997cb3a082a32e982a7417be6",
  "repos/joshuarli/img/index.html": "e281d38201f130afac677cbb309ad018a15805919d46e9ac41358f6db0fc9265",
  "repos/joshuarli/kache/index.html": "2470d33c9e152f7177b2aacca01e36fe6defa389e419f1c73acb741d0220df20",
  "repos/joshuarli/lz/index.html": "696ef7cf5983ede47ea5a99c8462187f4e31e3540939d0e98d7cafc1360a04de",
  "repos/joshuarli/mactop/index.html": "3772e9bba9ed463a8b5e10331c3f4c92d39186a279080b84dc155f7e89ae8cb6",
  "repos/joshuarli/pytest-parallel/index.html": "26a2ac40ed9799fb3f648b656ebc381586f23821ce9d97a762bef0d86245e990",
  "repos/joshuarli/syncthing/index.html": "869ab068cdb8eed74f007b87d6148c565f4566b806eea26de315602382290a1e",
  "repos/laputa-systems/doas-rs/index.html": "a774e124033d6c120081199f9fa1755a6ef5202375a3934f18975728f0f97245",
  "repos/laputa-systems/laputa-ui-dashboard/index.html": "ad01e324b9b4dc3cc74c1697c9ee65e25fa810c1ce989f8a7507cbf5db7269e4",
  "repos/laputa-systems/mdevd-rs/index.html": "45f70d32d3aa17a2f368ab3c551bfd9f4d43f0dfc39e0e7e80424143d6654671",
  "repos/laputa-systems/python-build/index.html": "b27ac949c15059f50208ca53aa435cb5877aeb39b67b03c228c7cf82bf0204e1",
  "repos/laputa-systems/rage/index.html": "ce6fc6060ecc66670d8e837c71c5f52853a321364596b636994551c080651ec0",
  "repos/laputa-systems/srv/index.html": "0867f9e3f21c7d0cca7e7ac100925a85890b952ae8ad21282c72afcf436852ad",
  "repos/laputa-systems/ssh-build/index.html": "f89d270890aaf685548b4b9850fb02c12cb4ee77a3f075742157074fd3b14d47",
  "repos/laputa-systems/xsh/index.html": "5b931b222f10f5122ce212329ef3536aad478be8eeb080eaa4064752881395c6",
  "repos/laputa-systems/zzz/index.html": "5709268205303ef0343305bc213007f972785e276ccac992bb355d35582d2cf9",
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
