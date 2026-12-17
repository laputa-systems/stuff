##! Reports preserve dependency counts, evidence, and repository selection.
use dependency_analysis as analysis
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_roles as roles
use fleet.intent

pure fixture_repo(name: Str, version: Str, issue: Bool) -> model.RepositoryData {
  let instance = model.instance("id-" + version, "pkg:cargo/demo@" + version, "pkg:cargo/demo", version, "git")
  {
    repository: name,
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [
      {
        id: ".:cargo",
        ecosystem: "cargo",
        directory: ".",
      },
    ],
    components: [
      {
        purl: "pkg:cargo/demo",
        ecosystem: "cargo",
        name: "demo",
        display_name: "demo",
      },
    ],
    instances: [
      instance,
    ],
    edges: [
      {
        from_id: ".:cargo",
        to_id: instance.id,
        relation: "direct",
        scope: "runtime",
        optional: false,
        constraint: null,
        resolved_version: null,
        condition: null,
        source_kind: "git",
        resolution: "resolved",
        evidence: [
          {
            path: "Cargo.toml",
            locator: "demo",
          },
        ],
      },
    ],
    issues: if issue { [model.issue("missing_lock", "missing", path: "Cargo.lock")] } else { [] },
    schema: 1,
  }
}

pure obj(value: Any) -> intent.Object { value.require(intent.Object) ?? {} }

pure get(value: intent.Object, key: Str) -> Any { intent.field(value, key) }

