##! Typed policy data for the fleet's pinned musl toolchain.
use fleet.intent
use musl

type Object = Map[Str, Any]

## A tool archive and its verified SHA-256.
export type Archive = {url: Str, sha256: Str}

## One Alpine release channel and its per-architecture packages.
export type Channel = {
  branch: Str,
  image: Str,
  index_digest: Str,
  release: Str,
  manifests: Map[Str, Str],
  packages: Map[Str, Map[Str, Str]],
}

## Compiler, linker and Rust toolchain version and archive pins.
export type Toolchain = {
  llvm_version: Str,
  llvm_release: Str,
  mold_version: Str,
  mold_release: Str,
  rustup_version: Str,
  musl_sha256: Str,
  archives: Map[Str, Map[Str, Archive]],
}

## Repository-specific musl migration adapter.
export type Adapter = {
  kind: Str,
  lock: Str?,
  workflow: Str?,
  dockerfile: Str?,
  zig_version: Str?,
  zig_archive_sha256: Str?,
}

## OCI image reference and digest.
export type Image = {reference: Str, digest: Str}

## An explicit exception for stock Alpine image use.
export type StockAlpineExemption = {repository: Str, paths: List[Str], reason: Str}

## Parsed and validated fleet musl policy.
export type Lock = {
  upstream_version: Str,
  upstream_released: Str,
  channels: Map[Str, Channel],
  toolchain: Toolchain,
  adapters: Map[Str, Adapter],
  image: Image?,
  alpine_image: Image?,
  stock_alpine_exemptions: List[StockAlpineExemption],
  owner_rebuilds: Map[Str, Map[Str, Str]],
}

pure optional_text(row: Object, key: Str) -> Str? {
  if let Ok(value) = intent.field(row, key).require(Str) { return value }
  null
}

pure optional_image(doc: Object, key: Str) -> Result[Image?, Error] {
  return Ok(null) unless key in doc
  let row = musl.table(doc, key)?
  Ok(Image(reference: musl.text(row, "reference")?, digest: musl.text(row, "digest")?))
}

pure read_channel(row: Object) -> Result[Channel, Error] {
  let raw_manifests = musl.table(row, "manifests")?
  let manifests = raw_manifests.require(Map[Str, Str])?
  let raw = musl.table(row, "packages")?
  var packages: Map[Str, Map[Str, Str]] = {}
  for {key, value} in raw { packages = packages.set(key, value.require()?) }
  Ok(
    Channel(
      branch: musl.text(row, "branch")?,
      image: musl.text(row, "image")?,
      index_digest: musl.text(row, "index_digest")?,
      release: musl.text(row, "release")?,
      manifests:,
      packages:,
    ),
  )
}

pure read_toolchain(row: Object) -> Result[Toolchain, Error] {
  let raw = musl.table(row, "archives")?
  var archives: Map[Str, Map[Str, Archive]] = {}
  for {key: tool, value} in raw {
    let arches = musl.object(value, tool)?
    var entries: Map[Str, Archive] = {}
    for {key: arch, value: raw_entry} in arches {
      let entry = musl.object(raw_entry, arch)?
      entries = entries.set(arch, Archive(url: musl.text(entry, "url")?, sha256: musl.text(entry, "sha256")?.lower()))
    }

    archives = archives.set(tool, entries)
  }

  Ok(
    Toolchain(
      llvm_version: musl.text(row, "llvm_version")?,
      llvm_release: musl.text(row, "llvm_release")?,
      mold_version: musl.text(row, "mold_version")?,
      mold_release: musl.text(row, "mold_release")?,
      rustup_version: musl.text(row, "rustup_version")?,
      musl_sha256: musl.text(row, "musl_sha256")?.lower(),
      archives:,
    ),
  )
}

## Parse a TOML policy after validating the shared schema.
export pure parse(source: Str) -> Result[Lock, Error] {
  musl.reject_temporal_values(source)
  let decoded = codec.decode("toml", source) ?? { fail f"musl-toolchain.toml is invalid TOML: {.message}" }
  let doc = musl.object(decoded, "musl-toolchain.toml")?
  musl.validate_lock(doc)
  let upstream = musl.table(doc, "upstream")?
  let raw_channels = musl.table(doc, "channels")?
  var channels: Map[Str, Channel] = {}
  for {key, value} in raw_channels { channels = channels.set(key, read_channel(musl.object(value, key)?)?) }
  let toolchain = read_toolchain(musl.table(doc, "toolchain")?)?
  let raw_adapters = musl.table(doc, "adapters")?
  var adapters: Map[Str, Adapter] = {}
  for {key, value} in raw_adapters {
    let row = musl.object(value, key)?
    let zig_sha = optional_text(row, "zig_archive_sha256")
    adapters = adapters.set(
      key,
      Adapter(
        kind: musl.text(row, "kind")?,
        lock: optional_text(row, "lock"),
        workflow: optional_text(row, "workflow"),
        dockerfile: optional_text(row, "dockerfile"),
        zig_version: optional_text(row, "zig_version"),
        zig_archive_sha256: zig_sha?.lower(),
      ),
    )
  }

  let entries = intent.field(doc, "stock_alpine_exemptions").require(List[Any]) ?? []
  let exemptions: List[StockAlpineExemption] = collect {
    for value in entries {
      let row = musl.object(value, "stock_alpine_exemptions")?
      yield StockAlpineExemption(
        repository: musl.text(row, "repository")?,
        paths: intent.field(row, "paths").require()?,
        reason: musl.text(row, "reason")?,
      )
    }
  }
  var rebuilds: Map[Str, Map[Str, Str]] = {}
  if "owner_rebuilds" in doc {
    for {key, value} in musl.table(doc, "owner_rebuilds")? { rebuilds = rebuilds.set(key, value.require()?) }
  }

  Ok(
    Lock(
      upstream_version: musl.text(upstream, "version")?,
      upstream_released: musl.text(upstream, "released")?,
      channels:,
      toolchain:,
      adapters:,
      image: optional_image(doc, "image")?,
      alpine_image: optional_image(doc, "alpine_image")?,
      stock_alpine_exemptions: exemptions,
      owner_rebuilds: rebuilds,
    ),
  )
}

## Load a policy without following a symlink at its final path.
export proc load(file: Path) [fs, error] -> Result[Lock, Error] {
  fail f"musl-toolchain.toml is a symlink: {file}" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read musl-toolchain.toml at {file}: {.message}" }
  parse(source)
}

## Look up a named channel.
export pure channel(lock: Lock, name: Str) -> Result[Channel, Error] {
  guard let result = lock.channels.get(name) else { fail f"unknown musl channel: {name}" }
  Ok(result)
}
