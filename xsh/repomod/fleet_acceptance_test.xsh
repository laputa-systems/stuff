use fleet.api
use fleet.intent
use fleet.views

const catalog_source = """
version = 4
[workspace]
root = "/tmp"
personal_owner = "acme"
[repos.acme]
tool = ["tool"]
[campaigns.release]
repositories = ["acme/tool"]
scope = "ACME-42 release"
objective = "release"
plan = "docs/plan.md"
next = "run checks"
disposition = "paused"
[campaigns.release.pause]
reason = "wait"
scope = "release"
source = "review"
resume = "decision"
"""

# A pause cannot be silently cleared just by requesting an active disposition.
test unresolved_pause_requires_a_new_resumption_decision { |ctx|
  let root = test.temp_dir(ctx, name: "pause")?
  let catalog = root / "catalog.toml"
  let active = catalog_source.replace("disposition = \"paused\"", with: "disposition = \"active\"")
  if let Err(problem) = api.decode_catalog(catalog, active) {
    assert problem.message == "campaigns.release cannot be active with an unresolved pause"
  } else {
    fail "accepted an active campaign with an unresolved pause"
  }

  let data = api.decode_catalog(catalog, catalog_source)?
  let campaigns = intent.object_at(data, "campaigns")?
  let paused = intent.object_at(campaigns, "release")?
  let desired = paused.remove("pause").set("disposition", "active")
  let request: intent.Object = {
    expected_intent_revision: intent.intent_revision(data)?,
    changes: [{kind: "campaign", id: "release", desired: desired}],
  }
  if let Err(problem) = api.desired_state(data, request) {
    assert problem.message == "campaigns.release requires an explicit resumption decision to clear its pause"
  } else {
    fail "cleared a pause without a new decision"
  }
}

# CLI catalog overrides and invalid pull selectors must produce distinct exit contracts.
test catalog_override_and_pull_argument_failures { |ctx|
  let root = test.temp_dir(ctx, name: "cli")?
  let valid = root / "valid.toml"
  let invalid = root / "invalid.toml"
  valid.write_atomic(catalog_source)
  invalid.write_atomic(catalog_source.replace("version = 4", with: "version = 99"))
  let script = ctx.file.parent().parent() / "fleet/cli.xsh"
  let executable = ctx.xsh_bin
  env ({REPOMOD_CATALOG: f"{invalid}", XDG_CACHE_HOME: f"{root}/cache", REPOMOD_ROOT: f"{root}/repos"}) {
    let bad = run.capture --text $executable $script validate --json
    assert bad.status.shell_code()? == 1
    let response = codec.decode("json", bad.stdout)?.require(intent.Object)?
    assert intent.field(intent.object_at(response, "error")?, "code") is "catalog_error"
    let override = run.capture --text $executable $script validate --json --catalog $valid
    assert override.status.ok
    let ok = codec.decode("json", override.stdout)?.require(intent.Object)?
    assert intent.field(ok, "valid") is true
    let requests: List[intent.Object] = [
      {schema: views.schema, op: "snapshot", freshness: "offline", views: []},
      {schema: views.schema, op: "snapshot", freshness: "offline", select: {repos: ["missing/repository"]}},
      {schema: views.schema, op: "snapshot", freshness: "offline", limit: 0},
    ]
    let messages = [
      "views must name one or more supported views",
      "select.repos contains an unknown repository ID",
      "offset must be nonnegative and limit must be positive",
    ]
    let request_file = root / "request.json"
    for i in range(requests.len()) {
      request_file.write_atomic(codec.encode("json", requests[i])?)
      let rejected = run.capture --text $executable $script api --catalog $valid < $request_file
      assert rejected.status.shell_code()? == 2
      let body = codec.decode("json", rejected.stdout)?.require(intent.Object)?
      let detail = intent.object_at(body, "error")?
      assert intent.field(detail, "code") is "invalid_request"
      assert intent.field(detail, "message") == messages[i]
    }

    let hours = run.capture --text $executable $script prs --catalog $valid --freshness offline --stale-hours 0
    assert hours.status.shell_code()? == 2 and hours.stdout == ""
    assert "--stale-hours must be at least 1" in hours.stderr
    let absent = root / "absent.toml"
    let missing = run.capture --text $executable $script prs --catalog $absent
    assert missing.status.shell_code()? == 1 and missing.stdout == ""
    assert "cannot read catalog" in missing.stderr
  }?
}

# Preserve the named archived repository in the pull-request diagnostic.
test pull_selector_identifies_archived_repository { |ctx|
  let root = test.temp_dir(ctx, name: "pull-selector")?
  let catalog = root / "catalog.toml"
  let source = catalog_source.replace("tool = [\"tool\"]", with: "tool = [\"tool\"]\nold = [\"tool\"]") + "\n[archived]\n\"acme/old\" = true\n"
  catalog.write_atomic(source)
  let script = ctx.file.parent().parent() / "fleet/cli.xsh"
  let executable = ctx.xsh_bin
  env ({XDG_CACHE_HOME: f"{root}/cache", REPOMOD_ROOT: f"{root}/repos"}) {
    let result = run.capture --text $executable $script prs --catalog $catalog --freshness offline acme/old
    assert result.status.shell_code()? == 2 and result.stdout == ""
    assert "not a managed repository: acme/old" in result.stderr
  }?
}
