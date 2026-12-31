##! Typed projection of fleet authority for the dashboard, limited to visible repositories.
use fleet.intent
use fleet_text as text

## A scoped hold and the condition that lifts it.
export type Pause = {scope: Str, reason: Str, source: Str, resume: Str}

## A catalogued repository with its resolved tier.
export type Repo = {
  name: Str,
  tier: Int,
  standing: Str,
  management: Str,
  archived: Bool,
  tags: List[Str],
  pause: Pause?,
  exclusion: Str,
}

## What the owner decided about a campaign.
export enum Disposition { Active, Proposed, Paused, Completed, Retired, Cancelled }

## Whether a completed campaign met its acceptance gates.
export enum Outcome { Met, Unmet }

## How far delivery evidence reaches.
export enum Stage { Implemented, Integrated, Qualified, Published, Adopted, Accepted }

## What a qualification compared with the reference it replaces.
export enum Gate { Parity, Performance }

## One recorded evidence stage and the exact revision that carries it.
export type Evidence = {stage: Stage, gate: Gate?, source: Str, revision: Str, at: Str, detail: Str}

## A campaign this one waits for, and the point it holds back.
export type Need = {campaign: Str, before: intent.Point, met: Bool}

## Why a readiness reason holds a campaign.
export enum Hold { Blocks, Coordinates, Unobserved, Closed }

## One reason from the readiness projection, classified by what clears it.
export type Reason = {code: Str, reference: Str, hold: Hold}

## A campaign as recorded, with the readiness that `fleet ready` derives from complete observations.
export type Campaign = {
  id: Str,
  repositories: List[Str],
  scope: Str,
  objective: Str,
  disposition: Disposition,
  outcome: Outcome?,
  plan: Str,
  next: Str,
  priority: Int?,
  environment: Str,
  assignment: Str,
  requires: List[Need],
  eras: List[Int],
  pause: Pause?,
  decision: Str,
  decision_source: Str,
  evidence: List[Evidence],
  ready: Bool,
  reasons: List[Reason],
  staffed_live: Bool,
  drifted: Bool,
  pulls: List[Str],
  unresolved: Str,
}

## One observation source and how much of it answered.
export type Source = {name: Str, complete: Bool, errors: Int, newest: Str}

## The fleet authority a dashboard may show.
export type Portfolio = {
  repositories: Map[Str, Repo],
  campaigns: List[Campaign],
  withheld: Bool,
  sources: List[Source],
  observed: Bool,
  as_of: Str,
  revision: Str,
}

## Shown for a prerequisite campaign this audience cannot see.
export const not_shown = "a prerequisite not shown"

## Dispositions in the order pages list them.
export const dispositions = [Active, Proposed, Paused, Completed, Retired, Cancelled]

## Evidence stages in delivery order.
export const stages = [Implemented, Integrated, Qualified, Published, Adopted, Accepted]

## The catalog's word for a disposition.
export pure disposition_name(value: Disposition) -> Str {
  match value {
    Active => "active"
    Proposed => "proposed"
    Paused => "paused"
    Completed => "completed"
    Retired => "retired"
    Cancelled => "cancelled"
  }
}

## The catalog's word for an evidence stage.
export pure stage_name(value: Stage) -> Str {
  match value {
    Implemented => "implemented"
    Integrated => "integrated"
    Qualified => "qualified"
    Published => "published"
    Adopted => "adopted"
    Accepted => "accepted"
  }
}

## Parse the catalog's word for a disposition.
export pure parse_disposition(raw: Str) -> Result[Disposition, Error] {
  let found = [item for item in dispositions if disposition_name(item) == raw]
  fail f"unknown campaign disposition {raw}" when found.is_empty()
  Ok(found[0])
}

## Parse the catalog's word for an evidence stage.
export pure parse_stage(raw: Str) -> Result[Stage, Error] {
  let found = [item for item in stages if stage_name(item) == raw]
  fail f"unknown evidence stage {raw}" when found.is_empty()
  Ok(found[0])
}

## The catalog's word for a qualification gate.
export pure gate_name(value: Gate) -> Str {
  match value {
    Parity => "parity"
    Performance => "performance"
  }
}

pure parse_gate(raw: Str) -> Result[Gate?, Error] {
  match raw {
    "" => Ok(null)
    "parity" => Ok(.Parity)
    "performance" => Ok(.Performance)
    else => {
      fail f"unknown evidence gate {raw}"
    }
  }
}

pure needs(row: intent.Object, listed: Set[Str]) -> Result[List[Need], Error] {
  let waiting = [string(item, "campaign") for item in objects(row, "waits")?]
  Ok([
    Need(
      campaign: if item.campaign in listed { item.campaign } else { not_shown },
      before: item.before,
      met: item.campaign not in waiting,
    )
    for item in intent.prerequisites(row)?
  ])
}

pure parse_outcome(raw: Str) -> Result[Outcome?, Error] {
  match raw {
    "" => Ok(null)
    "accepted" => Ok(.Met)
    "unmet" => Ok(.Unmet)
    else => {
      fail f"unknown campaign outcome {raw}"
    }
  }
}

