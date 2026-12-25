##! Crate releases known to need code changes in their callers.

use audit_latest as latest
use audit_manifests as manifests
use fleet.intent

## One release whose callers had to change.
export type Breaking = {name: Str, version: Str, reason: Str}

## Validate the policy, refusing an unknown field, an inexact version or a repeated release.
export pure parse(source: Str) -> Result[List[Breaking], Error] {
  let document = codec.decode("toml", source)?.require(intent.Object)?
  fail "breaking-upgrades.toml must contain only version = 1 and [[crate]]" unless intent.sorted(document.keys()) == [
    "crate",
    "version",
  ] and intent.field(document, "version") is 1
  var seen: Set[Str] = set.empty()
  let rows: List[Breaking] = collect {
    for raw in intent.field(document, "crate").require(List[intent.Object])? {
      fail "breaking-upgrades.toml [[crate]] needs exactly name, version and reason" unless intent.sorted(raw.keys()) == [
        "name",
        "reason",
        "version",
      ]
      let row = raw.require(Breaking)?
      fail f"breaking-upgrades.toml needs an exact version for {row.name}" unless rx"^[0-9]+\.[0-9]+\.[0-9]+$".matches(
        row.version,
      )
      let key = manifests.normalize_rust(row.name) + "@" + row.version
      fail f"breaking-upgrades.toml repeats {key}" when key in seen
      seen = seen.add(key)
      yield row
    }
  }
  Ok(rows)
}

## Read the policy beside the selected catalog.
export proc current() [fs, env, error] -> Result[List[Breaking], Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/breaking-upgrades.toml"
  let source = file.read_text() ?? { fail f"cannot read {file}: {.message}" }
  parse(source)
}

## Why moving a crate between two versions needs code changes, or null when no known release does.
export pure reason(rows: List[Breaking], name: Str, locked: Str, target: Str) -> Str? {
  let crossed = [
    f"{row.name} {row.version} breaks callers: {row.reason}"
    for row in rows
    if manifests.normalize_rust(row.name) == manifests.normalize_rust(name)
      and latest.outdated(locked, row.version)
      and ! latest.outdated(target, row.version)
  ]
  if crossed.is_empty() { null } else { crossed.join("; ") }
}
