##! Exact overview rendering and status fixtures.
use dependency_insights as insights
use dependency_model as model
use dependency_overview as overview
use dependency_roles as roles
use dependency_triage as triage
use dependency_ui as ui

test empty_page_matches_python [time, error] {
  assert overview.page(3, ["acme/fork"], null, null, [], 2, 1, [], [], [], [], ui.blank)?.markup == "<header class=\"ui-page-header\"><h1>To do</h1></header><p class=\"page-sub\">2 repositories · no registry data · <a href=\"changes.html\">no change baseline</a></p>\n<div class=\"status-strip\" style=\"--cells:5\"><a class=\"tile\" href=\"security.html\"><span class=\"tile-label\">Security</span><span class=\"tile-value\">—</span><span class=\"tile-note\">not checked</span></a><a class=\"tile\" href=\"outdated.html\"><span class=\"tile-label\">Upgrades</span><span class=\"tile-value\">—</span><span class=\"tile-note\">not checked</span></a><a class=\"tile\" href=\"coverage.html\"><span class=\"tile-label\">No lockfile</span><span class=\"tile-value\">0</span><span class=\"tile-note\">repositories with unknown versions</span></a><a class=\"tile\" href=\"alignment.html\"><span class=\"tile-label\">Version drift</span><span class=\"tile-value\">1</span><span class=\"tile-note\">packages upgrades will not align</span></a><a class=\"tile\" href=\"choices.html\"><span class=\"tile-label\">Role conflicts</span><span class=\"tile-value\">0</span><span class=\"tile-note\">0 repositories off preferred</span></a></div>\n<div class=\"ui-notice ui-notice-warn\"><div>Vulnerabilities and upgrades are not checked yet. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.</div></div>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Next</h2></div></div><div class=\"ui-panel-body ui-panel-flush\"><div class=\"ui-empty-state\"><div class=\"ui-empty-body\"><div class=\"ui-empty-text\"><p class=\"ui-empty-title\">Nothing to fix</p><p class=\"ui-empty-detail\">No vulnerabilities, unreadable checkouts, missing lockfiles, or pending upgrades.</p></div></div></div></div></section>"
}

