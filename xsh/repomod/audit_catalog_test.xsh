##! Registry catalog and package size tests with offline fixtures.
use audit_catalog as catalog
use fleet.intent

const server_source = r"""
  use test_support.fake_http as fake

  type Context = {log: Path, status: Int}

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let current = context.require(Context)?
    current.log.write_atomic(request.head)?
    let value = {packages: [{name: "example", versions: [{version: "2"}, {version: "1"}]}]}
    Ok(fake.Reply(context:, response: fake.json_response(current.status, value)?))
  }

  cli main(port_file: Path, log: Path, status: Int) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, Context(log:, status:), route)?
  }
  """

pure wheel(name: Str, size: Any) -> intent.Object { {filename: name, size, packagetype: "bdist_wheel"} }

pure sdist(name: Str, size: Any) -> intent.Object { {filename: name, size, packagetype: "sdist"} }

proc port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "catalog fixture server did not start"
}

test catalog_urls_and_records {
  assert catalog.mirror_catalog_url("sparse+https://crates.example/current/crates-io/")? == "https://crates.example/current/catalog.json"
  assert catalog.mirror_catalog_url("HTTPS://example.org:8443/base?query#fragment")? == "https://example.org:8443/current/catalog.json"
  assert catalog.mirror_catalog_url("https://[malformed") is Err(_)
  let document: intent.Object = {
    packages: [
      {
        name: "serde",
        source: "upstream",
        versions: [
          {
            version: "1.0.1",
          },
          {
            version: "1.0.0",
          },
        ],
      },
      {
        name: "serde",
        source: "native",
        versions: [
          {
            version: "2.0.0",
          },
          {
            version: "1.0.0",
          },
        ],
      },
      {
        name: "empty",
        versions: [],
      },
    ],
  }
  let served = catalog.parse_mirror_catalog("catalog", document)?
  assert served.get("serde")? == ["1.0.0", "1.0.1", "2.0.0"]
  assert served.get("empty")?.is_empty()
  assert catalog.parse_mirror_catalog("catalog", {packages: []})?.is_empty()
}

test malformed_catalog_rejected {
  for document in [
    {},
    {packages: [null]},
    {packages: [{name: 3, versions: []}]},
    {packages: [{name: "foo", versions: null}]},
    {packages: [{name: "foo", versions: [null]}]},
    {packages: [{name: "foo", versions: [{version: 3}]}]},
  ] {
    assert catalog.parse_mirror_catalog("catalog", document) is Err(_)
  }
}

test npm_sizes_and_platforms {
  let item: intent.Object = {
    dist: {unpackedSize: 4096, fileCount: 7},
    os: ["linux", "!win32"],
    cpu: "x64",
    libc: ["musl"],
  }
  let expected = catalog.PackageSize(
    bytes: 4096,
    kind: "unpacked",
    files: 7,
    platform: null,
    os: ["linux", "!win32"],
    cpu: ["x64"],
    libc: ["musl"],
  )
  assert catalog.npm_size(item, "1.2.3") == expected
  assert catalog.npm_size({versions: {"1.2.3": item}}, "1.2.3") == expected
  let absent = catalog.npm_size({versions: {}}, "1.0")
  assert absent.bytes == null and absent.os == [] and absent.cpu == [] and absent.libc == []
  let bad_os: List[Any] = [1, "darwin", null]
  let invalid = catalog.npm_size({dist: {unpackedSize: true, fileCount: 0}, os: bad_os}, "1")
  assert invalid.bytes == null and invalid.files == null and invalid.os == ["darwin"]
}

test crates_sizes {
  let versions: List[Any] = [{num: "1.0.1", crate_size: 900}, {num: "1.0.0", crate_size: 800}, "junk"]
  assert catalog.crate_size(versions, "1.0.0").bytes == 800
  assert catalog.crate_size(versions, "2.0.0").bytes == null
  assert catalog.crate_size([{num: "1", crate_size: false}], "1").bytes == null
}

