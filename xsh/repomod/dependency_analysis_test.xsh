##! Reports preserve dependency counts, evidence, and repository selection.
use dependency_analysis as analysis
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_enrichment as enrichment
use fleet.intent

pure fixture_repo(name: Str, version: Str, issue: Bool) -> model.RepositoryData {
  let instance = model.instance("id-" + version, "pkg:cargo/demo@" + version, "pkg:cargo/demo", version, "git")
  {repository: name, tags: [], inputs: [], inputs_fingerprint: "fp", projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}], components: [{purl: "pkg:cargo/demo", ecosystem: "cargo", name: "demo", display_name: "demo"}], instances: [instance], edges: [{from_id: ".:cargo", to_id: instance.id, relation: "direct", scope: "runtime", optional: false, constraint: null, resolved_version: null, condition: null, source_kind: "git", resolution: "resolved", evidence: [{path: "Cargo.toml", locator: "demo"}]}], issues: if issue { [model.issue("missing_lock", "missing", path: "Cargo.lock")] } else { [] }, schema: 1}
}

pure obj(value: Any) -> intent.Object { value.require(intent.Object) ?? {} }
pure get(value: intent.Object, key: Str) -> Any { intent.field(value, key) }

test report_and_render [time, error] {
  let inventory = load.Inventory(path: p".", repositories: {"acme/one": fixture_repo("acme/one", "1", true), "acme/two": fixture_repo("acme/two", "2", false)}, entries: {})
  let g = graph.build_graph(inventory, {}, set.empty())?
  let cache = enrichment.Enrichment(path: p".", fetched_at: null, results: {}, sources: {}, mirror: {})
  let result = analysis.report(g, null, 10, cache, 1000.0, [], {})?
  assert get(result, "repositories").require(List[Str])? == ["acme/one", "acme/two"]
  let risk = obj(get(result, "source_risk"))
  assert get(obj(get(risk, "git_sources")), "value").require(Int)? == 2
  assert get(obj(get(risk, "missing_locks")), "value").require(Int)? == 1
  let rendered = analysis.report_text(result)?
  assert "    acme/one Cargo.toml pkg:cargo/demo@1" in rendered
  assert "    acme/one Cargo.lock" in rendered
  let filtered = analysis.report(g, ["ACME/ONE"], 10, cache, 1000.0, [], {"acme/one": ["rust-project:lockfile:."]})?
  assert get(filtered, "repositories").require(List[Str])? == ["acme/one"]
  assert get(obj(get(obj(get(filtered, "source_risk")), "missing_locks")), "value").require(Int)? == 0
}

test forks_divergence_and_freshness [time, error] {
  let inventory = load.Inventory(path: p".", repositories: {"acme/one": fixture_repo("acme/one", "1", true), "acme/fork": fixture_repo("acme/fork", "2", true)}, entries: {})
  let g = graph.build_graph(inventory, {"acme/fork": ["fork"]}, set.empty())?
  let vulnerability: intent.Object = {id: "CVE-1"}
  let fresh_entry: intent.Object = {fetched_at: 1000.0, vulns: [vulnerability]}
  let empty: List[Any] = []
  let stale_entry: intent.Object = {fetched_at: 1.0, vulns: empty}
  let entries: Map[Str, intent.Object] = {"pkg:cargo/demo@1": fresh_entry, "pkg:cargo/demo@2": stale_entry}
  let cache = enrichment.Enrichment(path: p".", fetched_at: 1000.0, results: entries, sources: {}, mirror: {})
  let result = analysis.report(g, null, 10, cache, 100000.0, [], {})?
  assert get(obj(get(obj(get(result, "divergence")), "fleet")), "value").require(Int)? == 1
  assert get(obj(get(obj(get(result, "source_risk")), "git_sources")), "value").require(Int)? == 1
  assert get(obj(get(obj(get(result, "source_risk_forks")), "git_sources")), "value").require(Int)? == 1
  let fresh = obj(get(result, "freshness"))
  assert get(obj(get(fresh, "stale")), "value").require(Int)? == 2
  let later = analysis.report(g, null, 10, cache, 1001.0, [], {})?
  let later_fresh = obj(get(later, "freshness"))
  assert get(obj(get(later_fresh, "checked")), "value").require(Int)? == 2
  assert get(obj(get(later_fresh, "vulnerable")), "value").require(Int)? == 1
  let lines = analysis.report_text(later)?
  assert "freshness: 2 checked, 0 stale, 0 not checked, 1 vulnerable of 2 instances (fetched_at 1970-01-01T00:16:40Z)" in lines
}
