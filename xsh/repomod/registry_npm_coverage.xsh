##! Prove npm lock entries are present in the configured npm mirror.
use audit_catalog
use fleet.intent
use mirror_locks
use registry_report

type Object = Map[Str, Any]

const upstream = "https://registry.npmjs.org/"

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure package_lock(text: Str, file: Str, registries: List[Str]) -> Result[List[Str], Error] {
  guard let decoded = json.decode(text) else { fail f"cannot inspect npm coverage: {file} is invalid JSON" }
  let data = decoded.require(Object) ?? {}
  guard let packages = field(data, "packages").require(Object) else {
    fail f"cannot inspect npm coverage: {file} has no packages table"
  }
  collect {
    for {key: path, value: raw} in packages {
      guard let row = raw.require(Object) else { fail f"cannot inspect npm coverage: {file} has an invalid package" }
      continue when "node_modules/" not in path or field(row, "link") is true or field(row, "inBundle") is true
      if let Ok(url) = field(row, "resolved").require(Str) {
        continue when [prefix for prefix in registries if url.starts_with(prefix)].is_empty()
      }
      continue unless mirror_locks.targeted(field(row, "os"), field(row, "cpu"))
      let name = field(row, "name").require(Str) ?? path.split("node_modules/")[-1]
      guard let version = field(row, "version").require(Str) else {
        fail f"cannot inspect npm coverage: {file} has {name} without a version"
      }
      yield f"{name}@{version}"
    }
  }
}

## Refuse an npm registry edit unless the locks beside each edited .npmrc are mirrored.
export proc check(
  root: Path,
  configs: List[Str],
  policy: registry_report.Policy,
  fixture: Object? = null,
) [fs, net, error] -> Result[Unit, Error] {
  let registries = [policy.npm_registry, upstream]
  let packages: List[Str] = collect {
    for config in configs {
      let directory = (root / config).parent()
      let pnpm = directory / "pnpm-lock.yaml"
      if pnpm.kind()? == "file" {
        for item in mirror_locks.parse_pnpm_lock(pnpm.read_text()?, registries)? { yield f"{item.name}@{item.version}" }
      }
      for name in ["package-lock.json", "npm-shrinkwrap.json"] {
        let npm = directory / name
        if npm.kind()? == "file" { yield @package_lock(npm.read_text()?, f"{npm.relative_to(root)}", registries)? }
      }
    }
  }
  return Ok(()) when packages.is_empty()
  let document = fixture ?? audit_catalog.fetch_mirror_catalog(policy.npm_registry)?.require(Object)?
  fail "npm mirror catalog has an invalid registry" unless field(document, "registry") == "npm"
  let catalog = audit_catalog.parse_mirror_catalog(audit_catalog.mirror_catalog_url(policy.npm_registry)?, document)?
  let served = set.from([f"{entry.key}@{version}" for entry in catalog for version in entry.value])
  let missing = set.from([item for item in packages if item not in served]).to_list() |> sort |> collect()
  fail f"npm mirror is missing versions: {missing.join(", ")}; publish them before changing the npm registry" unless missing.is_empty()
  Ok(())
}
