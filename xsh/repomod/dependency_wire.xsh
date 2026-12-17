##! Dependency inventory v1 serialization and canonical ordering.

use dependency_model as model
use fleet.intent

## Version of the dependency input parser.
export const PARSER_VERSION = 11

type InputKey = {a_path: Str, b_blob: Str}

type EdgeKey = {
  a_from: Str,
  b_to: Str,
  c_scope: Str,
  d_relation: Str,
  e_constraint: Str,
  f_condition: Str,
  g_version: Str,
  h_source: Str,
  i_resolution: Str,
}

type IssueKey = {a_path: Str, b_kind: Str, c_locator: Str, d_message: Str}

pure input_key(item: model.InputFile) -> InputKey { {a_path: item.path, b_blob: item.blob} }

pure project_key(item: model.Project) -> Str { item.id }

pure component_key(item: model.Component) -> Str { item.purl }

pure instance_key(item: model.Instance) -> Str { item.id }

## Canonical ordering key for dependency edges.
export pure edge_key(item: model.Edge) -> EdgeKey {
  {
    a_from: item.from_id,
    b_to: item.to_id,
    c_scope: item.scope,
    d_relation: item.relation,
    e_constraint: item.constraint ?? "",
    f_condition: item.condition ?? "",
    g_version: item.resolved_version ?? "",
    h_source: item.source_kind,
    i_resolution: item.resolution,
  }
}

## Canonical ordering key for coverage issues.
export pure issue_key(item: model.Issue) -> IssueKey {
  {a_path: item.path ?? "", b_kind: item.kind, c_locator: item.locator ?? "", d_message: item.message}
}

## Hash the sorted tracked inputs and parser version in compact canonical JSON.
export pure fingerprint(inputs: List[model.InputFile]) -> Result[Str, Error] {
  let ordered = inputs |> sort-by(input_key) |> collect()
  let payload = {inputs: [[item.path, item.blob] for item in ordered], parser_version: PARSER_VERSION}
  Ok(hash.sha256(bytes.from_text(codec.encode("json", payload)?)).hex())
}

## Deduplicate extracted records, validate edge endpoints and build an ordered repository snapshot.
export pure repository_data(
  repository: Str,
  tags: List[Str],
  inputs: List[model.InputFile],
  issues: List[model.Issue],
  projects: List[model.Project] = [],
  components: List[model.Component] = [],
  instances: List[model.Instance] = [],
  edges: List[model.Edge] = [],
) -> Result[model.RepositoryData, Error] {
  let ordered_inputs = inputs |> sort-by(input_key) |> collect()
  var unique_projects: Map[Str, model.Project] = {}
  var unique_components: Map[Str, model.Component] = {}
  var unique_instances: Map[Str, model.Instance] = {}
  for item in projects { if item.id not in unique_projects { unique_projects = unique_projects.set(item.id, item) } }
  for item in components {
    if item.purl not in unique_components { unique_components = unique_components.set(item.purl, item) }
  }

  for item in instances {
    if item.id not in unique_instances { unique_instances = unique_instances.set(item.id, item) }
  }

  var unique_edges: List[model.Edge] = []
  var seen_edges: Set[Str] = set.empty()
  for item in edges {
    let key = codec.encode("json", item)?
    if key not in seen_edges {
      unique_edges = [@unique_edges, item]
      seen_edges = seen_edges.add(key)
    }
  }

  for edge in unique_edges {
    fail f"dependency edge has a missing endpoint: {edge.from_id} -> {edge.to_id}" when (edge.from_id not in unique_projects and edge.from_id not in unique_instances) or edge.to_id not in unique_instances
  }

  Ok(
    model.RepositoryData(
      repository:,
      tags: tags |> sort |> collect(),
      inputs: ordered_inputs,
      inputs_fingerprint: fingerprint(ordered_inputs)?,
      projects: [item.value for item in unique_projects] |> sort-by(project_key) |> collect(),
      components: [item.value for item in unique_components] |> sort-by(component_key) |> collect(),
      instances: [item.value for item in unique_instances] |> sort-by(instance_key) |> collect(),
      edges: unique_edges |> sort-by(edge_key) |> collect(),
      issues: issues |> sort-by(issue_key) |> collect(),
      schema: model.SCHEMA_VERSION,
    ),
  )
}

