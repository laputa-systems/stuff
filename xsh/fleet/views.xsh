##! Pure fleet selection and snapshot projections.

use intent

## Fleet request wire schema.
export const schema = "stuff.fleet.request.v1"

## Fleet response wire schema.
export const response = "stuff.fleet.response.v1"

## Core fleet views, in human display order.
export const views = ["brief", "repositories", "campaigns", "ready", "blockers", "conflicts", "status"]

## Planning views that do not require remote observations.
export const extra_views = ["dependencies", "upgrades"]

## A validated snapshot selection.
export type Snapshot = {
  repositories: List[Str],
  views: List[Str],
  freshness: Str,
  offset: Int,
  limit: Int?,
  tiers: List[Int],
}

## Project catalog intent into repository inventory rows.
export pure inventory(data: intent.Object) -> Result[Map[Str, intent.Object], Error] {
  let repos = intent.object_at(data, "repos")?
  let overrides = intent.object_at(data, "overrides")?
  let folded = {[item.key.lower()]: item.value for item in overrides}
  let policies = intent.object_at(data, "policy")?
  let archived = intent.object_at(data, "archived")?
  var rows: Map[Str, intent.Object] = {}
  for owner in repos {
    let entries = owner.value.require(intent.Object)?
    for entry in entries {
      let name = f"{owner.key}/{entry.key}"
      let tags = entry.value.require(List[Str])?
      let policy = intent.object_at(policies, name)?
      let management = if "IGNORE" in tags { "ignored" } else if ! tags.is_empty() { "managed" } else { "pending" }
      let standing = if "build" in tags and management == "managed" { "continuous" } else { "unclassified" }
      var options = intent.object_at(folded, name.lower())?
      for key in ["reason", "ignore_reason"] {
        if let Ok(value) = options.get(key) { options = options.set(key, value.require(Str)?.trim()) }
      }

      let row: intent.Object = {
        id: name,
        management: management,
        recorded_archived: name in archived,
        tags: intent.sorted([tag for tag in tags if tag != "IGNORE"]),
        standing: policy.get("standing") ?? standing,
        tier: if management != "managed" or name in archived { 4 } else { policy.get("tier") ?? 4 },
        pause: intent.field(policy, "pause"),
        overrides: options,
      }
      let item = if management == "ignored" and "management_exclusion" in policy {
        row.set("management_exclusion", policy.get("management_exclusion")?)
      } else {
        row
      }
      rows = rows.set(name, item)
    }
  }

  Ok(rows)
}

## Validate snapshot options, resolve IDs, and intersect inventory filters.
export pure normalize_snapshot(request: intent.Object, repos: Map[Str, intent.Object]) -> Result[Snapshot, Error] {
  let _ = intent.record(request, "snapshot", ["schema", "op", "select", "views", "freshness", "limit", "offset"])?
  let empty: intent.Object = {}
  let selection = intent.record(
    request.get("select") ?? empty,
    "select",
    ["inventory", "repos", "owners", "tags", "tiers"],
  )?
  let raw_kind = selection.get("inventory") ?? "all"
  let kinds = ["all", "managed", "ignored", "pending", "archived"]
  guard let kind = raw_kind.require(Str) else { fail "invalid inventory selector" }
  fail "invalid inventory selector" unless kind in kinds
  let by_id = {[repo.lower()]: repo for repo in repos.keys()}
  let empty_list: List[Str] = []
  let ids = intent.strings(selection.get("repos") ?? empty_list, "select.repos")?
  let requested = [name.lower() for name in ids]
  for name in requested {
    fail "select.repos contains an unknown repository ID" unless name in by_id
  }

  let raw_owners = intent.strings(selection.get("owners") ?? empty_list, "select.owners")?
  let owners = [owner.lower() for owner in raw_owners]
  let tags = intent.strings(selection.get("tags") ?? empty_list, "select.tags")?
  let empty_tiers: List[Int] = []
  let raw_tiers = selection.get("tiers") ?? empty_tiers
  guard let tiers = raw_tiers.require(List[Int]) else { fail "select.tiers must be an array of integers from 1 to 4" }
  fail "select.tiers must be distinct integers from 1 to 4" when ! [tier for tier in tiers if tier < 1 or tier > 4].is_empty() or {tier: true for tier in tiers}.len() != tiers.len()
  var selected = []
  for item in by_id {
    let repo = item.value
    let row = repos.get(repo)?
    let archived = intent.field(row, "recorded_archived") is true
    let management = intent.field(row, "management").require(Str)?
    let owner = item.key.split("/")[0]
    let row_tags = intent.field(row, "tags").require(List[Str])?
    let missing = [tag for tag in tags if ! (tag in row_tags)]
    if (kind == "all" or (kind == "archived" and archived) or (kind == management and ! archived))
      and (requested.is_empty() or item.key in requested)
      and (owners.is_empty() or owner in owners)
      and missing.is_empty()
      and (tiers.is_empty() or intent.field(row, "tier").require(Int)? in tiers) {
      selected = [@selected, repo]
    }
  }

  let names = intent.strings(request.get("views") ?? ["brief"], "views")?
  let allowed = views + extra_views
  let unsupported = [name for name in names if ! (name in allowed)]
  fail "views must name one or more supported views" when names.is_empty() or ! unsupported.is_empty()
  let raw_freshness = request.get("freshness") ?? "cached"
  guard let freshness = raw_freshness.require(Str) else { fail "invalid freshness" }
  fail "invalid freshness" unless freshness in ["refresh", "cached", "offline"]
  let raw_offset = request.get("offset") ?? 0
  let raw_limit = intent.field(request, "limit")
  let pagination_error = "offset must be nonnegative and limit must be positive"
  guard let offset = raw_offset.require(Int) else { fail pagination_error }
  guard let limit = raw_limit.require(Int?) else { fail pagination_error }
  fail pagination_error when offset < 0 or (limit != null and limit < 1)
  Ok(Snapshot(repositories: selected, views: names, freshness:, offset:, limit:, tiers:))
}

