use fleet.github
use fleet.intent
use plan
use queue
use settings

type Object = Map[Str, Any]
const example_name = "example/project"

const server_source = r"""
  use test_support.fake_http as fake
  type State = {base: Str, count: Int, log: Path}
  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let state = context.require(State)?
    fail "unexpected mutation" unless request.method == "GET"
    state.log.write(f"{state.count + 1}")
    let next = {...state, count: state.count + 1}
    let personal = "/joshuarli/" in request.path
    let name = if personal { "joshuarli/usr" } else { "laputa-systems/stuff" }
    if "/rules/branches/" in request.path {
      if "page=2" in request.path {
        let row: Map[Str, Any] = if personal {
          {type: "required_status_checks", ruleset_id: 3, ruleset_source: name, ruleset_source_type: "Repository",
            parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: "other", integration_id: 42}]}}
        } else {
          {type: "merge_queue", ruleset_id: 3, ruleset_source: name, ruleset_source_type: "Repository"}
        }
        return Ok(fake.Reply(context: next, response: fake.json_response(200, [row])?))
      }
      let row = {type: "required_status_checks", ruleset_id: 9, ruleset_source: name.split("/")[0], ruleset_source_type: "Organization",
        parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: "ci", integration_id: 42}]}}
      let response = fake.json_response(200, [row])?
      let link = f"Link: <{state.base}/repos/{name}/rules/branches/main?per_page=100&page=2>; rel=\"next\""
      return Ok(fake.Reply(context: next, response: {...response, headers: response.headers + [link]}))
    }
    if request.path.ends_with("/protection") {
      return Ok(fake.Reply(context: next, response: fake.json_response(200, {})?))
    }
    let owner_type = if personal { "User" } else { "Organization" }
    let id = if personal { 8 } else { 7 }
    let value = {id, name: name.split("/")[1], full_name: name, owner: {login: name.split("/")[0], type: owner_type},
      private: false, visibility: "public", default_branch: "main", archived: false, fork: false,
      html_url: f"https://github.com/{name}"}
    Ok(fake.Reply(context: next, response: fake.json_response(200, value)?))
  }
  cli main(file: Path, ready: Int, log: Path) {
    let listener = fake.listen(file)?
    let state = State(base: f"http://127.0.0.1:{listener.port}", count: 0, log:)
    net.connect("127.0.0.1", ready, timeout: 5s)?.close()
    fake.serve(listener, state, route)?
  }
  """


pure example_repository() -> Object { {
  id: 7, name: "project", full_name: example_name, owner: {login: "example", type: "Organization"},
  private: false, visibility: "public", default_branch: "main", archived: false, fork: false,
  html_url: "https://github.com/example/project",
} }

pure ok(value: Any) -> github.Reply { github.Reply(status: 200, value:, problem: null) }

test preserve_sources_and_report_missing_queue_parameters [error] {
  let repo = example_repository()
  let inherited = {type: "required_status_checks", ruleset_id: 9, ruleset_source: "example", ruleset_source_type: "Organization",
    parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: "ci", integration_id: 42}]}}
  let local = {type: "merge_queue", ruleset_id: 2, ruleset_source: example_name, ruleset_source_type: "Repository"}
  let observed = queue.resolve(example_name, repo, ok([inherited, local]), ok({}))?
  let report = settings.resolve(observed)
  assert json.encode(report.gaps)? == """[{"kind":"queue_parameters","ruleset_id":2},{"kind":"classic_checks","ruleset_id":null}]"""
  let encoded = json.encode(report)?
  assert "\"schema\":\"stuff.repoctl.settings-evidence.v1\"" in encoded
  assert "\"ruleset_source_type\":\"Organization\"" in encoded
  assert "\"integration_id\":42" in encoded
  let reordered = queue.resolve(example_name, repo, ok([local, inherited]), ok({}))?
  assert json.encode(report)? == json.encode(settings.resolve(reordered))?
  let parameters = {merge_method: "SQUASH", grouping_strategy: "ALLGREEN", max_entries_to_build: 3,
    min_entries_to_merge: 1, max_entries_to_merge: 5, min_entries_to_merge_wait_minutes: 0,
    check_response_timeout_minutes: 42}
  let classic = ok({required_status_checks: {strict: true, checks: [{context: "ci", app_id: 43}]}})
  let queue_rule = {...local, parameters}
  let full_rules: List[Any] = [inherited, queue_rule]
  let full = settings.resolve(queue.resolve(example_name, repo, ok(full_rules), classic)?)
  assert full.gaps == []
  assert "\"app_id\":43" in json.encode(full)?
}

