##! Audit collection and offline vulnerability finding fixtures.
use audit_collection as collection
use audit_latest as latest
use audit_vulns as vulns
use finding
use fleet.intent

pure locked(ecosystem: Str, name: Str, version: Str, direct = true) -> latest.LockedDependency {
  {ecosystem, name, locked: version, direct, release_policy: null}
}

test advisory_order_and_message {
  let items = [locked("pypi", "Requests", "2"), locked("crates", "serde", "1"), locked("pypi", "alpha", "3")]
  let rows: List[vulns.Row] = [
    {candidate: {ecosystem: "pypi", name: "Requests", locked: "2"}, advisories: [{id: "CVE-2", summary: "example"}]},
    {candidate: {ecosystem: "crates", name: "serde", locked: "1"}, advisories: [{id: "RUSTSEC-1", summary: ""}]},
    {candidate: {ecosystem: "pypi", name: "alpha", locked: "3"}, advisories: [{id: "CVE-1", summary: false}]},
  ]
  let findings = collection.vulnerability_findings("acme/demo", items, rows)
  assert [item.message for item in findings] == [
    "crates:serde 1 has RUSTSEC-1",
    "pypi:alpha 3 has CVE-1",
    "pypi:Requests 2 has CVE-2 example",
  ]
  assert [item.rule for item in findings] == ["audit-vuln", "audit-vuln", "audit-vuln"]
}

test cargo_alias_findings_preserve_distinct_evidence [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let items = [
    locked("crates", "serde_json", "1", true),
    locked("crates", "serde-json", "1", false),
    locked("crates", "serde-json", "2", false),
    locked("npm", "serde_json", "1", true),
    locked("npm", "serde-json", "1", false),
  ]
  let batch: List[Any] = [
    [{id: "ADV-1", summary: "direct"}, {id: "ADV-2"}],
    [{id: "ADV-1", summary: "transitive"}, {id: "ADV-3"}],
    [{id: "ADV-1"}],
    [{id: "ADV-1"}],
    [{id: "ADV-1"}],
  ]
  let observed = collection.Collection(locked: items, findings: [])
  let first = collection.check_candidates("acme/demo", observed, items, root / "first.json", 1000.0, batch)?
  let second = collection.check_candidates("acme/demo", observed, items, root / "second.json", 1000.0, batch)?
  assert [item.message for item in first] == [item.message for item in second]
  let messages = [item.message for item in first]
  assert messages.len() == 6
  assert "crates:serde_json 1 has ADV-2" in messages
  assert "crates:serde_json 1 has ADV-3" in messages
  assert "crates:serde-json 2 has ADV-1" in messages
  assert "npm:serde-json 1 has ADV-1" in messages
  assert "npm:serde_json 1 has ADV-1" in messages
  assert [message for message in messages if message.starts_with("crates:serde_json 1 has ADV-1")].len() == 1
}

test cargo_unknown_advisories_are_not_collapsed {
  let items = [locked("crates", "serde_json", "1"), locked("crates", "serde-json", "1", false)]
  let rows: List[vulns.Row] = [
    {candidate: {ecosystem: "crates", name: "serde_json", locked: "1"}, advisories: [{summary: "first"}]},
    {candidate: {ecosystem: "crates", name: "serde-json", locked: "1"}, advisories: [{id: "unknown", summary: "second"}]},
  ]
  assert collection.vulnerability_findings("acme/demo", items, rows).len() == 2
}

test cargo_manifest_alias_queries_both_spellings [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "Cargo.toml").write_atomic("[package]\nname = \"local\"\nversion = \"0.1.0\"\n[dependencies]\nserde_json = \"1\"\n")
  (root / "Cargo.lock").write_atomic("[[package]]\nname = \"serde_json\"\nversion = \"1.0.0\"\n")
  let observed = collection.collect_locked(root, "acme/demo", [])?
  let candidates = collection.collect_vuln_candidates(root, [], observed.locked)?
  assert [item.name for item in candidates] == ["serde_json", "serde-json"]
  let batch: List[Any] = [[{id: "ADV-1"}], [{id: "ADV-1"}]]
  let result = collection.vuln_check(root, "acme/demo", [], root / "cache.json", 1000.0, batch)?
  assert [item.message for item in result] == ["crates:serde_json 1.0.0 has ADV-1"]
  let transitive_only: List[Any] = [[], [{id: "ADV-2"}]]
  let transitive_result = collection.vuln_check(root, "acme/demo", [], root / "other.json", 1000.0, transitive_only)?
  assert [item.message for item in transitive_result] == ["crates:serde_json 1.0.0 has ADV-2"]
}

test fixture_lookup_filters_informational_and_writes_cache [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let items = [locked("pypi", "requests", "2")]
  let first: Any = {id: "CVE-1", summary: "example"}
  let second: Any = {id: "INFO-1", affected: [{database_specific: {informational: "unmaintained"}}]}
  let batch: List[Any] = [[first, second]]
  let observed = collection.Collection(locked: items, findings: [])
  let result = collection.check_candidates("acme/demo", observed, items, root / "audit.json", 1000.0, batch)?
  assert result.len() == 1 and result[0].message == "pypi:requests 2 has CVE-1 example"
  assert (root / "audit.json").is_file()?
}

