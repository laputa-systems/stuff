##! Discover active GitHub repositories and reconcile catalog intent.

use fleet.api
use fleet.github
use fleet.intent
use fleet.views
use jsonout

## Results of reconciling the catalog with GitHub.
export type Report = {owners: List[Str], uncatalogued: List[Str], missing: List[Str], pending: List[Str], removed: List[Str]}

pure order(name: Str) -> Str { name.lower() }

pure sorted(names: List[Str]) -> List[Str] { names |> sort-by(order) |> collect() }

## Compute discovery changes and the report.
export pure reconcile(data: intent.Object, owners: List[Str], found: List[Str], removed: List[Str]) -> Result[Report, Error] {
  let inventory = views.inventory(data)?
  let selected = [owner.lower() for owner in owners]
  let gone = [name.lower() for name in removed]
  let observed = [name.lower() for name in found]
  let known = [row.key.lower() for row in inventory] + gone
  let uncatalogued = sorted([name for name in found if ! (name.lower() in known)])
  let missing = sorted([row.key for row in inventory if row.key.split("/")[0].lower() in selected and intent.field(row.value, "management") is "managed" and ! (intent.field(row.value, "recorded_archived") is true) and ! (row.key.lower() in gone) and ! (row.key.lower() in observed)])
  let pending = sorted([row.key for row in inventory if row.key.split("/")[0].lower() in selected and intent.field(row.value, "management") is "pending" and ! (row.key.lower() in gone)] + uncatalogued)
  Ok({owners, uncatalogued, missing, pending, removed: sorted(removed)})
}

## Render the report in the requested format.
export pure render(report: Report, as_json: Bool) -> Str {
  if as_json {
    return jsonout.object(0, [
      {key: "owners", value: jsonout.strings(1, report.owners)},
      {key: "uncatalogued", value: jsonout.strings(1, report.uncatalogued)},
      {key: "missing", value: jsonout.strings(1, report.missing)},
      {key: "pending", value: jsonout.strings(1, report.pending)},
      {key: "removed", value: jsonout.strings(1, report.removed)},
    ])
  }
  var lines = []
  if ! report.removed.is_empty() {
    lines = [@lines, f"removed (archived on GitHub) ({report.removed.len()}):", @[f"  {name}" for name in report.removed]]
  }
  if report.uncatalogued.is_empty() {
    lines = [@lines, "added to pending (0): none"]
  } else {
    lines = [@lines, f"added to pending ({report.uncatalogued.len()}):", @[f"  {name}" for name in report.uncatalogued]]
  }
  if ! report.pending.is_empty() {
    lines = [@lines, f"pending review ({report.pending.len()}):", @[f"  {name}" for name in report.pending]]
  }
  if ! report.missing.is_empty() {
    lines = [@lines, f"missing from GitHub ({report.missing.len()}):", @[f"  {name}" for name in report.missing]]
  } else if report.pending.is_empty() {
    lines = [@lines, "catalog matches GitHub"]
  }
  lines.join("\n")
}

proc document(connection: github.Client, route: Str) -> Result[Any] {
  let values = github.get(connection, [route])?
  guard let value = values.get(route) else { fail f"GitHub request failed: {route}" }
  Ok(value)
}

proc listed(connection: github.Client, route: Str, owners: List[Str]) -> Result[List[Str]] {
  let reply = github.fetch_pages(connection, [route])?[0]
  if let problem = reply.problem { fail problem }
  let entries = reply.value.require(List[intent.Object])?
  var result = []
  for entry in entries {
    let owner = intent.object_at(entry, "owner")?
    let login = intent.field(owner, "login").require(Str) ?? ""
    let archived = intent.field(entry, "archived").require(Bool)?
    if let Ok(name) = intent.field(entry, "full_name").require(Str) {
      if ! archived and login.lower() in owners and name != "" { result = [@result, name] }
    }
  }
  Ok(result)
}

## Discover active repositories belonging to the selected owners.
export proc repositories(connection: github.Client, owners: List[Str]) [net, time, error] -> Result[List[Str], Error] {
  let folded = [owner.lower() for owner in owners]
  var found = []
  for owner in owners {
    let account = document(connection, f"users/{owner}")?.require(intent.Object)?
    let kind = intent.field(account, "type").require(Str)?
    let endpoint = if kind == "Organization" { "orgs" } else { "users" }
    found = found + listed(connection, f"{endpoint}/{owner}/repos?type=all&per_page=100", folded)?
    if endpoint == "users" {
      if let Ok(viewer) = document(connection, "user") {
        let object = viewer.require(intent.Object)?
        if (intent.field(object, "login").require(Str) ?? "").lower() == owner.lower() {
          found = found + listed(connection, "user/repos?type=all&per_page=100", folded)?
        }
      }
    }
  }
  Ok(sorted([name for name in set.from(found)]))
}

pure legacy_delete(original: Str, names: List[Str]) -> Result[Str] {
  var lines = original.split("\n")
  for name in names {
    let parts = name.split("/")
    let header = f"[repos.\"{parts[0]}\"]"
    let override = f"[overrides.\"{name}\"]".lower()
    var output = []
    var section = ""
    var found = false
    var owner_start = -1
    var owner_content = false
    for line in lines {
      let trimmed = line.trim()
      if trimmed.starts_with("[") {
        if section == "owner" and ! owner_content {
          output = output[..owner_start]
        }
        section = if trimmed == header { "owner" } else if trimmed.lower() == override { "override" } else { "other" }
        if section == "owner" {
          owner_start = output.len()
          owner_content = false
        }
      }
      continue when section == "override"
      if section == "owner" and trimmed != header {
        let pieces = trimmed.split("=")
        if pieces.len() > 1 and pieces[0].trim() == parts[1] {
          found = true
          continue
        }
        if trimmed != "" { owner_content = true }
      }
      output = [@output, line]
    }
    if section == "owner" and ! owner_content { output = output[..owner_start] }
    fail f"cannot delete {name}: entry changed" unless found
    lines = output
  }
  Ok(lines.join("\n"))
}

