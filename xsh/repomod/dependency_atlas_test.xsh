##! Compact atlas graph rows, summaries and filtered repositories.

use dependency_atlas as atlas
use dependency_graph as graph
use dependency_load as load
use dependency_model as model

type Object = Map[Str, Any]

pure edge(
  from_id: Str,
  to_id: Str,
  relation: Str,
  scope: Str,
  optional: Bool,
  condition: Str?,
  version: Str?,
) -> model.Edge {
  {
    from_id,
    to_id,
    relation,
    scope,
    optional,
    constraint: if relation == "direct" { "^1.0" } else { null },
    resolved_version: version,
    condition,
    source_kind: "registry",
    resolution: if condition == null { "resolved" } else { "conditional" },
    evidence: [],
  }
}

pure component(name: Str) -> model.Component {
  {purl: "pkg:cargo/" + name, ecosystem: "cargo", name, display_name: name}
}

pure instance(version: Str) -> model.Instance {
  model.instance(
    "pkg:cargo/serde@" + version + "#",
    "pkg:cargo/serde@" + version,
    "pkg:cargo/serde",
    version,
    "registry",
  )
}

pure repository(
  name: Str,
  instances: List[model.Instance],
  edges: List[model.Edge],
  issues: List[model.Issue],
) -> model.RepositoryData {
  {
    repository: name,
    tags: ["tool"],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [component("serde")],
    instances,
    edges,
    issues,
    schema: 1,
  }
}

pure shared() -> Result[graph.Graph, Error] {
  let a = instance("1.0.0")
  let b = instance("1.0.1")
  let one = repository("acme/one", [a], [edge(".:cargo", a.id, "direct", "runtime", false, null, "1.0.0")], [])
  let two = repository(
    "acme/two",
    [a, b],
    [
      edge(".:cargo", a.id, "direct", "dev", true, "cfg(dev)", "1.0.0"),
      edge(a.id, b.id, "transitive", "runtime", false, null, "1.0.1"),
    ],
    [],
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/one": one, "acme/two": two}, entries: {})
  graph.build_graph(inventory, {}, set.empty())
}

test shared_instances_edges_and_string_interning [error] {
  let g = shared()?
  let result = atlas.payload(g, set.empty())?
  let summary = result.get("summary")?.require(Object)?
  assert summary.get("repositories")? == 2 and summary.get("projects")? == 2
  assert summary.get("instances")? == 2 and summary.get("components")? == 1
  assert summary.get("edges")? == 3 and summary.get("direct")? == 2 and summary.get("transitive")? == 1
  assert result.get("ecosystems")?.require(List[Str])? == ["cargo"]
  assert result.get("strings")?.require(List[Str])? == ["^1.0", "1.0.0", "cfg(dev)", "1.0.1"]
  let instances = result.get("instances")?.require(List[List[Any]])?
  assert instances.len() == 2 and instances[0][5] == 2 and instances[1][5] == 1
  let repositories = result.get("repositories")?.require(List[Object])?
  assert repositories[0].get("n")? == "acme/one" and repositories[1].get("n")? == "acme/two"
  let rows = repositories[1].get("e")?.require(List[List[Int]])?
  assert rows.len() == 2 and rows[0][6] == 1 and rows[1][0] == 1
  assert rows[0][11] == 2 and rows[1][10] == 3
  assert repositories[1].get("a")?.require(List[List[Int]])? == [[0, 1, 1]]
}

test hidden_filtered_and_unavailable_state [error] {
  let public = repository("acme/public", [], [], [model.issue("checkout_missing", "missing")])
  let secret = repository("acme/secret", [], [], [])
  let inventory = load.Inventory(path: p".", repositories: {"acme/public": public, "acme/secret": secret}, entries: {})
  let visible = load.excluding(inventory, set.from(["acme/secret"]))
  let g = graph.build_graph(visible, {}, set.empty())?
  let result = atlas.payload(g, set.from(["acme/secret"]))?
  let summary = result.get("summary")?.require(Object)?
  assert summary.get("hidden")? == 1 and summary.get("repositories")? == 1
  let rows = result.get("repositories")?.require(List[Object])?
  assert rows[0].get("n")? == "acme/public" and rows[0].get("s")? == "unavailable"
  assert rows[0].get("r")? == 1 and rows[0].get("c")? == 1
  assert ! ("acme/secret" in atlas.build(g, hidden: set.from(["acme/secret"]))?)
}

test missing_edge_endpoint_fails [error] {
  let broken = repository("acme/a", [], [edge(".:cargo", "missing", "direct", "runtime", false, null, null)], [])
  let inventory = load.Inventory(path: p".", repositories: {"acme/a": broken}, entries: {})
  let g = graph.build_graph(inventory, {}, set.empty())?
  assert atlas.payload(g, set.empty()) is Err(_)
}

test hostile_strings_are_escaped [error] {
  let name = "evil</script><script>alert(1)</script>"
  let id = "pkg:cargo/hostile#"
  let hostile_component: model.Component = model.Component(
    purl: "pkg:cargo/hostile",
    ecosystem: "cargo",
    name:,
    display_name: name,
  )
  let item = model.instance(id, "pkg:cargo/hostile", hostile_component.purl, null, "registry")
  let data: model.RepositoryData = model.RepositoryData(
    repository: "acme/hostile",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [hostile_component],
    instances: [item],
    edges: [edge(".:cargo", id, "direct", "runtime", false, "<script>", null)],
    issues: [],
    schema: 1,
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/hostile": data}, entries: {})
  let text = atlas.build(graph.build_graph(inventory, {}, set.empty())?)?
  assert ! ("</script>" in text)
  assert "\\u003c" in text
}

test summary_counts_indexed_projects [error] {
  let project: model.Project = model.Project(id: ".:cargo", ecosystem: "cargo", directory: ".")
  let data: model.RepositoryData = model.RepositoryData(
    repository: "acme/a",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [project, project],
    components: [],
    instances: [],
    edges: [],
    issues: [],
    schema: 1,
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/a": data}, entries: {})
  let result = atlas.payload(graph.build_graph(inventory, {}, set.empty())?, set.empty())?
  assert result.get("summary")?.require(Object)?.get("projects")? == 1
  let repositories = result.get("repositories")?.require(List[Object])?
  assert repositories[0].get("p")?.require(List[List[Any]])?.len() == 2
}