test distinguish_missing_evidence_from_empty_rules [error] {
  let denied = github.Reply(status: 403, value: null, problem: "forbidden")
  let missing = github.Reply(status: 404, value: null, problem: "missing")
  let report = settings.resolve(queue.resolve(example_name, example_repository(), denied, missing)?)
  assert json.encode(report.gaps)? == """[{"kind":"effective_rules","ruleset_id":null},{"kind":"classic_protection","ruleset_id":null}]"""
  let classic = ok({required_status_checks: {strict: true, checks: []}})
  let complete = settings.resolve(queue.resolve(example_name, example_repository(), ok([]), classic)?)
  assert complete.gaps == []
  assert json.encode(settings.resolve(queue.resolve(example_name, example_repository(), ok([]), ok({}))?).gaps)? ==
    """[{"kind":"classic_checks","ruleset_id":null}]"""
  let partial = github.Reply(status: 200, value: [], problem: "incomplete")
  assert queue.resolve(example_name, example_repository(), partial, ok({})) is Err(_)
  assert queue.resolve(example_name, example_repository(), ok([]), partial) is Err(_)
  assert queue.verify_target(example_repository(), example_repository().set("default_branch", "other")) is Err(_)
}

pure plan_repo(name: Str, id: Int, owner_type: Str) -> Object { {
  id, name: name.split("/")[1], full_name: name, owner: {login: name.split("/")[0], type: owner_type},
  private: false, visibility: "public", default_branch: "main", archived: false, fork: false,
  html_url: f"https://github.com/{name}",
} }

pure catalog() -> Map[intent.Object] { {
  "laputa-systems/stuff": {management: "managed", recorded_archived: false, pause: null},
  "joshuarli/usr": {management: "managed", recorded_archived: false, pause: null},
} }

pure policy(profile: Str) -> Result[plan.Policy, Error] {
  let text = """{"schema": "stuff.repoctl.policy.v1", "repositories": {
    "laputa-systems/stuff": {"id": 7, "profile": "PROFILE", "apply": "reserved", "merge_queue": "required", "queue_settings": null,
      "required_checks": [{"context": "ci", "app_id": 42}], "exceptions": []},
    "joshuarli/usr": {"id": 8, "profile": "PROFILE", "apply": "reserved", "merge_queue": "required", "queue_settings": null,
      "required_checks": [{"context": "ci", "app_id": 42}], "exceptions": []}
  }}"""
  json.decode(text.replace("PROFILE", with: profile))?.require_exact()
}

pure snap(observation: queue.Observation) -> plan.Snapshot {
  plan.Snapshot(schema: .SnapshotV1, captured_at: 1000, expires_at: 2000, observation:)
}

pure rules(app: Int?) -> List[Any] { [
  {type: "required_status_checks", ruleset_id: 9, ruleset_source: "laputa-systems", ruleset_source_type: "Organization",
    parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: "ci", integration_id: app}]}},
  {type: "merge_queue", ruleset_id: 3, ruleset_source: "laputa-systems/stuff", ruleset_source_type: "Repository"},
] }

test deterministic_evidence_and_app_identity [fs, error] {
  let name = "laputa-systems/stuff"
  let repository = plan_repo(name, 7, "Organization")
  let observed = queue.resolve(name, repository, ok(rules(42)), ok({}))?
  let reversed = queue.resolve(name, repository, ok([rules(42)[1], rules(42)[0]]), ok({}))?
  let p = policy("ordinary")?
  let report = plan.resolve(p, catalog(), snap(observed), 1500, "policy", "catalog")?
  assert json.encode(report)? == json.encode(plan.resolve(p, catalog(), snap(reversed), 1500, "policy", "catalog")?)?
  let encoded = json.encode(report)?
  assert "\"status\":\"matched\"" in encoded and "\"integration_id\":42" in encoded
  assert "desired_queue_parameters_unspecified" in encoded and "classic_checks" in encoded
  let wrong = queue.resolve(name, repository, ok(rules(43)), ok({}))?
  assert "\"status\":\"drift\"" in json.encode(plan.resolve(p, catalog(), snap(wrong), 1500, "policy", "catalog")?)?
  let redacted = queue.resolve(name, repository, ok(rules(null)), ok({}))?
  assert "\"status\":\"unknown\"" in json.encode(plan.resolve(p, catalog(), snap(redacted), 1500, "policy", "catalog")?)?
  let classic = ok({required_status_checks: {strict: true, checks: [{context: "ci", app_id: 42}]}})
  let protected = queue.resolve(name, repository, ok([rules(42)[1]]), classic)?
  assert "\"status\":\"drift\"" not in json.encode(plan.resolve(p, catalog(), snap(protected), 1500, "policy", "catalog")?)?
  let denied = github.Reply(status: 403, value: null, problem: "denied")
  let unreadable = json.encode(plan.resolve(p, catalog(), snap(queue.resolve(name, repository, ok([rules(42)[1]]), denied)?), 1500, "policy", "catalog")?)?
  assert "\"status\":\"unknown\"" in unreadable and "\"status\":\"drift\"" not in unreadable
  let missing = queue.resolve(name, repository, denied, denied)?
  let unknown = json.encode(plan.resolve(p, catalog(), snap(missing), 1500, "policy", "catalog")?)?
  assert "effective_rules" in unknown and "classic_protection" in unknown
}

