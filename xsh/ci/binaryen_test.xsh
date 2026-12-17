##! Binaryen installation tests, also runnable directly with XSH.

use binaryen

## Exercise the installation contract inside a disposable directory.
export proc suite(root: Path) [fs, net, process, error] -> Result[Unit, Error] {
  let source = root / "source"
  let binary = source / "binaryen-version_133/bin/wasm-opt"
  binary.parent().mkdir()
  binary.write("binaryen", mode: 493)
  let packed = root / "fixture.tar.gz"
  archive.create(packed, source, [p"binaryen-version_133"], .Tar, compression: .Gzip)
  let data = packed.read_bytes()?
  let digest = hash.sha256(data).hex()
  let destination = root / "destination"
  destination.mkdir()
  let github_path = root / "path"
  let corrupt = bytes.concat([data, b"changed"])
  assert binaryen.install(corrupt, destination, github_path, digest) is Err(_)
  assert ! (github_path.exists() ?? false)
  assert ! ((destination / "binaryen.tar.gz").exists() ?? false)
  binaryen.install(data, destination, github_path, digest)
  let installed = destination / "binaryen-version_133/bin/wasm-opt"
  assert installed.read_bytes()? == b"binaryen"
  assert fs.stat(installed)?.mode % 512 == 493
  assert github_path.read_text()? == f"{destination}/binaryen-version_133/bin\n"
  let another = root / "another"
  another.mkdir()
  binaryen.install(data, another, github_path, digest)
  assert github_path.read_text()? == f"{destination}/binaryen-version_133/bin\n{another}/binaryen-version_133/bin\n"
  let path_before = github_path.read_text()?
  let escaping = "H4sIAKiNI2sA/+3OMQqDQBQEUI/iCYzgqueRsIWQQtR4fjcpgthZGC3ea+bzm5mieMTp2Q0xO0+ZNCF8M9lnEjb3599WVZ3l5Ymbft7T3I2p8h9dNxSX/nX1BgAAAAAAAAAAAI5bAYAz/ecAKAAA".base64_decode()?
  let unsafe_dir = root / "unsafe"
  unsafe_dir.mkdir()
  assert binaryen.install(escaping, unsafe_dir, github_path, hash.sha256(escaping).hex()) is Err(_)
  assert ! ((root / "escape").exists() ?? false)
  assert github_path.read_text()? == path_before
  let outside = root / "outside"
  outside.mkdir()
  let link_dir = root / "link-destination"
  link_dir.mkdir()
  (link_dir / "binaryen-version_133").symlink(to: outside)
  assert binaryen.install(data, link_dir, github_path, digest) is Err(_)
  assert ! ((outside / "bin/wasm-opt").exists() ?? false)
  assert github_path.read_text()? == path_before
  let archive_link = root / "archive-link"
  archive_link.mkdir()
  let victim = outside / "victim"
  victim.write("unchanged")
  (archive_link / "binaryen.tar.gz").symlink(to: victim)
  assert binaryen.install(data, archive_link, github_path, digest) is Err(_)
  assert victim.read_text()? == "unchanged"
  assert github_path.read_text()? == path_before
  assert binaryen.install(data, destination, github_path, digest) is Err(_)
  assert github_path.read_text()? == path_before
  let link_source = root / "link-source"
  (link_source / "binaryen-version_133/bin").mkdir()
  (link_source / "binaryen-version_133/bin/wasm-opt").symlink(to: p"../../escape")
  let link_tar = root / "link.tar.gz"
  archive.create(link_tar, link_source, [p"binaryen-version_133"], .Tar, compression: .Gzip)
  let link_data = link_tar.read_bytes()?
  let link_target = root / "link-archive"
  link_target.mkdir()
  assert binaryen.install(link_data, link_target, github_path, hash.sha256(link_data).hex()) is Err(_)
  assert github_path.read_text()? == path_before
  Ok(())
}

test setup_install_contract [fs, net, process, error] { |ctx|
  suite(ctx.temp_root)
}

