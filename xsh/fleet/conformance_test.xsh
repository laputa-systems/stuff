use api
use intent
use views

test shared_snapshot [fs, error] {
  let value = codec.read("json", p"tests/repomod/fleet-conformance.json")?
  let fixture = value.require(intent.Object)?
  let data = intent.object_at(fixture, "intent")?
  let facts = intent.object_at(fixture, "facts")?
  let raw = intent.object_at(fixture, "request")?
  let as_of = intent.field(fixture, "as_of").require(Str)?
  let revision = intent.intent_revision(data)?
  let request = views.normalize_snapshot(raw, views.inventory(data)?)?
  let response = views.project(data, revision, facts, request, as_of)?
  let results = intent.object_at(response, "results")?
  let expected = intent.object_at(fixture, "expected")?
  assert intent.fingerprint(intent.field(results, "brief"))? == intent.fingerprint(intent.field(expected, "brief"))?
  let ready = intent.object_at(results, "ready")?
  let ready_items = intent.field(ready, "items").require(List[intent.Object])?
  let ready_ids = [intent.field(row, "id").require(Str)? for row in ready_items]
  assert ready_ids == intent.field(expected, "ready").require(List[Str])?
  let blockers = intent.object_at(results, "blockers")?
  let blocker_items = intent.field(blockers, "items").require(List[intent.Object])?
  let reasons: intent.Object = {
    [intent.field(row, "id").require(Str)?]: intent.field(row, "reasons")
    for row in blocker_items
  }
  assert intent.fingerprint(reasons)? == intent.fingerprint(intent.field(expected, "blockers"))?
}

test validates_campaign_scope [error] {
  let data: intent.Object = {campaigns: {broken: {repositories: ["org/repo"], objective: "port", plan: "docs/plan.md"}}}
  if let Err(problem) = intent.validate_intent(data, ["org/repo"]) {
    assert problem.message == "campaigns.broken.scope must be a non-empty string"
  } else {
    fail "accepted campaign without a scope"
  }
}

pure with_eras(eras: Any) -> intent.Object {
  let campaign: intent.Object = {
    repositories: ["org/repo"],
    objective: "port",
    plan: "docs/plan.md",
    scope: "port",
    disposition: "proposed",
    eras: eras,
  }
  {campaigns: {mapped: campaign}}
}

test campaign_eras_are_bounded_and_distinct [error] {
  intent.validate_intent(with_eras([2, 5]), ["org/repo"])
  let rejected: List[Any] = [[0], [7], [2, 2], [], ["2"], 2]
  for eras in rejected {
    if let Err(problem) = intent.validate_intent(with_eras(eras), ["org/repo"]) {
      assert problem.message == "campaigns.mapped.eras must be distinct integers from 1 to 6"
    } else {
      fail f"accepted eras {codec.encode("json", eras)?}"
    }
  }
}

pure sequenced(requires: Any, evidence: Any) -> intent.Object {
  let first: intent.Object = {
    repositories: ["org/repo"],
    objective: "port",
    plan: "docs/plan.md",
    scope: "port",
    disposition: "proposed",
  }
  {campaigns: {first: first, second: first.set("requires", requires).set("evidence", evidence)}}
}

pure refusal(data: intent.Object) -> Str {
  if let Err(problem) = intent.validate_intent(data, ["org/repo"]) { problem.message } else { "" }
}

test prerequisites_name_what_they_hold_back [error] {
  assert refusal(sequenced({start: ["first"]}, [])) == ""
  assert refusal(sequenced({accepted: ["first"]}, [])) == ""
  assert refusal(sequenced({start: ["missing"]}, [])) == "campaigns.second has invalid prerequisite missing"
  assert refusal(sequenced({qualified: ["second"]}, [])) == "campaigns.second has invalid prerequisite second"
  assert refusal(sequenced({adopted: []}, [])) == "campaigns.second.requires.adopted must not be empty"
  assert refusal(sequenced({start: ["first"], accepted: ["first"]}, [])) == "campaigns.second.requires names a campaign twice"
  let shapes: List[Any] = [["first"], {published: ["first"]}]
  for requires in shapes { assert refusal(sequenced(requires, [])).starts_with("campaigns.second.requires") }
  let looped = sequenced({accepted: ["first"]}, [])
  let campaigns = intent.object_at(looped, "campaigns")?
  let first = intent.object_at(campaigns, "first")?.set("requires", {start: ["second"]})
  assert "cycle" in refusal({campaigns: campaigns.set("first", first)})
}

test evidence_gates_need_a_qualification [error] {
  let row: intent.Object = {stage: "qualified", source: "docs/plan.md", revision: "abc", gate: "parity"}
  assert refusal(sequenced({start: ["first"]}, [row])) == ""
  assert refusal(sequenced({start: ["first"]}, [row.set("stage", "integrated")])) == "campaigns.second.evidence.gate needs qualified or accepted evidence"
  assert refusal(sequenced({start: ["first"]}, [row.set("gate", "speed")])).starts_with("campaigns.second.evidence.gate")
}

test plans_changed_tags [error] {
  let data: intent.Object = {version: 4, repos: {org: {repo: ["tool"]}}}
  let revision = intent.intent_revision(data)?
  let request: intent.Object = {
    expected_intent_revision: revision,
    changes: [{kind: "repository", id: "org/repo", desired: {tags: ["tool", "xsh"]}}],
  }
  let changes = api.desired_state(data, request)?
  assert changes.len() == 1
  assert changes[0].kind == "repository"
  assert intent.field(changes[0].desired, "tags").require(List[Str])? == ["tool", "xsh"]
  let unchanged: intent.Object = {expected_intent_revision: revision, changes: []}
  assert api.desired_state(data, unchanged)?.len() == 0
}

test apply_conflict_and_brief_rendering [fs, net, process, env, time, error] { |ctx|
  let request: intent.Object = {
    schema: views.schema,
    op: "apply",
    expected_intent_revision: "sha256:stale",
    changes: [],
  }
  let reply = api.dispatch(p"fleet/catalog.toml", p"fleet", request)?
  assert reply.status == 3
  let detail = intent.object_at(reply.body, "error")?
  assert intent.field(detail, "code") is "revision_conflict"
  let executable = ctx.xsh_bin
  let rendered = run.capture --text $executable xsh/fleet/cli.xsh show --freshness offline --inventory pending --limit 1
  assert rendered.status.ok
  assert "Fleet brief" in rendered.stdout
  assert "ready: none" in rendered.stdout
  assert "next offset: 1" in rendered.stdout
}
