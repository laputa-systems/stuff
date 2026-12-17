##! Validate registry URLs before using them to check or edit projects.

use registry_report

type Object = Map[Str, Any]

pure field(object: Object, key: Str) -> Any { object.get(key) ?? null }

pure keys(object: Object) -> List[Str] { [entry.key for entry in object] |> sort |> collect() }

pure url_table(data: Object, table_name: Str, fields: List[Str], scheme: Str) -> Result[Object, Error] {
  guard let table = field(data, table_name).require(Object) else {
    fail f"registries.toml [{table_name}] must contain only {fields.join(", ")}"
  }
  let expected = fields |> sort |> collect()
  fail f"registries.toml [{table_name}] must contain only {fields.join(", ")}" unless keys(table) == expected
  for key in fields {
    let url = field(table, key).require(Str) ?? ""
    fail f"registries.toml {table_name}.{key} must be a {scheme} URL ending in /" unless url.starts_with(scheme) and url.ends_with(
      "/",
    )
  }

  Ok(table)
}

## Validate the shared registry policy for both package and Alpine checks.
export pure parse(source: Str) -> Result[registry_report.Policy, Error] {
  let decoded = codec.decode("toml", source) ?? { fail f"registries.toml is invalid TOML: {.message}" }
  guard let data = decoded.require(Object) else {
    fail "registries.toml must contain only enforce, [cargo], [npm], [python], and [artifacts]"
  }
  fail "registries.toml must contain only enforce, [cargo], [npm], [python], and [artifacts]" unless keys(data) == [
    "artifacts",
    "cargo",
    "enforce",
    "npm",
    "python",
  ]
  fail "registries.toml enforce must be a boolean" unless field(data, "enforce") is Bool
  let cargo = url_table(data, "cargo", ["source", "native"], "sparse+https://")?
  guard let npm = field(data, "npm").require(Object) else {
    fail "registries.toml [npm] must contain only registry and allowed"
  }
  fail "registries.toml [npm] must contain only registry and allowed" unless keys(npm) == ["allowed", "registry"]
  let registry = field(npm, "registry").require(Str) ?? ""
  fail "registries.toml npm.registry must be a https:// URL ending in /" unless registry.starts_with("https://") and registry.ends_with(
    "/",
  )
  guard let allowed = field(npm, "allowed").require(List[Any]) else {
    fail "registries.toml npm.allowed must contain unique https:// URLs ending in /"
  }
  var seen = []
  for item in allowed {
    let url = item.require(Str) ?? ""
    fail "registries.toml npm.allowed must contain unique https:// URLs ending in /" when ! url.starts_with("https://") or ! url.ends_with(
      "/",
    ) or url in seen
    seen += [url]
  }

  let python = url_table(data, "python", ["index"], "https://")?
  let artifacts = url_table(data, "artifacts", ["mirror", "alpine"], "https://")?
  let base = field(artifacts, "alpine").require(Str) ?? ""
  let mirror = field(artifacts, "mirror").require(Str) ?? ""
  fail "registries.toml artifacts.alpine must be a path under artifacts.mirror" unless base.starts_with(mirror)
  Ok(
    registry_report.Policy(
      enforce: field(data, "enforce").require()?,
      cargo_source: field(cargo, "source").require()?,
      cargo_native: field(cargo, "native").require()?,
      npm_registry: registry,
      python_index: field(python, "index").require()?,
      npm_allowed: seen,
      artifact_mirror: mirror,
      artifact_alpine: base,
    ),
  )
}

## Load the policy next to the selected fleet catalog.
export proc current() [fs, env, error] -> Result[registry_report.Policy, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let fleet = catalog.parent()
  let file = fleet / "registries.toml"
  fail f"registry policy is a symlink: {file}" when file.is_symlink() ?? false
  let contents = file.read_text() ?? { fail f"cannot read registry policy at {file}: {.message}" }
  parse(contents)
}
