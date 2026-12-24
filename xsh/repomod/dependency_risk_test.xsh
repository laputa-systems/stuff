##! Dashboard risk and duplicate-version markup.
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_risk as risk
use fleet.intent

pure repo(name: Str, versions: List[Str], url: Str) -> model.RepositoryData {
  let found = [
    model.instance("id-" + version, "pkg:cargo/demo@" + version, "pkg:cargo/demo", version, "git", vcs_url: url)
    for version in versions
  ]
  {
    repository: name,
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [],
    components: [{purl: "pkg:cargo/demo", ecosystem: "cargo", name: "demo", display_name: "Demo"}],
    instances: found,
    edges: [],
    issues: [],
    schema: 1,
  }
}

pure fixture() -> Result[graph.Graph, Error] {
  let inventory = load.Inventory(
    path: p".",
    repositories: {
      "acme/tool": repo("acme/tool", ["1.0", "2.0"], "https://example.com/repo"),
      "acme/fork": repo("acme/fork", ["3.0"], "https://example.com/repo"),
    },
    entries: {},
  )
  graph.build_graph(inventory, {}, set.empty())
}

pure report() -> intent.Object {
  let first: intent.Object = {repository: "acme/tool", path: "Cargo.lock", message: "missing"}
  let second: intent.Object = {repository: "acme/fork", path: "Cargo.lock", message: "missing"}
  let details: intent.Object = {git_sources: ["id-1.0", "id-2.0", "id-3.0"], missing_locks: [first, second]}
  let risk_data: intent.Object = {details}
  {source_risk: risk_data}
}

test python_markup_parity [error] {
  let data = fixture()?
  let expected = codec.decode(
    "json",
    "{\"risk\": \"<section class=\\\"ui-panel\\\"><div class=\\\"ui-panel-head\\\"><div class=\\\"ui-panel-title\\\"><h2>Source risk</h2></div><div class=\\\"ui-panel-meta\\\">3 sources that can change without a new commit</div></div><div class=\\\"ui-panel-body ui-panel-flush\\\"><ul class=\\\"change-list\\\"><li class=\\\"change-repo\\\"><div><h3 class=\\\"row-title\\\">Git sources&nbsp;·&nbsp;2</h3><div class=\\\"note\\\">A git ref can move or disappear; a registry is stable.</div></div><div><ul class=\\\"plain-list\\\"><li data-item><a href=\\\"packages.html#pkg=pkg%3Acargo%2Fdemo%401.0\\\" class=\\\"mono\\\">Demo@1.0</a> <span class=\\\"line-detail\\\">https://example.com/repo · <a href=\\\"repos/acme/tool/index.html\\\">tool</a></span></li><li data-item><a href=\\\"packages.html#pkg=pkg%3Acargo%2Fdemo%402.0\\\" class=\\\"mono\\\">Demo@2.0</a> <span class=\\\"line-detail\\\">https://example.com/repo · <a href=\\\"repos/acme/tool/index.html\\\">tool</a></span></li></ul></div></li><li class=\\\"change-repo\\\"><div><h3 class=\\\"row-title\\\">Missing locks&nbsp;·&nbsp;1</h3><div class=\\\"note\\\">Dependencies can resolve differently over time.</div></div><div><ul class=\\\"plain-list\\\"><li data-item><a href=\\\"repos/acme/tool/index.html\\\">tool</a> <span class=\\\"line-detail\\\">Cargo.lock</span></li></ul></div></li></ul></div></section>\", \"duplicates\": \"<details class=\\\"ui-panel collapsed-panel\\\"><summary><div class=\\\"ui-panel-head\\\"><div class=\\\"ui-panel-title\\\"><h2>Duplicate versions</h2></div><div class=\\\"ui-panel-meta\\\">Both versions are built</div></div></summary><div class=\\\"ui-panel-body\\\"><div class=\\\"scope\\\" data-table-scope><ul class=\\\"bar-list\\\" aria-label=\\\"Duplicate versions\\\"><li class=\\\"bar-row\\\" data-item><div class=\\\"bar-label\\\"><span><a href=\\\"repos/acme/tool/index.html\\\">tool</a></span></div><div class=\\\"bar-cell\\\"><div class=\\\"fill fill-bar\\\" style=\\\"width:calc((100% - 3em) * 1.000)\\\" role=\\\"img\\\" aria-label=\\\"Packages 1\\\"><span class=\\\"seg mark-accent\\\" style=\\\"flex-grow:1\\\" data-tip=\\\"Packages: 1\\\"></span></div><span class=\\\"bar-value\\\">1</span></div><div class=\\\"bar-tail\\\"><details class=\\\"ui-disclosure\\\"><summary class=\\\"ui-disclosure-summary\\\">Packages</summary><div class=\\\"ui-disclosure-body\\\"><ul class=\\\"plain-list\\\"><li><a href=\\\"packages.html#pkg=pkg%3Acargo%2Fdemo\\\" class=\\\"mono\\\">Demo</a> <span class=\\\"mono\\\">1.0, 2.0</span></li></ul></div></details></div></li></ul><div class=\\\"ui-empty-state\\\" data-empty hidden><p class=\\\"ui-empty-detail\\\">Nothing matches this view.</p></div></div></div></details>\"}",
  )?.require(intent.Object)?
  assert risk.section(data, set.from(["acme/fork"]), report()).markup == intent.field(expected, "risk").require(Str)?
  assert risk.duplicate_panel(data).markup == intent.field(expected, "duplicates").require(Str)?
}

