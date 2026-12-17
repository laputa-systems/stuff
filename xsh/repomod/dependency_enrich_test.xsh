##! Enrichment orchestration with offline service fixtures.
use audit_catalog as catalog
use audit_latest as latest
use audit_publications as publications
use audit_registry as registry
use dependency_enrich as enrich
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use fleet.intent

pure fixture_graph() -> Result[graph.Graph, Error] {
  let cargo = model.instance("cargo", "pkg:cargo/serde@1", "pkg:cargo/serde", "1", "registry")
  let npm = model.instance("npm", "pkg:npm/react@1", "pkg:npm/react", "1", "registry")
  let extra = model.instance("tool", "pkg:toolchain/rust@1", "pkg:toolchain/rust", "1", "url")
  let repo: model.RepositoryData = model.RepositoryData(
    repository: "acme/tool",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [],
    components: [
      {purl: cargo.component, ecosystem: "cargo", name: "serde", display_name: "serde"},
      {purl: npm.component, ecosystem: "npm", name: "react", display_name: "react"},
      {purl: extra.component, ecosystem: "toolchain", name: "rust", display_name: "rust"},
    ],
    instances: [cargo, npm, extra],
    edges: [],
    issues: [],
    schema: 1,
  )
  graph.build_graph(load.Inventory(path: p".", repositories: {"acme/tool": repo}, entries: {}), {}, set.empty())
}

pure fixtures() -> enrich.Fixtures {
  let a: intent.Object = {id: "OSV-serde"}
  let b: intent.Object = {id: "OSV-react"}
  let observations: List[Any] = [[a], [b]]
  let overrides = [
    latest.Override(ecosystem: "crates", name: "serde", version: "2"),
    latest.Override(ecosystem: "npm", name: "react", version: "3"),
  ]
  enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: observations,
    latest_overrides: overrides,
    source_overrides: null,
    size_overrides: null,
    mirror: {},
  )
}

test fetch_warm_offline_and_failure [fs, net, time, error, io] {
  let dir = fs.tempdir()?
  let target = dir.host_path()? / "cache.json"
  let g = fixture_graph()?
  let sources = registry.RegistrySources(cargo: null, npm: null, python: null)
  let pacer = publications.Pacer(0)
  let f = fixtures()
  let first = enrich.enrich(g, null, false, false, target, 1000.0, sources, pacer, f)?
  assert first.report.fetched == 2 and first.report.checked == 2 and first.report.vulnerable == 2
  assert first.report.not_checked == 1 and first.report.total == 3
  let entry = first.report.cache.results.get("pkg:cargo/serde@1")?
  assert intent.field(entry, "latest") == "2"
  assert intent.field(entry, "latest_source") == "public"
  # Python enrich output for this graph and observations.
  let expected = "{\n \"fetched_at\": 1000.0,\n \"mirror\": {},\n \"results\": {\n  \"pkg:cargo/serde@1\": {\n   \"fetched_at\": 1000.0,\n   \"latest\": \"2\",\n   \"latest_source\": \"public\",\n   \"upstream_checked\": true,\n   \"vulns\": [\n    {\n     \"id\": \"OSV-serde\"\n    }\n   ]\n  },\n  \"pkg:npm/react@1\": {\n   \"fetched_at\": 1000.0,\n   \"latest\": \"3\",\n   \"latest_source\": \"public\",\n   \"upstream_checked\": true,\n   \"vulns\": [\n    {\n     \"id\": \"OSV-react\"\n    }\n   ]\n  }\n },\n \"sources\": {}\n}\n"
  let original = target.read_text()?
  assert original == expected
  let warm = enrich.enrich(g, ["ACME/TOOL"], false, false, target, 1001.0, sources, pacer, f)?
  assert warm.report.fetched == 0 and warm.report.checked == 2
  assert target.read_text()? == original
  let offline = enrich.enrich(g, null, true, true, target, 100000.0, sources, pacer, f)?
  assert offline.report.fetched == 0 and offline.report.stale == 2
  assert target.read_text()? == original
  let broken = enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: [],
    latest_overrides: f.latest_overrides,
    source_overrides: null,
    size_overrides: null,
    mirror: {},
  )
  let failed = enrich.enrich(g, null, false, true, target, 2000.0, sources, pacer, broken)?
  assert failed.report.fetched == 2 and failed.report.errors.len() == 1
  let preserved = failed.report.cache.results.get("pkg:cargo/serde@1")?
  assert intent.field(preserved, "latest") == "2"
  assert intent.field(preserved, "vuln_error") != null
  assert failed.report.stale == 2
}

