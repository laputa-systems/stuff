##! Read what a released archive, native file or OCI image layout actually contains.
##!
##! Members are extracted into new directories and read as data; nothing is executed.

use elf_reader
use fleet.intent

## A text member or release asset, by path.
export type Document = {path: Str, text: Str}

## A library found in a native file through text that its own source puts there. `copyleft` is set
## when that text, or the library's only upstream terms, are the GPL or LGPL. `names` are the lowercase
## names a notice may use for it.
export type Library = {name: Str, names: List[Str], path: Str, evidence: Str, copyleft: Bool}

## A Rust crate that a native file records.
export type Crate = {name: Str, version: Str}

## The facts read from one artifact or one platform of an image. `unlisted` holds the native files
## without cargo-auditable data, `undecoded` what could not be read as text or JSON, `removed` the notices that a later image layer deletes.
export type Contents = {
  digests: Map[Str, Str],
  documents: List[Document],
  undecoded: List[Str],
  removed: List[Str],
  offers: List[Str],
  sboms: List[Document],
  unlisted: List[Str],
  packed: List[Str],
  libraries: List[Library],
  crates: List[Crate],
}

## One readable part of an artifact; `label` is an image platform, empty for an archive.
export type Part = {label: Str, contents: Contents}

type Member = {path: Str, file: Path}

type Entry = {path: Str, file: Bool, directory: Bool}

## What a release asset can be opened as.
export enum Kind { ArchiveFile, NativeFile, ImageLayout, OtherFile }

type Mark = {name: Str, needle: Bytes, pattern: Regex}

type Tree = {members: List[Member], removed: List[Str]}

type Image = {label: Str, layers: List[Str]}

const max_output = 8589934592
const legal_name = rx"(?i)(?:^|/)(?:[^/]*[-_.])?(?:(?:un)?licen[cs]es?|copying|copyright|notices?|credits)(?:[-_.][^/]*)?$|(?:^|/)readme\.ijg$"
const legal_directory = rx"(?i)(?:^|/)licen[cs]es/"
const code_name = rx"(?i)\.(?:py|pyc|pyi|h|hpp|c|cc|js|mjs|ts|rs|rt|go|zig|xsh|sh|so|a|o|png|svg)$"
const offer_name = rx"(?i)(?:^|/)(?:[^/]*[-_.])?(?:source[-_]?offer|written[-_]?offer|corresponding[-_]?source|sources)(?:\.(?:md|txt))?$"
const sbom_name = rx"(?i)(?:\.spdx(?:\.[a-z0-9]+)?|\.cdx\.(?:json|xml)|(?:^|[/._-])(?:sbom|bom)[^/]*\.(?:json|xml))$"
const archive_name = rx"(?i)\.(?:tar(?:\.[a-z0-9]+)?|tgz|txz|tbz2?|zip)$"
const crate_path = rx"^registry/src/[^/]+/([A-Za-z0-9_-]+)-([0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9.+-]*)/"
const crate_anchor = b"registry/src/"
const native_magics = [
  b"\x7fELF",
  b"\xcf\xfa\xed\xfe",
  b"\xce\xfa\xed\xfe",
  b"\xca\xfe\xba\xbe",
  b"!<arch>\n",
  b"MZ",
  b"\0asm",
]
const archive_magics = [b"\x1f\x8b", b"\xfd7zXZ\0", b"(\xb5/\xfd", b"BZh", b"PK\x03\x04"]
const packed_magics = [b"hsqs", b"070701"]
const copyleft_only = ["BusyBox", "Linux"]
const aliases: Map[Str, List[Str]] = {
  Linux: ["linux kernel", "linus torvalds"],
  "Rust standard library": ["rust standard library", "the rust project developers", "rust project contributors"],
  zstd: ["zstd", "zstandard"],
}
const layer_types = [
  "application/vnd.oci.image.layer.v1.tar",
  "application/vnd.oci.image.layer.v1.tar+gzip",
  "application/vnd.oci.image.layer.v1.tar+zstd",
  "application/vnd.docker.image.rootfs.diff.tar.gzip",
]
const index_types = [
  "application/vnd.oci.image.index.v1+json",
  "application/vnd.docker.distribution.manifest.list.v2+json",
]

