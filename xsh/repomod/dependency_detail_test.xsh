##! Repository detail rendering and todo selection.
use dependency_detail as detail
use dependency_insights as insights
use dependency_loc_view as loc_view
use dependency_migrations as migrations
use dependency_model as model
use dependency_roles as roles
use dependency_ui as ui
use dependency_weight as weight
use fleet.intent

pure part(name: Str) -> model.Component { {purl: f"pkg:cargo/{name}", ecosystem: "cargo", name, display_name: name} }

pure used(version: Str, names: List[Str]) -> insights.VersionUse { {version, repositories: names} }

pure declaration(name: Str) -> insights.Declaration {
  let instance = model.instance("other", "pkg:cargo/other@1", "pkg:cargo/other", "1", "registry")
  {repository: name, instance, component: part("other"), version: "1", scopes: set.from(["runtime"])}
}

test empty_repository_matches_python_body [error] {
  let data = model.repository_data("example/repo", [], [], "")
  let page = detail.repository("example/repo", data, null, false, ui.blank, detail.todo_panel([]), null, null)?.markup
  let expected = r"""<nav class="ui-breadcrumbs" aria-label="Breadcrumb"><ol><li><a href="../../../repositories.html">Repositories</a><span class="ui-breadcrumb-separator" aria-hidden="true">/</span></li><li><a href="../../../index.html">To do</a><span class="ui-breadcrumb-separator" aria-hidden="true">/</span></li><li><span aria-current="page">example/repo</span></li></ol></nav>
<header class="ui-page-header"><h1>example/repo</h1></header>

<section class="ui-panel" id="todo"><div class="ui-panel-head"><div class="ui-panel-title"><h2>To do here</h2></div></div><div class="ui-panel-body ui-panel-flush"><p class="zero">nothing flagged</p></div></section>
<p class="zero">complete: zero dependencies</p>"""
  assert page == expected
}

test todo_covers_actions_and_filters_duplicates [error] {
  let name = "o/repo"
  let vulnerable: insights.Vulnerable = insights.Vulnerable(
    component: part("unsafe"),
    version: "1",
    advisories: ["CVE-1", "CVE-2"],
    latest: null,
    direct_in: [name],
    transitive_in: [],
  )
  let behind: insights.Outdated = insights.Outdated(part("old"), "2&", [used("1<", [name])])
  let migrating: migrations.Pair = migrations.Pair(
    migration: {name: "rustix", target: null, reason: "", command: null},
    row: {component: part("rustix"), latest: "3", uses: [used("2", [name])]},
  )
  let behind_component = part("old")
  let blocked: insights.Split = insights.Split(
    behind_component,
    "3",
    .NewestInUse,
    [used("1<", [name]), used("3", ["o/other"])],
  )
  let distinct: insights.Split = insights.Split(
    part("ref"),
    "abcdefabcdefabcdefabcdefabcdefabcdefabcd",
    .NewestInUse,
    [used("a", [name]), used("abcdefabcdefabcdefabcdefabcdefabcdefabcd", ["o/other"])],
  )
  let policy_text = "[parser]\necosystem='cargo'\npreferred='preferred'\n[parser.options]\npreferred=['preferred']\nother=['other']\n"
  let decoded = codec.decode("toml", policy_text)?
  let doc: intent.Object = decoded.require()?
  let policy = roles.parse_roles_ordered(doc, "fixture", policy_text)?
  let role_rows = insights.role_uses(policy, [declaration(name)])
  let issue = model.issue("missing_lock", "missing <file>", path: "a & b.lock")
  let issue_rows: List[model.Issue] = [issue]
  let vuln_rows: List[insights.Vulnerable] = [vulnerable]
  let old_rows: List[insights.Outdated] = [behind]
  let migration_rows: List[migrations.Pair] = [migrating]
  let split_rows: List[insights.Split] = [blocked, distinct]
  let sections = detail.todo_sections(
    name,
    "abc",
    issue_rows,
    vuln_rows,
    old_rows,
    migration_rows,
    split_rows,
    role_rows,
  )
  assert [section.title for section in sections] == [
    "Security",
    "Coverage",
    "Migrate",
    "Role conflicts",
    "Version drift",
    "Upgrades",
  ]
  assert sections[0].lines[0].detail.markup == "declared · 2 advisories"
  assert "a%20%26%20b.lock" in sections[1].lines[0].primary.markup and "missing &lt;file&gt;" in sections[1].lines[0].detail.markup
  assert sections[2].lines[0].detail.markup == "2 → remove"
  assert sections[3].lines[0].detail.markup == "uses other · preferred preferred"
  assert sections[4].lines.len() == 1 and sections[4].lines[0].detail.markup == "a → abcdefabcdef"
  assert sections[5].lines[0].detail.markup == "1&lt; → 2&amp;"
  let panel = detail.todo_panel(sections).markup
  let expected = r"""<section class="ui-panel" id="todo"><div class="ui-panel-head"><div class="ui-panel-title"><h2>To do here</h2></div><div class="ui-panel-meta">6 items</div></div><div class="ui-panel-body"><section class="todo-section"><div class="change-group">Security · 1</div><ul class="todo-columns"><li><a href="../../../packages.html#pkg=pkg%3Acargo%2Funsafe" class="mono">unsafe@1</a> <span class="line-detail">declared · 2 advisories</span></li></ul></section><section class="todo-section"><div class="change-group">Coverage · 1</div><ul class="todo-columns"><li><a href="https://github.com/o/repo/blob/abc/a%20%26%20b.lock">a &amp; b.lock</a> <span class="line-detail">No lockfile · missing &lt;file&gt;</span></li></ul></section><section class="todo-section"><div class="change-group">Migrate · 1</div><ul class="todo-columns"><li><a href="../../../packages.html#pkg=pkg%3Acargo%2Frustix" class="mono">rustix</a> <span class="line-detail">2 → remove</span></li></ul></section><section class="todo-section"><div class="change-group">Role conflicts · 1</div><ul class="todo-columns"><li><a href="../../../choices.html#role-parser">parser</a> <span class="line-detail">uses other · preferred preferred</span></li></ul></section><section class="todo-section"><div class="change-group">Version drift · 1</div><ul class="todo-columns"><li><a href="../../../packages.html#pkg=pkg%3Acargo%2Fref" class="mono">ref</a> <span class="line-detail">a → abcdefabcdef</span></li></ul></section><section class="todo-section"><div class="change-group">Upgrades · 1</div><ul class="todo-columns"><li><a href="../../../packages.html#pkg=pkg%3Acargo%2Fold" class="mono">old</a> <span class="line-detail">1&lt; → 2&amp;</span></li></ul></section></div></section>"""
  assert panel == expected
}

