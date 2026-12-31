##! Repository selection shared by the native commands.

use fleet.intent

## Selection by explicit name, owner and tag. `rules` is the lint selection carried with it.
export type Filters = {repos: List[Str], owners: List[Str], tags: List[Str], rules: List[Str], include_private: Bool}

## The automatic work permitted for a repository selection.
export enum Scope { Synchronization, Maintenance }

## Limit automatic work by tier; explicit maintenance may name Tier 2 repositories.
export pure tiered(inventory: Map[Str, intent.Object], names: List[Str], scope: Scope, explicit: Bool) -> Result[List[Str], Error] {
  let limit = if scope == .Synchronization or explicit { 2 } else { 1 }
  let selected: List[Str] = collect {
    for name in names {
      let row = inventory.get(name)?
      let tier = intent.field(row, "tier").require(Int)?
      let paused = ! (intent.field(row, "pause") is null)
      if explicit and (tier > limit or paused) { fail f"{name} is outside the permitted maintenance scope or has a hold" }
      yield name when tier <= limit and ! paused
    }
  }
  Ok(selected)
}

type CatalogOrder = {a: Str, b: Str}

pure catalog_order(name: Str) -> CatalogOrder {
  let parts = name.lower().split("/")
  CatalogOrder(a: parts[0], b: parts[1])
}

## Select catalogued repositories in catalog order, or in the order they were named.
export pure repositories(inventory: Map[Str, intent.Object], filters: Filters) -> Result[List[Str], Error] {
  let unknown_tags = intent.sorted([tag for tag in set.from(filters.tags) if tag == "IGNORE" or ! (tag in intent.tags)])
  fail f"unknown tags: {unknown_tags.join(", ")}" unless unknown_tags.is_empty()
  fail "duplicate tags are not allowed" when set.from(filters.tags).len() != filters.tags.len()
  let listed = [
    row.key
    for row in inventory
    if intent.field(row.value, "management") is "managed" and ! (intent.field(row.value, "recorded_archived") is true)
  ]
  let managed = listed |> sort-by(catalog_order) |> collect()
  var names = []
  let identifier = rx"^[A-Za-z0-9_.-]+$"
  for raw in filters.repos {
    if "/" in raw {
      fail f"expected OWNER/REPO, got '{raw}'" when raw.split("/").len() != 2
    } else {
      fail f"invalid repository '{raw}'" when ! identifier.matches(raw) or raw in [".", ".."]
    }

    let requested = raw.lower()
    let candidates = [name for name in managed if requested in [name.lower(), name.split("/")[1].lower()]]
    fail f"repository is not catalogued: {raw}" when candidates.is_empty()
    fail f"ambiguous repository '{raw}': {candidates.join(", ")}" when candidates.len() > 1
    names = [@names, candidates[0]]
  }

  let selected = if filters.repos.is_empty() { managed } else { names }
  let owners = [owner.lower() for owner in filters.owners]
  var found = []
  for name in selected {
    continue when ! owners.is_empty() and ! (name.split("/")[0].lower() in owners)

    let tags = intent.field(inventory.get(name)?, "tags").require(List[Str])?
    if filters.tags.is_empty() or ! [tag for tag in filters.tags if tag in tags].is_empty() {
      found = [@found, name]
    }
  }

  Ok(found)
}
