##! Offline Alpine fill planning, resolution and archive fixtures.
use alpine_fill as fill
use alpine_manifest as manifest

pure pin(name: Str, version: Str) -> manifest.Pin { {name, version} }

pure request(arch: Str, name: Str, version: Str) -> fill.Request { {arch, pin: pin(name, version)} }

pure package(arch: Str, name: Str, version: Str, repository = "main") -> manifest.Package {
  {
    arch,
    name,
    version,
    repository,
    url: fill.upstream_url("v3.24", repository, arch, pin(name, version)),
    sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  }
}

pure repo(packages: List[manifest.Package]) -> manifest.AlpineRepository {
  {
    base: "https://mirror.example/current/alpine/",
    manifest: {branch: "v3.24", key: "keys/stuff-078fd572.rsa.pub", packages},
    key_sha256: "hash",
  }
}

test unserved_requests_are_sorted_and_deduplicated {
  let current = repo([package("x86_64", "make", "4.4.1-r4")]).manifest
  let wanted = fill.requests(
    [pin("make", "4.4.1-r4"), pin("make", "4.4.1-r4")],
    {x86_64: {bash: "5.3.9-r1"}, aarch64: {}},
    current,
  )
  assert wanted == [request("aarch64", "make", "4.4.1-r4"), request("x86_64", "bash", "5.3.9-r1")]
}

test simulation_output_and_script_match_contract {
  let output = "@@request x86_64 make=4.4.1-r4\nWARNING: cached\n(1/2) Installing musl (1.2.6-r3)\n(2/2) Installing make (4.4.1-r4)\nOK: 2 packages\n@@ok\n@@request aarch64 make=4.4.1-r4\n( 1/10) Installing musl (1.2.6-r3)\n(10/10) Installing make (4.4.1-r4)\n@@ok\n@@request x86_64 python3=3.14.10-r1\nERROR: unable to select packages:\n  python3-3.14.10-r2:\n@@failed\n"
  let plans = fill.parse_resolution(output)
  assert plans.len() == 3
  assert plans[0].error == "apk planned [10] packages but 2 were read"
  assert plans[1].pins == [pin("make", "4.4.1-r4"), pin("musl", "1.2.6-r3")]
  assert plans[2].error == "ERROR: unable to select packages: python3-3.14.10-r2:"
  let script = fill.resolution_script(
    [request("aarch64", "make", "4.4.1-r4")],
    ["https://example.invalid/main"],
    "stuff.rsa.pub",
    "PEM\n",
  )
  assert "cp /usr/share/apk/keys/aarch64/* /fill/aarch64/keys/" in script
  assert "add --simulate 'make=4.4.1-r4'" in script and "x86_64" not in script
}

test fill_closures_lost_requests_and_retired_mirror [error] {
  let existing = package("x86_64", "musl", "1.2.6-r3")
  let old = package("aarch64", "openssl", "3.5.9-r0")
  let stuck = package("aarch64", "libssl3", "3.5.9-r0")
  let current = repo([old, stuck, existing])
  let make = request("x86_64", "make", "4.4.1-r4")
  let bad = request("x86_64", "python3", "3.14.10-r2")
  let retired = request("x86_64", "python3", "3.14.10-r1")
  let index: fill.Index = {
    main: {x86_64: set.from(["make=4.4.1-r4", "musl=1.2.6-r3", "python3=3.14.10-r2"])},
    community: {x86_64: set.from(["zlib=1.4-r0"])},
  }
  let plans = [
    fill.Plan(
      request: make,
      pins: [
        pin("make", "4.4.1-r4"),
        pin("musl", "1.2.6-r3"),
        pin("zlib", "1.4-r0"),
      ],
      error: null,
    ),
    fill.Plan(request: bad, pins: null, error: "ERROR: no"),
  ]
  assert fill.fillable([make, bad, retired], index) == [make, bad]
  let prepared = fill.prepare(current.manifest, [make, bad, retired], index, plans)
  assert [item.name for item in prepared.drafts] == ["make", "zlib"]
  assert [item.repository for item in prepared.drafts] == ["main", "community"]
  let mirrored = manifest.package_url(current, old)
  assert fill.retired_urls(current, index) == [mirrored, manifest.package_url(current, stuck)]
  var digests: Map[Str, Str] = {}
  for draft in prepared.drafts { digests = digests.set(draft.url, "new-hash") }
  let result = fill.finish(current, prepared, index, digests, set.from([mirrored]))?
  assert [pkg.name for pkg in result.manifest.packages] == ["libssl3", "openssl", "make", "musl", "zlib"]
  assert result.added.len() == 2 and result.moved.len() == 1 and result.moved[0].url == mirrored
  assert [item.pin.name for item in result.lost] == ["libssl3", "python3", "python3"]
  assert result.lost[1].reason == "upstream Alpine no longer serves it; repin it" and result.lost[2].reason == "ERROR: no"
  if let Ok(_) = fill.finish(current, prepared, index, {}, set.from([])) { fail "missing hash must fail" }
}

test missing_closure_and_wrong_plan_are_reported {
  let current = repo([])
  let one = request("x86_64", "one", "1")
  let two = request("x86_64", "two", "1")
  let index: fill.Index = {main: {x86_64: set.from(["one=1", "two=1"])}}
  let plans = [
    fill.Plan(request: one, pins: [pin("one", "1"), pin("missing", "1")], error: null),
    fill.Plan(request: two, pins: [pin("other", "1")], error: null),
  ]
  let result = fill.prepare(current.manifest, [one, two], index, plans)
  assert result.drafts.len() == 1 and result.lost.len() == 2
  assert result.lost[0].reason == "one=1 needs it and upstream Alpine does not serve it"
  assert result.lost[1].reason == "apk installs another package for it"
}

test reads_apkindex_and_rejects_empty [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let source = root / "source"
  source.mkdir()
  (source / "APKINDEX").write_atomic("P:make\nV:4.4.1-r4\n\nP:musl\nV:1.2.6-r3\n\n")
  let target = root / "index.tar.gz"
  archive.create(target, source, [p"APKINDEX"], format: .Tar, compression: .Gzip)
  assert fill.parse_apkindex(target.read_bytes()?)? == set.from(["make=4.4.1-r4", "musl=1.2.6-r3"])
  (source / "APKINDEX").write_atomic("not a package\n")
  let empty = root / "empty.tar.gz"
  archive.create(empty, source, [p"APKINDEX"], format: .Tar, compression: .Gzip)
  if let Ok(_) = fill.parse_apkindex(empty.read_bytes()?) { fail "empty index must fail" }
}

test docker_invocation_uses_native_platform_and_stdin [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let fake = root / "docker"
  fake.write_atomic("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CAPTURE\"\ncat\n")
  run chmod +x $fake
  let capture = root / "argv"
  let overlay = {PATH: f"{root}:" + (e"PATH" ?? ""), CAPTURE: f"{capture}"}
  let result = env (overlay) { fill.run_resolution("alpine:test", "input script\n")? }?
  assert result == "input script\n"
  let argv = capture.read_text()?
  assert "run\n--rm\n-i\n--platform\n" in argv and "alpine:test\nsh\n-s\n" in argv
  assert "linux/amd64" in argv or "linux/arm64" in argv
  fake.write_atomic("#!/bin/sh\necho broken >&2\nexit 2\n")
  run chmod +x $fake
  env (overlay) {
    let outcome = fill.run_resolution("alpine:test", "script")
    if let Err(problem) = outcome {
      assert problem.message == "apk resolution in alpine:test failed: broken"
    } else {
      fail "failed docker must return an error"
    }
  }
}