proc update_locked(file: Path, added: List[Str], archived_names: List[Str]) -> Result[Report] {
  let original = file.read_text()?
  let data = api.load_catalog(file)?
  let inventory = views.inventory(data)?
  let version = intent.field(data, "version").require(Int)?
  var repos = intent.object_at(data, "repos")?
  var known = [name.lower() for name in inventory.keys()]
  var inserted = []
  let identifier = rx"^[A-Za-z0-9_.-]+$"
  for name in added {
    let parts = name.split("/")
    fail f"invalid repository: {name}" when parts.len() != 2
    fail f"invalid repository: {name}" when ! identifier.matches(parts[0]) or ! identifier.matches(parts[1]) or parts[0] in [".", ".."] or parts[1] in [".", ".."]
    continue when name.lower() in known
    let matches = [entry.key for entry in repos if entry.key.lower() == parts[0].lower()]
    let owner = if matches.is_empty() { parts[0] } else { matches[0] }
    let entries = intent.object_at(repos, owner)?
    let empty: List[Str] = []
    repos = repos.set(owner, entries.set(parts[1], empty))
    known = [@known, name.lower()]
    inserted = [@inserted, name]
  }
  var archived = intent.object_at(data, "archived")?
  var removed = []
  for name in archived_names {
    let matches = [key for key in inventory.keys() if key.lower() == name.lower()]
    if ! matches.is_empty() and ! (matches[0] in archived) {
      if version >= 4 { archived = archived.set(matches[0], true) }
      removed = [@removed, matches[0]]
    }
  }
  if ! inserted.is_empty() or ! removed.is_empty() {
    var updated = data.set("repos", repos)
    if version >= 4 and ! archived.is_empty() { updated = updated.set("archived", archived) }
    let base = if version < 4 and ! removed.is_empty() { legacy_delete(original, removed)? } else { original }
    let removed_data = codec.decode("toml", base)?.require(intent.Object)?
    if version < 4 and ! removed.is_empty() {
      let remaining = intent.object_at(removed_data, "repos")?
      fail "deleting the selected repositories would empty [repos]" when remaining.is_empty()
      var combined = remaining
      for owner in repos {
        let prior = intent.object_at(intent.object_at(data, "repos")?, owner.key)?
        var entries = intent.object_at(combined, owner.key)?
        for entry in owner.value.require(intent.Object)? {
          if ! (entry.key in prior) { entries = entries.set(entry.key, entry.value) }
        }
        if ! entries.is_empty() { combined = combined.set(owner.key, entries) }
      }
      updated = removed_data.set("repos", combined)
    }
    let output = if inserted.is_empty() and version < 4 { base } else { codec.encode("toml", updated, source: base)? }
    let decoded = codec.decode("toml", output)?.require(intent.Object)?
    let _ = views.inventory(decoded)?
    fail "catalog encoding changed unrelated data" unless intent.fingerprint(decoded)? == intent.fingerprint(updated)?
    file.write_atomic(output)
  }
  Ok({owners: [], uncatalogued: inserted, missing: [], pending: [], removed: sorted(removed)})
}

## Add pending entries and mark archived entries under the catalog lock.
export proc update(file: Path, added: List[Str], archived_names: List[Str]) [fs, env, error] -> Result[Report, Error] {
  let lock = fs.lock(file.parent())?
  let report = with held = lock { update_locked(file, added, archived_names)? }?
  Ok(report)
}

## Discover, update the catalog, and return the resulting report.
export proc collect(file: Path, requested: List[Str], connection: github.Client) [fs, net, process, env, time, error] -> Result[Report, Error] {
  let data = api.load_catalog(file)?
  let all = views.inventory(data)?
  let identifier = rx"^[A-Za-z0-9_.-]+$"
  var selected: Map[Str, Str] = {}
  let names = if requested.is_empty() { intent.object_at(data, "repos")?.keys() } else { requested }
  for name in names {
    fail f"invalid owner '{name}'" when name in [".", ".."] or ! identifier.matches(name)
    if ! (name.lower() in selected) { selected = selected.set(name.lower(), name) }
  }
  let owners = sorted(selected.values())
  let found = repositories(connection, owners)?
  let targets = [row.key for row in all if row.key.split("/")[0].lower() in selected]
  var remotes: intent.Object = {}
  if ! targets.is_empty() { remotes = github.metadata(targets, connection)? }
  var archived = []
  for row in remotes {
    let remote: intent.Object = row.value.require()?
    if intent.field(remote, "archived") is true and (intent.field(remote, "error") is null or intent.field(remote, "default_branch") is null) {
      archived = [@archived, row.key]
    }
  }
  archived = sorted(archived)
  let initial = reconcile(data, owners, found, archived)?
  let changed = update(file, initial.uncatalogued, archived)?
  let refreshed = api.load_catalog(file)?
  let result = reconcile(refreshed, owners, found, changed.removed)?
  Ok({owners, uncatalogued: changed.uncatalogued, missing: result.missing, pending: result.pending, removed: changed.removed})
}
