##! Read package release requirements beside the fleet catalog.

use dynamic_musl
use fleet.intent

pure unique(row: intent.Object, key: Str) -> Result[List[Str]] {
  let values = intent.field(row, key).require(List[Str])?
  fail f"release-policy.toml: duplicate {key}" when set.from(values).len() != values.len()
  Ok(values)
}

## Validate package rules before using any policy-supplied paths.
export pure validate(document: intent.Object) -> Result[Unit, Error] {
  let tables = ["cargo", "pypi", "npm", "binary", "archive"]
  fail "release-policy.toml must define cargo, pypi, npm, binary, and archive" unless document.len() == tables.len()
  for key in tables {
    let section = intent.field(document, key).require(intent.Object)?
    continue when key in ["binary", "archive"]
    fail f"release-policy.toml: missing {key}.bump_command" when intent.field(section, "bump_command").require(Str)?.trim() == ""
    if key != "cargo" { let _ = intent.field(section, "version_field").require(Str)? }
  }

  let binary = intent.object_at(document, "binary")?
  let _ = unique(binary, "portable_targets")?
  let _ = unique(binary, "macos_targets")?
  let _ = intent.field(binary, "linux_arches").require(List[Str])?
  let _ = intent.field(binary, "forbidden_target_markers").require(List[Str])?
  fail "release-policy.toml: missing binary.linux_musl_suffix" when intent.field(binary, "linux_musl_suffix").require(Str)? == ""
  let _ = dynamic_musl.products(binary)?
  let cargo = intent.object_at(document, "cargo")?
  for field in intent.field(cargo, "required_fields").require(List[Str])? {
    fail "release-policy.toml cargo.required_fields contains an unsupported field" unless field in [
      "name",
      "version",
      "license",
      "repository",
      "readme",
    ]
  }

  for source in intent.field(cargo, "version_fields").require(List[Str])? {
    fail "release-policy.toml cargo.version_fields contains an unsupported source" unless source in [
      "package.version",
      "workspace.package.version",
    ]
  }

  for path in unique(cargo, "bump_scripts")? {
    fail "release-policy.toml cargo.bump_scripts must stay within the repository" when path == "" or path.starts_with(
      "/",
    ) or ".." in path.split("/")
  }

  fail "release-policy.toml: empty bump requirement" when "" in unique(cargo, "bump_requirements")?
  let pypi = intent.object_at(document, "pypi")?
  let _ = intent.field(pypi, "build_backend").require(Str)?
  let npm = intent.object_at(document, "npm")?
  for name in unique(npm, "lockfiles")? {
    fail "release-policy.toml npm.lockfiles contains an unsupported file" unless name in [
      "package-lock.json",
      "npm-shrinkwrap.json",
      "pnpm-lock.yaml",
      "yarn.lock",
      "bun.lock",
      "bun.lockb",
    ]
  }

  Ok()
}

## Load one ecosystem's package policy.
export proc load(ecosystem: Str) [fs, env, error] -> Result[intent.Object, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let document = codec.read("toml", catalog.parent() / "policy/release-policy.toml")?.require(intent.Object)?
  validate(document)
  intent.field(document, ecosystem).require()
}
