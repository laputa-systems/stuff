##! Read mirror catalog versions and extract published package sizes.

use dependency_model as model
use fleet.intent

## A registry-reported size and optional platform restrictions.
export type PackageSize = {
  bytes: Int?,
  kind: Str,
  files: Int?,
  platform: Str?,
  os: List[Str]?,
  cpu: List[Str]?,
  libc: List[Str]?,
}

type Candidate = {name: Str, size: Int, platform: Str}

pure field(data: intent.Object, key: Str) -> Any { intent.field(data, key) }

pure object(data: Any) -> intent.Object { data.require(intent.Object) ?? {} }

pure positive(data: Any) -> Int? {
  guard let value = data.require(Int) else { return null }
  if value > 0 { value } else { null }
}

pure strings(data: Any) -> List[Str] {
  if let Ok(value) = data.require(Str) { return [value] }
  guard let values = data.require(List[Any]) else { return [] }
  collect { for item in values { if let Ok(value) = item.require(Str) { yield value } } }
}

## Form the catalog URL at the origin of a registry URL.
export pure mirror_catalog_url(registry_url: Str) -> Result[Str, Error] {
  var value = if registry_url.starts_with("sparse+") { registry_url[7..] } else { registry_url }
  value = rx"^[\x00-\x20]+".replace(value, with: "")
    .replace("\n", with: "")
    .replace("\r", with: "")
    .replace("\t", with: "")
  let matched = rx"^[A-Za-z][A-Za-z0-9+.-]*:".find(value)
  var scheme = ""
  if ! matched.is_empty() {
    let token = matched[0].text
    scheme = token[..token.count_chars() - 1].lower()
    value = value[token.count_chars()..]
  }

  var authority = ""
  if value.starts_with("//") {
    fail "invalid registry URL authority" when model.redact_url(registry_url, drop_query_and_fragment: true) == "[redacted-invalid-url]"
    let tail = value[2..]
    let end = rx"[/?#]".find(tail)
    authority = if end.is_empty() { tail } else { bytes.from_text(tail)[..end[0].start].utf8() ?? "" }
  }

  Ok(f"{scheme}://{authority}/current/catalog.json")
}

## Validate a decoded catalog and return sorted, deduplicated versions per package.
export pure parse_mirror_catalog(url: Str, document: Any) -> Result[Map[Str, List[Str]], Error] {
  let safe_url = model.redact_url(url, drop_query_and_fragment: true)
  let source = object(document)
  guard let packages = field(source, "packages").require(List[Any]) else { fail f"{safe_url} could not be read" }
  var served: Map[Str, List[Str]] = {}
  for raw in packages {
    guard let package = raw.require(intent.Object) else { fail f"{safe_url} has malformed package records" }
    guard let name = field(package, "name").require(Str) else { fail f"{safe_url} has malformed package records" }
    guard let versions = field(package, "versions").require(List[Any]) else {
      fail f"{safe_url} has malformed package versions"
    }
    var merged = served.get(name) ?? []
    for item in versions {
      guard let entry = item.require(intent.Object) else { fail f"{safe_url} has malformed version records" }
      guard let version = field(entry, "version").require(Str) else { fail f"{safe_url} has malformed version records" }
      if version not in merged { merged += [version] }
    }

    served = served.set(name, merged |> sort |> collect())
  }

  Ok(served)
}

## Fetch and decode a registry's catalog with the same timeout as the Python reader.
export proc fetch_mirror_catalog(registry_url: Str) [net, error] -> Result[Any, Error] {
  let url = mirror_catalog_url(registry_url)?
  let safe_url = model.redact_url(url, drop_query_and_fragment: true)
  let response = net.request({
    method: "GET",
    url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 30s,
    redirects: 10,
    max_body_bytes: 9223372036854775807,
  })
  guard let reply = response else { fail f"{safe_url} could not be read" }
  fail f"{safe_url} could not be read" unless reply.status >= 200 and reply.status < 300
  let decoded = reply.body.utf8() ?? { |_| fail f"{safe_url} could not be read" }
  json.decode(decoded) ?? { |_| fail f"{safe_url} could not be read" }
}

