##! Refresh musl lock plans from offline package and image observations.

use fleet.intent
use musl_pins

const fake_server = r"""
  proc send_all(fd: Int, data: Bytes) {
    var sent = 0
    while sent < data.len() { sent = sent + unix.write_fd(fd, data[sent..])? }
    Ok()
  }
  cli main(root: Path, port_file: Path) {
    let listener = linux.socket(2, 1)?
    linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
    linux.listen(listener)
    port_file.write(f"{linux.getsockname(listener)?.port}")
    while true {
      let fd = linux.accept(listener)?.fd
      let request = unix.read_fd(fd, 65536)?.utf8()?
      let route = request.split(" ")[1]
      let file = root / route[1..]
      if file.exists() {
        let body = file.read_bytes()?
        let header = bytes.from_text(f"HTTP/1.1 200 OK\r\nContent-Length: {body.len()}\r\nConnection: close\r\n\r\n")
        send_all(fd, header)
        send_all(fd, body)
      } else {
        send_all(fd, bytes.from_text("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))
      }
      unix.close_fd(fd)
    }
  }
  """

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Fixture = {source: Str, observed: musl_pins.Observed}

proc fixture(ctx: Ctx) -> Result[Fixture] {
  let file = ctx.core_dir.parent() / "fleet" / "policy" / "musl-toolchain.toml"
  let source = file.read_text()?
  let document = toml.decode(source)?.require(intent.Object)?
  let upstream = intent.object_at(document, "upstream")?
  let stable = intent.object_at(intent.object_at(document, "channels")?, "stable")?
  let manifests = intent.object_at(stable, "manifests")?
  let packages = intent.object_at(stable, "packages")?
  let x86 = intent.object_at(packages, "x86_64")?
  let arm = intent.object_at(packages, "aarch64")?
  var x86_index = ""
  for pair in x86 { x86_index = x86_index + f"P:{pair.key}\nV:{pair.value.require(Str)?}\nS:1\n\n" }
  var arm_index = ""
  for pair in arm { arm_index = arm_index + f"P:{pair.key}\nV:{pair.value.require(Str)?}\nS:1\n\n" }
  let extra = "P:unrelated\nV:1-r0\nS:1\n\nP:unrelated\nV:2-r0\nS:1\n\n"
  let observed = musl_pins.Observed(
    version: intent.field(upstream, "version").require()?,
    released: intent.field(upstream, "released").require()?,
    index: intent.field(stable, "index_digest").require()?,
    amd64: intent.field(manifests, "amd64").require()?,
    arm64: intent.field(manifests, "arm64").require()?,
    release: intent.field(stable, "release").require()?,
    branch_release: "3.24.3",
    x86_main: x86_index,
    x86_community: extra,
    arm_main: arm_index,
    arm_community: extra,
  )
  Ok({source, observed})
}

test unchanged_lock_renders_identically [fs, error] { |ctx|
  let f = fixture(ctx)?
  let result = musl_pins.plan(f.source, f.observed)?
  assert result.after == f.source
  assert result.observations == ["alpine:3.24 currently releases Alpine 3.24.3"]
}

test package_refresh_updates_both_architectures [fs, error] { |ctx|
  let f = fixture(ctx)?
  let changed = f.observed.x86_main.replace("V:1.2.6-r3", with: "V:1.2.6-r4")
  let other = f.observed.arm_main.replace("V:1.2.6-r3", with: "V:1.2.6-r4")
  let result = musl_pins.plan(f.source, {...f.observed, x86_main: changed, arm_main: other})?
  let updated = toml.decode(result.after)?.require(intent.Object)?
  let stable = intent.object_at(intent.object_at(updated, "channels")?, "stable")?
  let packages = intent.object_at(stable, "packages")?
  assert intent.field(intent.object_at(packages, "x86_64")?, "musl") is "1.2.6-r4"
  assert intent.field(intent.object_at(packages, "aarch64")?, "musl-dev") is "1.2.6-r4"
}

test image_digest_refresh_is_rendered [fs, error] { |ctx|
  let f = fixture(ctx)?
  let digest = "sha256:9999999999999999999999999999999999999999999999999999999999999999"
  let result = musl_pins.plan(f.source, {...f.observed, index: digest, amd64: digest})?
  let updated = toml.decode(result.after)?.require(intent.Object)?
  let stable = intent.object_at(intent.object_at(updated, "channels")?, "stable")?
  assert intent.field(stable, "index_digest").require(Str)? == digest
  assert intent.field(intent.object_at(stable, "manifests")?, "amd64").require(Str)? == digest
}

test malformed_and_missing_packages_fail [fs, error] { |ctx|
  let f = fixture(ctx)?
  assert musl_pins.plan(f.source, {...f.observed, x86_main: "P:bash\nS:1\n"}) is Err(_)
  assert musl_pins.plan(f.source, {...f.observed, x86_main: "P:other\nV:1\n"}) is Err(_)
}

test duplicate_packages_use_alpine_version_order [error] {
  let index = musl_pins.parse_index("P:foo\nV:9.0-r1\n\nP:foo\nV:10.0-r0\n\nP:foo\nV:10.0-r4\n")?
  assert index.get("foo")? == "10.0-r4"
}

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fixture HTTP server did not start"
}

proc archive_fixture(root: Path, dest: Path, content: Str) {
  let staging = fs.tempdir_in(root)?
  defer { staging.close() }
  staging.write(p"APKINDEX", content)
  archive.create(dest, staging.host_path()?, [p"APKINDEX"], format: .Tar, compression: .Gzip)
  Ok()
}

