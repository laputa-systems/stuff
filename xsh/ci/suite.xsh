##! Select and run isolated, golden-checked benchmark workloads.
use fleet.intent

const tiers = ["edit", "change", "scenario", "full"]

## The frozen golden content and its independently verified native page bytes.
export const golden_sha256 = "0ba3b2593440c65f730d41c26035b68e7cc267a1635fc28332ee881784117edd"

## SHA-256 of each page from a native preview verified against golden.json.
export const page_sha256: Map[Str, Str] = {
  "alignment.html": "1ad868cb27ed90ca7178c708bbfde91a70c3ce1a4861685c505abfce6d382be2",
  "changes.html": "6ca555b8cedb2c4dd3997805f73476cdb86d3fe914aec1ea17aa1dd8c5f7c000",
  "choices.html": "3477fa08fba512db20a13b1bcea7724efd2c0f9e25f986043abb4556a18f7a74",
  "coverage.html": "793df7ee1fba41fae258d4f21e0a3245950023b7386e821e055008ac6edd6478",
  "explore.html": "299442f478438c8f7704f7f432ed606b30defcaf086126fdae5fb01833da3fb8",
  "index.html": "679b96d6116ebe0cbab39100a2fdfd421dd11c66adb751efd7133caf64f4ebe4",
  "lines.html": "f3c0c318863749ae45ae5e3f541589bf91129297586db0e42bae4676ceafa184",
  "outdated.html": "c4609bb0da00d6f8c4d522359b5cb5e5778fba976daf0a41203a9d8bfd7d60a6",
  "packages.html": "94d236d4ab8a5e9f7ea53216ec99c9d7eab9866395dc084751e3574f913e07ec",
  "repos/joshuarli/ctrs/index.html": "febc309a8943b800a000d973c4839f2a50030220e7ee5aef4cdebe3f09352db4",
  "repos/joshuarli/extensions/index.html": "a5b1febc2999616abd9352127e5dadeb530cd9110343dd673bd3516bfe2e4450",
  "repos/joshuarli/gh/index.html": "99ca6b290e378c7a6ae9699a4800560038b4538438c8e426819c9083ab311f1f",
  "repos/joshuarli/img/index.html": "aa92a090caec757bfe937e772aa843e0052249430ef2a39324d959ae3afddc44",
  "repos/joshuarli/kache/index.html": "d1500dacf95e5b359e6d06c39b6c46d33d44b2bdd9a2a42a3e1599de24d79975",
  "repos/joshuarli/lz/index.html": "352020165e687f3d2e65e017e463ba799c1c6d433534cee23c23ff5fe477821d",
  "repos/joshuarli/mactop/index.html": "e2394ecf4fb5f54027a071a44c4dc0ef95cf440cf2ff1bd7b10f6614e795bbed",
  "repos/joshuarli/pytest-parallel/index.html": "9a59d29c277e8fcb754c947f6cedc541ff1a70eb1f025d994702cf0e8a617d19",
  "repos/joshuarli/syncthing/index.html": "0585bd3c8de695a0f353e26c3f16cc3d74408f40066a720e39aebe8473f10e80",
  "repos/laputa-systems/doas-rs/index.html": "95d628829a00add124486c5ae47933c8416d7833028032c4c36caf766d5c23f6",
  "repos/laputa-systems/laputa-ui-dashboard/index.html": "1f5ab07490190cda529eb37d401a05f2ed1b238b39faaf5d5f6e813f6eb8ccbb",
  "repos/laputa-systems/mdevd-rs/index.html": "80192062f218eeed31d14dc423d0ce266dbd8543d1daa7c29ac029697f7488fb",
  "repos/laputa-systems/python-build/index.html": "397dfdbf19276b078de7d5a567bf73893c7dff736f506a2e0bcc633ebf7d3d36",
  "repos/laputa-systems/rage/index.html": "3be7471fb93bb8e5045713b15f6d0a5cf0c4e09c5b05acda95cf33a4198f4781",
  "repos/laputa-systems/srv/index.html": "e36257170f6bbf8ecb9c7cdb84f7c3b42260c8eae93ed07912b46655c5c20d4f",
  "repos/laputa-systems/ssh-build/index.html": "6ff8843d576a3259f6d26155bbee2ed75e4aa2d227c7512710e77a4fcd9186d5",
  "repos/laputa-systems/xsh/index.html": "a7334a5ee2a6cb5521a0ba413f93bad799caf95e552734c41f0bc7902f024639",
  "repos/laputa-systems/zzz/index.html": "e923f1fefe1fdd27ee0d2552211b1c763d214a7d70bb7558cd3d79543489a406",
  "repositories.html": "e36e70c12e293227c05cf9e63a23677258aea3c66ea50f50b2c96d3ac204d625",
  "security.html": "aa997179efe61ccc5dce12ca533dae852c290beef6d8390ce337c179b7cb252a",
  "weight.html": "eee0ac7f73492954c4c1e719b13f95f00d9ad2582ae252cfbf2d7a222ae77aad",
  "world.html": "2d2bb60034911d7c65ceb2aa348e7378149063348c9d0a53848d4e557eb15ef8",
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

      for name in ["app.css", "app.js", "weight.js", "atlas.js", "atlas.css"] {
        yield f"repomod/dependencies/assets/{name}"
      }

      yield @[
        "xsh/repomod/preview.xsh",
        "tests/fixtures/dashboard/golden.json",
        "tests/fixtures/dashboard/meta.json",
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