## Fetch and validate a registry's catalog.
export proc read_mirror_catalog(registry_url: Str) [net, error] -> Result[Map[Str, List[Str]], Error] {
  let url = mirror_catalog_url(registry_url)?
  let document = fetch_mirror_catalog(registry_url)?
  parse_mirror_catalog(url, document)
}

## Read npm's unpacked size, file count and allowed platform lists.
export pure npm_size(document: intent.Object, version: Str) -> PackageSize {
  let versions = field(document, "versions")
  let current = if let Ok(table) = versions.require(intent.Object) { object(field(table, version)) } else { document }
  let dist = object(field(current, "dist"))
  PackageSize(
    bytes: positive(field(dist, "unpackedSize")),
    kind: "unpacked",
    files: positive(field(dist, "fileCount")),
    platform: null,
    os: strings(field(current, "os")),
    cpu: strings(field(current, "cpu")),
    libc: strings(field(current, "libc")),
  )
}

## Read a compressed crate archive size for one version.
export pure crate_size(versions: List[Any], version: Str) -> PackageSize {
  for item in versions {
    let entry = object(item)
    if field(entry, "num") == version {
      return PackageSize(
        bytes: positive(field(entry, "crate_size")),
        kind: "crate",
        files: null,
        platform: null,
        os: null,
        cpu: null,
        libc: null,
      )
    }
  }

  PackageSize(bytes: null, kind: "crate", files: null, platform: null, os: null, cpu: null, libc: null)
}

pure wheel_platform(name: Str) -> Str? {
  let filename = if name.ends_with(".whl") { name[..name.count_chars() - 4] } else { name }
  let tags = filename.split("-")[-1].split(".")
  for tag in tags {
    if tag.starts_with("macosx_") and (tag.ends_with("_arm64") or tag.ends_with("_universal2")) { return "macos-arm64" }
  }

  for tag in tags {
    if (tag.starts_with("manylinux") or tag.starts_with("musllinux") or tag.starts_with("linux")) and tag.ends_with(
      "_x86_64",
    ) {
      return "linux-x86_64"
    }
  }

  for tag in tags {
    if (tag.starts_with("manylinux") or tag.starts_with("musllinux") or tag.starts_with("linux")) and tag.ends_with(
      "_aarch64",
    ) {
      return "linux-aarch64"
    }
  }

  if tags == ["any"] { "any" } else { null }
}

pure size_key(item: Candidate) -> Str { item.name }

## Select the preferred wheel platform, or the lexically first source distribution.
export pure pypi_size(document: intent.Object) -> PackageSize {
  let files = field(document, "urls").require(List[Any]) ?? []
  let candidates = collect {
    for item in files {
      let entry = object(item)
      guard let name = field(entry, "filename").require(Str) else { continue }
      guard let size = positive(field(entry, "size")) else { continue }
      if field(entry, "packagetype") == "bdist_wheel" and name.ends_with(".whl") {
        if let platform = wheel_platform(name) { yield Candidate(name:, size:, platform:) }
      } else if field(entry, "packagetype") == "sdist" {
        yield Candidate(name:, size:, platform: "sdist")
      }
    }
  }
  for platform in ["macos-arm64", "linux-x86_64", "linux-aarch64", "any", "sdist"] {
    let matching = [item for item in candidates if item.platform == platform] |> sort-by(size_key) |> collect()
    if ! matching.is_empty() {
      let name = matching[0].name
      let sizes = [item.size for item in matching if item.name == name] |> sort |> collect()
      return PackageSize(
        bytes: sizes[0],
        kind: if platform == "sdist" {
          "sdist"
        } else {
          "wheel"
        },
        files: null,
        platform: if platform == "sdist" {
          null
        } else {
          platform
        },
        os: null,
        cpu: null,
        libc: null,
      )
    }
  }

  PackageSize(bytes: null, kind: "wheel", files: null, platform: null, os: null, cpu: null, libc: null)
}
