##! Dynamic-musl qualification: the approved closure passes and each forbidden shape fails.

use dynamic_musl
use elf_reader
use fleet.intent

type Spec = {
  machine: Int,
  kind: Int,
  interpreter: Str?,
  needed: List[Str],
  soname: Str?,
  runpath: Str?,
  pie: Bool,
  glibc: Bool,
}

const x86 = 62
const loader = "/lib/ld-musl-x86_64.so.1"
const libc = "libc.musl-x86_64.so.1"
const arm = 183
const exec_dyn = 3

pure le(value: Int, width: Int) -> Bytes { bytes.pack_le(value, width) ?? b"" }

pure segment(kind: Int, offset: Int, size: Int) -> Bytes {
  bytes.concat([le(kind, 4), le(5, 4), le(offset, 8), le(offset, 8), le(offset, 8), le(size, 8), le(size, 8), le(8, 8)])
}

pure executable(interpreter: Str?, needed: List[Str]) -> Spec {
  {
    machine: x86,
    kind: exec_dyn,
    interpreter,
    needed,
    soname: null,
    runpath: null,
    pie: interpreter != null,
    glibc: false,
  }
}

## Build a minimal little-endian ELF64 image with one load segment covering the file.
pure image(spec: Spec) -> Bytes {
  let count = if spec.interpreter == null { 2 } else { 3 }
  let interp_offset = 64 + 56 * count
  let interp = if let text = spec.interpreter { bytes.concat([bytes.from_text(text), b"\0"]) } else { b"" }
  let strings_offset = interp_offset + interp.len()
  var names = spec.needed
  if let name = spec.soname { names += [name] }
  if let path = spec.runpath { names += [path] }
  if spec.glibc { names += ["GLIBC_2.2.5"] }
  var strings = b"\0"
  var index: Map[Str, Int] = {}
  for name in names {
    index = index.set(name, strings.len())
    strings = bytes.concat([strings, bytes.from_text(name), b"\0"])
  }

  let dynamic_offset = (strings_offset + strings.len() + 7) / 8 * 8
  var entries: List[List[Int]] = [[5, strings_offset], [10, strings.len()]]
  for name in spec.needed { entries += [[1, index.get(name) ?? 0]] }
  if let name = spec.soname { entries += [[14, index.get(name) ?? 0]] }
  if let path = spec.runpath { entries += [[29, index.get(path) ?? 0]] }
  if spec.pie { entries += [[1879048187, 134217728]] }
  entries += [[0, 0]]
  let total = dynamic_offset + 16 * entries.len()
  let header = bytes.concat(
    [
      b"\x7fELF\x02\x01\x01",
      bytes.zero(9) ?? b"",
      le(spec.kind, 2),
      le(spec.machine, 2),
      le(1, 4),
      le(0, 8),
      le(64, 8),
      le(0, 8),
      le(0, 4),
      le(64, 2),
      le(56, 2),
      le(count, 2),
      le(0, 2),
      le(0, 2),
      le(0, 2),
    ],
  )
  var segments = [segment(1, 0, total)]
  if spec.interpreter != null { segments += [segment(3, interp_offset, interp.len())] }
  segments += [segment(2, dynamic_offset, 16 * entries.len())]
  let body = bytes.concat([header, @segments, interp, strings])
  let padding = bytes.zero(dynamic_offset - body.len()) ?? b""
  bytes.concat([body, padding, @[bytes.concat([le(entry[0], 8), le(entry[1], 8)]) for entry in entries]])
}

pure parsed(spec: Spec) -> elf_reader.Elf {
  (elf_reader.parse(image(spec)) ?? null) ?? {
    machine: "",
    kind: "",
    interpreter: null,
    needed: [],
    soname: null,
    runpaths: [],
    glibc: false,
  }
}

pure node() -> dynamic_musl.Product {
  {
    repository: "laputa-systems/node-build",
    tool: "node",
    executables: ["node/bin/node"],
    modules: [],
    smoke: ["node/bin/node"],
    provenance: {asset: "m.json", field: "hardening.deployment_target", expect: "musl-version"},
    reason: "addons",
  }
}