test source_escaping_and_fork_filter [error] {
  let inventory = load.Inventory(
    path: p".",
    repositories: {"acme/tool": repo("acme/tool", ["1.0"], "https://example.com/<script>alert(1)</script>")},
    entries: {},
  )
  let data = graph.build_graph(inventory, {}, set.empty())?
  let details: intent.Object = {git_sources: ["id-1.0"]}
  let risk_data: intent.Object = {details}
  let value: intent.Object = {source_risk: risk_data}
  let markup = risk.section(data, set.empty(), value).markup
  assert "&lt;script&gt;" in markup
  assert "<script>" not in markup
  let filtered = risk.section(data, set.from(["acme/tool"]), value).markup
  assert "No source risk" in filtered
}

test numeric_versions [error] {
  let inventory = load.Inventory(path: p".", repositories: {one: repo("one", ["2.0", "1.10", "1.9"], "x")}, entries: {})
  let data = graph.build_graph(inventory, {}, set.empty())?
  assert "1.9, 1.10, 2.0" in risk.duplicate_panel(data).markup
}

test pep440_duplicate_order [error] {
  let all = [
    model.instance("p-" + value, "pkg:pypi/demo@" + value, "pkg:pypi/demo", value, "registry")
    for value in ["1.0", "1.0rc1", "2.0", "not-version"]
  ]
  let repo_data: model.RepositoryData = model.RepositoryData(
    repository: "acme/tool",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [],
    components: [{purl: "pkg:pypi/demo", ecosystem: "pypi", name: "demo", display_name: "demo"}],
    instances: all,
    edges: [],
    issues: [],
    schema: 1,
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/tool": repo_data}, entries: {})
  let data = graph.build_graph(inventory, {}, set.empty())?
  assert "1.0rc1, 1.0, 2.0, not-version" in risk.duplicate_panel(data).markup
}

test download_url_is_escaped [error] {
  let item = model.instance(
    "u",
    "pkg:artifact/a@1?download_url=https%3A%2F%2Fexample.com%2F%3Ctag%3E",
    "pkg:artifact/a",
    "1",
    "url",
  )
  let source: model.RepositoryData = model.RepositoryData(
    repository: "acme/tool",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [],
    components: [{purl: item.component, ecosystem: "artifact", name: "a", display_name: "a"}],
    instances: [item],
    edges: [],
    issues: [],
    schema: 1,
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/tool": source}, entries: {})
  let data = graph.build_graph(inventory, {}, set.empty())?
  let details: intent.Object = {unpinned_artifacts: ["u"]}
  let risk_data: intent.Object = {details}
  let value: intent.Object = {source_risk: risk_data}
  let rendered = risk.section(data, set.empty(), value).markup
  assert "https://example.com/&lt;tag&gt;" in rendered
  assert "<tag>" not in rendered
}

test long_risk_list_is_scoped [error] {
  let data = fixture()?
  let locks: List[intent.Object] = collect {
    for index in range(26) { yield {repository: "acme/tool", path: f"{index}/Cargo.lock", message: "missing"} }
  }
  let details: intent.Object = {missing_locks: locks}
  let risk_data: intent.Object = {details}
  let report_data: intent.Object = {source_risk: risk_data}
  let rendered = risk.section(data, set.empty(), report_data).markup
  assert "data-limit=\"25\"" in rendered
  assert "26 sources that can change without a new commit" in rendered
}