# Each needle is text the library's own source compiles in, so finding it shows the code is there.
# A library without a row is not detected.
const marks: List[Mark] = [
  {name: "musl", needle: b"No error information\0Illegal byte sequence\0", pattern: rx"^No error information"},
  {name: "OpenSSL", needle: b"OpenSSL ", pattern: rx"^OpenSSL [0-9]+\.[0-9.]+[a-z]* [0-9]+ [A-Z][a-z]+ [0-9]{4}"},
  {name: "zlib", needle: b"inflate 1.", pattern: rx"^inflate 1\.[0-9.]+ Copyright 1995-[0-9]{4}"},
  {name: "zlib", needle: b"deflate 1.", pattern: rx"^deflate 1\.[0-9.]+ Copyright 1995-[0-9]{4}"},
  {name: "zstd", needle: b"Frame requires too much memory for decoding", pattern: rx"^Frame requires too much memory"},
  {name: "bzip2", needle: b"bzip2/libbzip2: internal error", pattern: rx"^bzip2/libbzip2: internal error"},
  {name: "mimalloc", needle: b"mimalloc: ", pattern: rx"^mimalloc: "},
  {name: "Expat", needle: b"expat_", pattern: rx"^expat_[0-9]+\.[0-9]+\.[0-9]+"},
  {name: "ncurses", needle: b"ncurses ", pattern: rx"^ncurses [0-9]+\.[0-9]+\.[0-9]+"},
  {name: "FFmpeg", needle: b"libavcodec license: ", pattern: rx"^libavcodec license: [ -~]+"},
  {name: "FFmpeg", needle: b"libavformat license: ", pattern: rx"^libavformat license: [ -~]+"},
  {name: "FFmpeg", needle: b"libavutil license: ", pattern: rx"^libavutil license: [ -~]+"},
  {name: "BusyBox", needle: b"BusyBox v", pattern: rx"^BusyBox v[0-9]+\.[0-9]+[0-9.]*"},
  {name: "Linux", needle: b"Linux version ", pattern: rx"^Linux version [0-9]+\.[0-9]+[0-9.]*"},
  {name: "Rust standard library", needle: b"/rustc/", pattern: rx"^/rustc/[0-9a-f]{40}/library/"},
]

pure starts(data: Bytes, magics: List[Bytes]) -> Bool {
  ! [magic for magic in magics if data.len() >= magic.len() and data[..magic.len()] == magic].is_empty()
}

pure base(path: Str) -> Str { path.split("/")[-1] }

## Whether a path names a licence or notice text rather than source code.
export pure legal(path: Str) -> Bool {
  ! code_name.matches(path) and (legal_name.matches(path) or legal_directory.matches(path))
}

## Whether a path names a software bill of materials.
export pure sbom(path: Str) -> Bool { sbom_name.matches(path) }

pure printable(data: Bytes, at: Int, limit: Int) -> Str {
  let end = if at + limit > data.len() { data.len() } else { at + limit }
  let window = data[at..end]
  let content = window[..window.find(b"\0") ?? window.len()]
  if let Ok(text) = content.utf8() { return text }
  var length = 0
  for value in content {
    break when value < 32 or value > 126
    length += 1
  }

  content[..length].utf8() ?? ""
}

pure libraries_in(data: Bytes, path: Str) -> List[Library] {
  var found: List[Library] = []
  for mark in marks {
    continue when mark.name in [library.name for library in found]
    var at = 0
    loop {
      guard let hit = data.find(mark.needle, start: at) else { break }
      let text = printable(data, hit, 120)
      let matched = mark.pattern.find(text)
      if ! matched.is_empty() {
        let evidence = matched[0].text
        let copyleft = mark.name in copyleft_only or "GPL version" in evidence
        let names = aliases.get(mark.name) ?? [mark.name.lower()]
        found += [Library(name: mark.name, names:, path:, evidence:, copyleft:)]
        break
      }

      at = hit + mark.needle.len()
    }
  }

  found
}

pure crates_in(data: Bytes) -> List[Crate] {
  var at = 0
  let found: List[Crate] = collect {
    loop {
      guard let hit = data.find(crate_anchor, start: at) else { break }
      at = hit + crate_anchor.len()
      let parts = crate_path.captures(printable(data, hit, 240))
      continue when parts.is_empty()
      yield Crate(name: parts[1], version: parts[2])
    }
  }
  found
}

# Use memory for ordinary .dep-v0 lists; retry the previous file reader only on the size limit.
proc audited_text(packed: Bytes, scratch: Path) -> Result[Str, Error] {
  let decoded = compression.decompress(packed, .Zlib, max_bytes: 16MiB)
  if let Ok(plain) = decoded { return plain.utf8() }
  fail "cannot decode .dep-v0" unless decoded is Err(.Limit {..})

  let source = scratch / "dep-v0.z"
  let plain = scratch / "dep-v0.json"
  source.write(packed)
  compression.transform(source:, destination: plain, format: "zlib", decode: true, overwrite: true)
  plain.read_text()
}

