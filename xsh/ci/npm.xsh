##! Install the npm version pinned by the musl image without invoking Python.

## The release version and npm registry integrity pin.
export type Pin = {version: Str, integrity: Str}

## Read the last complete npm ARG values, as the Dockerfile does.
export pure pins(source: Str) -> Result[Pin, Error] {
  let pattern = rx"(?u)^ARG (NPM_VERSION|NPM_INTEGRITY)=(\S+)$"
  var version = ""
  var integrity = ""
  for row in source.split("\n") {
    let found = pattern.captures(row)
    if ! found.is_empty() {
      if found[1] == "NPM_VERSION" { version = found[2] } else { integrity = found[2] }
    }
  }
  fail "deploy/musl-linux.Dockerfile must pin NPM_VERSION and NPM_INTEGRITY" when version == "" or integrity == ""
  Ok({version, integrity})
}

proc append(file: Path, value: Str) {
  let _ = bytes.write_at(file, 0, b"", create: true)?
  let fd = unix.open_fd(file, write: true, flags: ["append"])?
  defer { unix.close_fd(fd) }
  let content = bytes.from_text(value)
  var offset = 0
  while offset < content.len() {
    let written = unix.write_fd(fd, content[offset..])?
    fail "cannot append npm path" when written == 0
    offset += written
  }
  Ok(())
}

pure shell_double_quote(value: Str) -> Str {
  value.replace("\\", with: "\\\\").replace("\"", with: "\\\"").replace("$", with: "\\$").replace("`", with: "\\`")
}

## Write the npm launcher, keeping shell metacharacters in a path literal.
export proc write_launcher(package: Path, bin_dir: Path) [fs, error] -> Result[Path, Error] {
  fail f"npm bin directory already exists: {bin_dir}" when (bin_dir.exists() ?? false) or (bin_dir.is_symlink() ?? false)
  bin_dir.mkdir()
  let launcher = bin_dir / "npm"
  let executable = shell_double_quote(f"{package}/bin/npm-cli.js")
  launcher.write(f"#!/bin/sh\nexec node \"{executable}\" \"$@\"\n", mode: 0o755)
  Ok(launcher)
}

# Match tarfile's data-filter regular-file permissions and avoid group/other-writable directories.
proc normalize_modes(directory: Path) {
  for child in fs.children(directory)? {
    let file = child.path
    continue when file.is_symlink()
    let metadata = fs.stat(file)?
    let mode = metadata.mode.bit_and(0o777)
    if file.is_dir() {
      file.chmod(mode.bit_and(0o755), follow_symlinks: false)
      normalize_modes(file)
    } else if file.is_file() {
      let permitted = mode.bit_and(0o755)
      let executable = if permitted.bit_and(0o100) == 0 { permitted.clear_bits(0o111) } else { permitted }
      file.chmod(executable.bit_or(0o600), follow_symlinks: false)
    }
  }
  Ok(())
}

## Check registry integrity, extract only package/, and activate its launcher.
export proc install(data: Bytes, destination: Path, pin: Pin, github_path: Path? = null) [fs, net, process, error] -> Result[Path, Error] {
  fail f"npm integrity must be sha512-...: {pin.integrity}" unless pin.integrity.starts_with("sha512-")
  let actual = data.sha512().base64()
  let expected = pin.integrity[7..]
  fail f"npm archive has integrity sha512-{actual}, not {pin.integrity}" unless actual == expected
  if ! (destination.is_dir() ?? false) { destination.mkdir() }
  let root = destination.resolve()?
  let package = root / "npm"
  fail f"npm destination already exists: {package}" when (package.exists() ?? false) or (package.is_symlink() ?? false)
  archive.extract(data, package, .Tar, compression: .Gzip, members: [p"package"], strip_components: 1)
  normalize_modes(package)
  fail "npm archive does not contain package/bin/npm-cli.js" unless (package / "bin/npm-cli.js").is_file() ?? false
  let launcher = write_launcher(package, root / "bin")?
  let output = run.capture --text $launcher --version
  fail f"{launcher} failed: {output.stderr.trim()}" unless output.status.ok
  let reported = output.stdout.trim()
  fail f"{launcher} reports '{reported}', want {pin.version}" unless reported == pin.version
  if let file = github_path { append(file, f"{launcher.parent()}\n") }
  Ok(launcher.parent())
}

## Download the pinned HTTPS tarball and install it under the runner destination.
export proc setup(root: Path, destination: Path, github_path: Path? = null) [fs, net, process, error] -> Result[Path, Error] {
  let pin = pins((root / "deploy" / "musl-linux.Dockerfile").read_text()?)?
  fail f"npm integrity must be sha512-...: {pin.integrity}" unless pin.integrity.starts_with("sha512-")
  let url = f"https://registry.npmjs.org/npm/-/npm-{pin.version}.tgz"
  let response = net.request({method: "GET", url, timeout: 120s, redirects: 5, fail_status: true, max_body_bytes: 268435456})?
  install(response.body, destination, pin, github_path)
}
