##! Route obsolete dependencies to their fleet replacements.
use casefold
use dependency_insights as insights

## A preferred migration and its suggested command.
export type Migration = {name: Str, target: Str?, reason: Str, command: Str?}

## One outdated dependency assigned to a migration.
export type Pair = {migration: Migration, row: insights.Outdated}

## Partitioned migrations and ordinary upgrades in input order.
export type Split = {migrating: List[Pair], rest: List[insights.Outdated]}

## Partition outdated dependencies by fleet migration policy.
export pure split(rows: List[insights.Outdated]) -> Split {
  var migrating = []
  var rest = []
  for row in rows {
    let name = casefold.fold(row.component.name)
    let migration: Migration? = if row.component.ecosystem == "cargo" and name == "rustix" {
      {
        name: "rustix",
        target: "laputa-rustix",
        reason: "The fleet prefers the laputa-systems fork of rustix; migrate the dependency instead of bumping it",
        command: "fleet/repomod fix --rule laputa-rustix",
      }
    } else if row.component.ecosystem == "npm" and name == "oxlint-tsgolint" {
      {
        name: "oxlint-tsgolint",
        target: null,
        reason: "Oxlint loads tsrs-lint from the tsrs package; remove oxlint-tsgolint instead of bumping it",
        command: null,
      }
    } else {
      null
    }
    if let value = migration { migrating += [{migration: value, row}] } else { rest += [row] }
  }

  {migrating, rest}
}
