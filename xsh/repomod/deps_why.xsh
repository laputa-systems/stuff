##! Validate dependency snapshots before querying their graph.

use fleet.intent
use ownedpolicy

const ecosystems = [
  "cargo",
  "pypi",
  "npm",
  "golang",
  "swift",
  "github",
  "docker",
  "apk",
  "generic",
  "local",
  "toolchain",
  "system",
  "service",
  "artifact",
  "git",
  "command",
]
const sources = ["registry", "git", "path", "workspace", "url", "vendored", "image"]
const relations = ["direct", "transitive"]
const scopes = ["runtime", "dev", "build", "test", "optional", "peer", "ci", "toolchain", "image", "system", "service"]
const resolutions = ["resolved", "conditional", "declared_only", "unknown", "unsupported"]
const coverage = [
  "checkout_missing",
  "origin_mismatch",
  "default_ref_missing",
  "git_failure",
  "parse_error",
  "lock_mismatch",
  "missing_lock",
  "unsupported_format",
  "dynamic_value",
  "symlink_skipped",
  "submodule",
  "vendored_unknown",
  "non_utf8",
]

pure text(row: intent.Object, key: Str) -> Result[Str, Error] {
  intent.field(row, key).require(Str) ?? { |_| fail f"dependency inventory field {key} is malformed" }
}

pure optional(row: intent.Object, key: Str) -> Result[Unit, Error] {
  let value = intent.field(row, key)
  if value != null { let _ = value.require(Str) ?? { |_| fail f"dependency inventory field {key} is malformed" } }
  Ok()
}

pure boolean(row: intent.Object, key: Str) -> Result[Unit, Error] {
  let _ = intent.field(row, key).require(Bool) ?? { |_| fail f"dependency inventory field {key} is malformed" }
  Ok()
}

pure list(value: Any) -> Result[List[Any], Error] {
  return Ok([]) when value == null
  value.require(List[Any]) ?? { |_| fail "dependency inventory record is not a list" }
}

pure table(value: Any) -> Result[intent.Object, Error] {
  value.require(intent.Object) ?? { |_| fail "dependency inventory record is not an object" }
}

pure enumeration(row: intent.Object, key: Str, allowed: List[Str], kind: Str) -> Result[Unit, Error] {
  let value = text(row, key)?
  if value not in allowed {
    if kind == "ecosystem" { fail f"unknown ecosystem: {value}" }
    fail f"{ownedpolicy.repr(value)} is not a valid {kind}"
  }

  Ok()
}

pure input_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "path")?
  let _ = text(row, "blob")?
  Ok()
}

pure project_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "id")?
  enumeration(row, "ecosystem", ecosystems, "ecosystem")
  let _ = text(row, "directory")?
  Ok()
}

pure component_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "purl")?
  enumeration(row, "ecosystem", ecosystems, "ecosystem")
  let _ = text(row, "name")?
  let _ = text(row, "display_name")?
  Ok()
}

pure instance_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "id")?
  let _ = text(row, "purl")?
  let _ = text(row, "component")?
  optional(row, "version")
  enumeration(row, "source_kind", sources, "SourceKind")
  let _ = text(row, "context")?
  optional(row, "registry_url")
  optional(row, "repository_url")
  optional(row, "vcs_url")
  optional(row, "commit")
  boolean(row, "first_party")
  Ok()
}

pure evidence_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "path")?
  let _ = text(row, "locator")?
  Ok()
}

pure edge_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  let _ = text(row, "from")?
  let _ = text(row, "to")?
  enumeration(row, "relation", relations, "Relation")
  enumeration(row, "scope", scopes, "Scope")
  boolean(row, "optional")
  optional(row, "constraint")
  optional(row, "resolved_version")
  optional(row, "condition")
  enumeration(row, "source_kind", sources, "SourceKind")
  enumeration(row, "resolution", resolutions, "Resolution")
  for item in list(intent.field(row, "evidence"))? { evidence_row(item) }
  Ok()
}

pure issue_row(value: Any) -> Result[Unit, Error] {
  let row = table(value)?
  enumeration(row, "kind", coverage, "CoverageKind")
  let _ = text(row, "message")?
  optional(row, "path")
  optional(row, "locator")
  Ok()
}

## Validate a decoded repository snapshot, using the Python graph loader's field order.
export pure validate(row: intent.Object) -> Result[Unit, Error] {
  let tags = intent.field(row, "tags").require(List[Any])
  let inputs = intent.field(row, "inputs").require(List[Any])
  let fingerprint = intent.field(row, "inputs_fingerprint").require(Str)
  fail "dependency inventory repository file is malformed" when tags is Err(_) or inputs is Err(_) or fingerprint is Err(_)
  for tag in tags? { fail "dependency inventory repository file is malformed" when tag.require(Str) is Err(_) }
  let _ = text(row, "repository")?
  for item in inputs? { input_row(item) }
  for item in list(intent.field(row, "projects"))? { project_row(item) }
  for item in list(intent.field(row, "components"))? { component_row(item) }
  for item in list(intent.field(row, "instances"))? { instance_row(item) }
  for item in list(intent.field(row, "edges"))? { edge_row(item) }
  for item in list(intent.field(row, "issues"))? { issue_row(item) }
  Ok()
}