pure cpython() -> dynamic_musl.Product {
  {
    repository: "laputa-systems/python-build",
    tool: "cpython",
    executables: ["python/bin/python3.*"],
    modules: ["python/lib/libpython3*.so*", "python/lib/python3.*/lib-dynload/*.so"],
    smoke: ["python/bin/python3"],
    provenance: {asset: "a.json", field: "build.receipts[].digest", expect: "musl-image"},
    reason: "extensions",
  }
}

pure node_with(item: Spec) -> List[Str] {
  dynamic_musl.check_images([{path: "node/bin/node", image: parsed(item)}], node(), "x86_64")
}

test the_reader_reads_the_synthetic_image [error] {
  let read = elf_reader.parse(image(executable(loader, [libc])))?
  guard let found = read else { fail "not ELF" }
  assert found.machine == "x86_64"
  assert found.kind == "pie"
  assert found.interpreter == loader
  assert found.needed == [libc]
  assert elf_reader.parse(b"#!/bin/sh\n")? == null
  assert elf_reader.parse(b"\x7fELF") is Err(_)
}

test the_approved_closure_qualifies [error] {
  assert node_with(executable(loader, [libc])).is_empty()
  let interpreter = {
    machine: x86,
    kind: exec_dyn,
    interpreter: loader,
    needed: ["libpython3.15.so.1.0", libc],
    soname: null,
    runpath: "$ORIGIN/../lib",
    pie: true,
    glibc: false,
  }
  let library = {
    machine: x86,
    kind: exec_dyn,
    interpreter: null,
    needed: [libc],
    soname: "libpython3.15.so.1.0",
    runpath: "$ORIGIN",
    pie: false,
    glibc: false,
  }
  let module = {
    machine: x86,
    kind: exec_dyn,
    interpreter: null,
    needed: ["_graviola.abi3.so", libc],
    soname: null,
    runpath: "$ORIGIN",
    pie: false,
    glibc: false,
  }
  let helper = {
    machine: x86,
    kind: exec_dyn,
    interpreter: null,
    needed: [libc],
    soname: null,
    runpath: null,
    pie: false,
    glibc: false,
  }
  let static_tool = {
    machine: x86,
    kind: 2,
    interpreter: null,
    needed: [],
    soname: null,
    runpath: null,
    pie: false,
    glibc: false,
  }
  let images = [
    {path: "python/bin/python3.15", image: parsed(interpreter)},
    {path: "python/lib/libpython3.15.so.1.0", image: parsed(library)},
    {path: "python/lib/python3.15/lib-dynload/_sha3.so", image: parsed(module)},
    {path: "python/lib/python3.15/lib-dynload/_graviola.abi3.so", image: parsed(helper)},
    {path: "python/share/static-tool", image: parsed(static_tool)},
  ]
  assert dynamic_musl.check_images(images, cpython(), "x86_64") == []
}

test each_forbidden_shape_fails [error] {
  let glibc_loader = node_with(executable("/lib64/ld-linux-x86-64.so.2", [libc]))
  assert glibc_loader == ["node/bin/node: interpreter /lib64/ld-linux-x86-64.so.2, expected /lib/ld-musl-x86_64.so.1"], glibc_loader.join(
    "; ",
  )
  assert node_with(executable(loader, ["libc.so.6"])) == ["node/bin/node: undeclared dependency libc.so.6"]
  assert node_with(executable(loader, [libc, "libstdc++.so.6"])) == [
    "node/bin/node: undeclared dependency libstdc++.so.6",
  ]
  assert node_with(executable(null, [libc])).len() == 2
  let arm_image = {
    machine: arm,
    kind: exec_dyn,
    interpreter: loader,
    needed: [libc],
    soname: null,
    runpath: null,
    pie: true,
    glibc: false,
  }
  assert node_with(arm_image) == ["node/bin/node: aarch64 image in an x86_64 archive"]
  let host_path = {
    machine: x86,
    kind: exec_dyn,
    interpreter: loader,
    needed: [libc],
    soname: null,
    runpath: "/usr/lib",
    pie: true,
    glibc: false,
  }
  assert node_with(host_path) == ["node/bin/node: run path /usr/lib is not relative to $ORIGIN"]
  let versioned = {
    machine: x86,
    kind: exec_dyn,
    interpreter: loader,
    needed: [libc],
    soname: null,
    runpath: null,
    pie: true,
    glibc: true,
  }
  assert node_with(versioned) == ["node/bin/node: requires glibc symbol versions"]
  let outside = dynamic_musl.check_images(
    [
      {path: "node/bin/node", image: parsed(executable(loader, [libc]))},
      {path: "node/bin/helper", image: parsed(executable(loader, [libc]))},
    ],
    node(),
    "x86_64",
  )
  assert outside == ["node/bin/helper: dynamic ELF outside the node exception"]
  let missing = dynamic_musl.check_images([], node(), "x86_64")
  assert missing == ["node: no ELF executable matches node/bin/node"]
  let module_loader = dynamic_musl.check_images(
    [
      {path: "python/bin/python3.15", image: parsed(executable(loader, [libc]))},
      {path: "python/lib/python3.15/lib-dynload/x.so", image: parsed(executable(loader, [libc]))},
    ],
    cpython(),
    "x86_64",
  )
  assert "python/lib/python3.15/lib-dynload/x.so: a shared module must not name an interpreter" in module_loader
}

