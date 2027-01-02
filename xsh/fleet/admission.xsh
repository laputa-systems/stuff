##! Fleet claim and TODO sync admission decisions.

use claims
use intent

## Managed, unarchived repositories in a selection.
export pure managed(inventory: Map[Str, intent.Object], selected: List[Str]) -> Result[List[Str], Error] {
  let names = collect {
    for name in selected {
      let row = inventory.get(name)?
      if intent.field(row, "management") is "managed" and intent.field(row, "recorded_archived") is false {
        yield name
      }
    }
  }

  Ok(names)
}

## Check whether a repository admits a new autonomous claim.
export pure claim(inventory: Map[Str, intent.Object], repository: Str, summary: Str?) -> Result[Unit, Error] {
  let folded = {[row.key.lower()]: row.value for row in inventory}
  guard let row = folded.get(repository.lower()) else { fail f"repository is not in the fleet catalog: {repository}" }
  let tier = intent.field(row, "tier").require(Int)?
  fail f"autonomous claims are excluded for tier {tier}: {repository}" unless tier in [1, 2]
  fail f"tier 2 claims require --summary naming the consumer, outcome and stop condition: {repository}" when tier == 2 and (summary ?? "").trim() == ""
}

## TODO sync scope selected before opening a network connection.
export type Selection = {names: List[Str], archived: List[Str], managed: List[Str]}

## Resolve and admit the repositories for TODO sync.
export pure todo(
  inventory: Map[Str, intent.Object],
  repos: List[Str],
  all_repos: Bool,
  apply: Bool,
  claim_label_only: Bool,
  note: Str,
) -> Result[Selection, Error] {
  let archived = [row.key.lower() for row in inventory if intent.field(row.value, "recorded_archived") is true]
  let all_names = [row.key for row in inventory]
  let eligible = managed(inventory, all_names)?
  let managed_names = [name.lower() for name in eligible]
  let automatic = [row.key for row in inventory if intent.field(row.value, "tier") is 1]
  let tiers = {[row.key.lower()]: intent.field(row.value, "tier").require(Int)? for row in inventory}
  let selected = if ! all_repos { repos } else { automatic }
  var names = []
  var folded = []
  for repo in selected {
    let name = claims.repository_name(repo)?
    let key = name.lower()
    fail f"not a managed, unarchived repository: {name}" when claim_label_only and key not in managed_names
    if apply {
      let tier = tiers.get(key) ?? 4
      fail f"automatic todo sync is excluded for tier {tier}: {name}" unless tier in [1, 2]
      fail f"tier 2 todo sync requires --summary naming the consumer, outcome and stop condition: {name}" when tier == 2 and note.trim() == ""
    }
    if key not in folded {
      names += [name]
      folded += [key]
    }
  }

  Ok(Selection(names:, archived:, managed: managed_names))
}
