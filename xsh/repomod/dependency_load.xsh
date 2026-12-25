##! Decode and load dependency inventory files.

use dependency_model as model
use dependency_store as store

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
const relations = ["direct", "transitive"]
const scopes = ["runtime", "dev", "build", "test", "optional", "peer", "ci", "toolchain", "image", "system", "service"]
const resolutions = ["resolved", "conditional", "declared_only", "unknown", "unsupported"]
const sources = ["registry", "git", "path", "workspace", "url", "vendored", "image"]
const states = ["complete", "partial", "failed", "unavailable"]
const kinds = [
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

## Inventory root and the typed index and repository snapshots it contains.
export type Inventory = {path: Path, repositories: Map[Str, model.RepositoryData], entries: Map[Str, model.IndexEntry]}

type IndexRow = {schema: Int, repositories: Map[model.IndexEntry]}

pure known(name: Str, values: List[Str], allowed: List[Str]) -> Result[Unit, Error] {
  for value in set.from(values) { fail f"invalid {name}: {value}" unless value in allowed }
  Ok()
}

## Decode and validate the version-one index document.
export pure parse_index(document: Any) -> Result[Map[Str, model.IndexEntry], Error] {
  let row = document.require(IndexRow) ?? { fail f"dependency inventory index is malformed: {.message}" }
  fail f"dependency inventory index has schema {row.schema}" when row.schema != model.SCHEMA_VERSION
  known("state", [entry.value.state for entry in row.repositories], states)
  Ok(row.repositories)
}

type EdgeRow = {
  from: Str,
  to: Str,
  relation: Str,
  scope: Str,
  optional: Bool,
  constraint: Str?,
  resolved_version: Str?,
  condition: Str?,
  source_kind: Str,
  resolution: Str,
  evidence: List[model.Evidence]?,
}

type RepositoryRow = {
  repository: Str,
  tags: List[Str],
  inputs: List[model.InputFile],
  inputs_fingerprint: Str,
  projects: List[model.Project]?,
  components: List[model.Component]?,
  instances: List[model.Instance]?,
  edges: List[EdgeRow]?,
  issues: List[model.Issue]?,
}

## Decode a repository document, preserving its recorded order.
export pure parse_repository(document: Any) -> Result[model.RepositoryData, Error] {
  let row = document.require(RepositoryRow) ?? { fail f"dependency inventory repository file is malformed: {.message}" }
  let projects = row.projects ?? []
  let components = row.components ?? []
  let instances = row.instances ?? []
  let edges = row.edges ?? []
  let issues = row.issues ?? []
  known("ecosystem", [item.ecosystem for item in projects] + [item.ecosystem for item in components], ecosystems)
  known("source_kind", [item.source_kind for item in instances] + [item.source_kind for item in edges], sources)
  known("relation", [item.relation for item in edges], relations)
  known("scope", [item.scope for item in edges], scopes)
  known("resolution", [item.resolution for item in edges], resolutions)
  known("kind", [item.kind for item in issues], kinds)
  Ok({
    repository: row.repository,
    tags: row.tags,
    inputs: row.inputs,
    inputs_fingerprint: row.inputs_fingerprint,
    projects,
    components,
    instances,
    edges: [
      {
        from_id: item.from,
        to_id: item.to,
        relation: item.relation,
        scope: item.scope,
        optional: item.optional,
        constraint: item.constraint,
        resolved_version: item.resolved_version,
        condition: item.condition,
        source_kind: item.source_kind,
        resolution: item.resolution,
        evidence: item.evidence ?? [],
      }
      for item in edges
    ],
    issues,
    schema: model.SCHEMA_VERSION,
  })
}

## Load an index and each referenced repository inventory.
export proc load_inventory(root: Path) [fs, error] -> Result[Inventory, Error] {
  let index = root / "index.json"
  store.refuse_symlinks(index)
  fail f"dependency inventory not found: {index}" unless index.exists()
  let entries = parse_index(json.decode(index.read_text()?)?)?
  var repositories: Map[Str, model.RepositoryData] = {}
  for {key: name, value: _} in entries {
    let file = store.repository_file(root, name)?
    store.refuse_symlinks(file)
    fail f"dependency inventory file is missing: {file}" unless file.exists()
    let repo = parse_repository(json.decode(file.read_text()?)?)?
    fail f"dependency inventory repository mismatch: {file}" when repo.repository != name
    repositories = repositories.set(name, repo)
  }

  Ok({path: root, repositories, entries})
}

## Remove selected repositories from both inventory maps.
export pure excluding(inventory: Inventory, excluded: Set[Str]) -> Inventory {
  {
    path: inventory.path,
    repositories: {key: value for {key, value} in inventory.repositories if key not in excluded},
    entries: {key: value for {key, value} in inventory.entries if key not in excluded},
  }
}
