##! Offline-testable GitHub topic and branch-protection policy checks.
use casefold
use dependency_model as model
use finding
use fleet.github
use fleet.intent
use ownedpolicy
use topics

type Object = Map[Str, Any]

## One repository's branch protection observation.
export type Protection = {name: Str, protected: Bool, count: Int, contexts: List[Str], strict_policy: Bool, error: Str?}

pure field(row: Object, key: Str) -> Any { intent.field(row, key) }

pure sort_key(name: Str) -> Str { casefold.fold(name) }

pure empty(name: Str, problem: Str? = null) -> Protection {
  {name, protected: false, count: 0, contexts: [], strict_policy: false, error: problem}
}

pure unavailable(response: github.Response) -> Bool {
  response.status == 404
}

## GitHub repository resource for a catalog identity.
export pure route(name: Str) -> Result[Str, Error] {
  let parts = name.split("/")
  fail f"repository {ownedpolicy.repr(name)} is not owner/name" unless parts.len() == 2 and parts[0] != "" and parts[1] != ""
  Ok("repos/" + model.quote(parts[0], false) + "/" + model.quote(parts[1], false))
}

proc request(
  connection: github.Client,
  routes: List[Str],
  jobs: Int,
  fixtures: Map[Str, github.Response]?,
) -> Result[List[github.Response], Error] {
  if let replies = fixtures { return Ok([replies.get(item)? for item in routes]) }
  github.exchange_bounded(connection, [github.Call(path: item, query: null) for item in routes], jobs)
}

## Validate the repository response and return the current default branch.
export pure metadata(raw: Any) -> Result[Str, Error] {
  guard let row = raw.require(Object) else { fail "GitHub returned an invalid repository: expected an object" }
  for name in ["id", "name", "full_name", "owner", "private", "default_branch", "archived", "fork", "html_url"] {
    if name == "default_branch" and "visibility" in row {
      fail "GitHub returned an invalid repository.visibility: expected a string" unless field(row, "visibility") is Str
    }

    fail f"GitHub returned an invalid repository.{name}: expected a value" unless name in row
    let item = field(row, name)
    let expected = if name == "id" {
      "an integer"
    } else if name in ["private", "archived", "fork"] {
      "a boolean"
    } else if name == "owner" {
      "an object"
    } else {
      "a string"
    }
    let valid = if name == "id" {
      item is Int
    } else if name in ["private", "archived", "fork"] {
      item is Bool
    } else if name == "owner" {
      item is Object
    } else {
      item is Str
    }
    fail f"GitHub returned an invalid repository.{name}: expected {expected}" unless valid
    if name == "owner" {
      let owner = item.require(Object)?
      fail "GitHub returned an invalid repository.owner.login: expected a value" unless "login" in owner
      fail "GitHub returned an invalid repository.owner.login: expected a string" unless field(owner, "login") is Str
    }
  }

  if "allow_auto_merge" in row {
    fail "GitHub returned an invalid repository.allow_auto_merge: expected a boolean" unless field(
      row,
      "allow_auto_merge",
    ) is Bool
  }

  let branch = field(row, "default_branch").require(Str)?
  fail "GitHub returned invalid repository metadata" when branch == ""
  Ok(branch)
}

pure required_checks(raw: Any) -> Result[List[Str], Error] {
  guard let row = raw.require(Object) else { fail "GitHub returned invalid status check protection" }
  if "enforcement_level" in row and ! (field(row, "enforcement_level") is Str) {
    fail "GitHub returned invalid status check protection"
  }

  guard field(row, "contexts") is List[Str] else { fail "GitHub returned invalid status check protection" }
  guard let checks = field(row, "checks").require(List[Any]) else {
    fail "GitHub returned invalid status check protection"
  }
  let contexts: List[Str] = collect {
    for entry in checks {
      guard let item = entry.require(Object) else { fail "GitHub returned invalid status check protection" }
      guard let context = field(item, "context").require(Str) else {
        fail "GitHub returned invalid status check protection"
      }
      fail "GitHub returned invalid status check protection" when context == "" or "app_id" not in item
      let app = field(item, "app_id")
      fail "GitHub returned invalid status check protection" unless app == null or app is Int
      yield context when app == 15368 or app == -1
    }
  }
  Ok(contexts)
}

type Effective = {contexts: List[Str], count: Int, strict_policy: Bool}
enum BranchRule: Str { Reviews = "pull_request", StatusChecks = "required_status_checks" }