test full_page_matches_python [time, error] {
  let sec: triage.Action = triage.Action(
    kind: .Security,
    subject: "p",
    purl: null,
    change: "",
    reason: "",
    repositories: ["acme/a", "acme/b"],
    step: "",
    command: null,
    details: [],
    blocked: true,
  )
  let lock: triage.Action = triage.Action(
    kind: .Lockfile,
    subject: "lock",
    purl: null,
    change: "",
    reason: "",
    repositories: ["acme/a"],
    step: "",
    command: null,
    details: [],
    blocked: false,
  )
  let card: insights.Scorecard = insights.Scorecard(
    repository: "acme/a<&",
    vulnerable: 2,
    behind: 3,
    off_target: 0,
    mixed_roles: [],
    off_preferred: [],
  )
  let component: model.Component = model.Component(
    purl: "pkg:cargo/p",
    ecosystem: "cargo",
    name: "p",
    display_name: "p",
  )
  let vulnerable: insights.Vulnerable = insights.Vulnerable(
    component:,
    version: "1",
    advisories: ["A"],
    latest: null,
    direct_in: ["acme/fork"],
    transitive_in: ["acme/fork"],
  )
  let changes: overview.Changes = overview.Changes(
    baseline: true,
    repositories: 1,
    upgraded: 1,
    downgraded: 1,
    changed: 0,
    added: 1,
    removed: 0,
    source_changes: 1,
    new_issues: 2,
    resolved_issues: 1,
  )
  assert overview.page(
    3,
    ["acme/fork"],
    1700000000.0,
    changes,
    [sec, lock],
    2,
    1,
    [],
    [vulnerable],
    [card],
    [ui.html("<security>")],
    ui.html("<commands>"),
  )?.markup == "<header class=\"ui-page-header\"><h1>To do</h1></header><p class=\"page-sub\">2 repositories · registry data from 2023-11-14 · <a href=\"changes.html\">changes: 1 repository · 1 upgraded · 1 downgraded · 1 added · 1 source changes · 2 new issues · 1 resolved issues</a></p>\n<div class=\"status-strip\" style=\"--cells:5\"><a class=\"tile tile-bad\" href=\"security.html\"><span class=\"tile-label\">Security</span><span class=\"tile-value\">1</span><span class=\"tile-note\">2 repositories · 1 with no clean upgrade</span></a><a class=\"tile\" href=\"outdated.html\"><span class=\"tile-label\">Upgrades</span><span class=\"tile-value\">2</span><span class=\"tile-note\">direct dependencies behind</span></a><a class=\"tile tile-warn\" href=\"coverage.html\"><span class=\"tile-label\">No lockfile</span><span class=\"tile-value\">1</span><span class=\"tile-note\">repositories with unknown versions</span></a><a class=\"tile\" href=\"alignment.html\"><span class=\"tile-label\">Version drift</span><span class=\"tile-value\">1</span><span class=\"tile-note\">packages upgrades will not align</span></a><a class=\"tile\" href=\"choices.html\"><span class=\"tile-label\">Role conflicts</span><span class=\"tile-value\">0</span><span class=\"tile-note\">0 repositories off preferred</span></a></div>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Where the work is</h2></div><div class=\"ui-panel-meta\">1 repository with work · <a href=\"repositories.html\">all repositories</a></div></div><div class=\"ui-panel-body\"><div class=\"legend\"><ul class=\"ui-breakdown-legend\"><li><span class=\"ui-breakdown-key mark-bad\"></span>Vulnerable</li><li><span class=\"ui-breakdown-key mark-ghost\"></span>Upgrades</li></ul></div><ul class=\"bar-list\" aria-label=\"Open work by repository\"><li class=\"bar-row\" data-item><div class=\"bar-label\"><span><a href=\"repos/acme/a&lt;&amp;/index.html\">a&lt;&amp;</a></span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"Vulnerable 2, Upgrades 3\"><span class=\"seg mark-bad\" style=\"flex-grow:2\" data-tip=\"Vulnerable: 2\"></span><span class=\"seg mark-ghost\" style=\"flex-grow:3\" data-tip=\"Upgrades: 3\"></span></div><span class=\"bar-value\">5</span></div></li></ul></div></section>\n<security>\n<commands>\n<div class=\"ui-notice\"><div>1 forks keep upstream's dependency choices and are left out of this list. <a href=\"security.html#forks\">1 carry vulnerable versions</a>.</div></div>"
}

test summary_and_work_preview [time, error] {
  let none: overview.Changes = overview.Changes(
    baseline: false,
    repositories: 0,
    upgraded: 0,
    downgraded: 0,
    changed: 0,
    added: 0,
    removed: 0,
    source_changes: 0,
    new_issues: 0,
    resolved_issues: 0,
  )
  assert overview.changes_line(null).markup == "<a href=\"changes.html\">no change baseline</a>"
  assert overview.changes_line(none).markup == "<a href=\"changes.html\">no change baseline</a>"
  let empty: overview.Changes = overview.Changes(
    baseline: true,
    repositories: 0,
    upgraded: 0,
    downgraded: 0,
    changed: 0,
    added: 0,
    removed: 0,
    source_changes: 0,
    new_issues: 0,
    resolved_issues: 0,
  )
  assert overview.changes_line(empty).markup == "<a href=\"changes.html\">changes: no changes</a>"
  assert overview.enrichment_stamp(null)? == "no registry data"
  assert overview.enrichment_stamp(0.0)? == "registry data from 1970-01-01"
  assert overview.enrichment_stamp(-0.5)? == "registry data from 1969-12-31"
  var cards: List[insights.Scorecard] = [
    {repository: f"owner/r{index}", vulnerable: 1, behind: 0, off_target: 0, mixed_roles: [], off_preferred: []}
    for index in range(10)
  ]
  let html = overview.work_panel(cards).markup
  assert "8 of 10 repositories with work" in html and "owner/r7" in html and "owner/r8" not in html
}

