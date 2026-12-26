##! Released-artifact notice checks on real archives and OCI layouts built by each test.
use artifact_contents
use elf_reader
use finding
use fleet.intent
use release_notices

const mit = """
MIT License

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies.
"""

const gpl = "GNU GENERAL PUBLIC LICENSE\nVersion 2, June 1991\n"
const lgpl = "GNU LESSER GENERAL PUBLIC LICENSE\nVersion 2.1, February 1999\n"
const musl = b"\x7fELF\0No error information\0Illegal byte sequence\0Domain error\0"
const plain = b"\x7fELF\0nothing recognisable\0"
const grant = "license = 'MIT'\n"
const enforced = "license = 'MIT'\nenforce_release_notices = true\n"

type Files = Map[Str, Bytes]

proc tree(root: Path, files: Files) -> Result[Path, Error] {
  root.mkdir()
  for {key: path, value: content} in files {
    let file = root / path
    file.parent().mkdir()
    file.write(content)
  }

  Ok(root)
}

proc pack(base: Path, name: Str, files: Files) -> Result[release_notices.Asset, Error] {
  let root = tree(base / f"{name}.d", files)?
  let file = base / "release" / name
  file.parent().mkdir()
  archive.create(file, root, [fp"{path}" for path in files.keys()], .Tar)
  Ok({name, file})
}

proc loose(base: Path, name: Str, content: Bytes) -> Result[release_notices.Asset, Error] {
  let file = base / "release" / name
  file.parent().mkdir()
  file.write(content)
  Ok({name, file})
}

proc check(base: Path, entry: Str, assets: List[release_notices.Asset]) -> Result[List[finding.Finding], Error] {
  base.mkdir()
  let policy = base / "licensing.toml"
  policy.write("version = 2\n[projects.'acme/tool']\n" + entry)
  release_notices.check("acme/tool", assets, policy, base / "work")
}

pure coded(rows: List[finding.Finding], code: Str) -> List[Str] { [row.message for row in rows if row.code == code] }

pure severities(rows: List[finding.Finding]) -> List[Str] {
  set.from([row.severity for row in rows]).to_list() |> sort |> collect()
}

pure license() -> Bytes { bytes.from_text(mit) }

test a_present_permissive_notice_is_accepted_and_a_missing_one_reported [fs, error] { |ctx|
  let root = ctx.temp_root
  let good = check(root, grant, [pack(root, "good.tar.xz", {"tool/bin/tool": plain, "tool/LICENSE": license()})?])?
  assert coded(good, "no-notice").is_empty() and coded(good, "root-text").is_empty()

  let bad = check(root, grant, [pack(root, "bad.tar.xz", {"tool/bin/tool": plain})?])?
  assert coded(bad, "no-notice").len() == 1
  assert "MIT" in coded(bad, "root-text")[0]
  assert severities(bad) == ["info"]

  let unlicense = pack(
    root,
    "unlicense.tar.xz",
    {"tool/bin/tool": plain, "tool/UNLICENSE": b"This is free and unencumbered\n"},
  )?
  assert coded(check(root, grant, [unlicense])?, "no-notice").is_empty()

  let vendored = pack(root, "vendored.tar.xz", {"bin/tool": plain, "vendor/x/LICENSE": license()})?
  assert coded(check(root, grant, [vendored])?, "root-text").len() == 1
}

test each_licence_in_a_combined_file_is_read [fs, error] { |ctx|
  let permission = "Redistribution and use in source and binary forms, with or without modification, are permitted\n"
  let clause = "Neither the name of the author may be used to endorse or promote products\n"
  let rule = "-----------------------------------------\n"
  let entry = "license = 'BSD-2-Clause'\n"
  let ruled = pack(ctx.temp_root, "ruled.tar.xz", {LICENSE: bytes.from_text(permission + rule + permission + clause)})?
  assert coded(check(ctx.temp_root, entry, [ruled])?, "root-text").is_empty()
  let single = pack(ctx.temp_root, "single.tar.xz", {LICENSE: bytes.from_text(permission + clause)})?
  assert coded(check(ctx.temp_root, entry, [single])?, "root-text").len() == 1
}

test one_alternative_serves_an_or_grant_but_not_an_and_grant [fs, error] { |ctx|
  let asset = pack(ctx.temp_root, "tool.tar.gz", {LICENSE: license()})?
  assert coded(check(ctx.temp_root, "license = 'MIT OR Apache-2.0'\n", [asset])?, "root-text").is_empty()
  let both = coded(check(ctx.temp_root, "license = 'MIT AND Apache-2.0'\n", [asset])?, "root-text")
  assert both.len() == 1 and "no standard Apache-2.0 text" in both[0]
}