test sources_sizes_and_mirror [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let base = fixtures()
  let pkg = publications.Package(ecosystem: "npm", name: "react")
  let source = publications.SourceRow(pkg, ["https://github.com/acme/react"])
  let package = publications.Versioned(ecosystem: "npm", name: "react", version: "1")
  let size = catalog.PackageSize(bytes: 123, kind: "unpacked", files: null, platform: null, os: [], cpu: [], libc: [])
  let size_row = publications.SizeRow(package:, size:)
  let version: intent.Object = {version: "1"}
  let package_row: intent.Object = {name: "react", versions: [version]}
  let document: intent.Object = {packages: [package_row]}
  let mirror: Map[Str, Any] = {"https://mirror.example/current/catalog.json": document}
  let f = enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: base.osv,
    latest_overrides: base.latest_overrides,
    source_overrides: [source],
    size_overrides: [size_row],
    mirror:,
  )
  let sources = registry.RegistrySources(cargo: null, npm: "https://mirror.example/npm", python: null)
  let result = enrich.enrich(fixture_graph()?, null, false, false, target, 1000.0, sources, publications.Pacer(0), f)?
  assert result.report.sources_fetched == 1 and result.report.sizes_fetched == 1
  assert result.report.cache.sources.get("pkg:npm/react")? == ["https://github.com/acme/react"]
  assert result.report.cache.mirror.get("npm")?.packages.get("react")? == ["1"]
  let entry = result.report.cache.results.get("pkg:npm/react@1")?
  let stored = intent.field(entry, "size").require(intent.Object)?
  assert intent.field(stored, "bytes") == 123
  assert result.report.errors.len() == 2
}

test rate_limit_keeps_crate_result_retryable [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let g = fixture_graph()?
  let sources = registry.RegistrySources(cargo: null, npm: null, python: null)
  let pacer = publications.Pacer(0)
  let old = fixtures()
  let first = enrich.enrich(g, null, false, false, target, 1000.0, sources, pacer, old)?
  assert first.report.checked == 2
  let rate = publications.Reply(
    url: "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde",
    status: 429,
    body: null,
    retry_after: "1801",
  )
  let npm = publications.Reply(
    url: "https://registry.npmjs.org/react/latest",
    status: 200,
    body: "{\"version\":\"4\"}",
    retry_after: null,
  )
  let f = enrich.Fixtures(
    latest_replies: [npm],
    crate_replies: [rate],
    source_replies: [],
    size_replies: [],
    osv: old.osv,
    latest_overrides: null,
    source_overrides: [],
    size_overrides: [],
    mirror: {},
  )
  let result = enrich.enrich(g, null, false, true, target, 2000.0, sources, pacer, f)?
  let retained = result.report.cache.results.get("pkg:cargo/serde@1")?
  assert intent.field(retained, "latest") == "2"
  assert intent.field(retained, "fetched_at") == 1000.0
  let refreshed = result.report.cache.results.get("pkg:npm/react@1")?
  assert intent.field(refreshed, "latest") == "4"
  assert ! result.report.errors.is_empty()
}

test falls_back_to_mirror_for_private_packages [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let base = fixtures()
  let batch = publications.Reply(
    url: "https://crates.io/api/v1/crates?per_page=50&ids%5B%5D=serde",
    status: 200,
    body: "{\"crates\":[{\"id\":\"serde\",\"max_stable_version\":\"2\",\"repository\":\"https://github.com/serde-rs/serde\"}]}",
    retry_after: null,
  )
  let public_npm = publications.Reply(
    url: "https://registry.npmjs.org/react/latest",
    status: 404,
    body: null,
    retry_after: null,
  )
  let private_npm = publications.Reply(
    url: "https://mirror.example/npm/react",
    status: 200,
    body: "{\"dist-tags\":{\"latest\":\"4\"}}",
    retry_after: null,
  )
  let packages: List[Any] = []
  let doc: intent.Object = {packages}
  let mirror: Map[Str, Any] = {"https://mirror.example/current/catalog.json": doc}
  let f = enrich.Fixtures(
    latest_replies: [public_npm, private_npm],
    crate_replies: [batch],
    source_replies: [],
    size_replies: [],
    osv: base.osv,
    latest_overrides: null,
    source_overrides: [],
    size_overrides: [],
    mirror:,
  )
  let sources = registry.RegistrySources(cargo: null, npm: "https://mirror.example/npm", python: null)
  let result = enrich.enrich(fixture_graph()?, null, false, false, target, 1000.0, sources, publications.Pacer(0), f)?
  let serde = result.report.cache.results.get("pkg:cargo/serde@1")?
  let react = result.report.cache.results.get("pkg:npm/react@1")?
  assert intent.field(serde, "latest") == "2" and intent.field(serde, "latest_source") == "public"
  assert intent.field(react, "latest") == "4" and intent.field(react, "latest_source") == "https://mirror.example/npm"
}