test role_conflict_and_first_lock [error] {
  let text = "[cli]\necosystem='cargo'\npreferred='lexopt'\n[cli.options]\nlexopt=['lexopt']\nclap=['clap']\n"
  let decoded = codec.decode("toml", text)?
  let document: Map[Str, Any] = decoded.require()?
  let policies = roles.parse_roles_ordered(document, "fixture", text)?
  let component: model.Component = model.Component(
    purl: "pkg:cargo/clap",
    ecosystem: "cargo",
    name: "clap",
    display_name: "clap",
  )
  let instance = model.instance("clap", "pkg:cargo/clap@1", component.purl, "1", "registry")
  let declaration: insights.Declaration = insights.Declaration(
    repository: "acme/app",
    instance:,
    component:,
    version: "1",
    scopes: set.from(["runtime"]),
  )
  let uses = insights.role_uses(policies, [declaration])
  let first: triage.Action = triage.Action(
    kind: .Lockfile,
    subject: "lock",
    purl: null,
    change: "",
    reason: "",
    repositories: ["one"],
    step: "",
    command: null,
    details: [],
    blocked: false,
  )
  let second: triage.Action = triage.Action(
    kind: .Lockfile,
    subject: "lock2",
    purl: null,
    change: "",
    reason: "",
    repositories: ["two", "three"],
    step: "",
    command: null,
    details: [],
    blocked: false,
  )
  let tiles = overview.tiles(true, [first, second], 0, 0, uses)
  assert tiles[2].value == "1" and tiles[4].value == "1"
  assert tiles[4].note == "1 repository off preferred"
}

test native_diff_metrics [error] {
  let decoded = codec.decode(
    "json",
    "{\"baseline\":true,\"from\":\"22b43ae877ea37b529c610ab2cc3f9a02b1a8d23\",\"inventory\":\"data/dependencies/v1\",\"repositories\":[{\"commit\":{\"new\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"old\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"},\"instances\":{\"added\":[{\"component\":\"pkg:cargo/foo\",\"id\":\"pkg:cargo/foo@1.1.0#\",\"purl\":\"pkg:cargo/foo@1.1.0\",\"source_kind\":\"registry\",\"version\":\"1.1.0\"}],\"removed\":[{\"component\":\"pkg:cargo/foo\",\"id\":\"pkg:cargo/foo@1.0.0#\",\"purl\":\"pkg:cargo/foo@1.0.0\",\"source_kind\":\"registry\",\"version\":\"1.0.0\"}]},\"issues\":{\"new\":[],\"resolved\":[]},\"repository\":\"acme/tool\",\"sources\":[],\"state\":{\"new\":\"complete\",\"old\":\"complete\"},\"status\":\"changed\",\"versions\":[{\"component\":\"pkg:cargo/foo\",\"direction\":\"upgrade\",\"ecosystem\":\"cargo\",\"name\":\"foo\",\"new\":\"1.1.0\",\"old\":\"1.0.0\"}]}],\"summary\":{\"instances_added\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":1},\"instances_removed\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":1},\"issues_new\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":0},\"issues_resolved\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":0},\"repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":1},\"sources_changed\":{\"denominator\":\"all instances\",\"unit\":\"sources\",\"value\":0},\"versions_added\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_changed\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_downgraded\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_removed\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_upgraded\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":1}},\"to\":\"working tree\"}\n",
  )?
  let document: Map[Str, Any] = decoded.require()?
  let changes = overview.changes_from_diff(document)?
  assert changes.baseline and changes.repositories == 1 and changes.upgraded == 1
  assert overview.changes_line(changes).markup == "<a href=\"changes.html\">changes: 1 repository · 1 upgraded</a>"
  assert overview.changes_from_diff({baseline: true, summary: {}}) is Err(_)
}