test a_static_library_without_a_notice_is_reported [fs, error] { |ctx|
  let root = ctx.temp_root
  let triple = "tool-x86_64-unknown-linux-musl"
  let text = bytes.from_text(mit + "\nBuilt for x86_64-unknown-linux-musl.\n")
  let silent = pack(root, f"{triple}.tar.xz", {[f"{triple}/tool"]: musl, [f"{triple}/LICENSE"]: text})?
  let missing = coded(check(root, grant, [silent])?, "library-notice")
  assert missing.len() == 1 and missing[0].starts_with("musl found in"), missing.join("; ")

  let notice = b"This program contains musl, copyright Rich Felker, et al.\n"
  let named = pack(root, "named.tar.xz", {tool: musl, LICENSE: license(), NOTICE: notice})?
  assert coded(check(root, grant, [named])?, "library-notice").is_empty()
}

test crates_are_named_only_with_a_version_or_alone_on_a_line [fs, error] { |ctx|
  let first = b"/root/.cargo/registry/src/index.crates.io-1/bytes-1.12.2/src/lib.rs"
  let second = b"/root/.cargo/registry/src/index.crates.io-1/bzip2-sys-0.1.13+1.0.8/lib.rs\0"
  let binary = bytes.concat([plain, first, second])
  let vague = pack(ctx.temp_root, "vague.tar.xz", {tool: binary, NOTICE: b"The first bytes of the file.\n"})?
  let missing = coded(check(ctx.temp_root, grant, [vague])?, "crate-notice")
  assert missing.len() == 1 and "of them: bytes 1.12.2, bzip2-sys 0.1.13+1.0.8" in missing[0], missing.join("; ")
  let exact = pack(ctx.temp_root, "exact.tar.xz", {tool: binary, NOTICE: b"bytes 1.12.2 (MIT)\n\n## bzip2-sys\n"})?
  assert coded(check(ctx.temp_root, grant, [exact])?, "crate-notice").is_empty()
}

type Copyleft = {name: Str, binary: Bytes, file: Str, text: Str}

test copyleft_needs_source_information [fs, error] { |ctx|
  let cases = [
    Copyleft(
      name: "lgpl",
      binary: b"\x7fELF\0libavcodec license: LGPL version 2.1 or later\0",
      file: "licenses/FFmpeg-COPYING.LGPLv2.1",
      text: lgpl,
    ),
    Copyleft(name: "gpl", binary: b"\x7fELF\0BusyBox v1.37.0 (2026)\0", file: "licenses/busybox-COPYING", text: gpl),
  ]
  for item in cases {
    let root = ctx.temp_root / item.name
    let files: Files = {lib: item.binary, [item.file]: bytes.from_text(item.text)}
    let bare = pack(root, "bare.tar.xz", files)?
    let silent = check(root, grant, [bare])?
    assert coded(silent, "source").len() == 1 and "no source offer file" in coded(silent, "source")[0]
    assert coded(silent, "library-notice").is_empty()

    let offer = pack(root, "offer.tar.xz", files.set("SOURCES.md", b"Source for every component: ...\n"))?
    let notes = [row for row in check(root, enforced, [offer])? if row.code == "source"]
    assert notes.len() == 1 and notes[0].severity == "info" and "SOURCES.md" in notes[0].message

    let sources = pack(root, "tool-source.tar.xz", {"main.c": b"int main(void) { return 0; }\n"})?
    let beside = [row for row in check(root, grant, [bare, sources])? if row.file == "bare.tar.xz"]
    assert "release asset tool-source.tar.xz" in coded(beside, "source")[0]
  }

  let permissive = pack(ctx.temp_root, "mit.tar.xz", {tool: plain, LICENSE: license()})?
  assert coded(check(ctx.temp_root, grant, [permissive])?, "source").is_empty()
}

test scopes_ship_or_stay_unknown [fs, error] { |ctx|
  let scopes = "scopes = [{ path = 'vendor/x', license = 'GPL-2.0-only' }, { path = 'vendor/y', license = 'ISC' }]\n"
  let asset = pack(ctx.temp_root, "tool.tar.xz", {"tool/LICENSE": license(), "tool/vendor/x/x.c": b"int x;\n"})?
  let rows = check(ctx.temp_root, grant + scopes, [asset])?
  assert coded(rows, "scope-text").len() == 1 and "scope vendor/x is present" in coded(rows, "scope-text")[0]
  assert "GPL-2.0-only text" in coded(rows, "scope-text")[0]
  assert "scope vendor/x (GPL-2.0-only)" in coded(rows, "source")[0]
  assert coded(rows, "scope-unknown").len() == 1
  assert "vendor/y" in coded(rows, "scope-unknown")[0] and "vendor/x" not in coded(rows, "scope-unknown")[0]
}

