##! Version-bound license declarations from normalized crates.io manifests.
use dependency_model as model
use fleet.intent

## A declaration identifies the exact manifest bytes used by the audit.
export type Evidence = {license: Str, sha256: Str}

## The index is specific to the public Cargo registry, even when package URLs coincide.
export pure eligible(item: model.Instance) -> Bool {
  guard let version = item.version else { return false }
  return false when item.first_party or ! item.component.starts_with("pkg:cargo/")
  match item.source_kind {
    "registry" => item.registry_url == "https://github.com/rust-lang/crates.io-index" and item.purl == item.component + "@" + model.quote(version, false)
    else => false
  }
}

## Read the reviewed snapshot without consulting a local registry or the network.
export proc load(path: Path) [fs, error] -> Result[Map[Str, Evidence], Error] {
  let rows: Map[Str, Evidence] = json.decode(path.read_text()?)?.require()?
  for {key, value} in rows {
    fail f"invalid Cargo license evidence for {key}" unless rx"^pkg:cargo/[A-Za-z0-9_-]+@[A-Za-z0-9._-]+(%2B[A-Za-z0-9._-]+)?$".matches(key) and value.license.trim() != "" and rx"^[a-f0-9]{64}$".matches(value.sha256)
  }
  Ok(rows)
}

## A directory name alone cannot establish a package's registry identity.
export pure declaration(source: Str, purl: Str) -> Result[Evidence?, Error] {
  let document: intent.Object = toml.decode(source)?.require()?
  let package = intent.object_at(document, "package")?
  let name: Str = intent.field(package, "name").require()?
  let version: Str = intent.field(package, "version").require()?
  fail f"manifest identity differs from {purl}" unless model.purl("cargo", name, version:)? == purl
  guard let license = intent.field(package, "license").require(Str) else { return Ok(null) }
  return Ok(null) when license.trim() == ""
  Ok(Evidence(license:, sha256: hash.sha256(bytes.from_text(source)).hex()))
}
