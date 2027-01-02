##! Read-only comparison of declared queue policy and observed effective rules.
use fleet.github
use fleet.intent
use queue
use settings

## The policy file format this reader accepts.
export enum PolicySchema: Str { PolicyV1 = "stuff.repoctl.policy.v1" }
## The snapshot file format this reader accepts.
export enum SnapshotSchema: Str { SnapshotV1 = "stuff.repoctl.snapshot.v1" }
enum PlanSchema: Str { PlanV2 = "stuff.repoctl.plan.v2" }
enum Profile: Str { Ordinary = "ordinary", Mirror = "mirror", Release = "release" }
## Whether the policy requires a queue.
export enum Queue: Str { Required = "required", Absent = "absent" }
## Policy authority is distinct from read access.
export enum Authority: Str { Reserved = "reserved", Allowed = "allowed" }
enum Scope: Str { MergeQueue = "merge_queue", RequiredChecks = "required_checks" }
## How one declared setting compares with the effective rules.
export enum Outcome: Str { Matched = "matched", Drift = "drift", Unknown = "unknown", Unsupported = "unsupported" }
type Check = {context: Str, app_id: Int}
type Exception = {scope: Scope, reason: Str, evidence: Str, owner_decision: Str, review_before: Int, removal_condition: Str}
## The intentionally narrow policy covers queue membership and named required checks only.
export type RepositoryPolicy = {
  id: Int, profile: Profile, apply: Authority, merge_queue: Queue, queue_settings: queue.Settings?,
  required_checks: List[Check], exceptions: List[Exception],
}
## Every policy is keyed by the existing fleet catalog identity.
export type Policy = {schema: PolicySchema, repositories: Map[RepositoryPolicy]}
## Offline input is normalized observer output, not an authorization or a signed attestation.
export type Snapshot = {schema: SnapshotSchema, captured_at: Int, expires_at: Int, observation: queue.Observation, owned: Owned? = null}
## One normalized repoctl ruleset; id zero means the name is absent.
export type Owned = {id: Int, queue_settings: queue.Settings?, checks: List[Check], checks_present: Bool, strict: Bool}
## The single permitted mutation and the desired contents.
export enum Operation: Str { Create = "create", Update = "update", Delete = "delete" }
## An operation names the ruleset ID for update and delete.
export type Change = {operation: Operation, id: Int?, queue_settings: queue.Settings?, checks: List[Check]}
type Finding = {resource: Scope, status: Outcome, detail: Str}
## A plan reports evidence, gaps, and explicitly scoped intended changes.
export type Report = {
  schema: PlanSchema, actor_scope: Str, policy_digest: Str, catalog_digest: Str, observation_digest: Str,
  captured_at: Int, expires_at: Int, policy: RepositoryPolicy?, observation: queue.Observation, owned: Owned?,
  findings: List[Finding], gaps: List[Str], changes: List[Change],
}

## Validate all declarations, including exceptions for repositories not selected in this run.
export pure validate(policy: Policy, inventory: Map[intent.Object], now: Int) -> Result[Unit, Error] {
  var ids: Set[Str] = set.empty()
  for row in policy.repositories {
    fail "policy identity is outside the catalog" unless row.key in inventory
    let value = row.value
    fail "invalid repository ID" when value.id <= 0
    if value.queue_settings != null {
      let s = value.queue_settings
      fail "queue settings declared for absent queue" when value.merge_queue == .Absent
      fail "invalid queue limits" when s.max_entries_to_build < 1 or s.min_entries_to_merge < 1 or
        s.max_entries_to_merge < s.min_entries_to_merge or s.min_entries_to_merge_wait_minutes < 0 or
        s.check_response_timeout_minutes < 1
    }
    let identity = f"{value.id}"
    fail "repository ID appears more than once" when identity in ids
    ids = ids.add(identity)
    var seen: Set[Str] = set.empty()
    for check in value.required_checks {
      fail "invalid required check" when check.context.trim() == "" or check.app_id <= 0
      let key = f"{check.context}:{check.app_id}"
      fail "duplicate required check" when key in seen
      seen = seen.add(key)
    }
    for exception in value.exceptions {
      fail "incomplete exception" when exception.reason.trim() == "" or exception.evidence.trim() == "" or
        exception.owner_decision.trim() == "" or exception.removal_condition.trim() == ""
      fail "expired exception" when exception.review_before <= now
    }
  }
  Ok(())
}