# cargo-auditable writes a zlib-compressed JSON package list to the .dep-v0 section.
proc audited(data: Bytes, scratch: Path) -> Result[List[Crate]?, Error] {
  guard let packed = elf_reader.section(data, ".dep-v0") ?? null else { return Ok(null) }
  let document = json.decode(audited_text(packed, scratch)?)?.require(intent.Object)?
  let rows = intent.field(document, "packages").require(List[intent.Object])?
  let crates: List[Crate] = collect {
    for row in rows {
      continue when intent.field(row, "kind") is "build" or intent.field(row, "source") is "local"
      let name = intent.string(intent.field(row, "name"), "package name")?
      yield Crate(name:, version: intent.string(intent.field(row, "version"), "package version")?)
    }
  }

  Ok(crates)
}

pure crate_key(crate: Crate) -> Str { f"{crate.name} {crate.version}" }

proc survey(tree: Tree, scratch: Path) -> Result[Contents, Error] {
  var digests: Map[Str, Str] = {}
  var documents: List[Document] = []
  var undecoded = []
  var offers = []
  var sboms: List[Document] = []
  var unlisted = []
  var packed = []
  var libraries: List[Library] = []
  var crates: List[Crate] = []
  var seen: Set[Str] = set.empty()
  for member in tree.members {
    let {path, file} = member
    let digest = hash.sha256(file)?.hex()
    digests[path] = digest
    let head = file.read_prefix(8)?
    if starts(head, native_magics) {
      continue when digest in seen
      seen = seen.add(digest)
      let data = file.read_bytes()?
      libraries += libraries_in(data, path)
      if let Ok(listed) = audited(data, scratch) {
        unlisted += [path] when listed == null
        crates += listed ?? crates_in(data)
      } else {
        undecoded += [f"{path} section .dep-v0"]
        unlisted += [path]
        crates += crates_in(data)
      }
    } else if sbom(path) or legal(path) {
      if let Ok(text) = file.read_text() {
        let document = Document(path:, text:)
        if sbom(path) { sboms += [document] } else { documents += [document] }
      } else {
        undecoded += [path]
      }
    } else if starts(head, archive_magics) or starts(head, packed_magics) {
      packed += [path]
    }

    if offer_name.matches(path) and ! head.is_empty() { offers += [path] }
  }

  let distinct = crates |> unique-by(crate_key) |> sort-by .name |> collect()
  Ok({
    digests,
    documents,
    undecoded,
    removed: tree.removed,
    offers,
    sboms,
    unlisted,
    packed,
    libraries,
    crates: distinct,
  })
}

pure tidy(path: Str) -> Str {
  var clean = path
  while clean.starts_with("./") { clean = clean[2..] }
  while clean.ends_with("/") { clean = clean[..clean.count_chars() - 1] }
  clean
}

# Only regular files and hard links are extracted, so a link or device in the artifact is never created.
proc unpack(source: Path, dest: Path) -> Result[List[Entry], Error] {
  dest.mkdir()
  if starts(source.read_prefix(8)?, [b"PK\x03\x04"]) {
    let listed = archive.list(source, .Zip, max_output:)?.collect()
    let files = [entry.path for entry in listed if entry.kind == .File]
    if ! files.is_empty() { archive.extract(source, dest / "tree", format: .Zip, members: files, max_output:) }
    return Ok(
      [
        Entry(path: tidy(entry.path.display()), file: entry.kind == .File, directory: entry.kind == .Directory)
        for entry in listed
      ],
    )
  }

  let listed = archive.list(source, .Tar, max_output:)?.collect()
  let files = [entry.path for entry in listed if entry.kind == .File or entry.kind == .Hardlink]
  if ! files.is_empty() { archive.extract(source, dest / "tree", format: .Tar, members: files, max_output:) }
  Ok(
    [
      Entry(
        path: tidy(entry.path.display()),
        file: entry.kind == .File or entry.kind == .Hardlink,
        directory: entry.kind == .Directory,
      )
      for entry in listed
    ],
  )
}

pure ancestors(path: Str) -> List[Str] {
  let parts = path.split("/")
  [parts[..count].join("/") for count in range(parts.len()) if count > 0]
}

pure touches(paths: List[Str], names: Set[Str]) -> Bool { ! [path for path in paths if path in names].is_empty() }