pure effective_checks(raw: Any) -> Result[Effective, Error] {
  guard let rules = raw.require(List[Any]) else { fail "GitHub returned invalid effective branch rules" }
  var count = 0
  var strict_policy = false
  let contexts = collect {
    for raw_rule in rules {
      guard let rule = raw_rule.require(Object) else { fail "GitHub returned invalid effective branch rule" }
      guard let name = field(rule, "type").require(Str) else {
        fail "GitHub returned invalid effective branch rule type"
      }
      fail "GitHub returned empty effective branch rule type" when name == ""
      guard let kind = field(rule, "type").require(BranchRule) else { continue }
      if kind == Reviews {
        guard let parameters = field(rule, "parameters").require(Object) else {
          fail "GitHub returned invalid effective review rule"
        }
        guard let required = field(parameters, "required_approving_review_count").require(Int) else {
          fail "GitHub returned invalid effective review count"
        }
        fail "GitHub returned invalid effective review count" when required < 0
        if required > count { count = required }
        continue
      }

      continue unless kind == StatusChecks
      guard let parameters = field(rule, "parameters").require(Object) else {
        fail "GitHub returned invalid effective status checks"
      }
      guard let checks = field(parameters, "required_status_checks").require(List[Any]) else {
        fail "GitHub returned invalid effective status checks"
      }
      for raw_check in checks {
        guard let check = raw_check.require(Object) else { fail "GitHub returned invalid effective status check" }
        guard let context = field(check, "context").require(Str) else {
          fail "GitHub returned invalid effective status check context"
        }
        fail "GitHub returned invalid effective status check context" when context == ""
        if "integration_id" in check {
          let app = field(check, "integration_id")
          fail "GitHub returned invalid effective status check integration" unless app == null or app is Int
          continue unless app == null or app == 15368 or app == -1
          if context == "fleet-policy" and app == 15368 and field(parameters, "strict_required_status_checks_policy") == true and field(parameters, "do_not_enforce_on_create") == false {
            strict_policy = true
          }
        }

        yield context
      }
    }
  }
  Ok({contexts, count, strict_policy})
}

pure review_count(raw: Any) -> Result[Int, Error] {
  guard let row = raw.require(Object) else { fail "GitHub returned invalid review protection" }
  guard let count = field(row, "required_approving_review_count").require(Int) else {
    fail "GitHub returned invalid review protection"
  }
  fail "GitHub returned invalid review protection" when count < 0
  Ok(count)
}

## Fetch protection in bounded batches; fixture replies keyed by route keep tests offline.
export proc protection_many(
  connection: github.Client,
  names: List[Str],
  jobs = 4,
  fixtures: Map[Str, github.Response]? = null,
) [net, time, error] -> Result[List[Protection], Error] {
  fail "jobs must be at least one" when jobs < 1
  let ordered = names |> sort-by(sort_key) |> collect()
  let concurrency = if jobs > 16 { 16 } else { jobs }
  var results: Map[Str, Protection] = {}
  var repo_routes = []
  var valid_names = []
  for name in ordered {
    let candidate = route(name)
    if let Err(problem) = candidate {
      results = results.set(name, empty(name, problem.message))
      continue
    }

    repo_routes += [candidate?]
    valid_names += [name]
  }

  let repos = request(connection, repo_routes, concurrency, fixtures)?
  var endpoints: Map[Str, Str] = {}
  var rule_endpoints: Map[Str, Str] = {}
  for index, name in valid_names {
    let response = repos[index]
    if response.error != null {
      results = results.set(name, empty(name, response.error))
      continue
    }

    let branch_result = metadata(response.value)
    if let Err(problem) = branch_result {
      results = results.set(name, empty(name, problem.message))
      continue
    }

    let branch = branch_result?
    endpoints = endpoints.set(name, repo_routes[index] + "/branches/" + model.quote(branch, false) + "/protection")
    rule_endpoints = rule_endpoints.set(name, repo_routes[index] + "/rules/branches/" + model.quote(branch, false) + "?per_page=100")
  }

  let review_names = [name for name in ordered if name in endpoints]
  let reviews = request(
    connection,
    [
      endpoints.get(name)? + "/required_pull_request_reviews"
      for name in review_names
    ],
    concurrency,
    fixtures,
  )?
  var review_data: Map[Str, Any] = {}
  var absent_reviews: Set[Str] = set.from([])
  for index, name in review_names {
    let response = reviews[index]
    if unavailable(response) {
      absent_reviews = absent_reviews.add(name)
      review_data = review_data.set(name, {required_approving_review_count: 0})
      continue
    }

    if response.error != null {
      results = results.set(name, empty(name, response.error))
      continue
    }

    review_data = review_data.set(name, response.value)
  }

  let check_names = [name for name in review_names if name in review_data]
  let checks = request(
    connection,
    [
      endpoints.get(name)? + "/required_status_checks"
      for name in check_names
    ],
    concurrency,
    fixtures,
  )?
  for index, name in check_names {
    let response = checks[index]
    if ! unavailable(response) and response.error != null {
      results = results.set(name, empty(name, response.error))
      continue
    }

    let parsed = if response.status == 404 { Ok([]) } else { required_checks(response.value) }
    if let Err(problem) = parsed {
      results = results.set(name, empty(name, problem.message))
      continue
    }

    let count = review_count(review_data.get(name)?)
    if let Err(problem) = count {
      results = results.set(name, empty(name, problem.message))
      continue
    }

    results = results.set(name, Protection(name:, protected: name not in absent_reviews or response.status != 404, count: count?, contexts: parsed?, strict_policy: false, error: null))
  }

  let rule_names = [name for name in ordered if name in rule_endpoints]
  let rules = request(connection, [rule_endpoints.get(name)? for name in rule_names], concurrency, fixtures)?
  for index, name in rule_names {
    let previous = results.get(name)?
    continue when previous.error != null
    let response = rules[index]
    if let problem = response.error {
      results = results.set(name, empty(name, f"cannot read effective branch rules: {problem}"))
      continue
    }
    if response.next != null {
      results = results.set(name, empty(name, "cannot read effective branch rules: pagination is incomplete"))
      continue
    }
    let parsed = effective_checks(response.value)
    if let Err(problem) = parsed {
      results = results.set(name, empty(name, problem.message))
      continue
    }
    let effective = parsed?
    let count = if previous.count > effective.count { previous.count } else { effective.count }
    let protected = previous.protected or count > 0 or ! effective.contexts.is_empty()
    results = results.set(name, {...previous, protected, count, contexts: previous.contexts + effective.contexts, strict_policy: effective.strict_policy})
  }
  Ok([results.get(name)? for name in ordered])
}