test pypi_wheel_precedence_and_ties {
  let releases: List[Any] = [
    wheel("p-1-py3-none-any.whl", 10),
    wheel("p-1-cp312-cp312-manylinux_2_17_x86_64.manylinux2014_x86_64.whl", 20),
    wheel("p-1-cp312-cp312-macosx_11_0_arm64.whl", 30),
    sdist("p-1.tar.gz", 40),
  ]
  let chosen = catalog.pypi_size({urls: releases})
  assert chosen.bytes == 30 and chosen.kind == "wheel" and chosen.platform == "macos-arm64"
  let ties = [
    wheel("p-1-cp313-cp313-macosx_11_0_arm64.whl", 31),
    wheel("p-1-cp312-cp312-macosx_11_0_arm64.whl", 30),
    wheel("p-1-cp312-cp312-macosx_10_13_universal2.whl", 99),
  ]
  assert catalog.pypi_size({urls: ties}).bytes == 99
  let duplicate = [wheel("x-py3-none-any.whl", 80), wheel("x-py3-none-any.whl", 60)]
  assert catalog.pypi_size({urls: duplicate}).bytes == 60
  assert catalog.pypi_size({urls: [wheel("p-1-linux_x86_64.whl", 22), wheel("p-1-linux_aarch64.whl", 23)]}).platform == "linux-x86_64"
  assert catalog.pypi_size({urls: [wheel("p-1-linux_aarch64.whl", 23)]}).platform == "linux-aarch64"
  assert catalog.pypi_size({urls: [wheel("p-1-py3-none-any.whl", 10), sdist("s.tar.gz", 50)]}).platform == "any"
  assert catalog.pypi_size({urls: [sdist("s.tar.gz", 50)]}).kind == "sdist"
  assert catalog.pypi_size({urls: [wheel("p-1-win_amd64.whl", 20)]}).bytes == null
}

test loopback_catalog_fetch [fs, net, process, env, time, error] { |ctx|
  let script = ctx.temp_root / "fake.xsh"
  script.write(server_source)
  let port_file = ctx.temp_root / "port"
  let log = ctx.temp_root / "log"
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port_file $log 200 ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let number = port(port_file)?
  let observed = catalog.read_mirror_catalog(f"http://127.0.0.1:{number}/old/index")?
  assert observed.get("example")? == ["1", "2"]
  let head = log.read_text()?.lower().split("\r\n")
  assert head[0] == "get /current/catalog.json http/1.1"
  assert "user-agent: repomod" in head
}

test loopback_http_failure_is_reported [fs, net, process, env, time, error] { |ctx|
  let script = ctx.temp_root / "fake.xsh"
  script.write(server_source)
  let port_file = ctx.temp_root / "port"
  let log = ctx.temp_root / "log"
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port_file $log 404 ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let number = port(port_file)?
  let result = catalog.read_mirror_catalog(f"http://127.0.0.1:{number}/old/index")
  assert result is Err(_)
  if let Err(problem) = result {
    assert problem.message == f"http://127.0.0.1:{number}/current/catalog.json could not be read"
  }
}

test error_messages_redact_registry_credentials {
  let result = catalog.parse_mirror_catalog(
    "https://user:fixture-secret@example.org/current/catalog.json?token=fixture-secret",
    {},
  )
  assert result is Err(_)
  if let Err(problem) = result {
    assert problem.message == "https://example.org/current/catalog.json could not be read"
    assert "fixture-secret" not in problem.message
  }
}

test catalog_errors_name_the_invalid_part {
  let cases: List[Any] = [
    {packages: [null]},
    {packages: [{name: "foo", versions: null}]},
    {packages: [{name: "foo", versions: [null]}]},
  ]
  let expected = [
    "catalog has malformed package records",
    "catalog has malformed package versions",
    "catalog has malformed version records",
  ]
  for index in range(cases.len()) {
    let result = catalog.parse_mirror_catalog("catalog", cases[index])
    assert result is Err(_)
    if let Err(problem) = result { assert problem.message == expected[index] }
  }
}
