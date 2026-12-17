##! Extract Cloudflare service bindings from Wrangler configuration.
use dependency_model as model
use fleet.intent
use typescript_config

type Object = Map[Str, Any]

## One service binding, its identifier, and its source locator.
export type Binding = {kind: Str, name: Str, identifier: Str, locator: Str}

## Recognize supported Wrangler configuration names.
export pure matches(path: Str) -> Bool {
  let name = path.split("/")[-1]
  name in ["wrangler.toml", "wrangler.json", "wrangler.jsonc"] or (name.starts_with("wrangler.") and name.ends_with(
    ".jsonc",
  ))
}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

## Decode a TOML, JSON or JSONC configuration, retaining parse diagnostics.
export pure load(path: Str, text: Str) -> Result[Object?, Error] {
  let name = path.split("/")[-1]
  let source = if name.ends_with(".jsonc") {
    typescript_config.jsonc(text) ?? { fail f"invalid JSONC: {.message}" }
  } else {
    text
  }
  let raw = if name.ends_with(".toml") {
    toml.decode(source) ?? { fail f"invalid configuration: {.message}" }
  } else {
    json.decode(source) ?? { fail f"invalid configuration: {.message}" }
  }
  if let Ok(object) = raw.require(Object) { Ok(object) } else { Ok(null) }
}

pure list_bindings(
  config: Object,
  key: Str,
  kind: Str,
  name_key: Str,
  identifier_keys: List[Str],
  prefix = "",
) -> List[Binding] {
  let rows = field(config, key).require(List[Any]) ?? []
  let result: List[Binding] = collect {
    for index, item in rows {
      guard let table = item.require(Object) else { continue }
      let name = field(table, name_key).require(Str) ?? ""
      continue when name == ""
      var identifier = ""
      for id_key in identifier_keys {
        let value = field(table, id_key).require(Str) ?? ""
        if value != "" {
          identifier = value
          break
        }
      }

      yield Binding(kind:, name:, identifier:, locator: f"{prefix}{key}[{index}].{name_key}")
    }
  }
  result
}

pure config_bindings(config: Object) -> List[Binding] {
  let result: List[Binding] = collect {
    yield @list_bindings(config, "d1_databases", "d1", "binding", ["database_id", "database_name"])
    yield @list_bindings(config, "kv_namespaces", "kv", "binding", ["id"])
    yield @list_bindings(config, "r2_buckets", "r2", "binding", ["bucket_name"])
    yield @list_bindings(config, "services", "service", "binding", ["service", "environment"])
    if let Ok(durable) = field(config, "durable_objects").require(Object) {
      yield @list_bindings(durable, "bindings", "durable-object", "name", ["class_name"], prefix: "durable_objects.")
    }

    if let Ok(queues) = field(config, "queues").require(Object) {
      yield @list_bindings(queues, "producers", "queue", "binding", ["queue"], prefix: "queues.")
      let consumers = field(queues, "consumers").require(List[Any]) ?? []
      for index, item in consumers {
        guard let table = item.require(Object) else { continue }
        let name = field(table, "queue").require(Str) ?? ""
        if name != "" {
          yield Binding(kind: "queue", name:, identifier: name, locator: f"queues.consumers[{index}].queue")
        }
      }
    }
  }
  result
}

## Collect top-level and environment service bindings in declaration order.
export pure bindings(document: Object, env_order: List[Str] = []) -> List[Binding] {
  var result = config_bindings(document)
  if let Ok(environments) = field(document, "env").require(Object) {
    var seen: Set[Str] = set.from([])
    let ordered = if env_order.is_empty() { [entry.key for entry in environments] } else { env_order }
    for name in ordered {
      continue when name in seen
      seen = seen.add(name)
      if let Ok(value) = environments.get(name) {
        if let Ok(config) = value.require(Object) { result += config_bindings(config) }
      }
    }
  }

  result
}

## Extract shared Wrangler-shaped service bindings under an ecosystem prefix.
export pure extract_prefixed(inputs: List[model.InputContent], prefix: Str) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var seen: Set[Str] = set.from([])
  for input in inputs {
    let result = load(input.path, input.text)
    guard let document = result else { |problem|
      issues += [model.issue("parse_error", problem.message, path: input.path)]
      continue
    }
    guard let config = document else { continue }
    let cleaned = if input.path.ends_with(".jsonc") {
      typescript_config.jsonc(input.text) ?? input.text
    } else {
      input.text
    }
    let env_order = if input.path.ends_with(".toml") {
      toml.declared_keys(cleaned, path: ["env"]) ?? []
    } else {
      json.declared_keys(cleaned, path: ["env"]) ?? []
    }
    let found = bindings(config, env_order:)
    continue when found.is_empty()
    let parts = input.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project = model.project_key(directory, "generic")
    if [prior for prior in projects if prior.id == project].is_empty() {
      projects += [model.Project(id: project, ecosystem: "generic", directory:)]
    }

    for item in found {
      let name = f"{prefix}-{item.kind}/{item.name}"
      let component = model.purl("service", name)?
      let id = component + "#"
      if component not in seen {
        seen = seen.add(component)
        components += [model.Component(purl: component, ecosystem: "service", name:, display_name: name)]
        instances += [model.instance(id, component, component, null, "registry")]
      }

      edges += [
        model.Edge(
          from_id: project,
          to_id: id,
          relation: "direct",
          scope: "service",
          optional: false,
          constraint: item.identifier,
          resolved_version: null,
          condition: null,
          source_kind: "registry",
          resolution: "resolved",
          evidence: [
            model.Evidence(path: input.path, locator: item.locator),
          ],
        ),
      ]
    }
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}

## Extract Cloudflare service inventory records from supplied configurations.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  extract_prefixed(inputs, "cloudflare")
}
