##! Install the npm release the musl image pins, for a host whose Node ships no npm.

## An npm version and the integrity its registry publishes for the tarball.
export type Pin = {version: Str, integrity: Str}

pure argument(dockerfile: Str, name: Str) -> Result[Str, Error] {
  let prefix = f"ARG {name}="
  let values = [line[prefix.count_chars()..] for line in dockerfile.lines() if line.starts_with(prefix)]
  fail f"the musl image must pin {name} exactly once" unless values.len() == 1 and rx"^\S+$".matches(values[0])
  Ok(values[0])
}

## Read the npm pin from the musl image's Dockerfile.
export pure pin(dockerfile: Str) -> Result[Pin, Error] {
  Ok({version: argument(dockerfile, "NPM_VERSION")?, integrity: argument(dockerfile, "NPM_INTEGRITY")?})
}

## Verify and unpack one npm tarball below destination, prove its launcher runs, and return the launcher's directory.
export proc install(data: Bytes, release: Pin, destination: Path) [fs, process, error] -> Result[Path, Error] {
  let actual = f"sha512-{data.sha512().base64()}"
  fail f"npm {release.version} has integrity {actual}, not {release.integrity}" unless actual == release.integrity
  let bin = destination / "bin"
  bin.mkdir()
  let root = fs.open_root(destination)?
  defer { root.close() }
  root.extract(data, p".", format: .Tar, compression: .Gzip, links: .Refuse)
  let launcher = bin / "npm"
  launcher.write(f"#!/bin/sh\nexec node \"{destination}/package/bin/npm-cli.js\" \"$@\"\n", mode: 0o755)
  let reported = run.text $launcher --version
  fail f"{launcher} reports {reported.trim()}, not {release.version}" unless reported.trim() == release.version
  Ok(bin)
}

## Download the pinned release from the npm registry and install it below destination.
export proc setup(dockerfile: Path, destination: Path) [fs, net, process, error] -> Result[Path, Error] {
  let release = pin(dockerfile.read_text()?)?
  let url = f"https://registry.npmjs.org/npm/-/npm-{release.version}.tgz"
  let response = net.request(
    {method: "GET", url, timeout: 120s, redirects: 5, fail_status: true, max_body_bytes: 67108864},
  )?
  install(response.body, release, destination)
}