## Return campaigns that involve one or more selected repositories.
export pure relevant_campaigns(data: intent.Object, selected: List[Str]) -> Result[Map[Str, intent.Object], Error] {
  let raw = intent.object_at(data, "campaigns")?
  var relevant: Map[Str, intent.Object] = {}
  for item in raw {
    let entry = item.value.require(intent.Object)?
    let repos = intent.field(entry, "repositories").require(List[Str])?
    if ! [repo for repo in repos if repo in selected].is_empty() {
      relevant = relevant.set(item.key, entry)
    }
  }

  Ok(relevant)
}

type Reason = {code: Str, ref: Str}

pure reason(code: Str, ref: Str) -> Reason {
  {code, ref}
}

pure campaign(
  name: Str,
  row: intent.Object,
  all_campaigns: intent.Object,
  repos: Map[Str, intent.Object],
  selected: List[Str],
  facts: intent.Object,
  conflicted: Bool,
) -> Result[intent.Object] {
  let environments = intent.object_at(facts, "environments")?
  let empty: List[Str] = []
  let empty_drift: List[intent.Object] = []
  let active = name in (facts.get("active_agents") ?? empty).require(List[Str])?
  let drift = (intent.object_at(facts, "source_drift")?.get(name) ?? empty_drift).require(List[intent.Object])?
  let prs = (intent.object_at(facts, "campaign_prs")?.get(name) ?? empty).require(List[Str])?
  let state = intent.field(row, "disposition").require(Str)?
  let objective = intent.field(row, "objective").require(Str) ?? ""
  let eligible = [
    repo for repo in intent.field(row, "repositories").require(List[Str])?
    if intent.field(repos.get(repo)?, "tier") is 1
      or (intent.field(repos.get(repo)?, "tier") is 2 and objective.trim() != "")
  ]
  let selected_eligible = [repo for repo in eligible if repo in selected]
  let pending = [repo for repo in intent.field(row, "repositories").require(List[Str])? if intent.field(repos.get(repo)?, "management") is "pending"]
  let environment = intent.field(row, "environment").require(Str?)?
  let environment_blocked = environment != null and ! (intent.field(environments, environment) is true)
  let waits: List[intent.Prerequisite] = [
    item
    for item in intent.prerequisites(row)?
    if state in ["active", "paused", "proposed"] and ! intent.is_accepted(intent.object_at(all_campaigns, item.campaign)?)
  ]
  var reasons: List[Reason] = []
  if state == "active" {
    if selected_eligible.is_empty() { reasons = reasons + [reason("investment_excluded", name)] }
    reasons = reasons + [reason("management_excluded", repo) for repo in pending]
    for repo in eligible {
      let info = repos.get(repo)?
      let archived = intent.field(info, "archived")
      let code = if ! (intent.field(info, "management") is "managed") or archived is true {
        "management_excluded"
      } else if ! (intent.field(info, "pause") is null) {
        "scope_review_required"
      } else if archived is null {
        "repository_unverified"
      } else {
        ""
      }
      if code != "" {
        reasons = reasons + [reason(code, repo)]
      }
    }

    reasons = reasons + [reason("dependency_blocked", item.campaign) for item in waits if item.before == .Start]

    if environment != null and environment_blocked {
      reasons = reasons + [reason("environment_required", environment)]
    }

    if conflicted {
      reasons = reasons + [reason("decision_needed", name)]
    }

    if ! drift.is_empty() {
      reasons = reasons + [reason("source_review_required", name)]
    }

    let assignment = intent.field(row, "assignment").require(Str?)?
    if assignment != null {
      reasons = reasons + [reason("coordinate_assignment", assignment)]
    }

    if active {
      reasons = reasons + [reason("coordinate_agent", name)]
    }

    reasons = reasons + [reason("coordinate_pull_request", url) for url in prs]
  } else {
    let code = if state == "proposed" { "decision_needed" } else { state }
    reasons = [reason(code, name)]
    if environment != null and state == "proposed" and environment_blocked {
      reasons = reasons + [reason("environment_required", environment)]
    }
  }

  let readiness = if reasons.is_empty() { "ready" } else { reasons[0].code }
  Ok(
    row.set("id", name)
      .set("eligible_repositories", selected_eligible)
      .set("readiness", readiness)
      .set("reasons", reasons)
      .set("waits", [{campaign: item.campaign, before: intent.point_name(item.before)} for item in waits])
      .set("liveness", if active { "active" } else { "unknown" })
      .set("source_drift", drift)
      .set("overlapping_pull_requests", prs),
  )
}