pure is_ready(raw: Str) -> Result[Bool, Error] {
  return Ok(true) when raw == "ready"
  let _ = hold(raw)?
  Ok(false)
}

pure is_staffed(raw: Str) -> Result[Bool, Error] {
  fail f"unknown campaign liveness {raw}" unless raw in ["active", "unknown"]
  Ok(raw == "active")
}

pure string(row: intent.Object, key: Str) -> Str { intent.field(row, key).require(Str) ?? "" }

pure pause(value: Any, rule: text.Visibility) -> Pause? {
  guard let row = value.require(intent.Object) else { return null }
  Pause(
    scope: text.redact(string(row, "scope"), rule),
    reason: text.redact(string(row, "reason"), rule),
    source: text.redact(string(row, "source"), rule),
    resume: text.redact(string(row, "resume"), rule),
  )
}

## Classify a readiness code: a real blocker, coordination to do first, or a missing observation.
export pure hold(code: Str) -> Result[Hold, Error] {
  match code {
    "investment_excluded" | "management_excluded" | "scope_review_required" | "dependency_blocked" | "environment_required" | "decision_needed" => Ok(
      .Blocks,
    )
    "coordinate_assignment" | "coordinate_agent" | "coordinate_pull_request" => Ok(.Coordinates)
    "repository_unverified" | "source_review_required" => Ok(.Unobserved)
    "paused" | "completed" | "retired" | "cancelled" => Ok(.Closed)
    else => {
      fail f"unknown readiness code {code}"
    }
  }
}

pure repository(row: intent.Object, rule: text.Visibility) -> Result[Repo, Error] {
  let exclusion = intent.object_at(row, "management_exclusion")?
  Ok(
    Repo(
      name: string(row, "id"),
      tier: intent.field(row, "tier").require()?,
      standing: string(row, "standing"),
      management: string(row, "management"),
      archived: intent.field(row, "archived") is true or intent.field(row, "recorded_archived") is true,
      tags: intent.field(row, "tags").require()?,
      pause: pause(intent.field(row, "pause"), rule),
      exclusion: text.redact(string(exclusion, "reason"), rule),
    ),
  )
}

pure objects(row: intent.Object, key: Str) -> Result[List[intent.Object], Error] {
  let empty: List[intent.Object] = []
  (row.get(key) ?? empty).require()
}

pure names(row: intent.Object, key: Str) -> Result[List[Str], Error] {
  let empty: List[Str] = []
  (row.get(key) ?? empty).require()
}

pure campaign(row: intent.Object, rule: text.Visibility, listed: Set[Str], observed: Bool) -> Result[Campaign, Error] {
  let no_eras: List[Int] = []
  let decided = parse_disposition(string(row, "disposition"))?
  let decision = intent.object_at(row, "decision")?
  let review = intent.object_at(row, "reconciliation")?
  let conflict = intent.object_at(review, "conflict")?
  let evidence: List[Evidence] = collect {
    for item in objects(row, "evidence")? {
      yield Evidence(
        stage: parse_stage(string(item, "stage"))?,
        gate: parse_gate(string(item, "gate"))?,
        source: text.redact(string(item, "source"), rule),
        revision: string(item, "revision"),
        at: string(item, "at"),
        detail: text.redact(string(item, "detail"), rule),
      )
    }
  }
  let holds: List[Reason] = collect {
    for item in objects(row, "reasons")? {
      let code = string(item, "code")
      let raw = string(item, "ref")
      let reference = if code == "dependency_blocked" and raw not in listed {
        not_shown
      } else {
        text.redact(raw, rule)
      }
      let unseen = code == "environment_required" and ! observed
      yield Reason(code:, reference:, hold: if unseen { .Unobserved } else { hold(code)? })
    }

    if ! observed and decided == .Active {
      yield Reason(code: "work_unobserved", reference: "", hold: .Unobserved)
    }
  }
  let detail = string(conflict, "detail")
  Ok(
    Campaign(
      id: string(row, "id"),
      repositories: names(row, "repositories")?,
      scope: text.redact(string(row, "scope"), rule),
      objective: text.redact(string(row, "objective"), rule),
      disposition: decided,
      outcome: parse_outcome(string(row, "outcome"))?,
      plan: text.redact(string(row, "plan"), rule),
      next: text.redact(string(row, "next"), rule),
      priority: intent.field(row, "priority").require()?,
      environment: text.redact(string(row, "environment"), rule),
      assignment: text.redact(string(row, "assignment"), rule),
      requires: needs(row, listed)?,
      eras: (row.get("eras") ?? no_eras).require()?,
      pause: pause(intent.field(row, "pause"), rule),
      decision: text.redact(string(decision, "reason"), rule),
      decision_source: text.redact(string(decision, "source"), rule),
      evidence:,
      ready: observed and is_ready(string(row, "readiness"))?,
      reasons: holds,
      staffed_live: is_staffed(string(row, "liveness"))?,
      drifted: ! objects(row, "source_drift")?.is_empty(),
      pulls: [text.redact(url, rule) for url in names(row, "overlapping_pull_requests")?],
      unresolved: text.redact(if detail != "" { detail } else { string(review, "unresolved") }, rule),
    ),
  )
}