test unknown_contents_never_pass_silently [fs, error] { |ctx|
  let files: Files = {
    tool: plain,
    LICENSE: license(),
    "rootfs.gz": b"\x1f\x8b\x08\0\0\0\0\0",
    COPYRIGHT: b"\xa9 Acme\n",
  }
  let assets = [pack(ctx.temp_root, "tool.tar.xz", files)?, loose(ctx.temp_root, "Tool.dmg", b"koly")?]
  let rows = check(ctx.temp_root, grant, assets)?
  assert coded(rows, "components").len() == 1
  assert "rootfs.gz" in coded(rows, "packed")[0]
  assert coded(rows, "unopened").len() == 2
  assert coded(rows, "sbom").len() == 1
  assert severities(rows) == ["info"]
  assert severities(check(ctx.temp_root, enforced, assets)?) == ["error"]
}

test a_repository_without_an_entry_is_unknown [fs, error] { |ctx|
  let asset = pack(ctx.temp_root, "tool.tar.xz", {LICENSE: license()})?
  let policy = ctx.temp_root / "other.toml"
  policy.write("version = 2\n[projects.'acme/other']\nlicense = 'MIT'\n")
  let rows = release_notices.check("acme/tool", [asset], policy, ctx.temp_root / "work")?
  assert coded(rows, "inventory").len() == 1 and "unknown: no entry" in coded(rows, "inventory")[0]
  let unresolved = check(ctx.temp_root, "unresolved = 'No root grant.'\n", [asset])?
  assert coded(unresolved, "inventory").len() == 1
}

test a_release_without_an_artifact_is_unknown [fs, error] { |ctx|
  let sums = loose(ctx.temp_root, "SHA256SUMS", b"")?
  for assets in [[], [sums]] {
    let rows = check(ctx.temp_root, enforced, assets)?
    assert rows.len() == 1 and coded(rows, "unopened").len() == 1 and severities(rows) == ["error"]
  }
}

test corrupt_archives_and_policies_are_operational [fs, error] { |ctx|
  let whole = pack(ctx.temp_root, "whole.tar.xz", {LICENSE: license(), tool: musl})?
  let data = whole.file.read_bytes()?
  let cut = loose(ctx.temp_root, "cut.tar.xz", data[..data.len() - 40])?
  let junk = loose(ctx.temp_root, "junk.tar.gz", b"not an archive")?
  let rows = check(ctx.temp_root, grant, [cut, junk])?
  assert [row.kind for row in rows] == ["operational", "operational"]
  assert severities(rows) == ["error"]
  assert [row.file ?? "" for row in rows] == ["cut.tar.xz", "junk.tar.gz"]
  let bad = check(ctx.temp_root, "license = 'MIT'\nenforce_release_notices = 'yes'\n", [whole])?
  assert bad.len() == 1 and bad[0].kind == "operational"
}

test a_bare_native_asset_uses_the_notices_beside_it [fs, error] { |ctx|
  let binary = loose(ctx.temp_root, "tool-x86_64-unknown-linux-musl", musl)?
  let rows = check(ctx.temp_root, grant, [binary, loose(ctx.temp_root, "LICENSE", license())?])?
  assert coded(rows, "root-text").is_empty()
  assert "carries LICENSE beside it" in coded(rows, "no-notice")[0]
  assert coded(rows, "library-notice").len() == 1
}

pure sha(data: Bytes) -> Str { hash.sha256(data).hex() }

pure spdx_2(tool: Str, packages: List[Str]) -> Result[Bytes, Error] {
  let document = {
    spdxVersion: "SPDX-2.3",
    packages: [{name, versionInfo: "1.0.0"} for name in packages],
    files: [{fileName: "./tool", checksums: [{algorithm: "SHA256", checksumValue: tool}]}],
  }
  Ok(bytes.from_text(json.encode(document)?))
}

