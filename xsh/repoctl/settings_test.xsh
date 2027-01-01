use fleet.github
use queue
use settings

type Object = Map[Str, Any]
const name = "example/project"

pure repository() -> Object { {
  id: 7, name: "project", full_name: name, owner: {login: "example", type: "Organization"},
  private: false, visibility: "public", default_branch: "main", archived: false, fork: false,
  html_url: "https://github.com/example/project",
} }

pure ok(value: Any) -> github.Reply { github.Reply(status: 200, value:, problem: null) }

test preserve_sources_and_report_missing_queue_parameters [error] {
  let repo = repository()
  let inherited = {type: "required_status_checks", ruleset_id: 9, ruleset_source: "example", ruleset_source_type: "Organization",
    parameters: {strict_required_status_checks_policy: true, required_status_checks: [{context: "ci", integration_id: 42}]}}
  let local = {type: "merge_queue", ruleset_id: 2, ruleset_source: name, ruleset_source_type: "Repository"}
  let observed = queue.resolve(name, repo, ok([inherited, local]), ok({}))?
  let report = settings.resolve(observed)
  assert json.encode(report.gaps)? == """[{"kind":"queue_parameters","ruleset_id":2},{"kind":"classic_checks","ruleset_id":null}]"""
  let encoded = json.encode(report)?
  assert "\"schema\":\"stuff.repoctl.settings-evidence.v1\"" in encoded
  assert "\"ruleset_source_type\":\"Organization\"" in encoded
  assert "\"integration_id\":42" in encoded
  let reordered = queue.resolve(name, repo, ok([local, inherited]), ok({}))?
  assert json.encode(report)? == json.encode(settings.resolve(reordered))?
  let parameters = {merge_method: "SQUASH", grouping_strategy: "ALLGREEN", max_entries_to_build: 3,
    min_entries_to_merge: 1, max_entries_to_merge: 5, min_entries_to_merge_wait_minutes: 0,
    check_response_timeout_minutes: 42}
  let classic = ok({required_status_checks: {strict: true, checks: [{context: "ci", app_id: 43}]}})
  let queue_rule = {...local, parameters}
  let full_rules: List[Any] = [inherited, queue_rule]
  let full = settings.resolve(queue.resolve(name, repo, ok(full_rules), classic)?)
  assert full.gaps == []
  assert "\"app_id\":43" in json.encode(full)?
}

test distinguish_missing_evidence_from_empty_rules [error] {
  let denied = github.Reply(status: 403, value: null, problem: "forbidden")
  let missing = github.Reply(status: 404, value: null, problem: "missing")
  let report = settings.resolve(queue.resolve(name, repository(), denied, missing)?)
  assert json.encode(report.gaps)? == """[{"kind":"effective_rules","ruleset_id":null},{"kind":"classic_protection","ruleset_id":null}]"""
  let classic = ok({required_status_checks: {strict: true, checks: []}})
  let complete = settings.resolve(queue.resolve(name, repository(), ok([]), classic)?)
  assert complete.gaps == []
  assert json.encode(settings.resolve(queue.resolve(name, repository(), ok([]), ok({}))?).gaps)? ==
    """[{"kind":"classic_checks","ruleset_id":null}]"""
  let partial = github.Reply(status: 200, value: [], problem: "incomplete")
  assert queue.resolve(name, repository(), partial, ok({})) is Err(_)
  assert queue.resolve(name, repository(), ok([]), partial) is Err(_)
  assert queue.verify_target(repository(), repository().set("default_branch", "other")) is Err(_)
}