test report_and_render [time, error] {
  let inventory = load.Inventory(
    path: p".",
    repositories: {"acme/one": fixture_repo("acme/one", "1", true), "acme/two": fixture_repo("acme/two", "2", false)},
    entries: {},
  )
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
  # Frozen from the Python report for this fixture.
  let expected = codec.decode(
    "json",
    "{\"composition\":{\"direct_edges\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":2},\"ecosystems\":{\"cargo\":{\"edges\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":2},\"instances\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":2},\"name_versions\":{\"denominator\":\"all name@version pairs\",\"unit\":\"name@version\",\"value\":2},\"package_names\":{\"denominator\":\"all package names\",\"unit\":\"package names\",\"value\":1},\"projects\":{\"denominator\":\"all projects\",\"unit\":\"projects\",\"value\":2}}},\"instances\":{\"denominator\":\"selected repositories\",\"unit\":\"instances\",\"value\":2},\"name_versions\":{\"denominator\":\"selected repositories\",\"unit\":\"name@version\",\"value\":2},\"package_names\":{\"denominator\":\"selected repositories\",\"unit\":\"package names\",\"value\":1},\"projects\":{\"denominator\":\"selected repositories\",\"unit\":\"projects\",\"value\":2},\"repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":2},\"transitive_edges\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":0}},\"concentration\":{\"package_names\":{\"denominator\":\"selected repositories\",\"unit\":\"package names\",\"value\":1},\"repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":2},\"rows\":[{\"all_repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":2},\"component\":\"pkg:cargo/demo\",\"direct_repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":2},\"ecosystem\":\"cargo\",\"name\":\"demo\",\"transitive_only_repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":0}}],\"top\":10},\"divergence\":{\"fleet\":{\"denominator\":\"selected package names\",\"unit\":\"package names\",\"value\":1},\"packages\":[{\"component\":\"pkg:cargo/demo\",\"consumers\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":2},\"versions\":[{\"repositories\":[\"acme/one\"],\"sources\":[\"git\"],\"version\":\"1\"},{\"repositories\":[\"acme/two\"],\"sources\":[\"git\"],\"version\":\"2\"}]}],\"repositories\":[],\"within_repository\":{\"denominator\":\"selected repositories\",\"unit\":\"repository packages\",\"value\":0}},\"first_party\":{\"edges\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":0},\"package_names\":{\"denominator\":\"selected package names\",\"unit\":\"package names\",\"value\":0},\"packages\":[]},\"freshness\":{\"available\":false,\"checked\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":0},\"fetched_at\":null,\"not_checked\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":2},\"stale\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":0},\"total\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":2},\"vulnerable\":{\"denominator\":\"checked instances\",\"unit\":\"instances\",\"value\":0}},\"repositories\":[\"acme/one\",\"acme/two\"],\"roles\":{\"repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":0},\"rows\":[]},\"scopes\":{\"by_scope\":{\"runtime\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":2}},\"edges\":{\"denominator\":\"all edges\",\"unit\":\"edges\",\"value\":2}},\"source_risk\":{\"coverage_errors\":{},\"coverage_gaps\":{\"missing_lock\":1},\"details\":{\"floating_images\":[],\"git_sources\":[\"id-1\",\"id-2\"],\"missing_locks\":[{\"message\":\"missing\",\"path\":\"Cargo.lock\",\"repository\":\"acme/one\"}],\"unpinned_actions\":[],\"unpinned_artifacts\":[],\"vendored\":[]},\"floating_images\":{\"denominator\":\"container image instances\",\"unit\":\"instances\",\"value\":0},\"git_sources\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":2},\"issues\":{\"denominator\":\"selected repositories\",\"unit\":\"issues\",\"value\":1},\"locations\":{\"floating_images\":[],\"git_sources\":[{\"path\":\"Cargo.toml\",\"purl\":\"pkg:cargo/demo@1\",\"repository\":\"acme/one\"},{\"path\":\"Cargo.toml\",\"purl\":\"pkg:cargo/demo@2\",\"repository\":\"acme/two\"}],\"unpinned_actions\":[],\"unpinned_artifacts\":[]},\"missing_locks\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":1},\"unpinned_actions\":{\"denominator\":\"GitHub Actions instances\",\"unit\":\"instances\",\"value\":0},\"unpinned_artifacts\":{\"denominator\":\"download artifact instances\",\"unit\":\"instances\",\"value\":0},\"vendored\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":0}},\"source_risk_forks\":{\"coverage_errors\":{},\"coverage_gaps\":{},\"details\":{\"floating_images\":[],\"git_sources\":[],\"missing_locks\":[],\"unpinned_actions\":[],\"unpinned_artifacts\":[],\"vendored\":[]},\"floating_images\":{\"denominator\":\"container image instances\",\"unit\":\"instances\",\"value\":0},\"git_sources\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":0},\"issues\":{\"denominator\":\"selected repositories\",\"unit\":\"issues\",\"value\":0},\"locations\":{\"floating_images\":[],\"git_sources\":[],\"unpinned_actions\":[],\"unpinned_artifacts\":[]},\"missing_locks\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":0},\"unpinned_actions\":{\"denominator\":\"GitHub Actions instances\",\"unit\":\"instances\",\"value\":0},\"unpinned_artifacts\":{\"denominator\":\"download artifact instances\",\"unit\":\"instances\",\"value\":0},\"vendored\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":0}}}",
  )?
  let actual = codec.decode("json", codec.encode("json", result)?)?
  assert actual == expected
  let expected_lines = codec.decode(
    "json",
    "[\"composition\",\"  repositories: 2 repositories (denominator: selected repositories)\",\"  projects: 2 projects (denominator: selected repositories)\",\"  package_names: 1 package names (denominator: selected repositories)\",\"  name_versions: 2 name@version (denominator: selected repositories)\",\"  instances: 2 instances (denominator: selected repositories)\",\"  direct_edges: 2 edges (denominator: all edges)\",\"  transitive_edges: 0 edges (denominator: all edges)\",\"  cargo\",\"    projects: 2 projects (denominator: all projects)\",\"    package_names: 1 package names (denominator: all package names)\",\"    name_versions: 2 name@version (denominator: all name@version pairs)\",\"    instances: 2 instances (denominator: all instances)\",\"    edges: 2 edges (denominator: all edges)\",\"\",\"concentration (top 10 of 1 package names)\",\"  demo (cargo) 2 direct, 2 total of selected repositories\",\"\",\"divergence: 1 package names across the fleet, 0 within one repository\",\"  pkg:cargo/demo: 1, 2\",\"\",\"source risk\",\"  git_sources: 2 instances (denominator: all instances)\",\"    acme/one Cargo.toml pkg:cargo/demo@1\",\"    acme/two Cargo.toml pkg:cargo/demo@2\",\"  unpinned_actions: 0 instances (denominator: GitHub Actions instances)\",\"  floating_images: 0 instances (denominator: container image instances)\",\"  missing_locks: 1 issues (denominator: all coverage issues)\",\"    acme/one Cargo.lock\",\"  unpinned_artifacts: 0 instances (denominator: download artifact instances)\",\"  vendored: 0 instances (denominator: all instances)\",\"  issues: 1 issues (denominator: selected repositories)\",\"\",\"source risk in forks\",\"  git_sources: 0 instances (denominator: all instances)\",\"  unpinned_actions: 0 instances (denominator: GitHub Actions instances)\",\"  floating_images: 0 instances (denominator: container image instances)\",\"  missing_locks: 0 issues (denominator: all coverage issues)\",\"  unpinned_artifacts: 0 instances (denominator: download artifact instances)\",\"  vendored: 0 instances (denominator: all instances)\",\"  issues: 0 issues (denominator: selected repositories)\",\"\",\"scopes\",\"  runtime: 2 edges (denominator: all edges)\",\"\",\"first-party links: 0 edges, 0 package names\",\"\",\"curated-role overlap\",\"  none\",\"\",\"freshness: not checked (run repomod deps enrich)\"]",
  )?.require(List[Str])?
  assert rendered == expected_lines
  let filtered = analysis.report(g, ["ACME/ONE"], 10, cache, 1000.0, [], {"acme/one": ["rust-project:lockfile:."]})?
  assert get(filtered, "repositories").require(List[Str])? == ["acme/one"]
  assert get(obj(get(obj(get(filtered, "source_risk")), "missing_locks")), "value").require(Int)? == 0
}