pure spdx_3(tool: Str, name: Str) -> Result[Bytes, Error] {
  let hashes = [{type: "Hash", algorithm: "sha256", hashValue: tool}]
  let library: intent.Object = {type: "software_Package", name, software_packageVersion: "1.0.0"}
  let member: intent.Object = {type: "software_File", name: "tool", verifiedUsing: hashes}
  let document: intent.Object = {
    "@context": "https://spdx.org/rdf/3.0.1/spdx-context.jsonld",
    "@graph": [library, member],
  }
  Ok(bytes.from_text(json.encode(document)?))
}

test an_sbom_must_parse_name_the_artifact_and_agree [fs, error] { |ctx|
  let root = ctx.temp_root
  let base: Files = {tool: musl, LICENSE: license(), NOTICE: b"musl\n"}
  for index, sbom in [spdx_2(sha(musl), ["musl"])?, spdx_3(sha(musl), "musl")?] {
    let passed = check(root, enforced, [pack(root, f"good-{index}.tar.xz", base.set("tool.spdx.json", sbom))?])?
    assert passed.is_empty(), [row.message for row in passed].join("; ")
  }

  let silent = pack(root, "silent.tar.xz", base.set("tool.spdx.json", spdx_2(sha(musl), ["zlib"])?))?
  let messages = coded(check(root, enforced, [silent])?, "sbom")
  assert messages.len() == 2 and "does not list musl" in messages[0] and "lists 1 package that neither" in messages[1]
  let noticed = pack(
    root,
    "noticed.tar.xz",
    {...base, NOTICE: b"musl\nzlib 1.0.0\n", "tool.spdx.json": spdx_2(sha(musl), ["musl", "zlib", "tool"])?},
  )?
  assert check(root, enforced, [noticed])?.is_empty()

  let foreign = pack(root, "foreign.tar.xz", base.set("tool.spdx.json", spdx_2(sha(plain), ["musl"])?))?
  let rows = check(root, enforced, [foreign])?
  assert "records another SHA-256 for tool" in coded(rows, "sbom")[0]
  assert "names this artifact" in coded(rows, "sbom")[1]
  assert coded(rows, "components").len() == 1

  let broken = pack(root, "broken.tar.xz", base.set("sbom.json", b"{"))?
  let unread = coded(check(root, enforced, [broken])?, "sbom")
  assert unread.len() == 2 and "was not read" in unread[0]
}

pure le(value: Int, width: Int) -> Bytes { bytes.pack_le(value, width) ?? b"" }

pure section_header(name: Int, offset: Int, size: Int) -> Bytes {
  bytes.concat([le(name, 4), le(1, 4), le(0, 8), le(0, 8), le(offset, 8), le(size, 8), bytes.zero(24) ?? b""])
}

## An ELF64 image whose only named section is .dep-v0.
pure audited_elf(data: Bytes) -> Bytes {
  let names = b"\0.dep-v0\0"
  let table = 64 + data.len() + names.len()
  let ident = bytes.concat([b"\x7fELF\x02\x01\x01", bytes.zero(9) ?? b""])
  let fields = bytes.concat([le(2, 2), le(62, 2), le(1, 4), le(0, 8), le(0, 8), le(table, 8), le(0, 4)])
  let counts = bytes.concat([le(64, 2), le(56, 2), le(0, 2), le(64, 2), le(3, 2), le(2, 2)])
  let headers = [
    section_header(0, 0, 0),
    section_header(1, 64, data.len()),
    section_header(0, 64 + data.len(), names.len()),
  ]
  bytes.concat([ident, fields, counts, data, names, @headers])
}

test cargo_auditable_data_is_a_complete_crate_list [fs, error] { |ctx|
  let packages: List[intent.Object] = [
    {name: "tool", version: "0.1.0", source: "local", root: true},
    {name: "cc", version: "1.2.0", source: "crates.io", kind: "build"},
    {name: "anyhow", version: "1.0.104", source: "crates.io"},
  ]
  let plain_file = ctx.temp_root / "deps.json"
  let packed = ctx.temp_root / "deps.z"
  plain_file.write(json.encode({packages})?)
  compression.transform(source: plain_file, destination: packed, format: "zlib")
  let binary = audited_elf(packed.read_bytes()?)
  assert elf_reader.section(binary, ".dep-v0")? == packed.read_bytes()?
  assert elf_reader.section(binary, ".absent")? == null
  let rows = check(ctx.temp_root, grant, [pack(ctx.temp_root, "tool.tar.xz", {tool: binary, LICENSE: license()})?])?
  assert coded(rows, "components").is_empty(), [row.message for row in rows].join("; ")
  assert coded(rows, "crate-notice").len() == 1 and coded(rows, "crate-notice")[0].ends_with(": anyhow 1.0.104")

  let damaged = pack(ctx.temp_root, "damaged.tar.xz", {tool: audited_elf(b"junk"), LICENSE: license()})?
  let unread = check(ctx.temp_root, grant, [damaged])?
  assert coded(unread, "unopened").len() == 1 and coded(unread, "components").len() == 1
}

