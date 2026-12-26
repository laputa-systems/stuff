##! Prove crates.io lock entries are present in the configured Cargo mirror.
use audit_catalog
use checkout_tree
use fleet.intent
use registry_packages
use registry_report

type Object = Map[Str, Any]
type Package = {name: Str, version: Str}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure lock_packages(text: Str, file: Str) -> Result[List[Package], Error] {
  guard let document = toml.decode(text) else { fail f"cannot inspect Cargo coverage: {file} is invalid TOML" }
  let data = document.require(Object)?
  let raw = field(data, "package")
  return Ok([]) when raw == null
  guard let packages = raw.require(List[Object]) else { fail f"cannot inspect Cargo coverage: {file} has invalid package records" }
  collect {
    for row in packages {
      guard let name = field(row, "name").require(Str) else { fail f"cannot inspect Cargo coverage: {file} has a package without a name" }
      guard let version = field(row, "version").require(Str) else { fail f"cannot inspect Cargo coverage: {file} has a package without a version" }
      fail f"cannot inspect Cargo coverage: {file} has an empty package name or version" when name == "" or version == ""
      let source = field(row, "source")
      continue when source == null
      guard let value = source.require(Str) else { fail f"cannot inspect Cargo coverage: {file} has an invalid source" }
      continue unless value in ["registry+https://github.com/rust-lang/crates.io-index", "sparse+https://index.crates.io/"]
      yield Package(name:, version:)
    }
  }
}

proc vendored(root: Path, directory: Path, ignored: List[Str], policy: registry_report.Policy) -> Result[Bool, Error] {
  let relative = f"{directory.relative_to(root)}"
  return Ok(false) unless "registry-sources:vendored:" + relative in ignored
  let config = directory / ".cargo/config.toml"
  return Ok(false) unless config.kind()? == "file"
  guard let decoded = toml.decode(config.read_text()?) else { return Ok(false) }
  let doc = decoded.require(Object) ?? {}
  let sources = intent.object_at(doc, "source") ?? {}
  let crates = intent.object_at(sources, "crates-io") ?? {}
  let vendor = intent.object_at(sources, "vendored") ?? {}
  return Ok(false) unless field(crates, "replace-with") == "vendored" and vendor.keys() == ["directory"] and field(vendor, "directory") == "vendor"
  Ok(registry_packages.cargo_config(root, "", directory, ignored, policy)?.is_empty())
}

pure upstream(url: Str, document: Any) -> Result[Map[Str, List[Str]], Error] {
  let doc = document.require(Object) ?? {}
  fail "Cargo mirror catalog has an invalid registry" unless field(doc, "registry") == "cargo"
  let _ = audit_catalog.parse_mirror_catalog(url, document)?
  let packages = field(doc, "packages").require(List[Object])?
  for item in packages {
    fail "Cargo mirror catalog has an invalid package source" unless field(item, "source") in ["upstream", "native"]
  }
  let selected = [item for item in packages if field(item, "source") == "upstream"]
  audit_catalog.parse_mirror_catalog(url, {packages: selected})
}

## Refuse a Cargo source edit unless every affected crates.io lock entry is mirrored.
export proc check(root: Path, ignored: List[Str], policy: registry_report.Policy, fixture: Object? = null) [fs, net, process, error] -> Result[Unit, Error] {
  let entries = checkout_tree.walk(root, [".git", ".work", ".venv", "node_modules", "target"])?
  let packages: List[Package] = collect {
    for entry in entries {
      continue unless entry.name == "Cargo.lock"
      fail f"cannot inspect Cargo coverage: {entry.relative} is not a regular file" unless entry.kind == "file"
      let file = root / entry.relative
      continue when vendored(root, file.parent(), ignored, policy)
      yield @lock_packages(file.read_text()?, entry.relative)?
    }
  }
  return Ok(()) when packages.is_empty()
  let url = audit_catalog.mirror_catalog_url(policy.cargo_source)?
  let suffix = "/current/catalog.json"
  let expected = "sparse+" + url[..url.count_chars() - suffix.count_chars()] + "/current/crates-io/"
  fail "cannot prove Cargo mirror coverage for a source outside /current/crates-io/" unless policy.cargo_source == expected
  let document = if fixture == null { audit_catalog.fetch_mirror_catalog(policy.cargo_source)? } else { fixture }
  let served = upstream(url, document)?
  let missing = set.from([f"{item.name}@{item.version}" for item in packages if item.version not in (served.get(item.name) ?? [])]).to_list() |> sort |> collect()
  fail f"Cargo mirror is missing crates.io versions: {missing.join(", ")}; publish them before changing the Cargo source" unless missing.is_empty()
  Ok(())
}
