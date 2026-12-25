##! Pinned fixer tools from a loopback wheel and a scratch rustup home.

use fixer_tools
use rust_toolchain

const wheel_fake = r"""
  use test_support.fake_http as fake

  type Context = {wheel: Path, log: Path}

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let current = context.require(Context)?
    let prior = current.log.read_text() ?? ""
    current.log.write(prior + request.path + "\n")
    Ok(fake.Reply(context:, response: fake.Response(status: 200, body: current.wheel.read_bytes()?, headers: [])))
  }

  cli main(port_file: Path, wheel: Path, log: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, Context(wheel:, log:), route)?
  }
  """

proc u16(value: Int) -> Result[Bytes] { bytes.pack_le(value, 2) }

proc u32(value: Int) -> Result[Bytes] { bytes.pack_le(value, 4) }

# One ZIP entry's central directory row, with only the fields the reader uses filled in.
proc central(name: Str, method: Int, packed: Int, size: Int, offset: Int) -> Result[Bytes] {
  Ok(
    bytes.concat(
      [
        u32(33639248)?,
        u16(20)?,
        u16(20)?,
        u16(0)?,
        u16(method)?,
        u32(0)?,
        u32(0)?,
        u32(packed)?,
        u32(size)?,
        u16(bytes.from_text(name).len())?,
        u16(0)?,
        u16(0)?,
        u16(0)?,
        u16(0)?,
        u32(0)?,
        u32(offset)?,
        bytes.from_text(name),
      ],
    ),
  )
}

proc zip(name: Str, content: Bytes, packed: Bytes, method: Int) -> Result[Bytes] {
  let local = bytes.concat(
    [
      u32(67324752)?,
      u16(20)?,
      u16(0)?,
      u16(method)?,
      u32(0)?,
      u32(0)?,
      u32(packed.len())?,
      u32(content.len())?,
      u16(bytes.from_text(name).len())?,
      u16(0)?,
      bytes.from_text(name),
      packed,
    ],
  )
  let directory = central(name, method, packed.len(), content.len(), 0)?
  let end = bytes.concat(
    [
      u32(101010256)?,
      u16(0)?,
      u16(0)?,
      u16(1)?,
      u16(1)?,
      u32(directory.len())?,
      u32(local.len())?,
      u16(0)?,
    ],
  )
  Ok(bytes.concat([local, directory, end]))
}

proc port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "the loopback wheel server did not start"
}

pure lock(address: Str, digest: Str, size: Int) -> Str {
  let tags = ["musllinux_1_1_x86_64", "musllinux_1_1_aarch64", "macosx_11_0_arm64", "manylinux_2_17_x86_64"]
  let wheels = [
    f"  {{ url = \"http://127.0.0.1:{address}/uv-1.2.3-py3-none-{tag}.whl\", hash = \"sha256:{digest}\", size = {size} }},"
    for tag in tags
  ].join("\n")
  f"version = 1\n[[package]]\nname = \"uv\"\nversion = \"1.2.3\"\nwheels = [\n{wheels}\n]\n"
}

test uv_comes_verified_from_the_lock_and_is_kept [fs, net, process, env, time, error] { |ctx|
  let base = ctx.temp_root
  let content = bytes.from_text("#!/bin/sh\necho uv 1.2.3\n")
  let plain = base / "plain"
  let deflated = base / "deflated"
  plain.write(content)
  compression.transform(source: plain, destination: deflated, format: "deflate-raw")
  let archive = zip("uv-1.2.3.data/scripts/uv", content, deflated.read_bytes()?, 8)?
  let wheel = base / "uv.whl"
  wheel.write(archive)
  let server = base / "server.xsh"
  server.write(wheel_fake)
  let port_file = base / "port"
  let log = base / "log"
  let fake = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $server $port_file $wheel $log ?
  defer { fake.cancel(signal: "KILL", kill_after: 0ms) }
  let address = port(port_file)?
  let digest = hash.sha256(archive).hex()
  (base / "fleet").mkdir()
  let variables = {REPOMOD_CATALOG: f"{base}/fleet/catalog.toml", XDG_CACHE_HOME: f"{base}/cache", PATH: "/usr/bin:/bin"}

  (base / "uv.lock").write(lock(address, hash.sha256(content).hex(), archive.len()))
  let refused = env (variables) { fixer_tools.locate("uv") }?
  if let Err(problem) = refused {
    assert "does not match its pinned SHA-256" in problem.message, problem.message
  } else {
    fail "accepted a wheel with another digest"
  }

  (base / "uv.lock").write(lock(address, digest, archive.len()))
  let found = env (variables) { fixer_tools.locate("uv")? }?
  let version = run.text $found
  assert version == "uv 1.2.3\n"
  assert env (variables) { fixer_tools.locate("uv")? }? == found
  assert log.read_text()?.split("\n").len() == 3

  (base / "uv.lock").write("version = 1\n")
  let unpinned = env (variables) { fixer_tools.locate("uv") }?
  if let Err(problem) = unpinned {
    assert "expected one uv wheel for this host" in problem.message, problem.message
  } else {
    fail "accepted a lock without uv"
  }
}

test cargo_comes_from_the_pinned_toolchain_and_not_path [fs, net, process, env, error] { |ctx|
  let home = ctx.temp_root / "rustup"
  let other = ctx.temp_root / "bin/cargo"
  for file in [home / "toolchains/stable-x86_64-unknown-linux-musl/bin/cargo", other] {
    file.parent().mkdir()
    file.write("#!/bin/sh\n", mode: 0o755)
  }
  let variables: Map[Str, Str] = {RUSTUP_HOME: f"{home}", PATH: f"{other.parent()}:/usr/bin:/bin"}
  let missing = env (variables) { fixer_tools.locate("cargo") }?
  if let Err(problem) = missing {
    assert f"rustup toolchain install {rust_toolchain.channel}" in problem.message, problem.message
  } else {
    fail "accepted a Cargo the fleet does not pin"
  }

  let pinned = home / f"toolchains/{rust_toolchain.channel}-x86_64-unknown-linux-musl/bin/cargo"
  pinned.parent().mkdir()
  pinned.write("#!/bin/sh\n", mode: 0o755)
  assert env (variables) { fixer_tools.locate("cargo")? }? == pinned
  assert env (variables) { fixer_tools.search_path(pinned) }?.starts_with(f"{pinned.parent()}:")
  assert env (variables.set("REPOMOD_CARGO", f"{other}")) { fixer_tools.locate("cargo")? }? == other
}
