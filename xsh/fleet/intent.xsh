##! Fleet intent validation and semantic identity.

## An untyped structured-data object.
export type Object = Map[Str, Any]

## Tags that identify a repository's primary role.
export const primary_tags = ["app", "build", "cloudflare", "config", "data", "extension", "library", "system", "tool"]

## All accepted catalog tags, including the management exclusion marker.
export const tags = [
  "IGNORE",
  "app",
  "build",
  "c",
  "cloudflare",
  "config",
  "cpp",
  "crates-io",
  "data",
  "exempt-ci",
  "extension",
  "fork",
  "fork-diverged",
  "go",
  "javascript",
  "library",
  "linux",
  "macos",
  "npm",
  "pypi",
  "python",
  "rust",
  "shell",
  "swift",
  "system",
  "tool",
  "typescript",
  "xsh",
  "zig",
]

## Recognize scoped package and lockfile exceptions in catalog and policy checks.
export pure scoped_ignore(code: Str) -> Bool {
  if code.starts_with("laputa-rustix:manifest:") {
    let fields = code.split(":")
    return false unless fields.len() == 3
    let relative = fields[2]
    let parts = relative.split("/")
    return false when "." in parts or ".." in parts
    return rx"^(?:[A-Za-z0-9_.+-]+/)*Cargo\.toml$".matches(relative)
  }
  if code.starts_with("registry-sources:vendored:") {
    let parts = code.split(":")[-1].split("/")
    return false when "." in parts or ".." in parts
  }
  rx"^(?:(?:audit-upgrades:(?:pypi|npm|crates|go)|registry-sources:(?:git|path)):[A-Za-z0-9@_./+-]+|audit-banned:(?:transitive|direct):[A-Za-z0-9_.+-]+|(?:rust-project:lockfile|registry-sources:vendored):[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_.+-]+)*)$".matches(
    code,
  )
}

## Digest the canonical JSON representation of a structured value.
export pure fingerprint(value: Any) -> Result[Str, Error] {
  let wire = codec.encode("json", value)?
  Ok("sha256:" + hash.sha256(bytes.from_text(wire)).hex())
}

## Read an optional nested object, defaulting an absent key to an empty object.
export pure object_at(data: Object, key: Str) -> Result[Object, Error] {
  let empty: Object = {}
  let value = data.get(key) ?? empty
  value.require()
}

## Read a field, or null when absent.
export pure field(data: Object, key: Str) -> Any {
  data.get(key) ?? null
}

## Order strings lexicographically.
export pure sorted(values: List[Str]) -> List[Str] {
  values |> sort |> collect()
}

## Digest the semantic fleet intent without workspace settings or tag ordering.
export pure intent_revision(intent: Object) -> Result[Str, Error] {
  let repos = object_at(intent, "repos")?
  let overrides = object_at(intent, "overrides")?
  var normalized_repos: Object = {}
  for owner in repos {
    let entries = owner.value.require(Object)?
    var normalized: Object = {}
    for repo in entries {
      normalized = normalized.set(repo.key, sorted(repo.value.require()?))
    }

    normalized_repos = normalized_repos.set(owner.key, normalized)
  }

  var normalized_overrides: Object = {}
  for repo in overrides {
    var entry = repo.value.require(Object)?
    if "ignore" in entry {
      let ignore = entry.get("ignore")?
      entry = entry.set("ignore", sorted(ignore.require()?))
    }

    normalized_overrides = normalized_overrides.set(repo.key, entry)
  }

  fingerprint({
    repos: normalized_repos,
    overrides: normalized_overrides,
    archived: object_at(intent, "archived")?,
    policy: object_at(intent, "policy")?,
    campaigns: object_at(intent, "campaigns")?,
  })
}

## Check an object and optionally reject fields outside the supplied vocabulary.
export pure record(value: Any, where: Str, fields: List[Str]? = null) -> Result[Object, Error] {
  guard let data = value.require(Object) else { fail f"{where} must be an object" }
  if fields != null {
    let allowed = fields
    let unknown = [entry.key for entry in data if ! (entry.key in allowed)]
    fail f"{where}: unknown fields: {unknown.join(", ")}" unless unknown.is_empty()
  }

  Ok(data)
}

## Check a non-blank string.
export pure string(value: Any, where: Str) -> Result[Str, Error] {
  guard let text = value.require(Str) else { fail f"{where} must be a non-empty string" }
  fail f"{where} must be a non-empty string" when text.trim() == ""
  Ok(text)
}

## Check a distinct list of non-blank strings.
export pure strings(value: Any, where: Str) -> Result[List[Str], Error] {
  guard let entries = value.require(List[Any]) else { fail f"{where} must be an array" }
  let result = [string(item, where)? for item in entries]
  let unique = {item: true for item in result}
  fail f"{where} contains duplicates" when unique.len() != result.len()
  Ok(result)
}

## Check a non-blank string against the supplied vocabulary.
export pure choice(value: Any, allowed: List[Str], where: Str) -> Result[Str, Error] {
  let result = string(value, where)?
  fail f"{where} must be one of {sorted(allowed).join(", ")}" unless result in allowed
  Ok(result)
}

