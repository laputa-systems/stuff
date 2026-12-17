##! Prioritize dependency security, repair, migration, and upgrade actions.
use casefold
use dependency_insights as insights
use dependency_migrations as migrations

## Priority class of a dependency action.
export enum ActionKind {
    Security,
    Unreadable,
    Lockfile,
    Tooling,
    Migrate,
    Routine,
}

## A user-facing dependency action with its supporting evidence.
export type Action = {
  kind: ActionKind,
  subject: Str,
  purl: Str?,
  change: Str,
  reason: Str,
  repositories: List[Str],
  step: Str,
  command: Str?,
  details: List[Str],
  blocked: Bool,
}

pure ordered(values: Set[Str]) -> List[Str] {
  var result = []
  for value in values {
    var index = 0
    while index < result.len() and casefold.fold(result[index]) <= casefold.fold(value) { index += 1 }
    result = [@result[..index], value, @result[index..]]
  }

  result
}

pure repositories(rows: List[insights.Outdated]) -> List[Str] {
  var found: Set[Str] = set.empty()
  for row in rows { for usage in row.uses { for repo in usage.repositories { found = found.add(repo) } } }
  ordered(found)
}

pure rank(kind: ActionKind) -> Int {
  match kind {
    Security => 0
    Unreadable => 1
    Lockfile => 2
    Tooling => 3
    Migrate => 4
    Routine => 5
  }
}

pure before(a: Action, b: Action) -> Bool {
  let ar = rank(a.kind)
  let br = rank(b.kind)
  return ar < br when ar != br
  return ! a.blocked when a.blocked != b.blocked
  return a.repositories.len() > b.repositories.len() when a.repositories.len() != b.repositories.len()
  casefold.fold(a.subject) < casefold.fold(b.subject)
}

# Compare the integer tuples Python's insights.release produces, without zero-padding.
pure release_compare(a: List[Str], b: List[Str]) -> Int {
  let common = if a.len() < b.len() { a.len() } else { b.len() }
  for index in range(common) {
    let left = rx"^0+".replace(a[index], with: "")
    let right = rx"^0+".replace(b[index], with: "")
    return if left.byte_len() < right.byte_len() { -1 } else { 1 } when left.byte_len() != right.byte_len()
    return if left < right { -1 } else { 1 } when left != right
  }

  if a.len() == b.len() { 0 } else if a.len() < b.len() { -1 } else { 1 }
}

pure change_text(versions: List[Str], target: Str?, latest: Str?, latest_vulnerable: Bool) -> Str {
  let shown = versions.join(", ")
  if let value = target { return shown + " → " + value }
  if latest_vulnerable { return shown + ", latest " + (latest ?? "") + " is also vulnerable" }
  shown + ", no newer release"
}

pure security_action(rows: List[insights.Vulnerable], forks: Set[Str]) -> Action? {
  let component = rows[0].component
  let owned = [
    row
    for row in rows
    if ! [repo for repo in row.direct_in + row.transitive_in if repo not in forks].is_empty()
  ]
  return null when owned.is_empty()
  let versions = set.from([row.version for row in owned]) |> sort |> collect()
  var latest = null
  for row in rows {
    guard row.latest == null else {
      latest = row.latest
      break
    }
  }

  let latest_vulnerable = latest != null and latest in [row.version for row in rows]
  var newest = null
  for row in owned {
    if let parsed = insights.release(component.ecosystem, row.version) {
      if let previous = newest {
        if release_compare(parsed, previous) > 0 { newest = parsed }
      } else {
        newest = parsed
      }
    }
  }

  var target = null
  if ! latest_vulnerable {
    if let latest_value = latest {
      if let prior = newest {
        if let candidate = insights.release(component.ecosystem, latest_value) {
          if release_compare(candidate, prior) > 0 { target = latest_value }
        }
      }
    }
  }

  let advisories = set.from(
    [
      advisory
      for row in owned
      for advisory in row.advisories
    ],
  ) |> sort |> collect()
  let direct = set.from(
    [
      repo
      for row in owned
      for repo in row.direct_in
      if repo not in forks
    ],
  )
  let repos = set.from(
    [
      repo
      for row in owned
      for repo in row.direct_in + row.transitive_in
      if repo not in forks
    ],
  )
  let shown = advisories[..if advisories.len() < 2 { advisories.len() } else { 2 }].join(", ")
  let extra = advisories.len() - 2
  let reason = shown + (if extra > 0 { f" +{extra} more" } else { "" })
  let change = change_text(versions, target, latest, latest_vulnerable)
  let step = if target == null {
    "Replace it or accept the risk"
  } else if ! direct.is_empty() {
    "Upgrade the requirement"
  } else {
    "Update the lockfile"
  }
  Action(
    kind: .Security,
    subject: component.display_name,
    purl: component.purl,
    change:,
    reason:,
    repositories: ordered(repos),
    step:,
    command: null,
    details: advisories,
    blocked: target == null,
  )
}

