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
const sources = ["registry", "git", "path", "workspace", "url", "vendored", "image"]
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

type Object = Map[Str, Any]

## Inventory root and the typed index and repository snapshots it contains.
export type Inventory = {path: Path, repositories: Map[Str, model.RepositoryData], entries: Map[Str, model.IndexEntry]}

pure field(data: Object, key: Str) -> Any { data.get(key) ?? null }

pure object(value: Any) -> Result[Object, Error] {
  guard let result = value.require(Object) else { fail "dependency inventory record is not an object" }
  Ok(result)
}

pure text(value: Object, key: Str) -> Result[Str, Error] {
  guard let result = field(value, key).require(Str) else { fail f"dependency inventory field {key} is malformed" }
  Ok(result)
}

pure optional_text(value: Object, key: Str) -> Result[Str?, Error] {
  let item = field(value, key)
  return Ok(null) when item == null
  guard let result = item.require(Str) else { fail f"dependency inventory field {key} is malformed" }
  Ok(result)
}

pure boolean(value: Object, key: Str) -> Result[Bool, Error] {
  guard let result = field(value, key).require(Bool) else { fail f"dependency inventory field {key} is malformed" }
  Ok(result)
}

pure items(value: Any) -> Result[List[Any], Error] {
  return Ok([]) when value == null
  guard let result = value.require(List[Any]) else { fail "dependency inventory record is not a list" }
  Ok(result)
}

pure choice(value: Object, key: Str, allowed: List[Str]) -> Result[Str, Error] {
  let item = text(value, key)?
  fail f"invalid {key}: {item}" when item not in allowed
  Ok(item)
}

pure input(value: Any) -> Result[model.InputFile, Error] {
  let data = object(value)?
  Ok({path: text(data, "path")?, blob: text(data, "blob")?})
}

pure project(value: Any) -> Result[model.Project, Error] {
  let data = object(value)?
  Ok({id: text(data, "id")?, ecosystem: choice(data, "ecosystem", ecosystems)?, directory: text(data, "directory")?})
}

pure component(value: Any) -> Result[model.Component, Error] {
  let data = object(value)?
  Ok({
    purl: text(data, "purl")?,
    ecosystem: choice(data, "ecosystem", ecosystems)?,
    name: text(data, "name")?,
    display_name: text(data, "display_name")?,
  })
}

pure instance(value: Any) -> Result[model.Instance, Error] {
  let data = object(value)?
  Ok({
    id: text(data, "id")?,
    purl: text(data, "purl")?,
    component: text(data, "component")?,
    version: optional_text(data, "version")?,
    source_kind: choice(data, "source_kind", sources)?,
    context: text(data, "context")?,
    registry_url: optional_text(data, "registry_url")?,
    repository_url: optional_text(data, "repository_url")?,
    vcs_url: optional_text(data, "vcs_url")?,
    commit: optional_text(data, "commit")?,
    first_party: boolean(data, "first_party")?,
  })
}

pure evidence(value: Any) -> Result[model.Evidence, Error] {
  let data = object(value)?
  Ok({path: text(data, "path")?, locator: text(data, "locator")?})
}

pure edge(value: Any) -> Result[model.Edge, Error] {
  let data = object(value)?
  Ok({
    from_id: text(data, "from")?,
    to_id: text(data, "to")?,
    relation: choice(data, "relation", ["direct", "transitive"])?,
    scope: choice(
      data,
      "scope",
      ["runtime", "dev", "build", "test", "optional", "peer", "ci", "toolchain", "image", "system", "service"],
    )?,
    optional: boolean(data, "optional")?,
    constraint: optional_text(data, "constraint")?,
    resolved_version: optional_text(data, "resolved_version")?,
    condition: optional_text(data, "condition")?,
    source_kind: choice(data, "source_kind", sources)?,
    resolution: choice(data, "resolution", ["resolved", "conditional", "declared_only", "unknown", "unsupported"])?,
    evidence: [evidence(item)? for item in items(field(data, "evidence"))?],
  })
}

pure issue(value: Any) -> Result[model.Issue, Error] {
  let data = object(value)?
  Ok({
    kind: choice(data, "kind", kinds)?,
    message: text(data, "message")?,
    path: optional_text(data, "path")?,
    locator: optional_text(data, "locator")?,
  })
}

## Decode and validate the version-one index document.
export pure parse_index(document: Any) -> Result[Map[Str, model.IndexEntry], Error] {
  guard let data = document.require(Object) else { fail "cannot read dependency inventory index" }
  fail "cannot read dependency inventory index" when field(data, "schema") != 1
  guard let rows = field(data, "repositories").require(Object) else {
    fail "dependency inventory index has no repositories"
  }
  var result: Map[Str, model.IndexEntry] = {}
  for {key, value} in rows {
    guard let entry = value.require(Object) else { fail "dependency inventory index is malformed" }
    let commit = optional_text(entry, "commit")?
    let fingerprint = text(entry, "inputs_fingerprint")?
    let state = choice(entry, "state", ["complete", "partial", "failed", "unavailable"])?
    result = result.set(key, {commit, inputs_fingerprint: fingerprint, state})
  }

  Ok(result)
}

## Decode a repository document, preserving its recorded order.
export pure parse_repository(document: Any) -> Result[model.RepositoryData, Error] {
  guard let data = document.require(Object) else { fail "dependency inventory file is malformed" }
  guard let tags = field(data, "tags").require(List[Str]) else {
    fail "dependency inventory repository file is malformed"
  }
  guard let inputs = field(data, "inputs").require(List[Any]) else {
    fail "dependency inventory repository file is malformed"
  }
  let fingerprint = text(data, "inputs_fingerprint")?
  Ok({
    repository: text(data, "repository")?,
    tags,
    inputs: [input(item)? for item in inputs],
    inputs_fingerprint: fingerprint,
    projects: [project(item)? for item in items(field(data, "projects"))?],
    components: [component(item)? for item in items(field(data, "components"))?],
    instances: [instance(item)? for item in items(field(data, "instances"))?],
    edges: [edge(item)? for item in items(field(data, "edges"))?],
    issues: [issue(item)? for item in items(field(data, "issues"))?],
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
