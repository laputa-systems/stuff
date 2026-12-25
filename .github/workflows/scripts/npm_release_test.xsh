##! npm release installation tests.

use npm_release

pure integrity(data: Bytes) -> Str { f"sha512-{data.sha512().base64()}" }

test pins_come_from_the_musl_image {
  let release = npm_release.pin(p"../../../deploy/musl-linux.Dockerfile".read_text()?)?
  assert rx"^[0-9]+\.[0-9]+\.[0-9]+$".matches(release.version)
  assert release.integrity.starts_with("sha512-")
  assert npm_release.pin("ARG NPM_VERSION=1.2.3\n") is Err(_)
  assert npm_release.pin("ARG NPM_VERSION=1\nARG NPM_VERSION=2\nARG NPM_INTEGRITY=sha512-x\n") is Err(_)
}

test install_verifies_the_tarball_and_its_launcher [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  let source = root / "source"
  let cli_script = source / "package/bin/npm-cli.js"
  cli_script.parent().mkdir()
  cli_script.write("1.2.3\n")
  let packed = root / "npm.tgz"
  archive.create(packed, source, [p"package"], .Tar, compression: .Gzip)
  let data = packed.read_bytes()?
  let node = root / "tools/node"
  node.parent().mkdir()
  node.write("#!/bin/sh\ncat \"$1\"\n", mode: 0o755)

  env ({PATH: f"{node.parent()}:/usr/bin:/bin"}) {
    let bin = npm_release.install(data, {version: "1.2.3", integrity: integrity(data)}, root / "good")?
    assert bin == root / "good/bin"
    let reported = run.text $bin/npm --version
    assert reported == "1.2.3\n"

    let corrupt = bytes.concat([data, b"changed"])
    assert npm_release.install(corrupt, {version: "1.2.3", integrity: integrity(data)}, root / "corrupt") is Err(_)
    assert ! (root / "corrupt").exists()?
    assert npm_release.install(data, {version: "9.9.9", integrity: integrity(data)}, root / "other") is Err(_)
  }?
}