pure repository(row: intent.Object, observation: intent.Object, git: intent.Object?) -> Result[intent.Object] {
  let archived: Bool? = if intent.field(row, "recorded_archived") is true {
    true
  } else {
    intent.field(observation, "archived").require()?
  }
  let management = intent.field(row, "management").require(Str)?
  let standing = intent.field(row, "standing").require(Str)?
  let readiness = if archived is true {
    "archived"
  } else if management != "managed" {
    management
  } else if standing == "scoped-hold" {
    "paused"
  } else if standing == "continuous" {
    "continuous_without_task"
  } else if standing == "demand-driven" {
    "demand_driven_without_task"
  } else if standing == "campaign-led" {
    "campaign_led"
  } else {
    "unknown"
  }
  let metadata_state = if "management_exclusion" in row {
    "excluded"
  } else if ! (intent.field(observation, "archived") is null) {
    "observed"
  } else if git != null {
    "git_only"
  } else if ! (intent.field(observation, "error") is null) and ! (intent.field(observation, "error") is "") {
    "access_error"
  } else {
    "unknown"
  }
  Ok(
    row.set("archived", archived)
      .set("private", intent.field(observation, "private"))
      .set(
        "head",
        if let Ok(head) = intent.field(observation, "sha").require(Str) {
          if head != "" { head } else { intent.field(git ?? {}, "sha") }
        } else {
          intent.field(git ?? {}, "sha")
        },
      )
      .set("metadata_state", metadata_state)
      .set("head_committed_at", intent.field(observation, "committed_at"))
      .set("observed_at", intent.field(observation, "observed_at"))
      .set("age_seconds", intent.field(observation, "age_seconds"))
      .set("readiness", readiness),
  )
}

pure counts(rows: List[intent.Object], key: Str) -> Result[Map[Str, Int]] {
  var result: Map[Str, Int] = {}
  for row in rows {
    let value = intent.field(row, key).require(Str)?
    result = result.set(value, (result.get(value) ?? 0) + 1)
  }

  Ok(result)
}

pure facts_rows(facts: intent.Object, key: Str) -> Result[List[intent.Object]] {
  let empty: List[intent.Object] = []
  let value = facts.get(key) ?? empty
  value.require()
}

pure page(rows: List[intent.Object], request: Snapshot) -> intent.Object {
  let start = if request.offset < rows.len() { request.offset } else { rows.len() }
  let remaining = rows.len() - start
  let size = request.limit ?? remaining
  let count = if size < remaining { size } else { remaining }
  let end = start + count
  let next: Int? = if end < rows.len() { end } else { null }
  {items: rows[start..end], total: rows.len(), next_offset: next}
}

