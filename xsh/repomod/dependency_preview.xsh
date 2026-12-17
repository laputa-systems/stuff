##! Load the frozen dependency dashboard preview and reconstruct its prior inventory.
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_load as load
use dependency_loc_view as loc_view
use dependency_model as model
use fleet.intent
use status as observations

type Object = Map[Str, Any]

## One status observation as displayed by the dashboard.
export type StatusItem = observations.StatusItem

## Fixture inputs and the scripted previous snapshot for the changes page.
export type Dataset = {
  inventory: load.Inventory,
  graph: graph.Graph,
  enrichment: enrichment.Enrichment,
  loc: loc_view.Data,
  status: Map[Str, List[StatusItem]],
  previous: load.Inventory,
  rendered_at: Float,
}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure truthy(raw: Any) -> Bool {
  guard raw != null else { return false }
  if let Ok(value) = raw.require(Bool) { return value }
  if let Ok(value) = raw.require(Str) { return value != "" }
  if let Ok(value) = raw.require(Int) { return value != 0 }
  if let Ok(value) = raw.require(Float) { return value != 0.0 }
  if let Ok(value) = raw.require(List[Any]) { return ! value.is_empty() }
  if let Ok(value) = raw.require(Object) { return ! value.is_empty() }
  true
}

## Parse frozen status rows, rejecting unknown areas and levels.
export pure status_document(raw: Any) -> Result[Map[Str, List[StatusItem]], Error] {
  guard let doc = raw.require(Object) else { fail "preview status must be an object" }
  var result: Map[Str, List[StatusItem]] = {}
  for entry in doc {
    guard let items = entry.value.require(List[Any]) else { fail f"preview status for {entry.key} must be a list" }
    let rows: List[StatusItem] = collect {
      for item in items {
        guard let data = item.require(Object) else { fail f"preview status item for {entry.key} must be an object" }
        guard let area = field(data, "area").require(Str) else { fail "preview status area is missing" }
        fail f"unknown preview status area: {area}" unless area in [
          "local",
          "CI",
          "workflows",
          "PRs",
          "upstream",
          "release",
        ]
        guard let label = field(data, "label").require(Str) else { fail "preview status label is missing" }
        guard let level = field(data, "level").require(Str) else { fail "preview status level is missing" }
        fail f"unknown preview status level: {level}" unless level in ["32", "33", "31", "90"]
        let raw_url = field(data, "url")
        var url = null
        if raw_url != null { url = raw_url.require(Str)? }
        yield observations.StatusItem(area:, label:, level:, url:, running: truthy(field(data, "running")))
      }
    }
    result = result.set(entry.key, rows)
  }

  Ok(result)
}

pure old_version(repository: Str, name: Str) -> Str? {
  if repository == "laputa-systems/xsh" and name == "serde" {
    "1.0.210"
  } else if repository == "laputa-systems/xsh" and name == "regex" {
    "1.11.1"
  } else if repository == "joshuarli/lz" and name == "libc" {
    "0.2.160"
  } else if repository == "laputa-systems/srv" and name == "rustix" {
    "1.0.8"
  } else if repository == "joshuarli/extensions" and name == "vite" {
    "7.1.4"
  } else if repository == "laputa-systems/doas-rs" and name == "bitflags" {
    "2.14.0"
  } else {
    null
  }
}

## Rewind selected versions and remove the scripted added package without mutating the input.
export pure previous(inventory: load.Inventory) -> load.Inventory {
  var repositories: Map[Str, model.RepositoryData] = {}
  for entry in inventory.repositories {
    let data = entry.value
    var names: Map[Str, Str] = {}
    for component in data.components { names = names.set(component.purl, component.name) }
    var instances: List[model.Instance] = []
    for item in data.instances {
      let name = names.get(item.component) ?? ""
      continue when entry.key == "laputa-systems/xsh" and name == "anyhow"
      if let version = old_version(entry.key, name) {
        guard item.version == null else {
          let base = rx"@[^@]*$".replace(item.purl, with: "")
          instances += [{...item, version: version, purl: base + "@" + version}]
          continue
        }
      }

      instances += [item]
    }

    repositories = repositories.set(entry.key, {...data, instances: instances})
  }

  {...inventory, repositories: repositories}
}

## Load a frozen fixture; registry identities are supplied by the caller.
export proc load(fixture: Path, native: Set[Str]) [fs, error] -> Result[Dataset, Error] {
  let meta = json.decode((fixture / "meta.json").read_text()?)?.require(Object)?
  let raw_time = field(meta, "rendered_at")
  var rendered_at = 0.0
  if let Ok(value) = raw_time.require(Float) {
    rendered_at = value
  } else if let Ok(value) = raw_time.require(Int) {
    rendered_at = value.float()
  } else if let Ok(value) = raw_time.require(Str) {
    rendered_at = value.trim().parse_float() ?? { |_| fail "preview rendered_at is not a number" }
  } else if let Ok(value) = raw_time.require(Bool) {
    rendered_at = if value { 1.0 } else { 0.0 }
  } else {
    fail "preview rendered_at is not a number"
  }

  let inventory = load.load_inventory(fixture / "inventory")?
  let built = graph.build_graph(inventory, {}, native)?
  let status = status_document(json.decode((fixture / "status.json").read_text()?)?)?
  let cache = enrichment.load_cache(fixture / "enrichment.json")?
  let lines = loc_view.load(fixture / "loc")?
  Ok(
    Dataset(inventory:, graph: built, enrichment: cache, loc: lines, status:, previous: previous(inventory), rendered_at:),
  )
}
