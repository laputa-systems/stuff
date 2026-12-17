##! Qualify the locked dynamic-musl products: fetch the exact locked archive, verify it,
##! extract it, check its ELF closure and the producer's musl provenance, and optionally run
##! its native-module smoke in the pinned Alpine image on the native architecture.
use dynamic_musl
use fleet.intent

type Options = {tools: List[Str], lock: Path, target: Str?, work: Path, smoke: Bool}

const help = "usage: dynamic-musl TOOL... [--lock PATH] [--target TRIPLE] [--work DIR] [--smoke]\n\nQualify locked Node or CPython archives under release-policy.toml binary.dynamic_musl.\n"

pure parse(arguments: List[Str]) -> Result[Options, Error] {
  var lock = p".github/tools.lock.json"
  var target = null
  var work = p".work/dynamic-musl"
  var smoke = false
  var index = 0
  let tools: List[Str] = collect {
    while index < arguments.len() {
      let value = arguments[index]
      if value == "--smoke" {
        smoke = true
      } else if value in ["--lock", "--target", "--work"] {
        index += 1
        fail f"{value} requires a value" when index >= arguments.len()
        if value == "--lock" { lock = fp"{arguments[index]}" }
        if value == "--target" { target = arguments[index] }
        if value == "--work" { work = fp"{arguments[index]}" }
      } else if value.starts_with("-") {
        fail f"unrecognized argument {value}"
      } else {
        yield value
      }

      index += 1
    }
  }

  fail "expected at least one TOOL" when tools.is_empty()
  Ok({tools, lock, target, work, smoke})
}

proc native_arch() -> Result[Str, Error] {
  let machine = run.text uname -m
  let arch = machine.trim()
  fail f"unsupported host architecture {arch}" unless arch in ["x86_64", "aarch64"]
  Ok(arch)
}

proc fetch(repository: Str, tag: Str, name: Str, dest: Path) {
  return Ok(()) when dest.is_file() ?? false
  dest.parent().mkdir()
  let url = f"https://github.com/{repository}/releases/download/{tag}/{name}"
  let _ = net.download({url, dest, fail_status: true})?
  Ok(())
}

proc qualify(
  options: Options,
  product: dynamic_musl.Product,
  entry: intent.Object,
  toolchain: dynamic_musl.Musl,
  target: Str,
  arch: Str,
) -> Result[List[Str], Error] {
  let repository = intent.string(intent.field(entry, "repository"), f"{product.tool}.repository")?
  fail f"{product.tool}: the lock takes it from {repository}, but only {product.repository} is approved" when repository != product.repository
  let tag = intent.string(intent.field(entry, "tag"), f"{product.tool}.tag")?
  let version = intent.string(intent.field(entry, "version"), f"{product.tool}.version")?
  let asset = intent.object_at(intent.object_at(entry, "assets")?, target)?
  let name = intent.string(intent.field(asset, "name"), f"{product.tool}.{target}.name")?
  let digest = intent.string(intent.field(asset, "sha256"), f"{product.tool}.{target}.sha256")?
  let size = intent.field(asset, "size").require(Int)?
  let download = options.work / tag / name
  fetch(repository, tag, name, download)
  let data = download.read_bytes()?
  fail f"{name}: {data.len()} bytes, the lock records {size}" when data.len() != size
  fail f"{name}: SHA-256 does not match the lock" when hash.sha256(data).hex() != digest
  let work = if options.work.starts_with(p"/") { options.work } else { fs.cwd()? / options.work }
  let root = work / f"{product.tool}-{target}"
  root.remove()
  archive.extract(download, root, format: .Tar, compression: .Xz)
  var problems = dynamic_musl.check_images(dynamic_musl.images(root)?, product, arch)
  let record_name = product.provenance.asset.replace("{tool}", with: product.tool)
    .replace("{version}", with: version)
    .replace("{target}", with: target)
  let record_file = options.work / tag / record_name
  fetch(repository, tag, record_name, record_file)
  problems += dynamic_musl.check_provenance(codec.decode("json", record_file.read_text()?)?, product, arch, toolchain)
  if options.smoke and problems.is_empty() {
    fail f"{product.tool}: run the smoke on a native {arch} host" when arch != native_arch()?
    let platform = if arch == "x86_64" { "linux/amd64" } else { "linux/arm64" }
    let program = f"/product/{product.smoke[0]}"
    let mount = f"{root}:/product:ro"
    let image = toolchain.image
    let arguments = product.smoke[1..]
    let result = run.capture --text docker run --rm --network none --platform $platform -v $mount $image $program \
      @arguments
    if ! result.status.ok {
      problems += [f"{product.tool}: smoke failed in {toolchain.image}: {result.stderr.trim()}"]
    }
  }

  Ok(problems)
}

proc execute(options: Options) -> Result[Int, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = codec.read("toml", catalog.parent() / "policy/release-policy.toml")?.require(intent.Object)?
  let products = dynamic_musl.products(intent.object_at(policy, "binary")?)?
  let toolchain = dynamic_musl.musl(codec.read("toml", catalog.parent() / "policy/musl-toolchain.toml")?.require()?)?
  let target = options.target ?? f"{native_arch()?}-unknown-linux-musl"
  let arch = target.split("-")[0]
  fail f"unsupported target {target}" unless target in ["x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
  let lock = codec.decode("json", options.lock.read_text()?)?.require(intent.Object)?
  let entries = intent.object_at(lock, "tools")?
  var failed = 0
  for tool in options.tools {
    let matched = [product for product in products if product.tool == tool]
    if matched.is_empty() {
      io.write_stderr(f"dynamic-musl: {tool} is not an approved dynamic-musl product\n")
      failed += 1
      continue
    }

    let problems = qualify(options, matched[0], intent.object_at(entries, tool)?, toolchain, target, arch)?
    for problem in problems { io.write_stderr(f"dynamic-musl: {problem}\n") }
    if problems.is_empty() {
      let smoked = if options.smoke { " and its smoke passed" } else { "" }
      print f"dynamic-musl: {tool} {target} qualifies{smoked}"
    } else {
      failed += 1
    }
  }

  Ok(failed)
}

if args.is_empty() or "-h" in args or "--help" in args {
  io.write_stdout(help)
  exit 0
}

let options = parse(args)

if let Err(problem) = options {
  io.write_stderr(f"dynamic-musl: {problem.message}\n")
  exit 2
}

let outcome = execute(options?)

if let Err(problem) = outcome {
  io.write_stderr(f"dynamic-musl: {problem.message}\n")
  exit 1
}

exit 1 when outcome? != 0