## Bind a comparison to an unexpired observation and refuse changed repository identities.
export proc resolve(policy: Policy, inventory: Map[intent.Object], snapshot: Snapshot, now: Int, policy_digest: Str, catalog_digest: Str) [fs, error] -> Result[Report, Error] {
  validate(policy, inventory, now)
  fail "stale or invalid snapshot" when snapshot.captured_at <= 0 or snapshot.captured_at > now or
    snapshot.expires_at <= now or snapshot.expires_at <= snapshot.captured_at or
    snapshot.expires_at - snapshot.captured_at > 900000
  let observation = snapshot.observation
  fail "invalid observed identity" when observation.id <= 0 or observation.branch.trim() == ""
  fail "inconsistent rules evidence" when observation.rules_status == 200 and observation.effective == null
  fail "inconsistent rules evidence" when observation.rules_status != 200 and observation.effective != null
  fail "inconsistent classic evidence" when observation.protection_status != 200 and observation.classic != null
  guard let entry = inventory.get(observation.repository) else { fail "repository is outside the fleet catalog" }
  let declared = policy.repositories.get(observation.repository) ?? null
  if declared != null {
    fail "repository identity changed" unless observation.id == declared.id
  }
  let evidence = settings.resolve(observation)
  var gaps: List[Str] = ["capability_and_entitlement_unverified", "other_repository_settings_unobserved"]
  for gap in evidence.gaps {
    let item = json.encode(gap)?
    gaps += [item]
  }
  var findings: List[Finding] = []
  if ! (intent.field(entry, "management") is "managed") or intent.field(entry, "recorded_archived") is true {
    gaps += ["catalog_unmanaged_or_archived"]
  } else if intent.field(entry, "pause") != null {
    gaps += ["catalog_hold_requires_scope_review"]
  }
  if declared == null {
    gaps += ["repository_policy_unspecified"]
  } else {
    if declared.merge_queue == .Required and declared.queue_settings == null {
      gaps += ["desired_queue_parameters_unspecified"]
    }
    for exception in declared.exceptions {
      gaps += [f"exception_requires_review:{exception.scope}"]
    }
    if observation.effective != null {
      let queues = [rule for rule in observation.effective if rule.queue]
      let queue_status: Outcome = if declared.merge_queue == .Absent {
        if queues.is_empty() { .Matched } else { .Drift }
      } else if ! queues.is_empty() { .Matched } else if observation.eligibility == .Personal { .Unsupported } else { .Drift }
      findings += [{resource: .MergeQueue, status: queue_status, detail: "effective rule membership"}]
      if queue_status == .Unsupported { gaps += ["merge_queue_unsupported_for_personal_owner"] }
      for check in declared.required_checks |> sort-by .context {
        var found = false
        # Unreadable classic protection may require the check too.
        var unknown = observation.protection_status != 200
        if observation.classic != null {
          for actual in observation.classic.checks {
            if actual.context == check.context {
              if actual.app_id == check.app_id { found = true }
              if actual.app_id == null { unknown = true }
            }
          }
        }
        for rule in observation.effective {
          if rule.checks != null {
            for actual in rule.checks.required_status_checks {
              if actual.context == check.context {
                if actual.integration_id == check.app_id { found = true }
                if actual.integration_id == null { unknown = true }
              }
            }
          }
        }
        let status: Outcome = if found { .Matched } else if unknown { .Unknown } else { .Drift }
        findings += [{resource: .RequiredChecks, status, detail: f"{check.context}:{check.app_id}"}]
      }
    }
  }
  let digest = observation_digest(observation, snapshot.owned)?
  let changes = if declared != null and snapshot.owned != null { intended(declared, snapshot.owned) } else { [] }
  Ok(Report(schema: .PlanV2, actor_scope: "read_only", policy_digest:, catalog_digest:,
    observation_digest: digest, captured_at: snapshot.captured_at, expires_at: snapshot.expires_at,
    policy: declared, observation:, owned: snapshot.owned, findings:, gaps: gaps |> sort() |> collect(), changes:))
}

