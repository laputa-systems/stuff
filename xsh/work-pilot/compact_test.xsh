use portfolio
use projection

type Object = Map[Str, Any]

const root = p"xsh/work-pilot/fixtures"
const manifest = p"xsh/work-pilot/fixtures/compact/manifest.json"
const definitions = p"xsh/work-pilot/views.json"

proc read(file: Path) -> Result[Object] {
  codec.read("json", file)?.require()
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

proc assert_unavailable(local: Path, code: Str) {
  let report = portfolio.render(local, definitions, "ready")?
  assert report.exit_code == 1
  assert report.body.get("status")? is "incomplete"
  assert report.body.get("dispatch_authorized")? is false
  assert report.body.get("views")? == null
  assert report.body.get("query_packet")? == null
  let errors = report.body.get("errors")?.require(List[Object])?
  assert errors.len() == 1
  assert errors[0].get("code")?.require(Str)? == code
}

test compact_flat_triage_and_standalone_rows [fs, error] {
  let snapshot = read(fp"{root}/compact/snapshot.json")?
  let tickets = snapshot.get("tickets")?.require(List[Object])?
  let report = portfolio.render(manifest, definitions, "ready")?
  assert report.exit_code == 0
  assert report.body.get("dispatch_authorized")? is false
  assert codec.encode("json", rows(report.body, "triage")?)? == codec.encode("json", [tickets[0]])?
  assert codec.encode("json", rows(report.body, "ready")?)? == codec.encode("json", [tickets[1]])?
  assert codec.encode("json", rows(report.body, "blocked")?)? == codec.encode(
    "json",
    [tickets[0], tickets[2], tickets[3]],
  )?
  let campaigns = rows(report.body, "campaigns")?
  assert campaigns.len() == 1
  assert campaigns[0].get("campaign")? is "transport"
  let readiness = campaigns[0].get("readiness_counts")?.require(Map[Str, Int])?
  let expected: Map[Str, Int] = {ready: 0, blocked: 1, "not-eligible": 0}
  assert readiness == expected
  assert campaigns[0].get("disposition")? == null
  assert campaigns[0].get("accepted_count")? == null
  let packet = report.body.get("query_packet")?.require(Object)?
  assert codec.encode("json", packet.get("ticket")?)? == codec.encode("json", tickets[1])?
}

test compact_rejects_malformed_nullability_and_triage [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "compact-validation")?
  stage(directory, "manifest", read(manifest)?)
  let local = fp"{directory}/manifest.json"
  let snapshot = read(fp"{root}/compact/snapshot.json")?
  let tickets = snapshot.get("tickets")?.require(List[Object])?
  let intake = tickets[0]
  let wrong_ref = tickets[1].get("ref")?
  let reason = {code: "untriaged", ref: intake.get("ref")?}
  let invalid = [
    intake.remove("campaign"),
    intake.remove("priority"),
    intake.set("campaign", 7),
    intake.set("priority", []),
    intake.set("priority", " "),
    intake.set("title", null),
    intake.set("readiness", {status: "ready", reasons: [reason]}),
    intake.set("readiness", {status: "not-eligible", reasons: [{code: "untriaged"}]}),
    intake.set("readiness", {status: "not-eligible", reasons: [{code: "untriaged", ref: wrong_ref}]}),
  ]
  for ticket in invalid {
    stage(directory, "snapshot", snapshot.set("tickets", [ticket]))
    assert_unavailable(local, "corrupt_snapshot")
  }

  for field in ["campaign", "priority"] {
    let legacy = tickets[1].set("campaign", "named").set("priority", "P2").set(field, null)
    let envelope = snapshot.set("schema", "work-snapshot/1").set("tickets", [legacy])
    stage(directory, "snapshot", envelope)
    assert_unavailable(local, "corrupt_snapshot")
  }
}

test compact_keeps_triage_provenance_in_a_mixed_manifest [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "compact-mixed")?
  let compact = read(fp"{root}/compact/snapshot.json")?
  let compact_tickets = compact.get("tickets")?.require(List[Object])?
  let legacy = read(fp"{root}/alpha.json")?
  let legacy_tickets = legacy.get("tickets")?.require(List[Object])?
  let legacy_ref = legacy_tickets[0].get("ref")?
  let legacy_row = legacy_tickets[0].set(
    "readiness",
    {status: "not-eligible", reasons: [{code: "untriaged", ref: legacy_ref}]},
  )
  stage(directory, "alpha", legacy.set("tickets", [legacy_row]))
  stage(directory, "snapshot", compact.set("tickets", [compact_tickets[1]]))
  let targets = read(manifest)?.get("projects")?.require(List[Object])?
  let legacy_targets = read(fp"{root}/manifest.json")?.get("projects")?.require(List[Object])?
  stage(directory, "manifest", {projects: targets + [legacy_targets[1]]})
  let report = portfolio.render(fp"{directory}/manifest.json", definitions, "ready")?
  assert report.exit_code == 0
  assert rows(report.body, "triage")?.is_empty()
  assert rows(report.body, "blocked")?.len() == 1
  assert rows(report.body, "ready")?.len() == 1
}

test compact_corroborates_primary_freshness_without_authorizing_dispatch [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "compact-coverage")?
  let local = fp"{directory}/manifest.json"
  let targets = read(manifest)?.get("projects")?.require(List[Object])?
  let legacy_targets = read(fp"{root}/manifest.json")?.get("projects")?.require(List[Object])?
  let advanced = "dddddddddddddddddddddddddddddddddddddddd"
  stage(directory, "bravo", read(fp"{root}/bravo.json")?.set("revision", advanced))
  stage(directory, "manifest", {projects: targets + [legacy_targets[0].set("revision", advanced)]})
  assert_unavailable(local, "missing_snapshot")

  let snapshot = read(fp"{root}/compact/snapshot.json")?
  stage(directory, "snapshot", snapshot.set("revision", "older"))
  assert_unavailable(local, "stale_snapshot")

  let tickets = snapshot.get("tickets")?.require(List[Object])?
  let external = {repo: "example/bravo", id: "BRAVO-4"}
  let standalone = tickets[1].set("depends_on", [external])
  stage(directory, "snapshot", snapshot.set("tickets", [tickets[0], standalone, tickets[2]]))
  let report = portfolio.render(local, definitions, "ready")?
  assert report.exit_code == 0
  assert report.body.get("dispatch_authorized")? is false
  let packet = report.body.get("query_packet")?.require(Object)?
  assert codec.encode("json", packet.get("ticket")?)? == codec.encode("json", standalone)?
  let legacy = projection.project_manifest(local)?
  assert legacy.exit_code == 0
}