pure items(results: intent.Object, view: Str) -> Result[List[intent.Object], Error] {
  objects(intent.object_at(results, view)?, "items")
}

## Project a fleet snapshot response, dropping repositories and campaigns that are not wholly visible.
export pure build(response: intent.Object, shown: Set[Str], observed: Bool) -> Result[Portfolio, Error] {
  let results = intent.object_at(response, "results")?
  let rows = items(results, "repositories")?
  let rule = text.visibility(shown.to_list(), [string(row, "id") for row in rows])
  let repositories: Map[Str, Repo] = {
    [string(row, "id")]: repository(row, rule)?
    for row in rows
    if string(row, "id") in shown
  }
  let recorded = items(results, "campaigns")?
  let allowed = [
    row
    for row in recorded
    if [name for name in names(row, "repositories")? if name not in repositories].is_empty()
  ]
  let listed = set.from([string(row, "id") for row in allowed])
  # Observation errors on hidden repositories and campaigns must not change a visible count.
  let withheld = set.from([string(row, "id") for row in recorded if string(row, "id") not in listed])
  let sources: List[Source] = collect {
    for {key, value} in intent.object_at(response, "sources")? {
      let row = value.require(intent.Object)?
      let observations = intent.sorted(names(row, "observations")?)
      let gaps = [
        entry.key
        for entry in intent.object_at(row, "errors")?
        if entry.key not in withheld and ("/" not in entry.key or entry.key in repositories)
      ].len()
      let whole = intent.field(row, "complete") is true
      yield Source(
        name: key,
        complete: whole or (gaps == 0 and ! intent.object_at(row, "errors")?.is_empty()),
        errors: gaps,
        newest: if observations.is_empty() { "" } else { observations[-1] },
      )
    }
  }
  Ok(
    Portfolio(
      repositories:,
      campaigns: [campaign(row, rule, listed, observed)? for row in allowed],
      withheld: allowed.len() != recorded.len(),
      sources:,
      observed:,
      as_of: string(response, "as_of"),
      revision: string(response, "intent_revision"),
    ),
  )
}

## The highest-investment tier among a campaign's repositories, as a number from 1 to 4.
export pure tiers(campaign: Campaign, data: Portfolio) -> List[Int] {
  let found = [entry.value.tier for entry in data.repositories if entry.key in campaign.repositories]
  [tier for tier in [1, 2, 3, 4] if tier in found]
}

## Reasons of one class.
export pure reasons(campaign: Campaign, kind: Hold) -> List[Reason] {
  [reason for reason in campaign.reasons if reason.hold == kind]
}

## Whether the owner has neither finished nor dropped the campaign.
export pure open(campaign: Campaign) -> Bool {
  campaign.disposition == .Active or campaign.disposition == .Proposed or campaign.disposition == .Paused
}

## Whether a repository follows an upstream whose own tooling isn't the fleet's to port.
export pure upstream(data: Portfolio, name: Str) -> Bool {
  if let Ok(repo) = data.repositories.get(name) { "fork" in repo.tags } else { false }
}

## Whether the campaign waits on something other than coordination or a missing observation.
export pure blocked(campaign: Campaign) -> Bool {
  campaign.disposition == .Active and ! reasons(campaign, .Blocks).is_empty()
}

## Whether missing or stale observations are the only thing holding an active campaign.
export pure unobserved_only(campaign: Campaign) -> Bool {
  campaign.disposition == .Active and ! campaign.reasons.is_empty() and reasons(campaign, .Unobserved).len() == campaign.reasons.len()
}

## Recorded evidence stages in delivery order; a stage absent here is unrecorded, not failed.
export pure recorded_stages(campaign: Campaign) -> List[Stage] {
  let found = [item.stage for item in campaign.evidence]
  [stage for stage in stages if stage in found]
}

## Whether delivery evidence exists without recorded adoption or acceptance in an open campaign.
export pure awaiting_adoption(campaign: Campaign) -> Bool {
  let found = recorded_stages(campaign)
  (campaign.disposition == .Active or campaign.disposition == .Paused) and ! found.is_empty() and Adopted not in found and Accepted not in found
}

## Something several campaigns wait for.
export type Prerequisite = {kind: Str, reference: Str, campaigns: List[Str]}

## Blocking references ordered by how many active campaigns each holds, then by name.
export pure prerequisites(data: Portfolio) -> List[Prerequisite] {
  var held: Map[Str, Prerequisite] = {}
  for row in data.campaigns {
    continue unless row.disposition == .Active
    for reason in reasons(row, .Blocks) {
      continue when reason.code == "investment_excluded"
      let key = reason.code + "\u{1}" + reason.reference
      let current = held.get(key) ?? Prerequisite(kind: reason.code, reference: reason.reference, campaigns: [])
      held = held.set(key, {...current, campaigns: [@current.campaigns, row.id]})
    }
  }

  held.values() |> sort-by { {a_count: -.campaigns.len(), b_name: .reference} } |> collect()
}
