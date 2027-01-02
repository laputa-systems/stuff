##! Offline GitHub protection and topic policy parity fixtures.
use fleet.github
use remote_policy as policy
use topics
use workflow_checks

pure reply(status: Int, data: Any = null, problem: Str? = null) -> github.Response {
  {status, value: data, error: problem, date: null, next: null}
}

pure repo(branch = "main") -> Any {
  {
    id: 1,
    name: "demo",
    full_name: "acme/demo",
    owner: {login: "acme"},
    private: false,
    default_branch: branch,
    archived: false,
    fork: false,
    html_url: "https://github.com/acme/demo",
  }
}

pure client() -> github.Client { github.Client(base: "https://invalid.example", token: "unused") }

test effective_rules_require_produced_checks_without_classic_protection [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(200, [
      {type: "deletion"},
      {type: "required_status_checks", parameters: {required_status_checks: [{context: "CI", integration_id: 15368}]}}
    ]),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  assert item.protected
  let findings = policy.protection_findings("acme/demo", item, set.from(["other"]))
  assert [row.message for row in findings if row.severity == "error"] == ["branch protection requires status checks no workflow produces: CI"]
  assert [row.message for row in findings if row.severity == "warning"] == ["default branch does not require fleet-policy; migration is pending"]
  assert policy.protection_findings("acme/demo", item, null)[0].kind == "operational"
}

test effective_rule_detects_a_missing_workflow_job [fs, net, time, error] {
  let root = fs.tempdir()?.host_path()?
  let dir = root / ".github/workflows"
  dir.mkdir()
  (dir / "test.yml").write("jobs:\n  other:\n    runs-on: ubuntu-latest\n    steps: []\n")
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(200, [
      {type: "required_status_checks", parameters: {required_status_checks: [{context: "CI"}, {context: "fleet-policy"}]}}
    ]),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  let names = workflow_checks.produced_check_names(root)?
  let findings = policy.protection_findings("acme/demo", item, names)
  assert findings[0].message == "branch protection requires status checks no workflow produces: CI, fleet-policy"
  (dir / "test.yml").write("jobs:\n  CI:\n    runs-on: ubuntu-latest\n    steps: []\n  fleet-policy:\n    runs-on: ubuntu-latest\n    steps: []\n")
  assert policy.protection_findings("acme/demo", item, workflow_checks.produced_check_names(root)?).is_empty()
}

test enrolled_branches_require_one_complete_actions_rule [net, time, error] {
  let bound = {context: "fleet-policy", integration_id: 15368}
  let strict = {
    strict_required_status_checks_policy: true,
    do_not_enforce_on_create: false,
    required_status_checks: [bound],
  }
  let valid = {type: "required_status_checks", parameters: strict}
  let weak = {...valid, parameters: {...strict, strict_required_status_checks_policy: false}}
  let other = {...valid, parameters: {...strict, required_status_checks: [{...bound, context: "other"}]}}
  let cases: List[Any] = [
    [valid],
    [],
    [weak, other],
    [{...valid, parameters: {...strict, do_not_enforce_on_create: true}}],
    [{...valid, parameters: {...strict, required_status_checks: [{context: "fleet-policy"}]}}],
    [{...valid, parameters: {...strict, required_status_checks: [{...bound, integration_id: -1}]}}],
    [{...valid, parameters: {...strict, required_status_checks: [{...bound, integration_id: 123}]}}],
  ]
  for index, rules in cases {
    let fixtures: Map[Str, github.Response] = {
      "repos/acme/demo": reply(200, repo()),
      "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
      "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
      "repos/acme/demo/rules/branches/main?per_page=100": reply(200, rules),
    }
    let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
    let names = set.from(["fleet-policy", "other"])
    let findings = policy.protection_findings("acme/demo", item, names, enrolled: true)
    if index == 0 {
      assert findings.is_empty()
      assert policy.protection_findings("acme/demo", item, set.empty(), enrolled: true)[0].severity == "error"
    } else {
      assert findings.len() == 1 and findings[0].severity == "error" and "strict fleet-policy" in findings[0].message
    }
  }
}