## Bind both effective evidence and the independently listed owned ruleset.
export pure observation_digest(observation: queue.Observation, owned: Owned?) -> Result[Str, Error] {
  let text = json.encode({observation, owned})?
  Ok(hash.sha256(bytes.from_text(text)).hex())
}

type Order = {context: Str, app_id: Int}
pure check_order(check: Check) -> Order { Order(check.context, check.app_id) }

## Compute at most one mutation without touching inherited or classic rules.
export pure intended(policy: RepositoryPolicy, owned: Owned) -> List[Change] {
  return [] when policy.merge_queue == .Required and policy.queue_settings == null
  let checks = policy.required_checks |> sort-by(check_order) |> collect()
  let empty = policy.merge_queue == .Absent and checks.is_empty()
  if empty {
    return [] when owned.id == 0
    return [Change(operation: .Delete, id: owned.id, queue_settings: null, checks: [])]
  }
  if owned.id == 0 {
    return [Change(operation: .Create, id: null, queue_settings: policy.queue_settings, checks:)]
  }
  if owned.queue_settings == policy.queue_settings and owned.checks == checks and
    owned.checks_present == ! checks.is_empty() and (checks.is_empty() or owned.strict) {
    return []
  }
  [Change(operation: .Update, id: owned.id, queue_settings: policy.queue_settings, checks:)]
}

## Normalize only a ruleset with the exact owned target and managed rule kinds.
export pure owned_ruleset(raw: intent.Object) -> Result[Owned, Error] {
  fail "foreign repoctl ruleset target" unless intent.field(raw, "name") is "repoctl" and
    intent.field(raw, "target") is "branch" and intent.field(raw, "enforcement") is "active"
  let bypass = intent.field(raw, "bypass_actors").require(List[Any])?
  fail "foreign repoctl ruleset bypass actors" unless bypass.is_empty()
  let conditions = intent.field(raw, "conditions").require(intent.Object)?
  fail "foreign repoctl ruleset conditions" unless conditions.len() == 1
  let refs = intent.field(conditions, "ref_name").require(intent.Object)?
  fail "foreign repoctl ruleset conditions" unless refs.len() == 2 and
    intent.field(refs, "include").require(List[Str])? == ["~DEFAULT_BRANCH"] and
    intent.field(refs, "exclude").require(List[Str])?.is_empty()
  let id = intent.field(raw, "id").require(Int)?
  fail "invalid repoctl ruleset ID" when id <= 0
  let rules = intent.field(raw, "rules").require(List[intent.Object])?
  var desired_queue: queue.Settings? = null
  var checks: List[Check] = []
  var strict = false
  var seen_queue = false
  var seen_checks = false
  for rule in rules {
    let kind = intent.field(rule, "type").require(Str)?
    if kind == "merge_queue" {
      let parameters = intent.field(rule, "parameters").require(intent.Object)?
      fail "duplicate merge queue rule" when seen_queue
      desired_queue = parameters.require_exact(queue.Settings)?
      seen_queue = true
    } else if kind == "required_status_checks" {
      let parameters = intent.field(rule, "parameters").require(intent.Object)?
      fail "duplicate required checks rule" when seen_checks
      for field in parameters {
        fail "foreign required checks parameters" unless field.key in ["strict_required_status_checks_policy", "required_status_checks", "do_not_enforce_on_create"]
      }
      fail "foreign required checks parameters" when intent.field(parameters, "do_not_enforce_on_create") != null and
        ! (intent.field(parameters, "do_not_enforce_on_create") is false)
      strict = intent.field(parameters, "strict_required_status_checks_policy").require(Bool)?
      var seen: Set[Str] = set.empty()
      for check in intent.field(parameters, "required_status_checks").require(List[intent.Object])? {
        for field in check {
          fail "foreign required check fields" unless field.key in ["context", "integration_id"]
        }
        let context = intent.field(check, "context").require(Str)?
        let app_id = intent.field(check, "integration_id").require(Int)?
        fail "invalid owned required check" when context.trim() == "" or app_id <= 0
        let key = json.encode([context, f"{app_id}"])?
        fail "duplicate owned required check" when key in seen
        seen = seen.add(key)
        checks += [Check(context:, app_id:)]
      }
      seen_checks = true
    } else {
      fail f"foreign repoctl rule: {kind}"
    }
  }
  Ok(Owned(id:, queue_settings: desired_queue, checks: checks |> sort-by(check_order) |> collect(),
    checks_present: seen_checks, strict:))
}