## Turn an optional topic comparison into the corresponding policy finding.
export pure topics_findings(repository: Str, result: topics.Row?) -> List[finding.Finding] {
  guard let item = result else {
    return [finding.finding(repository, "topics", null, "cannot read GitHub topics: missing result", "operational")]
  }
  if let problem = item.error {
    return [finding.finding(repository, "topics", null, f"cannot read GitHub topics: {problem}", "operational")]
  }

  let details: List[Str] = collect {
    yield "add " + item.additions.join(", ") unless item.additions.is_empty()
    yield "remove " + item.removals.join(", ") unless item.removals.is_empty()
  }
  return [] when details.is_empty()
  [finding.finding(repository, "topics", null, details.join("; "))]
}

## Turn protection and optional determinable workflow check names into a policy finding.
export pure protection_findings(repository: Str, result: Protection?, produced: Set[Str]?, enrolled = false) -> List[finding.Finding] {
  guard let item = result else {
    return [
      finding.finding(
        repository,
        "github-protection",
        null,
        "cannot read branch protection: missing result",
        "operational",
      ),
    ]
  }
  if let problem = item.error {
    return [
      finding.finding(repository, "github-protection", null, f"cannot read branch protection: {problem}", "operational"),
    ]
  }

  if item.count != 0 {
    return [
      finding.finding(
        repository,
        "github-protection",
        null,
        f"branch protection requires {item.count} approving review(s); owner-only repositories must require none",
      ),
    ]
  }

  if ! item.contexts.is_empty() and produced == null {
    return [finding.finding(repository, "github-protection", null, "cannot determine workflow check names", "operational")]
  }

  let findings = collect {
    if enrolled and ! item.strict_policy {
      yield finding.finding(
        repository,
        "github-protection",
        null,
        "default branch must require a strict fleet-policy check from GitHub Actions, including on creation",
      )
    } else if "fleet-policy" not in item.contexts {
      let debt = finding.finding(
        repository,
        "github-protection",
        null,
        "default branch does not require fleet-policy; migration is pending",
      )
      yield {...debt, severity: "warning"}
    }

    if produced != null {
      let stale = [name for name in set.from(item.contexts) if name not in produced] |> sort |> collect()
      if ! stale.is_empty() {
        yield finding.finding(
          repository,
          "github-protection",
          null,
          "branch protection requires status checks no workflow produces: " + stale.join(", "),
        )
      }
    }
  }

  findings
}
