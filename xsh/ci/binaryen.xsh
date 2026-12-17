##! Install the pinned Binaryen release for GitHub Actions.

const url = "https://github.com/WebAssembly/binaryen/releases/download/version_133/binaryen-version_133-x86_64-linux.tar.gz"
const sha256 = "2dc9c7813f5375db93d96ead4b78222fcc3e2677bbb832297af4797782a37489"

proc append(file: Path, value: Str) {
  let _ = bytes.write_at(file, 0, b"", create: true)?
  let fd = unix.open_fd(file, write: true, flags: ["append"])?
  defer { unix.close_fd(fd) }
  let data = bytes.from_text(value)
  var offset = 0
  while offset < data.len() {
    let written = unix.write_fd(fd, data[offset..])?
    fail "cannot append Binaryen path" when written == 0
    offset += written
  }

  Ok(())
}

## Verify and extract one release, then append its binary directory to GITHUB_PATH.
export proc install(
  data: Bytes,
  destination: Path,
  github_path: Path,
  expected: Str,
) [fs, net, process, error] -> Result[Unit, Error] {
  fail "Binaryen archive checksum mismatch" unless hash.sha256(data).hex() == expected
  let root = fs.open_root(destination)?
  defer { root.close() }
  root.write_atomic(p"binaryen.tar.gz", data, replace: "regular_or_absent")
  root.extract(data, p".", format: .Tar, compression: .Gzip, links: .Refuse)
  append(github_path, f"{destination}/binaryen-version_133/bin\n")
  Ok(())
}

## Fetch the pinned release and install it to the supplied runner paths.
export proc setup(destination: Path, github_path: Path) [fs, net, process, error] -> Result[Unit, Error] {
  let response = net.request(
    {method: "GET", url, timeout: 60s, redirects: 5, fail_status: true, max_body_bytes: 268435456},
  )?
  install(response.body, destination, github_path, sha256)
}