test lookup_failure_keeps_cached_vulnerabilities [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let file = root / "audit.json"
  file.write_atomic(
    "{\"osv\":{\"pypi:requests:2\":{\"fetched_at\":1,\"vulns\":[{\"id\":\"CVE-1\",\"summary\":\"cached\"}]}}}",
  )
  let items = [locked("pypi", "requests", "2")]
  let observed = collection.Collection(locked: items, findings: [])
  let result = collection.check_candidates("acme/demo", observed, items, file, 100000.0, [])?
  assert result.len() == 2 and result[0].kind == "operational"
  assert result[1].message == "pypi:requests 2 has CVE-1 cached"
}

test collection_failure_prevents_network [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let item = finding.finding("acme/demo", "audit-lock", "uv.lock", "bad lock", "operational")
  let bad = collection.Collection(locked: [], findings: [item])
  let result = collection.check_candidates("acme/demo", bad, [locked("pypi", "requests", "2")], root / "cache", 1.0)?
  assert result.len() == 1 and result[0].rule == "audit-vuln" and result[0].message == "bad lock"
  assert ! (root / "cache").exists()?
}

test python_direct_and_transitive_candidates [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "pyproject.toml").write_atomic(
    "[project]\nname = \"demo\"\nversion = \"1\"\ndependencies = [\"Requests>=2\"]\n",
  )
  (root / "uv.lock").write_atomic(
    "[[package]]\nname = \"requests\"\nversion = \"2.1\"\n\n[[package]]\nname = \"zeta\"\nversion = \"3\"\n\n[[package]]\nname = \"alpha\"\nversion = \"4\"\n",
  )
  let observed = collection.collect_locked(root, "acme/demo", [])?
  assert observed.findings.is_empty()
  assert [item.name for item in observed.locked] == ["requests"]
  let candidates = collection.collect_vuln_candidates(root, [], observed.locked)?
  assert [item.name for item in candidates] == ["requests", "zeta", "alpha"]
  assert [item.direct for item in candidates] == [true, false, false]
}

test invalid_python_lock_stops_vulnerability_check [fs, net, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "pyproject.toml").write_atomic("[project]\ndependencies = [\"a\"]\n")
  (root / "uv.lock").write_atomic("invalid = [\n")
  let observed = collection.collect_locked(root, "acme/demo", [])?
  assert observed.findings.len() == 1 and observed.findings[0].file == "uv.lock"
  let result = collection.vuln_check(root, "acme/demo", [], root / "cache.json", 0.0)?
  assert result.len() == 1 and result[0].rule == "audit-vuln" and result[0].kind == "operational"
  assert ! (root / "cache.json").exists()?
}

test rust_go_and_js_collection [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "Cargo.toml").write_atomic(
    "[package]\nname = \"local\"\nversion = \"0.1.0\"\n[dependencies]\nserde = \"2\"\n",
  )
  (root / "Cargo.lock").write_atomic(
    "[[package]]\nname = \"local\"\nversion = \"0.1.0\"\n[[package]]\nname = \"serde\"\nversion = \"1.0.0\"\n[[package]]\nname = \"serde\"\nversion = \"2.0.0\"\n[[package]]\nname = \"zstd\"\nversion = \"1.0.0\"\n",
  )
  (root / "go.mod").write_atomic(
    "module example.com/local\n\ngo 1.22\n\nrequire (\n example.com/direct v1.0.0\n example.com/indirect v2.0.0 // indirect\n)\n",
  )
  (root / "package.json").write_atomic("{\"dependencies\":{\"foo\":\"v1.2.3\"}}")
  let result = collection.collect_locked(root, "acme/demo", [])?
  assert result.findings.is_empty()
  assert [item.name for item in result.locked] == ["foo", "serde", "example.com/direct", "example.com/indirect"]
  assert [item.locked for item in result.locked] == ["1.2.3", "2.0.0", "v1.0.0", "v2.0.0"]
  assert [item.direct for item in result.locked] == [true, true, true, false]
  let candidates = collection.collect_vuln_candidates(root, [], result.locked)?
  assert [item.name for item in candidates] == [
    "foo",
    "serde",
    "example.com/direct",
    "example.com/indirect",
    "serde",
    "zstd",
  ]
  assert candidates[4].locked == "1.0.0" and ! candidates[4].direct
}

test npm_lock_transitives_preserve_first_seen_order [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / "package.json").write_atomic("{\"dependencies\":{\"first\":\"^1.0.0\"}}")
  (root / "pnpm-lock.yaml").write_atomic(
    "lockfileVersion: '9.0'\nimporters:\n  .:\n    dependencies:\n      first:\n        specifier: ^1.0.0\n        version: 1.2.0\npackages:\n  first@1.2.0: {}\n  zebra@2.0.0: {}\n  alpha@3.0.0: {}\n",
  )
  let result = collection.collect_locked(root, "acme/demo", [])?
  assert result.findings.is_empty() and result.locked.len() == 1
  assert result.locked[0].name == "first" and result.locked[0].locked == "1.2.0"
  let candidates = collection.collect_vuln_candidates(root, [], result.locked)?
  assert [item.name for item in candidates] == ["first", "zebra", "alpha"]
}