pure decision(value: Any, where: Str, pause: Bool) -> Result[Unit] {
  let keys = if pause { ["reason", "resume", "scope", "source"] } else { ["reason", "source"] }
  let data = record(value, where, keys)?
  for key in keys {
    let _ = string(field(data, key), f"{where}.{key}")?
  }

  Ok()
}

pure reconciliation(value: Any, where: Str) -> Result[Unit] {
  let review = record(value, where, ["sources", "unresolved", "conflict"])?
  let empty: List[Any] = []
  let raw = review.get("sources") ?? empty
  guard let sources = raw.require(List[Any]) else {
    fail f"{where} requires reviewed sources or an unresolved reason"
  }
  fail f"{where} requires reviewed sources or an unresolved reason" when sources.is_empty() and ! ("unresolved" in review)
  for item in sources {
    let source = record(item, f"{where}.sources", ["ref", "revision"])?
    for key in ["ref", "revision"] {
      let _ = string(field(source, key), f"{where}.sources.{key}")?
    }
  }

  if "unresolved" in review {
    let _ = string(field(review, "unresolved"), f"{where}.unresolved")?
  }

  if "conflict" in review {
    let conflict = record(field(review, "conflict"), f"{where}.conflict", ["code", "detail"])?
    fail f"{where}.conflict requires two sources" when sources.len() < 2
    for key in ["code", "detail"] {
      let _ = string(field(conflict, key), f"{where}.conflict.{key}")?
    }
  }

  Ok()
}

## What a prerequisite holds back: starting a campaign, or its reaching an evidence stage.
export enum Point { Start, Qualified, Adopted, Accepted }

## A campaign another one waits for, and what it holds back.
export type Prerequisite = {campaign: Str, before: Point}

const points = [Start, Qualified, Adopted, Accepted]

## The catalog's word for what a prerequisite holds back.
export pure point_name(point: Point) -> Str {
  match point {
    Start => "start"
    Qualified => "qualified"
    Adopted => "adopted"
    Accepted => "accepted"
  }
}

## The prerequisites a validated campaign records, earliest point first.
export pure prerequisites(campaign: Object) -> Result[List[Prerequisite], Error] {
  let recorded = object_at(campaign, "requires")?
  let found: List[Prerequisite] = collect {
    for before in points {
      continue unless point_name(before) in recorded
      for name in sorted(field(recorded, point_name(before)).require()?) { yield Prerequisite(campaign: name, before:) }
    }
  }
  Ok(found)
}

## Whether a campaign no longer holds back the ones that wait for it.
export pure is_accepted(campaign: Object) -> Bool {
  field(campaign, "disposition") is "completed" and field(campaign, "outcome") is "accepted"
}

pure validate_requires(name: Str, data: Object, campaigns: Object, finished: Bool) -> Result[List[Str], Error] {
  let where = f"campaigns.{name}"
  let empty: Object = {}
  let table = record(data.get("requires") ?? empty, f"{where}.requires", [point_name(point) for point in points])?
  for entry in table {
    fail f"{where}.requires.{entry.key} must not be empty" when strings(entry.value, f"{where}.requires.{entry.key}")?.is_empty()
  }

  let needed = [item.campaign for item in prerequisites(data)?]
  for dependency in needed {
    fail f"{where} has invalid prerequisite {dependency}" when dependency == name or ! (dependency in campaigns)
    fail f"{where} is accepted before its prerequisite {dependency}" when finished and ! is_accepted(
      record(field(campaigns, dependency), f"campaigns.{dependency}")?,
    )
  }

  fail f"{where}.requires names a campaign twice" when set.from(needed).to_list().len() != needed.len()
  Ok(needed)
}