test refresh_preserves_cached_size_and_selection [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let base = fixtures()
  let sources = registry.RegistrySources(cargo: null, npm: null, python: null)
  let pacer = publications.Pacer(0)
  let size = catalog.PackageSize(bytes: 50, kind: "unpacked", files: null, platform: null, os: [], cpu: [], libc: [])
  let row = publications.SizeRow(package: publications.Versioned(ecosystem: "npm", name: "react", version: "1"), size:)
  let with_size = enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: base.osv,
    latest_overrides: base.latest_overrides,
    source_overrides: null,
    size_overrides: [row],
    mirror: {},
  )
  let first = enrich.enrich(fixture_graph()?, null, false, false, target, 1000.0, sources, pacer, with_size)?
  assert first.report.sizes_fetched == 1
  let refreshed = enrich.enrich(fixture_graph()?, null, false, true, target, 2000.0, sources, pacer, base)?
  let entry = refreshed.report.cache.results.get("pkg:npm/react@1")?
  assert intent.field(intent.field(entry, "size").require()?, "bytes") == 50
  assert refreshed.report.fetched == 2 and refreshed.report.checked == 2
  let content = target.read_text()?
  let excluded = enrich.enrich(fixture_graph()?, ["acme/elsewhere"], false, false, target, 2001.0, sources, pacer, base)?
  assert excluded.report.fetched == 0 and excluded.report.total == 0
  assert target.read_text()? == content
}

test failed_mirror_does_not_disclose_credentials [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let base = fixtures()
  let fake_mirror: Map[Str, Any] = {unrelated: null}
  let f = enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: base.osv,
    latest_overrides: base.latest_overrides,
    source_overrides: null,
    size_overrides: null,
    mirror: fake_mirror,
  )
  let sources = registry.RegistrySources(cargo: null, npm: "https://user:secret@mirror.example/npm", python: null)
  let result = enrich.enrich(fixture_graph()?, null, false, false, target, 1000.0, sources, publications.Pacer(0), f)?
  assert result.report.errors.len() == 1
  assert "secret" not in result.report.errors[0]
}

test failures_return_operational_status_and_structured_diagnostics [fs, net, time, error, io] {
  let temp = fs.tempdir()?
  let target = temp.host_path()? / "cache.json"
  let sources = registry.RegistrySources(
    cargo: "sparse+https://cargo.invalid/",
    npm: "https://npm.invalid/",
    python: "https://python.invalid/simple/",
  )
  let f = enrich.Fixtures(
    latest_replies: [],
    crate_replies: [],
    source_replies: [],
    size_replies: [],
    osv: [],
    latest_overrides: null,
    source_overrides: [],
    size_overrides: [],
    mirror: {},
  )
  let result = enrich.enrich(fixture_graph()?, null, false, true, target, 1000.0, sources, publications.Pacer(0), f)?
  let doc = enrichment.report_document(result.report)
  assert enrichment.exit_status(result.report) == 2
  assert doc.get("checked")? == 0
  assert doc.get("not_checked")? == 3
  let errors = doc.get("errors")?.require(List[Str])?
  assert errors == [
    "OSV returned an unexpected number of results",
    "crates.io returned no data for 1 crates; run enrich again",
    "2 package source lookups failed; run enrich again",
    "2 package size lookups failed; run enrich again",
    "https://cargo.invalid/current/catalog.json could not be read",
    "https://npm.invalid/current/catalog.json could not be read",
    "https://python.invalid/current/catalog.json could not be read",
  ]
}
