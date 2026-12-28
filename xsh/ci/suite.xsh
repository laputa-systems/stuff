##! Select and run isolated, golden-checked benchmark workloads.
use fleet.intent

const tiers = ["edit", "change", "scenario", "full"]

## The frozen golden content and its independently verified native page bytes.
export const golden_sha256 = "b6009a72d03f4260f53ab15d27c985fbc076e24e741f7d97fed1e506e7ab458b"

## SHA-256 of each page from a native preview verified against golden.json.
export const page_sha256: Map[Str, Str] = {
  "alignment.html": "77118f0f26e8573a2a7c11e6a99901c337db07d97a7c5db5f8823394520d7cc8",
  "campaigns.html": "ab25f143cebceb0650becc8f14c04309eabd806f4d454378a8fab45c3ced97c8",
  "changes.html": "c43ba9bd02dba7df292e3842c74d5a02627d1b03ce3844c010e32e93f85c228c",
  "choices.html": "09e96f9e147cbd7d9119b55cca1e46e8606cd148f7c875eb75d4e535088ff99a",
  "ci.html": "0a8c23b47be62bd6572b5afb4a7fa2f95a36158623b35102dbd1d3831faad200",
  "convergence.html": "1de36f414a35fffe1689010370d5f9253e113d58c697179a09603041cd082575",
  "coverage.html": "cbc66d6e8b4f8e1afd30e3cddf642f8651cf95478f6077a4bab8c4c494adaf0a",
  "eras.html": "96873aa69e13ef2289fd279a8f58906bca94516b5611fbf6722ab4ac08bf3e6c",
  "explore.html": "e87e4ec2701195ec8d20133a4145e664c364c162fe8fd982a3333d4f27575282",
  "index.html": "27b34328f7e6770607275f5940ec77ea0bd8e66419faa02f28dffc5faae2d315",
  "licenses.html": "21554c8180b7f3b57bb238fedc6222ca7fa0e25d784c497bb06898e583b53930",
  "lines.html": "ec3d67da2cdf5f4e7f2cbfbee7086e6cded81a1fae8e7179310fecac7701f8f8",
  "migration.html": "2a7c872d2c297987018b17f652a9ab0bfeabe920f64a963ec92d220483cd5293",
  "outdated.html": "2e5077ac75b41efcbd98d0903fa4e0f57ebcf493a2a1b054f8315dc1a2056d71",
  "packages.html": "5b1b838b733e34ecc4ea2620ef745ac99f9009684ca9df654cef9d28573cb4f5",
  "progress.html": "f6ae203eb937eb2c31043b3da6a30fd85e2ffa49b97c59e23aa3a9bcce876020",
  "repos/joshuarli/ctrs/index.html": "cf1b35060f76482eb9dd1b588a4063bab76f0ed5e0746eb87b882272a396171b",
  "repos/joshuarli/extensions/index.html": "10b0540003930d9c7e0337394c5ead61b651a490380483bcf91220187a1d5d09",
  "repos/joshuarli/gh/index.html": "e6c04ba6c9dc14262127a877f9f36250d9d57ea569eed6117a09cb95e2539953",
  "repos/joshuarli/img/index.html": "c9e00b7f3871227cb8ae524231f22ad01e7d20bd98dc38f424db3a507938d2b1",
  "repos/joshuarli/kache/index.html": "21ea27cab45aa81143eb789ca0a0556f7dfdbfaa80beb5c6bad7175a516e9ba3",
  "repos/joshuarli/lz/index.html": "df97fd0cba1858210b1a58e9d20fb79899196ea16db1ec78b812d7abf5a09163",
  "repos/joshuarli/mactop/index.html": "61c1d42f8e80c33e667755027ba56b8447cc4ae40c5db90a93d2a44275eea5cc",
  "repos/joshuarli/pytest-parallel/index.html": "0142924d06a25c2c6ece5e2a6a627e6db6c50fbd91e1d04ca774aa6a629288c7",
  "repos/joshuarli/syncthing/index.html": "3500d23cd95ab45897765f9939a765dd39bea9614acb67a1d3284206d8d3b5a9",
  "repos/laputa-systems/doas-rs/index.html": "35c822ed9960985889fe2c3477c4e4e5f31f32e59949b15fe1d61389b12d133f",
  "repos/laputa-systems/laputa-ui-dashboard/index.html": "5635582a8f81041bc7025bbd5f0cd252954b775ef02826447c274338e774a456",
  "repos/laputa-systems/mdevd-rs/index.html": "3fe4e5493c0b715968718c2719cc3b5a12ab8392e4313da421044077fdfae1e4",
  "repos/laputa-systems/python-build/index.html": "4e8e15744aee6597160f348a6f0622b1f13b4e964c7a4a3fc6d1b5ca3e93437c",
  "repos/laputa-systems/rage/index.html": "d2cd255c4b25a94cfb3a35e3a0bf6df305064230b405e23473d17459e726baa9",
  "repos/laputa-systems/srv/index.html": "b806d17417c392a8ed11c86898851f47098183edd4577a83ef7fe294c4be06c2",
  "repos/laputa-systems/ssh-build/index.html": "32a72f8e6e6f8d5cebc169b4f069b15f75a07c9006eed0adfec209903701b63a",
  "repos/laputa-systems/xsh/index.html": "5030fda0e82f0555b427eb191393e63054ef77ff89f8a6ab9176a3b73f568fe1",
  "repos/laputa-systems/zzz/index.html": "a7f0ac6bf5ae3e5dbfb0574ef93cfdd4dc62401b8e00ace930f5b62e4f139a7d",
  "repositories.html": "ae82dd2e33b1438c210260faba698e608f1bec859f16de28bed9a8f69195f63c",
  "security.html": "b80fc39c24acd69133f3a899a2695588fd692d987b6d6f31bfcc8480ca827939",
  "stack.html": "8b0dbdb2733dcc79c85c657c001451519d41dbaf3807625de3e36cb66c49ac18",
  "tiers.html": "4a8887026521b3f7b657c0338323532afc3c9f2145da2561b0ef369407e5792d",
  "todo.html": "72718b8c500f0ef6655b0a44455ea09c7b746505c6ca11ed604c6d168fe6447b",
  "weight.html": "05dc3d1d32f8f6775e7e5354fe9c571832e2a273e1c1f52f977b71b920dc83d9",
  "world.html": "c5c710f4ad4b77d4de08283a5c73ae08aa9bcfecd78a1c2ba55ecd018d614df3",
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
