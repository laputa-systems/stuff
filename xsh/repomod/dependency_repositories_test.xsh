##! Repository and coverage dashboard rendering on isolated data.
use dependency_insights as insights
use dependency_model as model
use dependency_preview as preview
use dependency_repositories as views
use dependency_security as security
use dependency_ui as ui

pure card(name: Str, vulnerable: Int, behind: Int, off_target: Int = 0) -> insights.Scorecard {
  {repository: name, vulnerable, behind, off_target, mixed_roles: [], off_preferred: []}
}

pure status(area: Str, label: Str, level: Str, url: Str? = null, running = false) -> preview.StatusItem {
  {area, label, level, url, running}
}

test status_and_labels {
  assert views.status_text("FAIL build (cached 7200s)") == "build checked 2 h ago failed"
  assert views.status_text("PASS abcdef0123456789012345678901234567890123 · cached 121s") == "abcdef012345, checked 2 min ago passed"
  let observations = [
    status("CI", "RUN build <x>", "33", "https://example.invalid/?a=1&b=2", true),
    status("CI", "broken", "31", "javascript:bad"),
    status("local", "ready", "32"),
  ]
  let rendered = views.status_lines(observations).markup
  assert "build &lt;x&gt; running" in rendered and "href=\"https://example.invalid/?a=1&amp;b=2\"" in rendered
  assert "javascript:bad" not in rendered and "broken" in rendered
  assert "status-rows" in rendered
  assert views.repository_status_panel(null, "a") == ui.blank
  let collected: Map[Str, List[preview.StatusItem]] = {}
  assert "nothing flagged" in views.repository_status_panel(collected, "a").markup
}

test repository_order_and_fork_exposure {
  let package: model.Component = model.Component(
    purl: "pkg:cargo/foo",
    ecosystem: "cargo",
    name: "foo",
    display_name: "foo<script>",
  )
  let vulnerable: insights.Vulnerable = insights.Vulnerable(
    component: package,
    version: "1",
    advisories: [],
    latest: null,
    direct_in: ["fork/a"],
    transitive_in: ["fork/a"],
  )
  let forks = set.from(["fork/a", "fork/clean"])
  let exposure = security.fork_exposure([vulnerable], forks.to_list())
  assert (exposure.get("fork/a") ?? []).len() == 1
  let section = security.forks_panel([vulnerable], forks.to_list()).markup
  assert "1 of 2 carry vulnerable versions" in section and "foo&lt;script&gt;@1" in section
  let statuses: Map[Str, List[preview.StatusItem]] = {"owned/b": [status("CI", "bad", "31")]}
  let page = views.repositories(
    [card("owned/a", 1, 0), card("owned/b", 1, 0), card("owned/c", 0, 0)],
    5,
    forks,
    1,
    [vulnerable],
    statuses,
    "no registry data",
  ).markup
  assert "3 repositories · 1 clean · 2 forks · no registry data · 1 private hidden" in page
  assert page.split("repos/owned/b/index.html").len() > 1
  assert page.split("repos/owned/b/index.html")[0].byte_len() < page.split("repos/owned/a/index.html")[0].byte_len()
  assert "Forks with vulnerable versions" in page
  assert views.work_total(card("a", 2, 3)) == 5
}

test coverage_ignores_known_limits_and_fork_parsing {
  let issues = [
    model.issue("parse_error", "bad"),
    model.issue("unsupported_format", "unsupported"),
    model.issue("checkout_missing", "missing"),
  ]
  let data = {...model.repository_data("fork/a", [], [], ""), issues}
  assert views.actionable_issues(set.from(["fork/a"]), "fork/a", data) == [issues[2]]
  let other = {...model.repository_data("owned/b", [], [], ""), issues: [issues[0]]}
  let page = views.coverage({"fork/a": data, "owned/b": other}, set.from(["fork/a"]), ui.html("<risk/>")).markup
  assert "2 repositories · 0 complete · 0 partial · 1 failed · 1 unavailable" in page
  assert "Known limits: 1 files in formats with no parser" in page
  assert "No checkout" in page and "File does not parse" in page and "<risk/>" in page
  assert views.coverage_label("missing_lock") == "No lockfile"
}
