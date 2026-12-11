use portfolio
use projection

type Object = Map[Str, Any]

const root = p"xsh/work-pilot/fixtures"
const manifest = p"xsh/work-pilot/fixtures/manifest.json"
const definitions = p"xsh/work-pilot/views.json"

proc fixture(name: Str) -> Result[Object] {
  codec.read("json", fp"{root}/{name}.json")?.require()
}

proc stage(directory: Path, name: Str, data: Any) {
  let file = fp"{directory}/{name}.json"
  file.write(codec.encode("json", data)?)
}

pure rows(report: Object, name: Str) -> Result[List[Object]] {
  let views = report.get("views")?.require(Object)?
  let view = views.get(name)?.require(Object)?
  view.get("rows")?.require()
}

test portfolio_retains_reader_rows_and_observed_campaign_counts [fs, error] {
  let report = portfolio.render(manifest, definitions, "ready")?
  let legacy = projection.project_manifest(manifest)?
  assert report.exit_code == 0
  assert report.body.get("status")? is "complete"
  assert report.body.get("dispatch_authorized")? is false
  let unselected = portfolio.render(manifest, definitions, "")?
  assert unselected.body.get("query_packet")? == null
  assert codec.encode("json", rows(report.body, "ready")?)? == codec.encode("json", legacy.body.get("ready")?)?
  assert codec.encode("json", rows(report.body, "blocked")?)? == codec.encode("json", legacy.body.get("blocked")?)?
  let packets = legacy.body.get("packets")?.require(List[Object])?
  assert codec.encode("json", report.body.get("query_packet")?)? == codec.encode("json", packets[0])?

  let campaigns = rows(report.body, "campaigns")?
  assert campaigns.len() == 2
  assert campaigns[0].get("repo")? is "example/alpha"
  assert campaigns[0].get("campaign")? is "transport"
  let readiness = campaigns[0].get("readiness_counts")?.require(Map[Str, Int])?
  let expected_readiness: Map[Str, Int] = {ready: 1, blocked: 2, "not-eligible": 0}
  assert readiness == expected_readiness
  let lifecycle = campaigns[0].get("lifecycle_counts")?.require(Map[Str, Int])?
  let expected_lifecycle: Map[Str, Int] = {open: 3}
  assert lifecycle == expected_lifecycle
  for campaign in campaigns {
    assert campaign.get("disposition")? == null
    assert campaign.get("accepted_count")? == null
  }
}

test portfolio_reuses_filters_and_orders_named_views_independently [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "portfolio-views")?
  let file = fp"{directory}/views.json"
  let views: List[Object] = [
    {id: "bravo", kind: "ready", repo: "example/bravo"},
    {id: "transport", kind: "blocked", campaign: "transport"},
    {id: "selected", kind: "campaign", repo: "example/alpha", campaign: "transport"},
  ]
  stage(directory, "views", {schema: "work-view-definitions/1", views: views})
  let first = portfolio.render(manifest, file, "bravo")?
  stage(directory, "views", {schema: "work-view-definitions/1", views: [views[2], views[0], views[1]]})
  let second = portfolio.render(manifest, file, "bravo")?
  assert codec.encode("json", first.body)? == codec.encode("json", second.body)?
  assert first.exit_code == 0
  assert first.body.get("query_packet")? == null
  assert rows(first.body, "bravo")?.is_empty()
  assert rows(first.body, "transport")?.len() == 2
  assert rows(first.body, "selected")?.len() == 1
}

test portfolio_withholds_views_and_query_packet_on_missing_or_stale_input [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "portfolio-coverage")?
  stage(directory, "manifest", fixture("manifest")?)
  stage(directory, "alpha", fixture("alpha")?)
  let local = fp"{directory}/manifest.json"
  let missing = portfolio.render(local, definitions, "ready")?
  stage(directory, "bravo", fixture("bravo")?.set("revision", "old"))
  let stale = portfolio.render(local, definitions, "ready")?
  for report in [missing, stale] {
    assert report.exit_code == 1
    assert report.body.get("status")? is "incomplete"
    assert report.body.get("dispatch_authorized")? is false
    assert report.body.get("views")? == null
    assert report.body.get("query_packet")? == null
  }

  let missing_errors = missing.body.get("errors")?.require(List[Object])?
  let stale_errors = stale.body.get("errors")?.require(List[Object])?
  assert missing_errors[0].get("code")? is "missing_snapshot"
  assert stale_errors[0].get("code")? is "stale_snapshot"
}

test portfolio_rejects_bad_definitions_and_missing_declared_scope [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "portfolio-definitions")?
  let file = fp"{directory}/views.json"
  let known: Object = {id: "view", kind: "ready"}
  for invalid in [[known, known], [known.set("kind", "assigned")], [known.set("disposition", "active")]] {
    stage(directory, "views", {schema: "work-view-definitions/1", views: invalid})
    let report = portfolio.render(manifest, file, "")?
    assert report.exit_code == 2
    assert report.body.get("views")? == null
    let errors = report.body.get("errors")?.require(List[Object])?
    assert errors[0].get("code")? is "invalid_view_definitions"
  }

  let query = portfolio.render(manifest, definitions, "blocked")?
  assert query.exit_code == 2
  let query_errors = query.body.get("errors")?.require(List[Object])?
  assert query_errors[0].get("code")? is "invalid_query_view"

  stage(directory, "views", {schema: "work-view-definitions/1", views: [known.set("repo", "example/other")]})
  let coverage = portfolio.render(manifest, file, "view")?
  assert coverage.exit_code == 1
  assert coverage.body.get("views")? == null
  assert coverage.body.get("query_packet")? == null
  let issues = coverage.body.get("errors")?.require(List[Object])?
  assert issues[0].get("code")? is "undeclared_view_repo"
}

test portfolio_keeps_mixed_dependency_revisions_query_only [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "portfolio-cross-repo")?
  let alpha = fixture("alpha")?
  let tickets = alpha.get("tickets")?.require(List[Object])?
  let dependency: Object = {repo: "example/bravo", id: "BRAVO-4"}
  let old_ready = tickets[1].set("depends_on", [dependency])
  stage(directory, "alpha", alpha.set("tickets", [tickets[0], old_ready, tickets[2]]))

  let revision = "cccccccccccccccccccccccccccccccccccccccc"
  stage(directory, "bravo", fixture("bravo")?.set("revision", revision))
  let projects = fixture("manifest")?.get("projects")?.require(List[Object])?
  stage(directory, "manifest", {projects: [projects[0].set("revision", revision), projects[1]]})

  let report = portfolio.render(fp"{directory}/manifest.json", definitions, "ready")?
  assert report.exit_code == 0
  assert report.body.get("dispatch_authorized")? is false
  let ready = rows(report.body, "ready")?
  assert ready.len() == 1
  let packet = report.body.get("query_packet")?.require(Object)?
  assert codec.encode("json", packet.get("ticket")?)? == codec.encode("json", old_ready)?
  assert packet.get("revision")? == alpha.get("revision")?
}
