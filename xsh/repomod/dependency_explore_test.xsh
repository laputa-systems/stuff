##! Explore and package page bodies on disposable graph data.

use dependency_explore as explore
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use fleet.intent

pure edge(from_id: Str, to_id: Str) -> model.Edge {
  {
    from_id,
    to_id,
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: "1.0",
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  }
}

pure repo(name: Str, package: model.Component, instance: model.Instance) -> model.RepositoryData {
  {
    repository: name,
    tags: ["tool"],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [package],
    instances: [instance],
    edges: [edge(".:cargo", instance.id)],
    issues: [],
    schema: 1,
  }
}

pure fixture() -> Result[graph.Graph, Error] {
  let package: model.Component = model.Component(
    purl: "pkg:cargo/foo",
    ecosystem: "cargo",
    name: "foo",
    display_name: "Foo <tool>",
  )
  let instance = model.instance(
    "pkg:cargo/foo@1.0#",
    "pkg:cargo/foo@1.0",
    package.purl,
    "1.0",
    "registry",
    registry_url: "https://example.invalid/index?x=<bad>",
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/a": repo("acme/a", package, instance)}, entries: {})
  graph.build_graph(inventory, {}, set.empty())
}

test explore_counts_options_and_privacy [error] {
  let g = fixture()?
  let page = explore.explore(g, set.empty(), set.from(["private/hidden"])).markup
  assert "1 private hidden" in page and ! ("private/hidden" in page)
  assert "<option value=\"cargo\">cargo</option>" in page
  assert "1 direct · 0 transitive" in page
  assert "No dependency edges are recorded" not in page
  let index = explore.package_index(g)
  assert index == [{purl: "pkg:cargo/foo", name: "foo", ecosystem: "cargo", label: "Foo <tool>"}]
}

test package_rows_escape_and_show_freshness [error] {
  let g = fixture()?
  let empty: Map[Str, intent.Object] = {}
  let unchecked = explore.packages(g, empty, 10000.0)?.markup
  assert "Foo &lt;tool&gt;" in unchecked and "<span class=\"unknown\">not checked</span>" in unchecked
  assert "https://example.invalid/index?x=&lt;bad&gt;" in unchecked
  assert "repos/acme/a/index.html" in unchecked and "data-purl=\"pkg:cargo/foo\"" in unchecked
  let fresh: Map[Str, intent.Object] = {
    "pkg:cargo/foo@1.0": {fetched_at: 9999.0, latest: "1.1<2", vulns: [{id: "VULN-1"}, {}]},
  }
  let page = explore.packages(g, fresh, 10000.0)?.markup
  assert "latest 1.1&lt;2" in page and "2 vulnerabilities: VULN-1, None" in page
  let stale: Map[Str, intent.Object] = {"pkg:cargo/foo@1.0": {fetched_at: -100000.0, vulns: []}}
  assert "<span class=\"unknown\">stale</span>" in explore.packages(g, stale, 10000.0)?.markup
}

test empty_explore_displays_notice [error] {
  let inventory = load.Inventory(path: p".", repositories: {}, entries: {})
  let g = graph.build_graph(inventory, {}, set.empty())?
  let page = explore.explore(g, set.empty(), set.empty()).markup
  assert "No dependency edges are recorded" in page
  assert "No repositories are visible" in page
  assert "0 packages in 0 ecosystems" in explore.packages(g, {}, 0.0)?.markup
}

test consumer_rows_are_capped [error] {
  let package: model.Component = model.Component(
    purl: "pkg:cargo/foo",
    ecosystem: "cargo",
    name: "foo",
    display_name: "foo",
  )
  let instance = model.instance("pkg:cargo/foo@1.0#", "pkg:cargo/foo@1.0", package.purl, "1.0", "registry")
  var repositories: Map[Str, model.RepositoryData] = {}
  for index in range(21) {
    let name = f"acme/repo-{index}"
    repositories = repositories.set(name, repo(name, package, instance))
  }

  let inventory = load.Inventory(path: p".", repositories:, entries: {})
  let page = explore.packages(graph.build_graph(inventory, {}, set.empty())?, {}, 0.0)?.markup
  assert "Used by · showing 20 of 21" in page
  assert "repos/acme/repo-9/index.html" not in page
}