pure migration_actions(rows: List[migrations.Pair]) -> List[Action] {
  var groups: Map[Str, List[migrations.Pair]] = {}
  let keys: List[Str] = collect {
    for pair in rows {
      let key = pair.migration.name
      yield key when key not in groups
      groups = groups.set(key, (groups.get(key) ?? []) + [pair])
    }
  }
  collect {
    for key in keys {
      let pairs = groups[key]
      let migration = pairs[0].migration
      let outdated = [pair.row for pair in pairs]
      let target = migration.target ?? "remove"
      yield Action(
        kind: .Migrate,
        subject: outdated[0].component.display_name + " → " + target,
        purl: outdated[0].component.purl,
        change: [usage.version for row in outdated for usage in row.uses].join(", "),
        reason: migration.reason,
        repositories: repositories(outdated),
        step: migration.reason,
        command: migration.command,
        details: [],
        blocked: false,
      )
    }
  }
}

## Build and order the dependency action queue.
export pure actions(
  vulnerable: List[insights.Vulnerable],
  outdated: List[insights.Outdated],
  forks: Set[Str],
  unreadable: List[Str],
  missing_locks: List[Str],
  tools: Set[Str],
) -> List[Action] {
  var security: Map[Str, List[insights.Vulnerable]] = {}
  let security_keys: List[Str] = collect {
    for row in vulnerable {
      let key = row.component.ecosystem + "\0" + row.component.name
      yield key when key not in security
      security = security.set(key, (security.get(key) ?? []) + [row])
    }
  }
  var result: List[Action] = collect {
    for key in security_keys { if let action = security_action(security[key], forks) { yield action } }
    let split = migrations.split(outdated)
    yield @migration_actions(split.migrating)
    var tool_purls: Map[Str, Bool] = {}
    for row in outdated {
      tool_purls = tool_purls.set(row.component.purl, row.component.ecosystem == "pypi" and row.component.name in tools)
    }

    let tooling = [row for row in split.rest if tool_purls[row.component.purl]]
    let routine = [row for row in split.rest if ! tool_purls[row.component.purl]]
    if ! tooling.is_empty() {
      let names = ordered(set.from([row.component.name for row in tooling]))
      yield Action(
        kind: .Tooling,
        subject: names.join(", "),
        purl: null,
        change: "",
        reason: "Centrally pinned Python tools",
        repositories: repositories(tooling),
        step: "Align with the approved pins",
        command: "fleet/repomod fix --rule python-standard",
        details: [],
        blocked: false,
      )
    }

    if ! routine.is_empty() {
      let subject = if routine.len() == 1 { "1 upgrade" } else { f"{routine.len()} upgrades" }
      yield Action(
        kind: .Routine,
        subject:,
        purl: null,
        change: "",
        reason: "Applied one pull request per repository",
        repositories: repositories(routine),
        step: "Run the fixer, which opens pull requests",
        command: "fleet/repomod fix --rule audit-upgrades",
        details: [],
        blocked: false,
      )
    }

    if ! unreadable.is_empty() {
      yield Action(
        kind: .Unreadable,
        subject: "Unreadable checkouts",
        purl: null,
        change: "",
        reason: "Dependencies in these repositories are unknown",
        repositories: unreadable,
        step: "Restore the checkout, then re-snapshot",
        command: "fleet/repomod deps snapshot",
        details: [],
        blocked: false,
      )
    }

    if ! missing_locks.is_empty() {
      yield Action(
        kind: .Lockfile,
        subject: "Missing lockfiles",
        purl: null,
        change: "",
        reason: "Exact versions are unknown, so vulnerabilities can be missed",
        repositories: missing_locks,
        step: "Generate and commit a lockfile",
        command: null,
        details: [],
        blocked: false,
      )
    }
  }
  var sorted: List[Action] = []
  for action in result {
    var index = 0
    while index < sorted.len() and ! before(action, sorted[index]) { index += 1 }
    sorted = [@sorted[..index], action, @sorted[index..]]
  }

  sorted
}