## List repo-owned rulesets, then read the complete named ruleset before considering a write.
export proc observe_owned(client: github.Client, repository: Str) [net, time, error] -> Result[Owned, Error] {
  let route = f"repos/{repository}/rulesets"
  let listing = github.fetch_pages(client, [route + "?includes_parents=false&per_page=100"])?[0]
  fail "ruleset listing unavailable" when listing.status != 200 or listing.problem != null
  let rows = listing.value.require(List[intent.Object])?
  let matching = [row for row in rows if intent.field(row, "name") is "repoctl"]
  fail "multiple repoctl rulesets" when matching.len() > 1
  return Ok(Owned(id: 0, queue_settings: null, checks: [], checks_present: false, strict: false)) when matching.is_empty()
  let id = intent.field(matching[0], "id").require(Int)?
  fail "invalid repoctl ruleset ID" when id <= 0
  let reply = github.fetch(client, [f"{route}/{id}"])?[0]
  fail "repoctl ruleset unavailable" when reply.status != 200 or reply.problem != null
  let document = reply.value.require(intent.Object)?
  fail "foreign repoctl ruleset source" unless intent.field(document, "source_type") is "Repository" and
    intent.field(document, "source") == repository
  let owned = owned_ruleset(document)?
  fail "repoctl ruleset ID changed" unless owned.id == id
  Ok(owned)
}

## The exact body of a create or update; no bypass actors or unmanaged rules.
export pure body(change: Change) -> intent.Object {
  let rules: List[Any] = collect {
    if change.queue_settings != null {
      yield {type: "merge_queue", parameters: change.queue_settings}
    }
    if ! change.checks.is_empty() {
      yield {type: "required_status_checks", parameters: {strict_required_status_checks_policy: true,
        required_status_checks: [{context: c.context, integration_id: c.app_id} for c in change.checks]}}
    }
  }
  {name: "repoctl", target: "branch", enforcement: "active", bypass_actors: [],
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}, rules}
}

## Verify GitHub's effective view includes exactly the owned rules read back by ID.
export pure effective_matches(observation: queue.Observation, owned: Owned, deleted_id: Int?) -> Bool {
  guard observation.effective != null else { return false }
  if owned.id == 0 {
    guard deleted_id != null else { return true }
    return [rule for rule in observation.effective if rule.source.ruleset_id == deleted_id and
      rule.source.ruleset_source == observation.repository].is_empty()
  }
  var queues = 0
  var checks = 0
  for rule in observation.effective {
    continue unless rule.source.ruleset_id == owned.id and rule.source.ruleset_source == observation.repository
    if rule.queue {
      queues += 1
      return false when rule.settings != owned.queue_settings
    } else if rule.checks != null {
      checks += 1
      return false when rule.checks.strict_required_status_checks_policy != owned.strict
      let actual: List[Check] = collect {
        for check in rule.checks.required_status_checks {
          guard check.integration_id != null else { return false }
          yield Check(check.context, check.integration_id)
        }
      }
      return false when (actual |> sort-by(check_order) |> collect()) != owned.checks
    }
  }
  let expected_queue = if owned.queue_settings == null { 0 } else { 1 }
  let expected_checks = if owned.checks_present { 1 } else { 0 }
  queues == expected_queue and checks == expected_checks
}