# Apply image layers in order. A whiteout hides lower layers only, never its own layer.
proc flatten(layers: List[Path], scratch: Path) -> Result[Tree, Error] {
  var present: Map[Str, Path] = {}
  let removed = collect {
    for index, layer in layers {
      let dest = scratch / f"layer-{index}"
      let entries = unpack(layer, dest)?
      var hidden: Set[Str] = set.empty()
      var opaque: Set[Str] = set.empty()
      var directories: Set[Str] = set.empty()
      for entry in entries {
        let name = base(entry.path)
        let parents = ancestors(entry.path)
        let parent = if parents.is_empty() { "" } else { parents[-1] }
        for directory in parents { directories = directories.add(directory) }
        if name == ".wh..wh..opq" {
          opaque = opaque.add(parent)
        } else if name.starts_with(".wh.") {
          hidden = hidden.add(if parent == "" { name[4..] } else { f"{parent}/{name[4..]}" })
        } else if entry.directory {
          directories = directories.add(entry.path)
        } else {
          hidden = hidden.add(entry.path)
        }
      }

      let gone = [
        path
        for path in present.keys()
        if path in directories or touches([path, @ancestors(path)], hidden) or touches(["", @ancestors(path)], opaque)
      ]
      let added = [entry.path for entry in entries if entry.file and ! base(entry.path).starts_with(".wh.")]
      for path in gone {
        present = present.remove(path)
        yield path when legal(path)
      }

      for path in added { present[path] = dest / "tree" / path }
    }
  }
  let members = [Member(path: item.key, file: item.value) for item in present]
  Ok(Tree(members:, removed: [path for path in removed if path not in present]))
}

proc blob(layout: Path, digest: Str) -> Result[Path, Error] {
  fail f"unsupported OCI digest {digest}" unless rx"^sha256:[0-9a-f]{64}$".matches(digest)
  let file = layout / "blobs/sha256" / digest[7..]
  fail f"OCI blob {digest} does not match its digest" unless hash.sha256(file)?.hex() == digest[7..]
  Ok(file)
}

proc images(layout: Path, document: intent.Object, depth: Int) -> Result[List[Image], Error] {
  fail "OCI index nests too deeply" when depth > 4
  var found: List[Image] = []
  for row in intent.field(document, "manifests").require(List[intent.Object])? {
    let digest = intent.string(intent.field(row, "digest"), "OCI descriptor digest")?
    let platform = if "platform" in row { intent.object_at(row, "platform")? } else { {} }
    let label = [intent.field(platform, key).require(Str) ?? "unknown" for key in ["os", "architecture"]].join("/")
    let data = json.decode(blob(layout, digest)?.read_text()?)?.require(intent.Object)?
    if intent.field(row, "mediaType").require(Str)? in index_types {
      found += images(layout, data, depth + 1)?
      continue
    }

    let layers: List[Str] = collect {
      for layer in intent.field(data, "layers").require(List[intent.Object])? {
        let media = intent.string(intent.field(layer, "mediaType"), "OCI layer mediaType")?
        fail f"{label}: unsupported OCI layer type {media}" unless media in layer_types
        yield intent.string(intent.field(layer, "digest"), "OCI layer digest")?
      }
    }
    found += [Image(label:, layers:)]
  }

  Ok(found)
}

proc image_parts(layout: Path, scratch: Path) -> Result[List[Part], Error] {
  let index = json.decode((layout / "index.json").read_text()?)?.require(intent.Object)?
  let found = images(layout, index, 0)?
  fail "OCI layout has no image manifest" when found.is_empty()
  let parts: List[Part] = collect {
    for number, image in found {
      let work = scratch / f"image-{number}"
      work.mkdir()
      let blobs = [blob(layout, digest)? for digest in image.layers]
      yield Part(image.label, survey(flatten(blobs, work)?, work)?)
    }
  }
  Ok(parts)
}

## Decide what a release asset can be opened as. An asset named as an archive is one whatever its bytes.
export proc kind(file: Path) [fs, error] -> Result[Kind, Error] {
  return Ok(if (file / "oci-layout").is_file() { ImageLayout } else { OtherFile }) when file.is_dir()
  return Ok(ArchiveFile) when archive_name.matches(file.name())
  let head = file.read_prefix(8)?
  Ok(
    if starts(head, native_magics) {
      NativeFile
    } else if starts(head, archive_magics) {
      ArchiveFile
    } else {
      OtherFile
    },
  )
}

## Read every part of one asset, using `scratch` as a new, empty directory.
export proc read(file: Path, scratch: Path) [fs, error] -> Result[List[Part], Error] {
  scratch.mkdir()
  let found = kind(file)?
  return image_parts(file, scratch) when found == ImageLayout
  if found == NativeFile {
    let tree = Tree(members: [Member(path: file.name(), file:)], removed: [])
    return Ok([Part("", survey(tree, scratch)?)])
  }

  let entries = unpack(file, scratch)?
  let root = scratch / "tree"
  let paths = [entry.path for entry in entries if entry.file]
  return image_parts(root, scratch) when "oci-layout" in paths and "index.json" in paths
  let members = [Member(path:, file: root / path) for path in set.from(paths).to_list() |> sort |> collect()]
  Ok([Part("", survey(Tree(members:, removed: []), scratch)?)])
}