test patterns_stay_within_one_directory [error] {
  assert dynamic_musl.matches("python/lib/python3.*/lib-dynload/*.so", "python/lib/python3.15/lib-dynload/_ssl.so")
  assert ! dynamic_musl.matches("python/lib/python3.*/lib-dynload/*.so", "python/lib/python3.15/lib-dynload/sub/x.so")
  assert ! dynamic_musl.matches("python/bin/python3.*", "python/bin/python3.15/../../evil")
  assert ! dynamic_musl.matches("node/bin/node", "node/bin/nodeX")
}

test provenance_must_match_the_pinned_toolchain [error] {
  let toolchain = dynamic_musl.Musl(
    version: "1.2.6",
    image: "alpine@sha256:i",
    manifests: {amd64: "sha256:a", arm64: "sha256:b"},
  )
  let good: intent.Object = {hardening: {deployment_target: "1.2.6"}}
  assert dynamic_musl.check_provenance(good, node(), "x86_64", toolchain) == []
  let old: intent.Object = {hardening: {deployment_target: "1.2.4"}}
  assert dynamic_musl.check_provenance(old, node(), "x86_64", toolchain) == [
    "node: hardening.deployment_target is 1.2.4, expected 1.2.6",
  ]
  assert dynamic_musl.check_provenance({}, node(), "x86_64", toolchain) == [
    "node: m.json has no hardening.deployment_target",
  ]
  let receipts: intent.Object = {build: {receipts: [{digest: "sha256:b"}, {digest: "sha256:b"}]}}
  assert dynamic_musl.check_provenance(receipts, cpython(), "aarch64", toolchain) == []
  assert dynamic_musl.check_provenance(receipts, cpython(), "x86_64", toolchain).len() == 2
}

test the_policy_admits_only_node_and_cpython [fs, error] { |ctx|
  let file = ctx.file.parent().parent().parent() / "fleet/policy/release-policy.toml"
  let binary = intent.object_at(codec.read("toml", file)?.require()?, "binary")?
  let products = dynamic_musl.products(binary)?
  assert [f"{product.tool}={product.repository}" for product in products] == [
    "node=laputa-systems/node-build",
    "cpython=laputa-systems/python-build",
  ]
  let rows = intent.field(binary, "dynamic_musl").require(List[intent.Object])?
  let row = rows[0]
  for broken in [
    row.set("executables", ["/node/bin/node"]),
    row.set("executables", ["node/../bin/node"]),
    row.set("executables", []),
    row.set("repository", "node-build"),
    row.set("extra", true),
    row.set("smoke", []),
    row.set("provenance", {asset: "a", field: "b", expect: "anything"}),
  ] {
    assert dynamic_musl.products(binary.set("dynamic_musl", [broken])) is Err(_)
  }

  assert dynamic_musl.products(binary.set("dynamic_musl", [row, row])) is Err(_)
  let lock = codec.read("toml", file.parent() / "musl-toolchain.toml")?.require(intent.Object)?
  let pinned = dynamic_musl.musl(lock)?
  assert pinned.image.starts_with("alpine:") and "@sha256:" in pinned.image, pinned.image
  assert pinned.manifests.keys() == ["amd64", "arm64"]
}