pure private_url(value: Str?) -> Str? {
  if value == null { null } else { model.redact_url(value, drop_query_and_fragment: true) }
}

pure private_text(value: Str?) -> Str? {
  if value == null { null } else { model.redact_urls(value) }
}

pure edge_dict(item: model.Edge) -> intent.Object {
  {
    from: item.from_id,
    to: item.to_id,
    relation: item.relation,
    scope: item.scope,
    optional: item.optional,
    constraint: private_text(item.constraint),
    resolved_version: item.resolved_version,
    condition: item.condition,
    source_kind: item.source_kind,
    resolution: item.resolution,
    evidence: [{path: evidence.path, locator: model.redact_urls(evidence.locator)} for evidence in item.evidence],
  }
}

## Convert a repository snapshot into its v1 wire document.
export pure repository_dict(data: model.RepositoryData) -> intent.Object {
  let inputs = data.inputs |> sort-by(input_key) |> collect()
  let projects = data.projects |> sort-by(project_key) |> collect()
  let components = data.components |> sort-by(component_key) |> collect()
  let instances = data.instances |> sort-by(instance_key) |> collect()
  let edges = data.edges |> sort-by(edge_key) |> collect()
  let issues = data.issues |> sort-by(issue_key) |> collect()
  {
    schema: data.schema,
    repository: data.repository,
    tags: data.tags,
    inputs: [{path: item.path, blob: item.blob} for item in inputs],
    inputs_fingerprint: data.inputs_fingerprint,
    projects: [{id: item.id, ecosystem: item.ecosystem, directory: item.directory} for item in projects],
    components: [
      {
        purl: item.purl,
        ecosystem: item.ecosystem,
        name: item.name,
        display_name: item.display_name,
      }
      for item in components
    ],
    instances: [
      {
        id: item.id,
        purl: item.purl,
        component: item.component,
        version: item.version,
        source_kind: item.source_kind,
        context: item.context,
        registry_url: private_url(item.registry_url),
        repository_url: private_url(item.repository_url),
        vcs_url: private_url(item.vcs_url),
        commit: item.commit,
        first_party: item.first_party,
      }
      for item in instances
    ],
    edges: [edge_dict(item) for item in edges],
    issues: [
      {
        kind: item.kind,
        path: item.path,
        locator: private_text(item.locator),
        message: model.redact_urls(item.message),
      }
      for item in issues
    ],
  }
}

## Convert index entries into their v1 wire document.
export pure index_dict(entries: Map[Str, model.IndexEntry], parser_version: Int) -> intent.Object {
  {
    schema: model.SCHEMA_VERSION,
    parser_version: parser_version,
    repositories: {
      entry.key: {
        commit: entry.value.commit,
        inputs_fingerprint: entry.value.inputs_fingerprint,
        state: entry.value.state,
      }
      for entry in entries
    },
  }
}

pure padding(level: Int) -> Str { [" " for _ in range(level)].join("") }

pure json_value(value: Any, level: Int) -> Result[Str, Error] {
  if let Ok(object) = value.require(intent.Object) {
    return Ok("{}") when object.is_empty()
    let keys = object.keys() |> sort |> collect()
    let members = [
      padding(level + 1) + codec.encode("json", name)? + ": " + json_value(object.get(name)?, level + 1)?
      for name in keys
    ]
    return Ok("{\n" + members.join(",\n") + "\n" + padding(level) + "}")
  }

  if let Ok(items) = value.require(List[Any]) {
    return Ok("[]") when items.is_empty()
    let rendered = [padding(level + 1) + json_value(item, level + 1)? for item in items]
    return Ok("[\n" + rendered.join(",\n") + "\n" + padding(level) + "]")
  }

  fail "dependency inventory does not support floating-point values" when value is Float
  codec.encode("json", value)
}

## Render a v1 document as sorted UTF-8 JSON with one-space indentation.
export pure serialize(document: intent.Object) -> Result[Str, Error] {
  Ok(json_value(document, 0)? + "\n")
}
