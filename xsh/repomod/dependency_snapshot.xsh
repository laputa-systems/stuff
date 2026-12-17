##! Generate or check the selected dependency inventory.

use dependency_inspect as inspection
use dependency_model as model
use dependency_store as store
use fleet.intent
use fleet.views
use registry_policy
use selection

pure states(repos: List[model.RepositoryData]) -> Map[Str, Int] {
  var counts: Map[Str, Int] = {}
  for repo in repos {
    let state = model.state(repo.issues)
    counts = counts.set(state, (counts.get(state) ?? 0) + 1)
  }

  counts
}

proc status(repos: List[model.RepositoryData], strict: Bool, report: Bool) -> Int {
  let counts = states(repos)
  if report {
    let labels = ["complete", "partial", "failed", "unavailable"]
    let summary = [f"{label} {counts.get(label) ?? 0}" for label in labels]
    print f"{repos.len()} repositories: {summary.join(", ")}"
  }

  let failed = (counts.get("failed") ?? 0) + (counts.get("unavailable") ?? 0)
  if strict and failed > 0 {
    io.write_stderr(f"strict: {failed} repositories are failed or unavailable\n")
    return 1
  }

  0
}

## Compare or persist snapshots, including private repositories selected by the catalog.
export proc run_inventory(
  root: Path,
  data: intent.Object,
  filters: selection.Filters,
  workers: Int,
  strict: Bool,
  write: Bool,
) -> Result[Int, Error] {
  let inventory = root / "fleet/dependencies/v1"
  let metadata = views.inventory(data)?
  let names = selection.repositories(metadata, filters)?
  let repos: List[inspection.Repository] = collect {
    for name in names {
      let tags = intent.field(metadata.get(name)?, "tags").require(List[Str])?
      yield inspection.Repository(name:, tags:)
    }
  }
  let filtered = ! filters.repos.is_empty() or ! filters.tags.is_empty()
  let inspected = inspection.all(data, repos, registry_policy.current()?, workers)?
  if write {
    let result = store.snapshot(inventory, inspected, filtered)?
    let code = status(result.repositories, strict, true)
    if result.written.is_empty() { print "inventory is current" } else { print f"wrote {result.written.len()} files" }
    print f"deleted {result.deleted.len()} stale files" unless result.deleted.is_empty()
    return Ok(code)
  }

  let result = store.check(inventory, inspected, filtered)?
  for file in result.drifted { print f"{file.relative_to(root)}" }
  return Ok(1) unless result.drifted.is_empty()
  Ok(status(result.repositories, strict, false))
}
