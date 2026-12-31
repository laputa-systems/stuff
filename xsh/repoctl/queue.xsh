##! Read-only evidence for qualifying merge groups on a catalog repository.
use fleet.github
use fleet.intent
use repomod.dependency_model as model
use repomod.remote_policy as policy

type Object = Map[Str, Any]
enum Owner: Str { UserAccount = "User", OrganizationAccount = "Organization" }
enum Visibility: Str { Public = "public", Private = "private", Internal = "internal" }
enum Origin: Str { Repository = "Repository", Organization = "Organization", Enterprise = "Enterprise" }
enum Relevant: Str { Queue = "merge_queue", RequiredChecks = "required_status_checks" }
type Source = {ruleset_id: Int, ruleset_source: Str, ruleset_source_type: Origin}
type Check = {context: Str, integration_id: Int?}
type Checks = {strict_required_status_checks_policy: Bool, required_status_checks: List[Check]}
enum Method: Str { Merge = "MERGE", Squash = "SQUASH", Rebase = "REBASE" }
enum Strategy: Str { AllGreen = "ALLGREEN", HeadGreen = "HEADGREEN" }
type Settings = {
  merge_method: Method, grouping_strategy: Strategy, max_entries_to_build: Int,
  min_entries_to_merge: Int, max_entries_to_merge: Int,
  min_entries_to_merge_wait_minutes: Int, check_response_timeout_minutes: Int,
}
type Rule = {source: Source, checks: Checks?, queue: Bool, settings: Settings?}
type ClassicCheck = {context: Str, app_id: Int?}
type Classic = {strict: Bool, checks: List[ClassicCheck]}

## Repository ownership can rule a queue out but cannot establish private entitlement.
export enum Eligibility: Str {
  Personal = "personal", PublicOrganization = "public_organization", Unverified = "entitlement_unverified",
}

## Rule sources stay separate so a repository override cannot hide inherited checks.
export type Observation = {
  repository: Str,
  id: Int,
  branch: Str,
  eligibility: Eligibility,
  effective: List[Rule]?,
  rules_status: Int,
  classic: Classic?,
  protection_status: Int,
}

type Key = {id: Int, queue: Bool}
pure rule_key(rule: Rule) -> Key { Key(rule.source.ruleset_id, rule.queue) }

pure rules(reply: github.Reply) -> Result[List[Rule]?, Error] {
  return Ok(null) when reply.status != 200
  fail "incomplete rules response" when reply.problem != null
  let relevant: List[Rule] = collect {
    for item in reply.value.require(List[Object])? {
      let tag = item.get("type")?
      fail "missing rule type" unless tag is Str
      guard let kind = tag.require(Relevant) else { continue }
      let raw = item.require(Source)?
      let source = Source(...raw)
      let queue = kind == .Queue
      var checks: Checks? = null
      var settings: Settings? = null
      if queue {
        if "parameters" in item {
          let value = item.get("parameters")?.require(Settings)?
          fail "invalid queue limits" when value.max_entries_to_build < 1 or value.min_entries_to_merge < 1 or
            value.max_entries_to_merge < value.min_entries_to_merge or value.min_entries_to_merge_wait_minutes < 0 or
            value.check_response_timeout_minutes < 1
          settings = Settings(...value)
        }
      } else {
        let selected = item.get("parameters")?.require(Checks)?
        for check in selected.required_status_checks {
          fail "empty required check context" when check.context.trim() == ""
        }
        checks = Checks(selected.strict_required_status_checks_policy,
          [Check(c.context, c.integration_id) for c in selected.required_status_checks])
      }
      yield Rule(source:, checks:, queue:, settings:)
    }
  }
  Ok(relevant |> sort-by(rule_key) |> collect())
}

## A forbidden or missing protection response cannot certify absence of checks.
export pure resolve(name: Str, repo: Object, effective: github.Reply, protection: github.Reply) -> Result[Observation, Error] {
  let branch = policy.metadata(repo)?
  fail "repository identity changed" unless repo.get("full_name")? == name
  let owner = repo.get("owner")?.require(Object)?
  let kind = owner.get("type")?.require(Owner)?
  let visibility = repo.get("visibility")?.require(Visibility)?
  let eligibility: Eligibility = if kind == .UserAccount {
    .Personal
  } else if kind == .OrganizationAccount and visibility == .Public and repo.get("private")? is false {
    .PublicOrganization
  } else {
    .Unverified
  }
  var classic: Classic? = null
  if protection.status == 200 {
    fail "incomplete branch protection response" when protection.problem != null
    let data = protection.value.require(Object)?
    let required = intent.field(data, "required_status_checks")
    if required != null {
      let raw = required.require(Classic)?
      for check in raw.checks {
        fail "empty classic check context" when check.context.trim() == ""
      }
      classic = Classic(raw.strict, [ClassicCheck(c.context, c.app_id) for c in raw.checks])
    }
  }
  Ok(Observation(
    repository: name, id: repo.get("id")?.require()?, branch:, eligibility:,
    effective: rules(effective)?, rules_status: effective.status,
    classic:, protection_status: protection.status,
  ))
}

## Read only the actual default branch. Avoid following a transfer to another identity.
export proc observe(client: github.Client, name: Str) [net, time, error] -> Result[Observation, Error] {
  let route = policy.route(name)?
  let metadata = github.fetch(client, [route])?[0]
  fail f"repository metadata unavailable (HTTP {metadata.status})" when metadata.problem != null
  let repo = metadata.value.require(Object)?
  fail "repository identity changed" unless repo.get("full_name")? == name
  let branch = model.quote(policy.metadata(repo)?, false)
  let effective = github.fetch_pages(client, [f"{route}/rules/branches/{branch}?per_page=100"])?[0]
  let protection = github.fetch(client, [f"{route}/branches/{branch}/protection"])?[0]
  resolve(name, repo, effective, protection)
}
