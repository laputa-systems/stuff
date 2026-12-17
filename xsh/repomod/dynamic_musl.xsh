##! Qualify the owner-approved dynamic-musl products against their declared ELF closure.
##!
##! Node and CPython keep dynamic musl because their in-process native module ABI needs it
##! (owner decision, 2026-12-16). Only the products and paths release-policy.toml names
##! qualify; every other ELF in the archive must still be fully static.

use elf_reader
use fleet.intent

## Where a producer records the musl its build used, and what it must equal.
export type Provenance = {asset: Str, field: Str, expect: Str}

## One product the owner allows to keep dynamic musl, and the paths that may use it.
export type Product = {
  repository: Str,
  tool: Str,
  executables: List[Str],
  modules: List[Str],
  smoke: List[Str],
  provenance: Provenance,
  reason: Str,
}

## The musl facts a qualified product must match, from fleet/policy/musl-toolchain.toml.
export type Musl = {version: Str, image: Str, manifests: Map[Str, Str]}

const fields = ["executables", "modules", "provenance", "reason", "repository", "smoke", "tool"]
const provenance_fields = ["asset", "expect", "field"]
const expectations = ["musl-image", "musl-version"]

pure inside(value: Str, where: Str) -> Result[Str, Error] {
  fail f"{where} must be a relative path inside the archive" when value == "" or value.starts_with("/") or ".." in value.split(
    "/",
  )
  Ok(value)
}

## Read binary.dynamic_musl; an absent table declares no exceptions.
export pure products(binary: intent.Object) -> Result[List[Product], Error] {
  return Ok([]) unless "dynamic_musl" in binary
  guard let rows = intent.field(binary, "dynamic_musl").require(List[Any]) else {
    fail "binary.dynamic_musl must be an array of tables"
  }
  var seen = []
  let result: List[Product] = collect {
    for index in range(rows.len()) {
      let where = f"binary.dynamic_musl[{index}]"
      let row = intent.record(rows[index], where, fields)?
      let repository = intent.string(intent.field(row, "repository"), f"{where}.repository")?
      fail f"{where}.repository must be OWNER/NAME" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(repository)
      let tool = intent.string(intent.field(row, "tool"), f"{where}.tool")?
      fail f"{where}: {tool} is declared twice" when tool in seen
      seen += [tool]
      let executables = [
        inside(item, f"{where}.executables")?
        for item in intent.strings(intent.field(row, "executables"), f"{where}.executables")?
      ]
      fail f"{where}.executables must name at least one path" when executables.is_empty()
      guard let module_list = intent.field(row, "modules").require(List[Any]) else {
        fail f"{where}.modules must be an array"
      }
      let modules = if module_list.is_empty() {
        []
      } else {
        [inside(item, f"{where}.modules")? for item in intent.strings(module_list, f"{where}.modules")?]
      }
      let smoke = intent.strings(intent.field(row, "smoke"), f"{where}.smoke")?
      fail f"{where}.smoke must start with a program inside the archive" when smoke.is_empty()
      let _ = inside(smoke[0], f"{where}.smoke[0]")?
      let record = intent.record(intent.field(row, "provenance"), f"{where}.provenance", provenance_fields)?
      let provenance: Provenance = Provenance(
        asset: intent.string(intent.field(record, "asset"), f"{where}.provenance.asset")?,
        field: intent.string(intent.field(record, "field"), f"{where}.provenance.field")?,
        expect: intent.choice(intent.field(record, "expect"), expectations, f"{where}.provenance.expect")?,
      )
      yield {
        repository,
        tool,
        executables,
        modules,
        smoke,
        provenance,
        reason: intent.string(intent.field(row, "reason"), f"{where}.reason")?,
      }
    }
  }
  Ok(result)
}

## Read the musl version and pinned Alpine image a dynamic product must have been built with.
export pure musl(lock: intent.Object) -> Result[Musl, Error] {
  let upstream = intent.object_at(lock, "upstream")?
  let stable = intent.object_at(intent.object_at(lock, "channels")?, "stable")?
  let manifests = intent.object_at(stable, "manifests")?
  Ok({
    version: intent.string(intent.field(upstream, "version"), "musl-toolchain upstream.version")?,
    image: intent.string(intent.field(stable, "image"), "musl-toolchain channels.stable.image")? + "@" + intent.string(
      intent.field(stable, "index_digest"),
      "musl-toolchain channels.stable.index_digest",
    )?,
    manifests: {
      amd64: intent.string(intent.field(manifests, "amd64"), "manifests.amd64")?,
      arm64: intent.string(intent.field(manifests, "arm64"), "manifests.arm64")?,
    },
  })
}