pure validate_campaign(name: Str, value: Any, repositories: List[Str], campaigns: Object) -> Result[List[Str]] {
  let where = f"campaigns.{name}"
  fail f"invalid campaign ID {name}" unless rx"^[a-z0-9][a-z0-9._-]*$".matches(name)
  let data = record(
    value,
    where,
    [
      "repositories",
      "objective",
      "disposition",
      "plan",
      "next",
      "priority",
      "environment",
      "assignment",
      "requires",
      "pause",
      "outcome",
      "decision",
      "evidence",
      "scope",
      "reconciliation",
      "eras",
    ],
  )?
  let refs = strings(field(data, "repositories"), f"{where}.repositories")?
  let unknown = [repo for repo in refs if ! (repo in repositories)]
  fail f"{where} requires known repository IDs" when refs.is_empty() or ! unknown.is_empty()
  for key in ["objective", "plan", "scope"] {
    let _ = string(field(data, key), f"{where}.{key}")?
  }

  let state = choice(
    field(data, "disposition"),
    ["active", "cancelled", "completed", "paused", "proposed", "retired"],
    f"{where}.disposition",
  )?
  fail f"{where} cannot be active with an unresolved pause" when state == "active" and "pause" in data
  if state == "active" or "next" in data {
    let _ = string(field(data, "next"), f"{where}.next")?
  }

  if state == "paused" or "pause" in data {
    decision(field(data, "pause"), f"{where}.pause", true)
  }

  if state in ["completed", "retired", "cancelled"] or "decision" in data {
    decision(field(data, "decision"), f"{where}.decision", false)
  }

  let outcome = if state == "completed" or "outcome" in data {
    choice(field(data, "outcome"), ["accepted", "unmet"], f"{where}.outcome")?
  } else {
    ""
  }
  for key in ["environment", "assignment"] {
    if key in data {
      let _ = string(field(data, key), f"{where}.{key}")?
    }
  }

  if "reconciliation" in data {
    reconciliation(field(data, "reconciliation"), f"{where}.reconciliation")
  }

  if "priority" in data {
    let priority = field(data, "priority")
    fail f"{where}.priority must be an integer from 1 to 100" unless priority is Int
    fail f"{where}.priority must be an integer from 1 to 100" unless priority >= 1 and priority <= 100
  }

  if "eras" in data {
    guard let eras = field(data, "eras").require(List[Int]) else {
      fail f"{where}.eras must be distinct integers from 1 to 6"
    }
    let outside = [era for era in eras if era < 1 or era > 6]
    fail f"{where}.eras must be distinct integers from 1 to 6" when eras.is_empty() or ! outside.is_empty() or set.from(eras).to_list().len() != eras.len()
  }

  let requires = validate_requires(name, data, campaigns, outcome == "accepted")?
  let empty: List[Any] = []
  let raw = data.get("evidence") ?? empty
  guard let evidence = raw.require(List[Any]) else { fail f"{where}.evidence must be an array" }
  var accepted = false
  for item in evidence {
    let entry = record(item, f"{where}.evidence", ["stage", "source", "revision", "at", "detail", "gate"])?
    let stage = choice(
      field(entry, "stage"),
      ["accepted", "adopted", "implemented", "integrated", "published", "qualified"],
      f"{where}.evidence.stage",
    )?
    accepted = accepted or stage == "accepted"
    if "gate" in entry {
      let _ = choice(field(entry, "gate"), ["parity", "performance"], f"{where}.evidence.gate")?
      fail f"{where}.evidence.gate needs qualified or accepted evidence" unless stage in ["qualified", "accepted"]
    }

    for key in ["source", "revision"] {
      let _ = string(field(entry, key), f"{where}.evidence.{key}")?
    }

    if "at" in entry {
      let at = string(field(entry, "at"), f"{where}.evidence.at")?
      fail f"{where}.evidence.at must be an ISO 8601 timestamp with a timezone" unless rx"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}:?\d{2})$".matches(
        at,
      )
    }

    if "detail" in entry {
      let _ = string(field(entry, "detail"), f"{where}.evidence.detail")?
    }
  }

  fail f"{where} needs accepted evidence" when outcome == "accepted" and ! accepted
  Ok(requires)
}

## Check fleet archive records, repository policies and campaign prerequisites.
export pure validate_intent(parsed: Object, repositories: List[Str]) -> Result[Unit, Error] {
  let empty: Object = {}
  let archived = record(parsed.get("archived") ?? empty, "archived")?
  let policies = record(parsed.get("policy") ?? empty, "policy")?
  let campaigns = record(parsed.get("campaigns") ?? empty, "campaigns")?
  for repo in sorted(archived.keys() + policies.keys()) {
    fail f"unknown repository {repo}" unless repo in repositories
  }

  for repo in archived {
    fail f"archived.{repo.key} must be true" unless repo.value is true
  }

  for repo in policies {
    let where = f"policy.{repo.key}"
    let data = record(repo.value, where, ["standing", "pause", "management_exclusion", "tier"])?
    let standing = choice(
      field(data, "standing"),
      ["campaign-led", "continuous", "demand-driven", "scoped-hold", "unclassified"],
      f"{where}.standing",
    )?
    if "tier" in data {
      let tier = field(data, "tier")
      fail f"{where}.tier must be an integer from 1 to 4" unless tier is Int
      fail f"{where}.tier must be an integer from 1 to 4" unless tier >= 1 and tier <= 4
    }

    if standing == "scoped-hold" or "pause" in data {
      decision(field(data, "pause"), f"{where}.pause", true)
    }

    if "management_exclusion" in data {
      decision(field(data, "management_exclusion"), f"{where}.management_exclusion", false)
    }
  }

  var remaining: Map[Str, List[Str]] = {
    item.key: validate_campaign(item.key, item.value, repositories, campaigns)?
    for item in campaigns
  }
  while ! remaining.is_empty() {
    let leaves = {item.key: true for item in remaining if item.value.is_empty()}
    fail "campaign prerequisites contain a cycle" when leaves.is_empty()
    remaining = {
      item.key: [dep for dep in item.value if ! (dep in leaves)]
      for item in remaining
      if ! (item.key in leaves)
    }
  }

  Ok()
}