test evidence_escapes_and_missing_checkout_state [error] {
  assert detail.evidence_path("o/name", "sha?", "a & b", "line <1>").markup == "<a href=\"https://github.com/o/name/blob/sha%3F/a%20%26%20b\">a &amp; b <span class=\"mono\">line &lt;1&gt;</span></a>"
  assert detail.evidence_path("o/name", null, "<file>", null).markup == "&lt;file&gt;"
  assert detail.evidence_path("o/name", null, null, null).markup == ""
  let base = model.repository_data("evil/<repo>", [], [], "")
  let data: model.RepositoryData = {...base, issues: [model.issue("checkout_missing", "gone")]}
  let card: insights.Scorecard = insights.Scorecard(
    repository: "evil/<repo>",
    vulnerable: 2,
    behind: 1,
    off_target: 3,
    mixed_roles: [],
    off_preferred: [],
  )
  let page = detail.repository("evil/<repo>", data, card, true, ui.html("<status>"), detail.todo_panel([]), null, null)?.markup
  assert "evil/&lt;repo&gt;" in page and "fork, tracked only" in page
  assert "ui-badge-bad" in page and "unavailable" in page and "tile-bad" in page
  assert "<status>" in page and "no dependency edges recorded" in page
}

test embeds_weight_and_loc_only_when_present [error] {
  let name = "acme/demo"
  let data = model.repository_data(name, [], [], "")
  let zero = weight.Total(bytes: 0, packages: 0, unknown: 0)
  var totals: Map[Str, Map[Str, weight.Total]] = {}
  for variant in weight.variants() {
    var values: Map[Str, weight.Total] = {}
    for language in weight.LANGUAGES { values = values.set(language.key, zero) }
    totals = totals.set(weight.variant_key(variant), values)
  }

  let empty = weight.Repository(repository: name, totals:, heaviest: [], dependencies: [])
  let counted = loc_view.Repository(name:, commit: null, state: .Failed, languages: [], error: "bad <input>")
  let first = detail.repository(name, data, null, false, ui.blank, detail.todo_panel([]), empty, counted)?.markup
  assert ! ("Dependency weight" in first) and "not counted: bad &lt;input&gt;" in first
  let selected = totals.get(weight.variant_key(weight.DEFAULT_VARIANT))?
  let changed = selected.set("npm", weight.Total(bytes: 1200, packages: 1, unknown: 0))
  let populated = {...empty, totals: totals.set(weight.variant_key(weight.DEFAULT_VARIANT), changed)}
  let page = detail.repository(name, data, null, false, ui.blank, detail.todo_panel([]), populated, null)?.markup
  assert "Dependency weight" in page and "1.2 kB" in page
  assert ! ("id=\"code\"" in page)
}