pure segment(pattern: Str) -> Str {
  let pieces = [rx"[.^$+{}()|\\\[\]?]".replace(piece, with: "\\$0") for piece in pattern.split("*")]
  pieces.join("[^/]*")
}

## Match an archive path against a pattern where `*` never crosses `/`.
export pure matches(pattern: Str, value: Str) -> Bool {
  regex.compile("^" + segment(pattern) + "$").matches(value)
}

pure scoped(patterns: List[Str], value: Str) -> Bool {
  ! [pattern for pattern in patterns if matches(pattern, value)].is_empty()
}

## The musl dynamic loader path for one architecture.
export pure loader(arch: Str) -> Str { f"/lib/ld-musl-{arch}.so.1" }

## The musl libc soname Alpine-built images name in DT_NEEDED.
export pure libc(arch: Str) -> Str { f"libc.musl-{arch}.so.1" }

## One ELF image found in an extracted archive, with its archive-relative path.
export type Image = {path: Str, image: elf_reader.Elf}

## Check every ELF image of one extracted product; the result lists each violation.
export pure check_images(images: List[Image], product: Product, arch: Str) -> List[Str] {
  let in_scope = [item for item in images if scoped([@product.executables, @product.modules], item.path)]
  let bundled: List[Str] = collect {
    for item in in_scope {
      yield item.path.split("/")[-1]
      if let name = item.image.soname { yield name }
    }
  }

  let problems: List[Str] = collect {
    for pattern in product.executables {
      yield f"{product.tool}: no ELF executable matches {pattern}" when [item for item in images if matches(
        pattern,
        item.path,
      )].is_empty()
    }

    for item in images {
      let {image, path, ..} = item
      yield f"{path}: {image.machine} image in an {arch} archive" when image.machine != arch
      yield f"{path}: requires glibc symbol versions" when image.glibc
      if scoped(product.executables, path) {
        yield f"{path}: interpreter {image.interpreter ?? "none"}, expected {loader(arch)}" when image.interpreter != loader(
          arch,
        )
        yield f"{path}: kind {image.kind}, expected an executable or PIE" unless image.kind in ["executable", "pie"]
      } else if scoped(product.modules, path) {
        yield f"{path}: a shared module must not name an interpreter" when image.interpreter != null
        yield f"{path}: kind {image.kind}, expected a shared module" when image.kind != "shared"
      } else {
        yield f"{path}: dynamic ELF outside the {product.tool} exception" when image.interpreter != null or ! image.needed.is_empty()
        continue
      }

      for name in image.needed {
        yield f"{path}: undeclared dependency {name}" unless name == libc(arch) or name in bundled
      }

      for entry in image.runpaths {
        yield f"{path}: run path {entry} is not relative to \$ORIGIN" unless entry == "$ORIGIN" or entry.starts_with(
          "$ORIGIN/",
        )
      }
    }
  }
  problems
}

## Walk an extracted archive without following links and parse each ELF image.
export proc images(root: Path) [fs, error] -> Result[List[Image], Error] {
  let entries = fs.walk(root, gitignore: false, hidden: true)?.collect()
  let found: List[Image] = collect {
    for entry in entries {
      continue unless entry.kind == "file"
      if let image = elf_reader.read(entry.path)? {
        yield {path: entry.path.relative_to(root).display(), image}
      }
    }
  }

  Ok(found)
}

pure walk_field(value: Any, parts: List[Str]) -> List[Any] {
  return [value] when parts.is_empty()
  let head = parts[0]
  if head.ends_with("[]") {
    guard let data = value.require(intent.Object) else { return [] }
    guard let items = intent.field(data, head[..head.count_chars() - 2]).require(List[Any]) else { return [] }
    let found: List[Any] = collect {
      for item in items {
        for inner in walk_field(item, parts[1..]) { yield inner }
      }
    }
    return found
  }

  guard let data = value.require(intent.Object) else { return [] }
  return [] unless head in data
  walk_field(intent.field(data, head), parts[1..])
}

## Check the producer's build record against the pinned musl toolchain.
export pure check_provenance(record: Any, product: Product, arch: Str, toolchain: Musl) -> List[Str] {
  let values = walk_field(record, product.provenance.field.split("."))
  let expected = if product.provenance.expect == "musl-version" {
    toolchain.version
  } else {
    toolchain.manifests.get(if arch == "x86_64" { "amd64" } else { "arm64" }) ?? ""
  }
  if values.is_empty() { return [f"{product.tool}: {product.provenance.asset} has no {product.provenance.field}"] }
  let problems: List[Str] = collect {
    for value in values {
      let text = value.require(Str) ?? "a non-string value"
      yield f"{product.tool}: {product.provenance.field} is {text}, expected {expected}" when text != expected
    }
  }
  problems
}
