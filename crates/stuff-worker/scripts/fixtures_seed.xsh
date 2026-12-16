##! Deterministic registry fixtures seeded by the development server.

use ordered_json

const oci_index = "sha256:04237663eeeaf2ee4f6dec1a5d23c8a7c1bc70275cbfa205e6f35377603c6388"
const oci_arm64 = "sha256:576055fc159808ebb0b91a55303a512f5730a93e036977f652e59adc769debf4"
const oci_amd64 = "sha256:d4ae9ea60e8f1f455de9959f23d711014d5f97e9d85ce82a6ecc769a61d1c65c"
const oci_referrer = "sha256:3a91f0fb91009745e3a72651ec98d02a4c758c4f580bd9ab8683467f1f264f25"
const oci_referrer_type = "application/vnd.stuff.sbom.v1+json"
const oci_blobs = [
  "sha256:120ab4e8b5d4dfbdda6b6ccd16c9e4320530c08b35463b414e411fb76d9e30c9",
  "sha256:1c17d23d45cae9129edb6a0f9ce247f5713ae939577e1b8f3e0b1bdf66972b55",
  "sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a",
  "sha256:6615b2d5776183ba25e1bfa8e789346fe3a65066e808ac5b6beb5710bb94d10e",
  "sha256:882765efc0f62ee831f26df7bd0a5098a1c10dbbe340dd03d84311b2d8cdeb6f",
  "sha256:bf2585f7b79b5ba8a5d7f256f7c2ce5a537ebc1c0d9e043ca90c461f2183f718",
]

## One deterministic bucket write performed before serving.
export type Put = {binding: Str, key: Str, bytes: Str}

pure catalog(registry: Str, name: Str) -> Str {
  let source = if registry == "cargo" { ordered_json.string("native") } else { "null" }
  let version = ordered_json.compact_object([
    ordered_json.Member(key: "version", value: ordered_json.string("1.0.0")),
    ordered_json.Member(key: "yanked", value: ordered_json.boolean(false)),
  ])
  let package = ordered_json.compact_object([
    ordered_json.Member(key: "name", value: ordered_json.string(name)),
    ordered_json.Member(key: "source", value: source),
    ordered_json.Member(key: "latest", value: ordered_json.string("1.0.0")),
    ordered_json.Member(key: "versions", value: ordered_json.compact_array([version])),
  ])
  ordered_json.compact_object([
    ordered_json.Member(key: "schema_version", value: ordered_json.integer(1)),
    ordered_json.Member(key: "registry", value: ordered_json.string(registry)),
    ordered_json.Member(key: "generation", value: ordered_json.string("g1")),
    ordered_json.Member(key: "packages", value: ordered_json.compact_array([package])),
  ])
}

pure mirror_catalog() -> Str {
  let package = ordered_json.compact_object([
    ordered_json.Member(key: "name", value: ordered_json.string("tool-1.0")),
    ordered_json.Member(key: "source", value: ordered_json.string("upstream")),
    ordered_json.Member(
      key: "versions",
      value: ordered_json.compact_array([
        ordered_json.compact_object([
          ordered_json.Member(key: "version", value: ordered_json.string("1.0")),
        ]),
      ]),
    ),
  ])
  ordered_json.compact_object([
    ordered_json.Member(key: "artifacts", value: ordered_json.compact_array([])),
    ordered_json.Member(key: "baseUrl", value: ordered_json.string("https://mirror.test/")),
    ordered_json.Member(key: "generation", value: ordered_json.string("g1")),
    ordered_json.Member(key: "packages", value: ordered_json.compact_array([package])),
    ordered_json.Member(key: "registry", value: ordered_json.string("mirror")),
    ordered_json.Member(key: "renderer", value: ordered_json.integer(1)),
    ordered_json.Member(key: "schemaVersion", value: ordered_json.integer(1)),
  ])
}

pure descriptor(media_type: Str, digest: Str, size: Int, extra: List[ordered_json.Member]) -> Str {
  var members = [
    ordered_json.Member(key: "mediaType", value: ordered_json.string(media_type)),
    ordered_json.Member(key: "digest", value: ordered_json.string(digest)),
    ordered_json.Member(key: "size", value: ordered_json.integer(size)),
  ]
  for item in extra {
    members += [item]
  }

  ordered_json.compact_object(members)
}

proc append_text(puts: List[Put], binding: Str, key: Str, text: Str) -> List[Put] {
  [@puts, {binding: binding, key: key, bytes: bytes.from_text(text).base64()}]
}

proc append_file(puts: List[Put], binding: Str, key: Str, source: Path) -> Result[List[Put], Error] {
  Ok([@puts, {binding: binding, key: key, bytes: source.read_bytes()?.base64()}])
}

