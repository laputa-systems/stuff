##! Read-only comparison of declared queue policy and observed effective rules.
use fleet.intent
use queue
use settings

## The policy file format this reader accepts.
export enum PolicySchema: Str { PolicyV1 = "stuff.repoctl.policy.v1" }
## The snapshot file format this reader accepts.
export enum SnapshotSchema: Str { SnapshotV1 = "stuff.repoctl.snapshot.v1" }
enum PlanSchema: Str { PlanV1 = "stuff.repoctl.plan.v1" }
enum Profile: Str { Ordinary = "ordinary", Mirror = "mirror", Release = "release" }
enum Queue: Str { Required = "required" }
enum Scope: Str { MergeQueue = "merge_queue", RequiredChecks = "required_checks" }
## How one declared setting compares with the effective rules.
export enum Outcome: Str { Matched = "matched", Drift = "drift", Unknown = "unknown", Unsupported = "unsupported" }
type Check = {context: Str, app_id: Int}
type Exception = {scope: Scope, reason: Str, evidence: Str, owner_decision: Str, review_before: Int, removal_condition: Str}
## The intentionally narrow policy covers queue membership and named required checks only.
export type RepositoryPolicy = {
  id: Int, profile: Profile, merge_queue: Queue, required_checks: List[Check], exceptions: List[Exception],
}
## Every policy is keyed by the existing fleet catalog identity.
export type Policy = {schema: PolicySchema, repositories: Map[RepositoryPolicy]}
## Offline input is normalized observer output, not an authorization or a signed attestation.
export type Snapshot = {schema: SnapshotSchema, captured_at: Int, expires_at: Int, observation: queue.Observation}
type Finding = {resource: Scope, status: Outcome, detail: Str}
## A plan reports evidence and gaps; it contains no write instructions.
export type Report = {
  schema: PlanSchema, actor_scope: Str, policy_digest: Str, catalog_digest: Str, observation_digest: Str,
  captured_at: Int, expires_at: Int, policy: RepositoryPolicy?, observation: queue.Observation,
  findings: List[Finding], gaps: List[Str],
}

## Validate all declarations, including exceptions for repositories not selected in this run.
export pure validate(policy: Policy, inventory: Map[intent.Object], now: Int) -> Result[Unit, Error] {
  var ids: Set[Str] = set.empty()
  for row in policy.repositories {
    fail "policy identity is outside the catalog" unless row.key in inventory
    let value = row.value
    fail "invalid repository ID" when value.id <= 0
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
    gaps += ["desired_queue_parameters_unspecified"]
    for exception in declared.exceptions {
      gaps += [f"exception_requires_review:{exception.scope}"]
    }
    if observation.effective != null {
      let queues = [rule for rule in observation.effective if rule.queue]
      let queue_status: Outcome = if ! queues.is_empty() { .Matched } else if observation.eligibility == .Personal { .Unsupported } else { .Drift }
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
  let digest = hash.sha256(bytes.from_text(json.encode(observation)?)).hex()
  Ok(Report(schema: .PlanV1, actor_scope: "read_only", policy_digest:, catalog_digest:,
    observation_digest: digest, captured_at: snapshot.captured_at, expires_at: snapshot.expires_at,
    policy: declared, observation:, findings:, gaps: gaps |> sort() |> collect()))
}