test reject_stale_identity_and_expired_exceptions [fs, error] {
  let name = "laputa-systems/stuff"
  let observed = queue.resolve(name, plan_repo(name, 7, "Organization"), ok(rules(42)), ok({}))?
  let p = policy("ordinary")?
  let input = snap(observed)
  assert plan.resolve(p, catalog(), input, 2000, "p", "c") is Err(_)
  assert plan.resolve(p, catalog(), {...input, captured_at: 1600}, 1500, "p", "c") is Err(_)
  assert plan.resolve(p, catalog(), {...input, expires_at: 1000000}, 1500, "p", "c") is Err(_)
  assert plan.resolve(p, catalog(), {...input, observation: {...observed, id: 99}}, 1500, "p", "c") is Err(_)
  assert plan.resolve(p, catalog(), {...input, observation: {...observed, rules_status: 403}}, 1500, "p", "c") is Err(_)
  let invalid = json.decode("""{"schema":"stuff.repoctl.policy.v1","repositories":{},"extra":true}""")?
  assert invalid.require_exact(plan.Policy) is Err(_)
  let raw: Object = {schema: "stuff.repoctl.policy.v1", repositories: {"laputa-systems/stuff": {
    id: 7, profile: "ordinary", apply: "reserved", merge_queue: "required", queue_settings: null,
    required_checks: [], exceptions: [{scope: "merge_queue",
      reason: "hold", evidence: "example", owner_decision: "decision", review_before: 1500, removal_condition: "review"}],
  }}}
  let expired = raw.require_exact(plan.Policy)?
  assert plan.validate(expired, catalog(), 1500) is Err(_)
  let held = catalog().set(name, {management: "managed", recorded_archived: false, pause: {reason: "held"}})
  assert "catalog_hold_requires_scope_review" in json.encode(plan.resolve(p, held, input, 1500, "p", "c")?)?
}


test both_namespaces_all_profiles_follow_pages_without_writes [fs, net, process, env, time, error] { |ctx|
  let script = ctx.temp_root / "server.xsh"
  script.write(server_source)
  let port = ctx.temp_root / "port"
  let log = ctx.temp_root / "log"
  let ready = net.listen("127.0.0.1", 0)?
  defer { ready.close() }
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port ${ready.port} $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  ready.accept(timeout: 10s)?.close()
  let client = github.Client(base: f"http://127.0.0.1:{port.read_text()?.trim()}", token: "test-token")
  for name in ["laputa-systems/stuff", "joshuarli/usr"] {
    let observed = queue.observe(client, name)?
    assert observed.effective != null and observed.effective.len() == 2
    for profile in ["ordinary", "mirror", "release"] {
      let report = plan.resolve(policy(profile)?, catalog(), snap(observed), 1500, "p", "c")?
      let text = json.encode(report)?
      assert "\"integration_id\":42" in text and "\"ruleset_id\":3" in text
      assert "\"status\":\"matched\"" in text
      if name == "joshuarli/usr" {
        assert "merge_queue_unsupported_for_personal_owner" in text and "\"status\":\"unsupported\"" in text
      }
    }
  }
  assert log.read_text()?.trim() == "10"
}

proc plan_exit(xsh: Path, file: Path, id: Int, owner: Str, observed: List[Any], expires: Int) [fs, process, env, error] -> Result[Int, Error] {
  let name = "laputa-systems/stuff"
  let observation = queue.resolve(name, plan_repo(name, id, owner), ok(observed), ok({}))?
  file.write(json.encode(plan.Snapshot(schema: .SnapshotV1, captured_at: expires - 600000, expires_at: expires, observation:))?)
  let ran = run.capture --text --timeout=60s $xsh xsh/repoctl/cli.xsh plan $name --snapshot $file
  ran.status.exit_code()
}

test the_command_exits_by_the_worst_finding [fs, process, env, time, error] { |ctx|
  let committed: plan.Policy = json.read(p"fleet/policy/github/settings.json")?.require_exact()?
  let declared = committed.repositories.get("laputa-systems/stuff")?
  let wanted = declared.required_checks[0]
  let check: List[Any] = [{type: "required_status_checks", ruleset_id: 9, ruleset_source: "laputa-systems", ruleset_source_type: "Organization",
    parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: wanted.context, integration_id: wanted.app_id}]}}]
  let file = ctx.temp_root / "snapshot.json"
  let later = time.now() + 300000
  assert plan_exit(ctx.xsh_bin, file, declared.id, "Organization", check + [rules(42)[1]], later)? == 2
  assert plan_exit(ctx.xsh_bin, file, declared.id, "Organization", check, later)? == 1
  assert plan_exit(ctx.xsh_bin, file, declared.id, "User", [], later)? == 4
  assert plan_exit(ctx.xsh_bin, file, declared.id, "Organization", check, time.now() - 1)? == 3
}
