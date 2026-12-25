##! The pinned Cargo, uv and Ruff that fixers run, whatever PATH offers.

use fleet.cache
use fleet.intent
use rust_toolchain

## The tools this lookup owns; every other tool a fixer runs still comes from PATH.
export const names = ["cargo", "uv", "ruff"]

type Wheel = {url: Str, sha256: Str, size: Int}

type Member = {offset: Int, packed: Int, size: Int, stored: Bool}

proc platform() -> Result[Regex] {
  let host = (run.text uname -s -m)?.trim()
  match host {
    "Linux x86_64" => Ok(rx"[-.]musllinux_[0-9]+_[0-9]+_x86_64\.whl$"),
    "Linux aarch64" => Ok(rx"[-.]musllinux_[0-9]+_[0-9]+_aarch64\.whl$"),
    "Darwin arm64" => Ok(rx"[-.]macosx_[0-9]+_[0-9]+_arm64\.whl$"),
    else => { fail f"no pinned fixer tools for {host}" },
  }
}

# Stuff's own uv.lock already pins uv and Ruff with a digest for every platform.
proc wheel(name: Str) -> Result[Wheel] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent().parent() / "uv.lock"
  let source = file.read_text() ?? { fail f"cannot read the {name} pin from {file}: {.message}" }
  let decoded = codec.decode("toml", source) ?? { fail f"cannot read the {name} pin from {file}: {.message}" }
  let document = decoded.require(intent.Object)?
  let tag = platform()?
  let found: List[Wheel] = collect {
    for package in intent.field(document, "package").require(List[intent.Object]) ?? [] {
      continue unless (intent.field(package, "name").require(Str) ?? "") == name
      for item in intent.field(package, "wheels").require(List[intent.Object]) ?? [] {
        let url = intent.field(item, "url").require(Str)?
        continue unless tag.matches(url)
        let digest = intent.field(item, "hash").require(Str)?
        fail f"{file} has no SHA-256 for {url}" unless rx"^sha256:[0-9a-f]{64}$".matches(digest)
        yield Wheel(url:, sha256: digest[7..], size: intent.field(item, "size").require()?)
      }
    }
  }
  fail f"expected one {name} wheel for this host in {file}, found {found.len()}" unless found.len() == 1
  Ok(found[0])
}

# A wheel is a ZIP archive, which XSH's archive module does not read.
pure member(data: Bytes, suffix: Str) -> Result[Member] {
  var end = data.len() - 22
  while end >= 0 and bytes.unpack_le(data, 4, offset: end)? != 101010256 { end -= 1 }
  fail "the wheel has no ZIP directory" when end < 0
  var at = bytes.unpack_le(data, 4, offset: end + 16)?
  for _ in range(bytes.unpack_le(data, 2, offset: end + 10)?) {
    fail "the wheel has a malformed ZIP directory" unless bytes.unpack_le(data, 4, offset: at)? == 33639248
    let length = bytes.unpack_le(data, 2, offset: at + 28)?
    if data[at + 46..at + 46 + length].utf8()?.ends_with(suffix) {
      let method = bytes.unpack_le(data, 2, offset: at + 10)?
      fail f"the wheel compresses {suffix} with ZIP method {method}" unless method in [0, 8]
      let header = bytes.unpack_le(data, 4, offset: at + 42)?
      let name = bytes.unpack_le(data, 2, offset: header + 26)?
      let extra = bytes.unpack_le(data, 2, offset: header + 28)?
      return Ok(
        Member(
          offset: header + 30 + name + extra,
          packed: bytes.unpack_le(data, 4, offset: at + 20)?,
          size: bytes.unpack_le(data, 4, offset: at + 24)?,
          stored: method == 0,
        ),
      )
    }
    at += 46 + length + bytes.unpack_le(data, 2, offset: at + 30)? + bytes.unpack_le(data, 2, offset: at + 32)?
  }

  fail f"the wheel has no file ending in {suffix}"
}

proc install(name: Str, pin: Wheel, destination: Path) {
  let reply = net.request({
    method: "GET",
    url: pin.url,
    timeout: 300s,
    redirects: 5,
    fail_status: true,
    max_body_bytes: pin.size,
  }) ?? { fail f"cannot download the pinned {name} from {pin.url}: {.message}" }
  let data = reply.body
  fail f"{pin.url} does not match its pinned SHA-256" unless hash.sha256(data).hex() == pin.sha256
  let found = member(data, f".data/scripts/{name}")?
  let content = data[found.offset..found.offset + found.packed]
  destination.parent().mkdir()
  let stage = fs.tempdir_in(destination.parent())?
  defer { stage.close() }
  let directory = stage.host_path()?
  let binary = directory / name
  if found.stored {
    binary.write(content)
  } else {
    let packed = directory / "packed"
    packed.write(content)
    compression.transform(source: packed, destination: binary, format: "deflate-raw", decode: true)
  }

  fail f"{pin.url} holds a truncated {name}" unless fs.stat(binary)?.size == found.size
  binary.chmod(0o755)
  binary.rename(to: destination, overwrite: true)
  Ok()
}

proc cargo() -> Result[Path] {
  let home = e"RUSTUP_HOME" ?? f"{e"HOME" ?? ""}/.rustup"
  let found = fp"{home}".glob(f"toolchains/{rust_toolchain.channel}-*/bin/cargo")?
  fail f"cargo is required, from the Rust toolchain the fleet pins; run rustup toolchain install {rust_toolchain.channel}" when found.is_empty()
  fail f"{home} has {found.len()} toolchains for {rust_toolchain.channel}; keep the one for this host" unless found.len() == 1
  Ok(found[0])
}

## The pinned executable: Cargo from rustup's toolchain, uv and Ruff from a verified wheel kept in the
## repomod cache. `REPOMOD_CARGO`, `REPOMOD_UV` and `REPOMOD_RUFF` name a replacement.
export proc locate(name: Str) [fs, net, process, env, error] -> Result[Path, Error] {
  let variable = "REPOMOD_" + name.upper()
  if let Ok(override) = env.get(variable) {
    fail f"{variable} is not an executable file: {override}" unless fp"{override}".executable() ?? false
    return Ok(fp"{override}")
  }

  return cargo() when name == "cargo"
  let pin = wheel(name)?
  let executable = cache.file(f"tools/{pin.sha256}/{name}")
  if ! (executable.executable() ?? false) { install(name, pin, executable) }
  Ok(executable)
}

## PATH for a located tool: Cargo runs the rustc beside it, not one a checkout or the host selects.
export proc search_path(executable: Path) [env] -> Str { f"{executable.parent()}:{e"PATH" ?? ""}" }