# Pad valid JSON to exercise the native buffer limit without inventing more crates.
pure audit_document(size: Int) -> Result[Bytes, Error] {
  let packages: List[intent.Object] = [
    {name: "tool", version: "0.1.0", source: "local", root: true},
    {name: "cc", version: "1.2.0", source: "crates.io", kind: "build"},
    {name: "anyhow", version: "1.0.0", source: "crates.io"},
  ]
  let document = bytes.from_text(json.encode({packages})?)
  Ok(bytes.concat([document, b" ".repeat(size - document.len())?]))
}

test cargo_auditable_memory_boundary_keeps_complete_release_notices [fs, error] { |ctx|
  for size in [16MiB, 16MiB + 1] {
    let root = ctx.temp_root / f"{size}"
    let document = audit_document(size)?
    assert document.len() == size
    let packed = compression.compress(document, .Zlib)?
    let binary = audited_elf(packed)
    let asset = pack(
      root,
      "tool.tar.xz",
      {tool: binary, LICENSE: license(), NOTICE: b"anyhow 1.0.0\n", "tool.spdx.json": spdx_2(sha(binary), ["anyhow"])?},
    )?
    let scratch = root / "inspect"
    let parts = artifact_contents.read(asset.file, scratch)?
    assert parts.len() == 1
    let contents = parts[0].contents
    assert contents.crates == [artifact_contents.Crate(name: "anyhow", version: "1.0.0")]
    assert contents.unlisted.is_empty() and contents.undecoded.is_empty()
    let used_file = size > 16MiB
    assert (scratch / "dep-v0.z").exists()? == used_file
    assert (scratch / "dep-v0.json").exists()? == used_file
    let rows = check(root, enforced, [asset])?
    assert rows.is_empty(), [row.message for row in rows].join("; ")
    if used_file {
      # The limit can be reached before a bad trailer is seen. The fallback must still reject it.
      let bad = loose(root, "bad", audited_elf(bytes.concat([packed, b"x"])))?
      let bad_scratch = root / "inspect-bad"
      let unread = artifact_contents.read(bad.file, bad_scratch)?[0].contents
      assert unread.crates.is_empty() and unread.unlisted == ["bad"]
      assert unread.undecoded == ["bad section .dep-v0"]
      assert (bad_scratch / "dep-v0.z").exists()?
      assert ! (bad_scratch / "dep-v0.json").exists()?
    }
  }
}

test cargo_auditable_memory_errors_never_become_complete_or_use_the_file_fallback [fs, error] { |ctx|
  let encoded = compression.compress(b"{\"packages\":[]}", .Zlib)?
  let cases = [
    encoded,
    b"junk",
    encoded[..encoded.len() - 1],
    bytes.concat([encoded, b"x"]),
    compression.compress(b"{", .Zlib)?,
    compression.compress(b"\xff", .Zlib)?,
  ]
  for index, packed in cases {
    let root = ctx.temp_root / f"{index}"
    let binary = audited_elf(packed)
    let asset = pack(root, "tool.tar.xz", {tool: binary, LICENSE: license(), "tool.spdx.json": spdx_2(sha(binary), [])?})?
    let scratch = root / "inspect"
    let contents = artifact_contents.read(asset.file, scratch)?[0].contents
    assert contents.crates.is_empty()
    let complete = index == 0
    assert contents.unlisted == (if complete { [] } else { ["tool"] })
    assert contents.undecoded == (if complete { [] } else { ["tool section .dep-v0"] })
    assert ! (scratch / "dep-v0.z").exists()?
    assert ! (scratch / "dep-v0.json").exists()?
    for entry in [grant, enforced] {
      let rows = check(root, entry, [asset])?
      assert coded(rows, "components").is_empty(), [row.message for row in rows].join("; ")
      assert coded(rows, "unopened").len() == (if complete { 0 } else { 1 })
      if ! complete {
        let unread = [row for row in rows if row.code == "unopened"][0]
        assert unread.severity == (if entry == enforced { "error" } else { "info" })
      }
    }
  }
}

