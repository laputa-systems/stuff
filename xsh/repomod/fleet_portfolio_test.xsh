##! The dashboard projection keeps readiness semantics and withholds everything not visible.
use fleet.intent
use fleet.views
use fleet_portfolio as portfolio

const public = ["acme/open", "acme/also", "acme/old", "acme/later", "acme/off"]

proc projected(facts: intent.Object, shown: List[Str], observed = true) -> Result[portfolio.Portfolio, Error] {
  let data = codec.read("json", p"tests/repomod/fleet-portfolio.json")?.require(intent.Object)?
  let request = views.normalize_snapshot(
    {schema: views.schema, op: "snapshot", views: ["repositories", "campaigns"]},
    views.inventory(data)?,
  )?
  let response = views.project(data, "sha256:x", facts, request, "2026-12-26T00:00:00.000Z")?
  portfolio.build(response, set.from(shown), observed)
}

pure metadata(names: List[Str]) -> intent.Object {
  let row: intent.Object = {archived: false, private: false}
  {metadata: {[name]: row for name in names}}
}

test campaigns_with_a_hidden_repository_disappear_everywhere [fs, error] {
  let data = projected(metadata(public), public)?
  assert [item.id for item in data.campaigns] == ["held", "ready", "waits"]
  assert data.withheld
  assert "acme/secret" not in data.repositories
  for item in data.campaigns {
    let printed = [item.objective, item.scope, item.plan, item.next, item.decision, item.unresolved, @item.repositories, @[need.campaign for need in item.requires], @[text for row in item.evidence for text in [row.source, row.detail, row.revision]], @[text for row in item.reasons for text in [row.reference]]]
    for value in printed {
      assert ! ("secret" in value.lower()) and ! ("private-work" in value), value
    }
  }
  let waits = data.campaigns[2]
  assert [need.campaign for need in waits.requires] == ["a prerequisite not shown", "ready"]
  assert [need.met for need in waits.requires] == [false, false]
  assert portfolio.blocked(waits)
}

test tiers_resolve_like_the_catalog [fs, error] {
  let data = projected(metadata(public), public)?
  assert {entry.key: entry.value.tier for entry in data.repositories} == {
    ["acme/open"]: 1,
    ["acme/also"]: 3,
    ["acme/old"]: 4,
    ["acme/later"]: 4,
    ["acme/off"]: 4,
  }
  assert portfolio.tiers(data.campaigns[1], data) == [1]
}

test readiness_is_the_fleet_projection [fs, error] {
  let data = projected(metadata(public), public)?
  let ready = data.campaigns[1]
  assert ready.ready and ready.eras == [2, 5]
  assert [portfolio.stage_name(item) for item in portfolio.recorded_stages(ready)] == ["implemented", "published"]
  assert portfolio.awaiting_adoption(ready)
  let blockers = portfolio.prerequisites(data)
  assert [item.reference for item in blockers] == ["a prerequisite not shown", "lab", "ready"]
}

test missing_observations_are_not_blockers [fs, error] {
  let data = projected({}, public)?
  let ready = data.campaigns[1]
  assert ! ready.ready and ! portfolio.blocked(ready) and portfolio.unobserved_only(ready)
}

test unobserved_renders_claim_no_readiness [fs, error] {
  let data = projected(metadata(public), public, observed: false)?
  assert [item.id for item in data.campaigns if item.ready].is_empty()
  let ready = data.campaigns[1]
  assert portfolio.unobserved_only(ready)
  let waits = data.campaigns[2]
  assert [item.code for item in portfolio.reasons(waits, .Unobserved)] == ["environment_required", "work_unobserved"]
  assert portfolio.blocked(waits)
}
