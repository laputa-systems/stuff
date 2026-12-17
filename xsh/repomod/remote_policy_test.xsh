##! Offline GitHub protection and topic policy parity fixtures.
use fleet.github
use remote_policy as policy
use topics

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

pure client() -> github.Client { {base: "https://invalid.example", token: "unused"} }

test protection_fetches_status_checks_offline [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/full": reply(200, repo("release/test")),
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
    "repos/acme/clean/branches/main/protection/required_pull_request_reviews": reply(
      200,
      {
        required_approving_review_count: 0,
      },
    ),
    "repos/acme/clean/branches/main/protection/required_status_checks": reply(404, null, "GitHub GET: HTTP 404"),
    "repos/acme/unprotected": reply(200, repo()),
    "repos/acme/unprotected/branches/main/protection/required_pull_request_reviews": reply(
      404,
      null,
      "GitHub GET: HTTP 404: Branch not protected",
    ),
    "repos/acme/private": reply(200, repo()),
    "repos/acme/private/branches/main/protection/required_pull_request_reviews": reply(
      403,
      null,
      "GitHub GET: HTTP 403: Upgrade to GitHub Pro",
    ),
    "repos/acme/badcount": reply(200, repo()),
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
  assert ! rows[4].protected and ! rows[5].protected
  assert policy.protection_many(client(), [], 0, fixtures) is Err(_)
  assert (policy.protection_many(client(), [], 1, fixtures)?).is_empty()
  let invalid = policy.protection_many(client(), ["broken"], 1, fixtures)?
  assert invalid[0].error == "repository 'broken' is not owner/name"
}

test protection_invalid_and_unavailable [net, time, error] {
  let fixtures: Map[Str, github.Response] = {
    "repos/acme/bad": reply(200, repo()),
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
  assert ! rows[1].protected and rows[1].error == null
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
  let observation = policy.Protection(name: "acme/demo", protected: true, count: 1, contexts: ["missing"], error: null)
  let blocked = policy.protection_findings("acme/demo", observation, set.empty())
  assert blocked[0].message == "branch protection requires 1 approving review(s); owner-only repositories must require none"
  let stale = policy.Protection(name: "acme/demo", protected: true, count: 0, contexts: ["z", "a", "z"], error: null)
  assert policy.protection_findings("acme/demo", stale, null).is_empty()
  assert policy.protection_findings("acme/demo", stale, set.from(["z"]))[0].message == "branch protection requires status checks no workflow produces: a"
  assert policy.protection_findings("acme/demo", null, null)[0].kind == "operational"
}