test cargo_auditable_memory_error_keeps_the_crate_path_fallback [fs, error] { |ctx|
  let binary = bytes.concat([audited_elf(b"junk"), b"/root/.cargo/registry/src/index.crates.io-1/bytes-1.0.0/src/lib.rs\0"])
  let asset = pack(
    ctx.temp_root,
    "tool.tar.xz",
    {tool: binary, LICENSE: license(), NOTICE: b"bytes 1.0.0\n", "tool.spdx.json": spdx_2(sha(binary), ["bytes"])?},
  )?
  let scratch = ctx.temp_root / "inspect"
  let contents = artifact_contents.read(asset.file, scratch)?[0].contents
  assert contents.crates == [artifact_contents.Crate(name: "bytes", version: "1.0.0")]
  assert contents.undecoded == ["tool section .dep-v0"] and contents.unlisted == ["tool"]
  assert ! (scratch / "dep-v0.z").exists()?
  assert ! (scratch / "dep-v0.json").exists()?
  let rows = check(ctx.temp_root, enforced, [asset])?
  assert rows.len() == 1 and rows[0].code == "unopened" and rows[0].severity == "error"
}

type Descriptor = {mediaType: Str, digest: Str, size: Int}

proc store(layout: Path, media: Str, data: Bytes) -> Result[Descriptor, Error] {
  let hex = sha(data)
  let file = layout / "blobs/sha256" / hex
  file.parent().mkdir()
  file.write(data)
  Ok({mediaType: media, digest: f"sha256:{hex}", size: data.len()})
}

proc image(base: Path, layers: List[Files]) -> Result[release_notices.Asset, Error] {
  let layout = base / "release/image"
  layout.mkdir()
  (layout / "oci-layout").write("{\"imageLayoutVersion\":\"1.0.0\"}")
  let blobs: List[Descriptor] = collect {
    for index, files in layers {
      let layer = pack(base, f"layer-{index}.tar.gz", files)?
      yield store(layout, "application/vnd.oci.image.layer.v1.tar+gzip", layer.file.read_bytes()?)?
    }
  }
  let manifest = store(
    layout,
    "application/vnd.oci.image.manifest.v1+json",
    bytes.from_text(json.encode({schemaVersion: 2, layers: blobs})?),
  )?
  let platform = {os: "linux", architecture: "amd64"}
  (layout / "index.json").write(json.encode({schemaVersion: 2, manifests: [{...manifest, platform}]})?)
  Ok({name: "image", file: layout})
}

test a_later_layer_can_remove_a_notice [fs, error] { |ctx|
  let notice = "usr/share/licenses/musl/COPYRIGHT"
  let first: Files = {LICENSE: license(), [notice]: b"musl as a whole is licensed ...\n", "bin/tool": musl}
  let kept = check(ctx.temp_root / "kept", grant, [image(ctx.temp_root / "kept", [first, {"etc/x": b"x"}])?])?
  assert coded(kept, "library-notice").is_empty() and coded(kept, "removed-notice").is_empty()
  assert kept[0].file == "image (linux/amd64)"

  let whiteouts: List[Files] = [
    {"usr/share/licenses/musl/.wh.COPYRIGHT": b""},
    {"usr/share/.wh.licenses": b""},
    {"usr/share/licenses/.wh..wh..opq": b""},
  ]
  for index, whiteout in whiteouts {
    let root = ctx.temp_root / f"gone-{index}"
    let rows = check(root, grant, [image(root, [first, whiteout])?])?
    assert coded(rows, "library-notice").len() == 1, f"{index}"
    assert coded(rows, "removed-notice").len() == 1 and notice in coded(rows, "removed-notice")[0], f"{index}"
    assert coded(rows, "root-text").is_empty(), f"{index}"
  }

  let same = ctx.temp_root / "same"
  let replaced: Files = {"usr/share/licenses/.wh..wh..opq": b"", [notice]: b"musl notice\n"}
  assert coded(check(same, grant, [image(same, [first, replaced])?])?, "removed-notice").is_empty()
}

test an_image_blob_must_match_its_digest [fs, error] { |ctx|
  let asset = image(ctx.temp_root, [{LICENSE: license()}])?
  let index = json.decode((asset.file / "index.json").read_text()?)?.require(intent.Object)?
  let manifests = intent.field(index, "manifests").require(List[intent.Object])?
  let digest = intent.string(intent.field(manifests[0], "digest"), "digest")?
  (asset.file / "blobs/sha256" / digest[7..]).write("{}")
  let rows = check(ctx.temp_root, grant, [asset])?
  assert rows.len() == 1 and rows[0].kind == "operational"
}