## Produce the ordered bucket writes used to seed the development runtime.
export proc seed_puts(repository: Path) -> Result[List[Put], Error] {
  var puts: List[Put] = []
  puts = append_text(puts, "MYCRATES", "current", "g1")
  puts = append_text(puts, "MYCRATES", "generations/g1/catalog.json", catalog("cargo", "crate"))
  puts = append_text(puts, "MYCRATES", "generations/g1/index.html", "<a href=\"catalog.json\">catalog</a>")
  puts = append_text(puts, "MYCRATES", "generations/g1/llms.txt", "# generation")
  puts = append_text(puts, "MYNPM", "current", "g1")
  puts = append_text(puts, "MYNPM", "generations/g1/catalog.json", catalog("npm", "package"))
  puts = append_text(puts, "MYNPM", "generations/g1/index.html", "<a href=\"catalog.json\">catalog</a>")
  puts = append_text(puts, "MYNPM", "generations/g1/llms.txt", "# generation")
  puts = append_text(puts, "PYPI", "current", "g1")
  puts = append_text(puts, "PYPI", "generations/g1/catalog.json", catalog("pypi", "wheelpkg"))
  puts = append_text(puts, "PYPI", "generations/g1/index.html", "<a href=\"catalog.json\">catalog</a>")
  puts = append_text(puts, "PYPI", "generations/g1/llms.txt", "# generation")
  puts = append_text(puts, "OCI", "current", "g1")
  puts = append_text(puts, "OCI", "generations/g1/catalog.json", catalog("oci", "example/app"))
  puts = append_text(puts, "OCI", "generations/g1/index.html", "<a href=\"catalog.json\">catalog</a>")
  puts = append_text(puts, "OCI", "generations/g1/llms.txt", "# generation")
  puts = append_text(puts, "MIRROR", "current", "g1")
  puts = append_text(puts, "MIRROR", "generations/g1/catalog.json", mirror_catalog())
  puts = append_text(puts, "MIRROR", "generations/g1/index.html", "<a href=\"catalog.json\">catalog</a>")
  puts = append_text(puts, "MIRROR", "generations/g1/llms.txt", "# generation")
  puts = append_text(puts, "PYPI", "wheels/wheelpkg-1.0-py3-none-any.whl", "wheel-bytes")
  puts = append_text(
    puts,
    "PYPI",
    "generations/g1/simple/wheelpkg/index.html",
    "<a href=\"../../wheels/wheelpkg-1.0-py3-none-any.whl\">wheel</a>",
  )
  puts = append_text(puts, "MYNPM", "tarballs/abc.tgz", "tarball-bytes")

  let annotations = ordered_json.compact_object([
    ordered_json.Member(key: "org.opencontainers.image.created", value: ordered_json.string("2026-11-01T00:00:00Z")),
  ])
  let index_descriptor = descriptor("application/vnd.oci.image.index.v1+json", oci_index, 491, [])
  let arm64_descriptor = descriptor("application/vnd.oci.image.manifest.v1+json", oci_arm64, 401, [])
  let amd64_descriptor = descriptor("application/vnd.oci.image.manifest.v1+json", oci_amd64, 401, [])
  let referrer_descriptor = descriptor(
    "application/vnd.oci.image.manifest.v1+json",
    oci_referrer,
    671,
    [
      ordered_json.Member(key: "artifactType", value: ordered_json.string(oci_referrer_type)),
      ordered_json.Member(key: "annotations", value: annotations),
    ],
  )
  let tags = ordered_json.compact_object([
    ordered_json.Member(key: "stable", value: index_descriptor),
    ordered_json.Member(key: "beta", value: arm64_descriptor),
  ])
  let repository_json = ordered_json.compact_object([
    ordered_json.Member(key: "schemaVersion", value: ordered_json.integer(1)),
    ordered_json.Member(key: "repository", value: ordered_json.string("example/app")),
    ordered_json.Member(key: "tags", value: tags),
    ordered_json.Member(
      key: "manifests",
      value: ordered_json.compact_array([index_descriptor, arm64_descriptor, amd64_descriptor, referrer_descriptor]),
    ),
  ])
  let referrers_json = ordered_json.compact_object([
    ordered_json.Member(key: "schemaVersion", value: ordered_json.integer(2)),
    ordered_json.Member(
      key: "mediaType",
      value: ordered_json.string("application/vnd.oci.image.index.v1+json"),
    ),
    ordered_json.Member(key: "manifests", value: ordered_json.compact_array([referrer_descriptor])),
  ])
  let blobs_json = ordered_json.compact_object([
    ordered_json.Member(key: "schemaVersion", value: ordered_json.integer(1)),
    ordered_json.Member(
      key: "blobs",
      value: ordered_json.compact_array([ordered_json.string(digest) for digest in oci_blobs]),
    ),
  ])

  let blob_directory = fp"{repository}/tests/fixtures/oci/layout/blobs/sha256"
  puts = append_text(puts, "OCI", "current", "g1")
  puts = append_text(puts, "OCI", "generations/g1/repositories/example/app/repository.json", repository_json)
  let arm64_hex = oci_arm64[7..]
  puts = append_text(
    puts,
    "OCI",
    f"generations/g1/repositories/example/app/referrers/sha256/{arm64_hex}.json",
    referrers_json,
  )
  puts = append_text(puts, "OCI", "generations/g1/blobs.json", blobs_json)
  for digest in [oci_index, oci_arm64, oci_amd64, oci_referrer] {
    let hex = digest[7..]
    puts = append_file(puts, "OCI", f"oci/manifests/sha256/{hex}", fp"{blob_directory}/{hex}")?
  }
  for digest in oci_blobs {
    let hex = digest[7..]
    puts = append_file(puts, "OCI_BLOBS", f"sha256/{hex}", fp"{blob_directory}/{hex}")?
  }

  Ok(puts)
}