test unreadable_effective_rules_do_not_pass [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(403, null, "denied"),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  assert policy.protection_findings("acme/demo", item, set.empty())[0].kind == "operational"
}

test classic_and_effective_rules_are_both_checked [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(200, {required_approving_review_count: 0}),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(200, {contexts: ["classic"], checks: [{context: "classic", app_id: 15368}]}),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(200, [
      {type: "required_status_checks", parameters: {required_status_checks: [{context: "fleet-policy"}, {context: "effective"}]}}
    ]),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  assert policy.protection_findings("acme/demo", item, set.from(["classic", "effective", "fleet-policy"])).is_empty()
  assert policy.protection_findings("acme/demo", item, set.from(["effective", "fleet-policy"]))[0].message == "branch protection requires status checks no workflow produces: classic"
}

test classic_checks_exist_without_review_protection [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(200, {contexts: ["classic"], checks: [{context: "classic", app_id: 15368}]}),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(200, []),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  assert item.contexts == ["classic"]
  assert [row.message for row in policy.protection_findings("acme/demo", item, set.empty()) if row.severity == "error"] == ["branch protection requires status checks no workflow produces: classic"]
}

test effective_review_requirements_are_not_ignored [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/demo": reply(200, repo()),
    "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
    "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/demo/rules/branches/main?per_page=100": reply(200, [{type: "pull_request", parameters: {required_approving_review_count: 1}}]),
  }
  let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
  assert policy.protection_findings("acme/demo", item, null)[0].message == "branch protection requires 1 approving review(s); owner-only repositories must require none"
}

test malformed_and_incomplete_effective_rules_do_not_pass [net, time, error] {
  for response in [reply(200, [{type: ""}]), reply(200, [{type: "required_status_checks", parameters: {required_status_checks: [{context: 4}]}}]), {...reply(200, []), next: "https://invalid.example/page/2"}] {
    let fixtures: Map[Str, github.Response] = {
      "repos/acme/demo": reply(200, repo()),
      "repos/acme/demo/branches/main/protection/required_pull_request_reviews": reply(404, null, "not protected"),
      "repos/acme/demo/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
      "repos/acme/demo/rules/branches/main?per_page=100": response,
    }
    let item = policy.protection_many(client(), ["acme/demo"], 1, fixtures)?[0]
    assert policy.protection_findings("acme/demo", item, set.empty())[0].kind == "operational"
  }
}

