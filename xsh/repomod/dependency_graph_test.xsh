##! Repository-scoped dependency graph and first-party classification.

use dependency_graph as graph
use dependency_load as load
use dependency_model as model

pure edge(from_id: Str, to_id: Str) -> model.Edge {
  {
    from_id,
    to_id,
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "path",
    resolution: "resolved",
    evidence: [],
  }
}

pure repo(name: Str, tags: List[Str], item: model.Instance) -> model.RepositoryData {
  {
    repository: name,
    tags,
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [{purl: item.component, ecosystem: "cargo", name: "my_crate", display_name: "My Crate"}],
    instances: [item],
    edges: [edge(".:cargo", item.id)],
    issues: [],
    schema: 1,
  }
}

test scopes_colliding_local_ids_and_edges [error] {
  let item = model.instance("pkg:local/my_crate@1#", "pkg:local/my_crate@1", "pkg:local/my_crate", "1", "path")
  let inventory = load.Inventory(
    path: p".",
    repositories: {"a/one": repo("a/one", [], item), "b/two": repo("b/two", [], item), "É/😀": repo("É/😀", [], item)},
    entries: {},
  )
  let built = graph.build_graph(inventory, {}, set.empty())?
  let first = "pkg:local/my_crate@1#:95a82502bac86d77b312597d60c27d962cb4828228ce5f496775c582d7d926fb"
  let second = "pkg:local/my_crate@1#:4d296a29c6e289560394a8b55b05dfa74019287681c5443445ad5d815a3688db"
  let unicode = "pkg:local/my_crate@1#:2c3ba6625ed39cf7a8b396f1d66de790caf2727a8c1f92370d4ec33eff2adfe0"
  assert first in built.instances and second in built.instances and unicode in built.instances
  assert built.incoming.get("a/one")?.get(first)?.len() == 1
  assert built.incoming.get("b/two")?.get(second)?.len() == 1
  assert built.projects.get("a/one")?.get(".:cargo")?.directory == "."
  assert graph.label(built, first) == "My Crate@1"
  assert graph.label(built, "unknown") == "unknown"
  assert built.instance_repositories.get(first)? == set.from(["a/one"])
}

test shared_registry_instance_and_first_party [error] {
  let local = model.instance("local#", "pkg:local/my_crate", "pkg:local/my_crate", null, "workspace")
  let registry_item = model.instance("registry#", "pkg:cargo/my-crate@1", "pkg:cargo/my-crate", "1", "registry")
  let source = repo("a/producer", [], local)
  let consumer = repo("b/client", [], registry_item)
  let inventory = load.Inventory(path: p".", repositories: {"a/producer": source, "b/client": consumer}, entries: {})
  let built = graph.build_graph(inventory, {"A/Producer": ["crates-io"]}, set.empty())?
  assert built.tags.get("a/producer")? == ["crates-io"]
  assert "my-crate" in built.first_party_names.get("cargo")?
  assert graph.is_first_party(built, registry_item)
  assert graph.is_first_party_edge(built, consumer.edges[0])
  assert graph.normalize_name("pypi", "My__Project.Name") == "my-project-name"
  assert graph.normalize_name("cargo", "FOO_bar") == "foo-bar"
}

test vcs_catalog_and_native_registry [error] {
  let base = load.Inventory(path: p".", repositories: {}, entries: {})
  let built = graph.build_graph(base, {"Acme/Tool": ["tool"]}, set.from(["sparse+https://native.example/index/"]))?
  let git = model.instance("git", "p", "missing", null, "git", vcs_url: "https://github.com/acme/tool.git")
  assert graph.is_first_party(built, git)
  let ssh = model.instance("ssh", "p", "missing", null, "git", vcs_url: "git@github.com:Acme/Tool.git")
  assert graph.is_first_party(built, ssh)
  let extra_slashes = model.instance(
    "slash",
    "p",
    "missing",
    null,
    "git",
    vcs_url: "https://github.com///acme/tool.git?ref=x",
  )
  assert graph.is_first_party(built, extra_slashes)
  let near = model.instance("git2", "p", "missing", null, "git", vcs_url: "https://github.com/acme/tool-extra")
  assert ! graph.is_first_party(built, near)
  let registry_item = model.instance(
    "reg",
    "pkg:cargo/other",
    "pkg:cargo/other",
    null,
    "registry",
    repository_url: "https://native.example/index/",
  )
  let input = load.Inventory(path: p".", repositories: {"b/client": repo("b/client", [], registry_item)}, entries: {})
  let with_component = graph.build_graph(input, {}, set.from(["sparse+https://native.example/index/"]))?
  assert graph.is_first_party(with_component, registry_item)
}

test registry_mirrors_share_identity_across_repositories [error] {
  let base = model.instance(
    "shared#",
    "pkg:cargo/shared@1",
    "pkg:cargo/shared",
    "1",
    "registry",
    registry_url: "https://one.example",
  )
  let mirror = model.instance(
    "shared#",
    "pkg:cargo/shared@1",
    "pkg:cargo/shared",
    "1",
    "registry",
    registry_url: "https://mirror.example",
  )
  let inventory = load.Inventory(
    path: p".",
    repositories: {"acme/one": repo("acme/one", [], base), "acme/two": repo("acme/two", [], mirror)},
    entries: {},
  )
  let built = graph.build_graph(inventory, {}, set.empty())?
  assert built.instances.len() == 1 and "shared#" in built.instances
  assert built.instance_repositories.get("shared#")? == set.from(["acme/one", "acme/two"])
  assert [item.edge.to_id for item in built.edges] == ["shared#", "shared#"]
}