## Build a deterministic response from intent, a normalized request and explicit observations.
export pure project(
  data: intent.Object,
  revision: Str,
  facts: intent.Object,
  request: Snapshot,
  as_of: Str,
) -> Result[intent.Object, Error] {
  let metadata = intent.object_at(facts, "metadata")?
  let availability = intent.object_at(facts, "git_availability")?
  let inventory_rows = inventory(data)?
  let repos = {
    item.key: repository(
      item.value,
      intent.object_at(metadata, item.key)?,
      if item.key in availability {
        intent.object_at(availability, item.key)?
      } else {
        null
      },
    )?
    for item in inventory_rows
  }
  let selected = request.repositories
  let campaigns = intent.object_at(data, "campaigns")?
  let touching = relevant_campaigns(data, selected)?
  let relevant = touching
  let conflicts = facts_rows(facts, "conflicts")?
  let reported = [
    row
    for row in conflicts
    if (intent.field(row, "campaign").require(Str) ?? "") in relevant
      or (intent.field(row, "repository").require(Str) ?? "") in selected
  ]
  let disagreements: List[intent.Object] = [
    {code: "archive_disagreement", repository: name, sources: ["catalog", "github.metadata"]}
    for name in selected
    if intent.field(repos.get(name)?, "recorded_archived") is true
      and intent.field(intent.object_at(metadata, name)?, "archived") is false
  ]
  let ordered = reported + disagreements |> sort-by { |row|
    {
      a_repository: intent.field(row, "repository").require(Str) ?? "",
      b_campaign: intent.field(row, "campaign").require(Str) ?? "",
      c_code: intent.field(row, "code").require(Str) ?? "",
      d_fingerprint: fingerprint_for_sort(row),
    }
  } |> collect()
  let conflicted = [intent.field(row, "campaign").require(Str) ?? "" for row in ordered]
  let entries = [item for item in relevant]
  let order = entries |> sort-by {
    {a_priority: intent.field(.value, "priority").require(Int) ?? 100, b_name: .key}
  } |> collect()
  let campaign_rows = [
    campaign(item.key, item.value, campaigns, repos, selected, facts, item.key in conflicted)?
    for item in order
  ]
  let ready = [
    row.set("repositories", intent.field(row, "eligible_repositories"))
    for row in campaign_rows
    if intent.field(row, "readiness") is "ready"
  ]
  let blockers = [
    row
    for row in campaign_rows
    if intent.field(row, "disposition") is "active" or intent.field(row, "disposition") is "proposed"
    if ! (intent.field(row, "readiness") is "ready")
  ]
  let repo_rows = [repos.get(name)? for name in selected]
  let ready_ids = [intent.field(row, "id").require(Str)? for row in ready]
  let brief: intent.Object = {
    repositories: counts(repo_rows, "readiness")?,
    management: counts(repo_rows, "management")?,
    standing: counts(repo_rows, "standing")?,
    campaigns: counts(campaign_rows, "disposition")?,
    ready: ready_ids[0..if ready_ids.len() < 5 { ready_ids.len() } else { 5 }],
    blocked: blockers.len(),
    conflicts: ordered.len(),
    staffed: [
      intent.field(row, "id").require(Str)?
      for row in campaign_rows
      if ! (intent.field(row, "assignment") is null) or intent.field(row, "liveness") is "active"
    ],
  }
  let lists: Map[Str, List[intent.Object]] = {
    repositories: repo_rows,
    campaigns: campaign_rows,
    ready: ready,
    blockers: blockers,
    conflicts: ordered,
    status: facts_rows(facts, "status")?,
    dependencies: facts_rows(facts, "dependencies")?,
    upgrades: facts_rows(facts, "upgrades")?,
  }
  let results: Map[Str, intent.Object] = {
    name: if name == "brief" { brief } else { page(lists.get(name)?, request) }
    for name in request.views
  }
  let sources = intent.object_at(facts, "sources")?
  let empty: List[Str] = []
  let observations = intent.sorted(
    [
      at
      for item in sources
      for at in (item.value.require(intent.Object)?.get("observations") ?? empty).require(List[Str])?
    ],
  )
  let observation_window = if observations.is_empty() {
    null
  } else {
    {oldest: observations[0], newest: observations[-1]}
  }
  let snapshot_id = intent.fingerprint({
    intent_revision: revision,
    repositories: selected,
    views: intent.sorted(request.views),
    freshness: request.freshness,
    offset: request.offset,
    limit: request.limit,
    as_of: as_of,
    facts,
  })?
  Ok({
    schema: response,
    op: "snapshot",
    intent_revision: revision,
    snapshot_id: snapshot_id,
    as_of: as_of,
    observation_window: observation_window,
    sources: sources,
    results: results,
  })
}

pure fingerprint_for_sort(row: intent.Object) -> Str {
  intent.fingerprint(row) ?? ""
}