test protection_fetches_status_checks_offline [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/full": reply(200, repo("release/test")),
    "repos/acme/full/rules/branches/release%2Ftest?per_page=100": reply(200, []),
    "repos/acme/full/branches/release%2Ftest/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: 2,
      },
    ),
    "repos/acme/full/branches/release%2Ftest/protection/required_status_checks": reply(
      200,
      {
        contexts: [
          "test (3.13)",
          "any",
          "codecov/patch",
        ],
        checks: [
          {
            context: "test (3.13)",
            app_id: 15368,
          },
          {
            context: "any",
            app_id: -1,
          },
          {
            context: "codecov/patch",
            app_id: 254,
          },
        ],
      },
    ),
    "repos/acme/clean": reply(200, repo()),
    "repos/acme/clean/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/clean/branches/main/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: 0,
      },
    ),
    "repos/acme/clean/branches/main/protection/required_status_checks": reply(404, null, "GitHub GET: HTTP 404"),
    "repos/acme/unprotected": reply(200, repo()),
    "repos/acme/unprotected/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/unprotected/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/unprotected/branches/main/protection/required_pull_request_reviews": reply(
      404,
      null,
      "GitHub GET: HTTP 404: Branch not protected",
    ),
    "repos/acme/private": reply(200, repo()),
    "repos/acme/private/branches/main/protection/required_status_checks": reply(404, null, "not protected"),
    "repos/acme/private/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/private/branches/main/protection/required_pull_request_reviews": reply(
      403,
      null,
      "GitHub GET: HTTP 403: Upgrade to GitHub Pro",
    ),
    "repos/acme/badcount": reply(200, repo()),
    "repos/acme/badcount/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/badcount/branches/main/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: "many",
      },
    ),
    "repos/acme/badcount/branches/main/protection/required_status_checks": reply(404, null, "HTTP 404"),
    "repos/acme/broken": reply(0, null, "boom"),
  }
  let rows = policy.protection_many(
    client(),
    ["acme/full", "acme/clean", "acme/unprotected", "acme/private", "acme/badcount", "acme/broken"],
    1,
    fixtures,
  )?
  assert [item.name for item in rows] == [
    "acme/badcount",
    "acme/broken",
    "acme/clean",
    "acme/full",
    "acme/private",
    "acme/unprotected",
  ]
  assert rows[0].error == "GitHub returned invalid review protection"
  assert rows[1].error == "boom"
  assert rows[2].protected and rows[2].count == 0 and rows[2].contexts.is_empty()
  assert rows[3].protected and rows[3].count == 2 and rows[3].contexts == ["test (3.13)", "any"]
  assert rows[4].error != null and ! rows[5].protected
  assert policy.protection_many(client(), [], 0, fixtures) is Err(_)
  assert (policy.protection_many(client(), [], 1, fixtures)?).is_empty()
  let invalid = policy.protection_many(client(), ["broken"], 1, fixtures)?
  assert invalid[0].error == "repository 'broken' is not owner/name"
}

test protection_invalid_and_unavailable [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/bad": reply(200, repo()),
    "repos/acme/bad/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/bad/branches/main/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: -1,
      },
    ),
    "repos/acme/bad/branches/main/protection/required_status_checks": reply(
      200,
      {
        contexts: [],
        checks: [
          {
            context: "",
            app_id: 15368,
          },
        ],
      },
    ),
    "repos/acme/disabled": reply(200, repo()),
    "repos/acme/disabled/rules/branches/main?per_page=100": reply(200, []),
    "repos/acme/disabled/branches/main/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: 0,
      },
    ),
    "repos/acme/disabled/branches/main/protection/required_status_checks": reply(
      403,
      null,
      "protection has been disabled",
    ),
    "repos/acme/meta": reply(200, {default_branch: "main"}),
  }
  let rows = policy.protection_many(client(), ["acme/bad", "acme/disabled", "acme/meta"], 4, fixtures)?
  assert rows[0].error == "GitHub returned invalid status check protection"
  assert rows[1].error != null
  assert rows[2].error == "GitHub returned an invalid repository.id: expected a value"
}

test findings_and_precedence {
  let topic = topics.Row(
    name: "acme/demo",
    changed: false,
    additions: ["build", "rust"],
    removals: ["old"],
    error: null,
  )
  let findings = policy.topics_findings("acme/demo", topic)
  assert findings.len() == 1 and findings[0].message == "add build, rust; remove old" and ! findings[0].fixable
  assert policy.topics_findings("acme/demo", null)[0].kind == "operational"
  let observation = policy.Protection(name: "acme/demo", protected: true, count: 1, contexts: ["missing"], strict_policy: false, error: null)
  let blocked = policy.protection_findings("acme/demo", observation, set.empty())
  assert blocked[0].message == "branch protection requires 1 approving review(s); owner-only repositories must require none"
  let stale = policy.Protection(name: "acme/demo", protected: true, count: 0, contexts: ["z", "a", "z"], strict_policy: false, error: null)
  assert policy.protection_findings("acme/demo", stale, null)[0].kind == "operational"
  assert policy.protection_findings("acme/demo", stale, set.from(["z"]))[1].message == "branch protection requires status checks no workflow produces: a"
  assert policy.protection_findings("acme/demo", null, null)[0].kind == "operational"
}