test refresh_collects_fixture_http_and_docker [fs, net, process, env, time, error] { |ctx|
  let f = fixture(ctx)?
  let root = ctx.temp_root / "http"
  root.mkdir()
  (root / "releases.html").write(
    "<p><dt><a href=\"releases/musl-1.2.6.tar.gz\">musl-1.2.6.tar.gz</a>\n(<a href=\"releases/musl-1.2.6.tar.gz.asc\">sig</a>)\n- March 20, 2026</p>\n",
  )
  for arch in ["x86_64", "aarch64"] {
    for component in ["main", "community"] {
      let dest = root / "v3.24" / component / arch
      dest.mkdir()
      let content = if component == "community" {
        "P:other\nV:1-r0\n"
      } else if arch == "x86_64" {
        f.observed.x86_main
      } else {
        f.observed.arm_main
      }
      archive_fixture(ctx.temp_root, dest / "APKINDEX.tar.gz", content)
    }
  }

  let script = ctx.temp_root / "server.xsh"
  script.write(fake_server)
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} $script $root $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let docker = bin / "docker"
  let shell = f"""
    #!/bin/sh
    if [ "$1" = buildx ]; then
      printf '%s' '{{"manifest":{{"digest":"{f.observed.index}","manifests":[{{"digest":"{f.observed.amd64}","platform":{{"os":"linux","architecture":"amd64"}}}},{{"digest":"{f.observed.arm64}","platform":{{"os":"linux","architecture":"arm64"}}}}]}}}}'
    elif [ "$5" = alpine:3.24 ]; then
      printf '3.24.3\\n'
    else
      printf '3.24.2\\n'
    fi
    """
  docker.write(shell)
  let mode = run.capture --text chmod +x $docker
  fail mode.stderr unless mode.status.ok
  let base = f"http://127.0.0.1:{port}"
  let report = env ({PATH: f"{bin}", TMPDIR: f"{ctx.temp_root}"}) {
    musl_pins.refresh_from(f.source, f"{base}/releases.html", base)?
  }?
  assert report.after == f.source
  assert report.observations == ["alpine:3.24 currently releases Alpine 3.24.3"]
  let broken = root / "v3.24" / "main" / "aarch64" / "APKINDEX.tar.gz"
  broken.write("not an archive")
  let bad_index = env ({PATH: f"{bin}", TMPDIR: f"{ctx.temp_root}"}) {
    musl_pins.refresh_from(f.source, f"{base}/releases.html", base)
  }?
  if let Err(problem) = bad_index {
    assert "cannot read APKINDEX" in problem.message
  } else {
    fail "accepted invalid archive"
  }

  (root / "releases.html").write("no releases")
  let bad_page = env ({PATH: f"{bin}", TMPDIR: f"{ctx.temp_root}"}) {
    musl_pins.refresh_from(f.source, f"{base}/releases.html", base)
  }?
  if let Err(problem) = bad_page {
    assert "no parseable release" in problem.message
  } else {
    fail "accepted invalid release page"
  }

  let offline = env ({PATH: f"{bin}", TMPDIR: f"{ctx.temp_root}"}) {
    musl_pins.refresh_from(f.source, f"{base}/missing", base)
  }?
  if let Err(problem) = offline { assert "cannot fetch" in problem.message } else { fail "accepted missing source" }
  (root / "releases.html").write("<a href=\"releases/musl-1.2.6.tar.gz\">musl-1.2.6.tar.gz</a> - March 20, 2026")
  docker.write("#!/bin/sh\nprintf 'broken docker' >&2\nexit 1\n")
  let bad_docker = env ({PATH: f"{bin}", TMPDIR: f"{ctx.temp_root}"}) {
    musl_pins.refresh_from(f.source, f"{base}/releases.html", base)
  }?
  if let Err(problem) = bad_docker {
    assert "docker failed while refreshing" in problem.message
  } else {
    fail "accepted docker failure"
  }
}

test canonical_renderer_preserves_unicode_and_normalizes_hashes [fs, error] { |ctx|
  let f = fixture(ctx)?
  let source = f.source.replace("the toolchain stages bootstrap", with: "café stages bootstrap")
  let result = musl_pins.plan(source, f.observed)?
  assert result.after == source
  let upper = source.replace(
    "d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a",
    with: "D585FD3B613C66151FC3249E8ED44F77020CB5E6C1E635A616D3F9F82460512A",
  )
  let normalized = musl_pins.plan(upper, f.observed)?
  assert normalized.after == source
}

test main_repository_takes_precedence_over_community [fs, error] { |ctx|
  let f = fixture(ctx)?
  let community = "P:musl\nV:1.2.6-r99\n\nP:musl-dev\nV:1.2.6-r99\n"
  let report = musl_pins.plan(f.source, {...f.observed, x86_community: community, arm_community: community})?
  assert report.after == f.source
}

test invalid_lock_fails_before_network [fs, net, process, env, error] { |ctx|
  let f = fixture(ctx)?
  let invalid = f.source.replace("version = 1", with: "version = 2")
  let attempt = musl_pins.refresh_from(invalid, "http://127.0.0.1:1/unreachable", "http://127.0.0.1:1")
  if let Err(problem) = attempt { assert "version must be 1" in problem.message } else { fail "accepted invalid lock" }
}

test invalid_musl_checksum_fails_before_network [fs, net, process, env, error] { |ctx|
  let f = fixture(ctx)?
  let invalid = f.source.replace("d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a", with: "bad")
  let attempt = musl_pins.refresh_from(invalid, "http://127.0.0.1:1/unreachable", "http://127.0.0.1:1")
  if let Err(problem) = attempt {
    assert "musl_sha256 must be a sha256" in problem.message
  } else {
    fail "accepted invalid checksum"
  }
}
