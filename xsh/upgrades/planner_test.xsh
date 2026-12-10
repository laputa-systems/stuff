##! Native tests of the captured-input planner.

use graph
use manifest

pure edge(provider: Str, consumer: Str, conditions: List[Str]) -> graph.Edge {
  {
    provider,
    consumer,
    conditions,
    kind: "build",
    status: "observed",
    product: null,
    path: "Makefile",
    locator: "",
    resolved: null,
    revision: null,
    digests: [],
    reason: null,
  }
}

test dependency_waves [error] {
  let edges = [edge("a", "b", []), edge("b", "c", []), edge("a", "d", []), edge("d", "c", [])]
  let nodes = ["a", "b", "c", "d"]
  let wave = graph.waves(nodes, edges, graph.components(nodes, edges)?)?
  assert wave == {["a"]: 0, ["b"]: 1, ["c"]: 2, ["d"]: 1}
}

test conditional_cycle [error] {
  let edges = [edge("a", "b", []), edge("b", "a", ["target == apple"])]
  assert graph.components(["a", "b"], graph.ordering(edges, "apple"))? == [["a", "b"]]
  assert graph.components(["a", "b"], graph.ordering(edges, "linux"))? == [["a"], ["b"]]
}

test empty_and_invalid_manifest [error] {
  let policy = manifest.decode("upgrades.toml", "version = 1")?
  assert policy.components.is_empty()
  if let Err(problem) = manifest.decode("upgrades.toml", "version = 2") {
    assert problem.message == "version: unsupported schema version 2; expected 1"
  } else {
    fail "invalid manifest version was not rejected"
  }
}