test forks_divergence_and_freshness [time, error] {
  let inventory = load.Inventory(
    path: p".",
    repositories: {"acme/one": fixture_repo("acme/one", "1", true), "acme/fork": fixture_repo("acme/fork", "2", true)},
    entries: {},
  )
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

test role_overlap_and_exception [error] {
  let first = model.instance("alpha", "pkg:cargo/alpha@1", "pkg:cargo/alpha", "1", "registry")
  let second = model.instance("beta", "pkg:cargo/beta@1", "pkg:cargo/beta", "1", "registry")
  let repo: model.RepositoryData = model.RepositoryData(
    repository: "acme/one",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [
      {purl: first.component, ecosystem: "cargo", name: "alpha", display_name: "alpha"},
      {purl: second.component, ecosystem: "cargo", name: "beta", display_name: "beta"},
    ],
    instances: [first, second],
    edges: [
      {
        from_id: ".:cargo",
        to_id: first.id,
        relation: "direct",
        scope: "runtime",
        optional: false,
        constraint: null,
        resolved_version: null,
        condition: null,
        source_kind: "registry",
        resolution: "resolved",
        evidence: [],
      },
      {
        from_id: ".:cargo",
        to_id: second.id,
        relation: "direct",
        scope: "runtime",
        optional: false,
        constraint: null,
        resolved_version: null,
        condition: null,
        source_kind: "registry",
        resolution: "resolved",
        evidence: [],
      },
    ],
    issues: [],
    schema: 1,
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/one": repo}, entries: {})
  let g = graph.build_graph(inventory, {}, set.empty())?
  let cache = enrichment.Enrichment(path: p".", fetched_at: null, results: {}, sources: {}, mirror: {})
  let options: Map[Str, Set[Str]] = {alpha: set.from(["alpha"]), beta: set.from(["beta"])}
  let role = roles.Role(
    name: "network",
    ecosystem: "cargo",
    preferred: "alpha",
    options:,
    option_order: options.keys(),
    complements: set.empty(),
    exceptions: {},
    bans: [],
  )
  let result = analysis.report(g, null, 10, cache, 0.0, [role], {})?
  let summary = obj(get(result, "roles"))
  assert get(obj(get(summary, "repositories")), "value").require(Int)? == 1
  let rows = get(summary, "rows").require(List[Any])?
  assert rows.len() == 1
  assert get(obj(rows[0]), "packages").require(List[Str])? == ["alpha", "beta"]
  let exempt = roles.Role(
    name: "network",
    ecosystem: "cargo",
    preferred: "alpha",
    options:,
    option_order: options.keys(),
    complements: set.empty(),
    exceptions: {"acme/one": "allowed"},
    bans: [],
  )
  let suppressed = analysis.report(g, null, 10, cache, 0.0, [exempt], {})?
  assert get(obj(get(obj(get(suppressed, "roles")), "repositories")), "value").require(Int)? == 0
}
