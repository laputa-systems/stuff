##! Build a public-only frozen dashboard dataset from explicit inputs.
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_store as store
use fleet.intent
use jsonout
use status

type Object = intent.Object

## The canonical, ordered public dashboard preview selection.
export const REPOSITORIES = [
  "joshuarli/ctrs",
  "joshuarli/extensions",
  "joshuarli/gh",
  "joshuarli/img",
  "joshuarli/kache",
  "joshuarli/lz",
  "joshuarli/mactop",
  "joshuarli/pytest-parallel",
  "joshuarli/syncthing",
  "laputa-systems/doas-rs",
  "laputa-systems/laputa-ui-dashboard",
  "laputa-systems/mdevd-rs",
  "laputa-systems/python-build",
  "laputa-systems/rage",
  "laputa-systems/srv",
  "laputa-systems/ssh-build",
  "laputa-systems/xsh",
  "laputa-systems/zzz",
]

pure json_value(value: Any) -> Result[Str, Error] {
  if let Ok(fields) = value.require(Object) {
    let parts = [
      jsonout.string(key) + ":" + json_value(intent.field(fields, key))?
      for key in intent.sorted(fields.keys())
    ]
    return Ok("{" + parts.join(",") + "}")
  }

  if let Ok(items) = value.require(List[Any]) { return Ok("[" + [json_value(item)? for item in items].join(",") + "]") }
  if let Ok(text) = value.require(Str) { return Ok(jsonout.string(text)) }
  codec.encode("json", value)
}

proc document(file: Path) -> Result[Object, Error] {
  store.refuse_symlinks(file)
  let value = codec.decode("json", file.read_text()?)?
  value.require()
}

pure selected_object(value: Any, names: Set[Str]) -> Result[Object, Error] {
  let fields = value.require(Object)?
  Ok({key: field for {key, value: field} in fields if key in names})
}

## Validate public visibility and build every output byte before changing the fixture.
export proc plan(
  inventory: Path,
  loc: Path,
  cache_file: Path,
  names: List[Str],
  visibility: Map[Str, Bool],
  observed: Map[Str, List[status.StatusItem]],
  rendered_at: Int,
) [fs, error] -> Result[Map[Str, Str], Error] {
  let selected = set.from(names)
  fail "duplicate preview repository" when selected.len() != names.len()
  for name in names {
    let _ = store.repository_file(inventory, name)?
    fail f"preview repository is not confirmed public: {name}" unless (visibility.get(name) ?? true) == false
  }

  var files: Map[Str, Str] = {}
  for kind in ["inventory", "loc"] {
    let source = if kind == "inventory" { inventory } else { loc }
    let index = document(source / "index.json")?
    let subset = selected_object(intent.field(index, "repositories"), selected)?
    let updated = index.set("repositories", subset)
    files = files.set(kind + "/index.json", json_value(updated)? + "\n")
    for name in names {
      let item = document(store.repository_file(source, name)?)?
      files = files.set(kind + "/repos/" + name + ".json", json_value(item)? + "\n")
    }
  }

  let index = codec.decode("json", files.get("inventory/index.json")?)?
  let entries = load.parse_index(index)?
  var repositories: Map[Str, model.RepositoryData] = {}
  for name in entries.keys() {
    let raw = codec.decode("json", files.get("inventory/repos/" + name + ".json")?)?
    repositories = repositories.set(name, load.parse_repository(raw)?)
  }

  let built = graph.build_graph(load.Inventory(path: inventory, repositories:, entries:), {}, set.empty())?
  let purls = set.from([item.purl for item in built.instances.values()])
  let bases = set.from([item.split("@")[0] for item in purls])
  let component_names = set.from([item.name for item in built.components.values()])
  let cache = document(cache_file)?
  let results = selected_object(intent.field(cache, "results"), purls)?
  let sources = selected_object(intent.field(cache, "sources"), bases)?
  var mirror = intent.field(cache, "mirror").require(Object) ?? {}
  for {key, value} in mirror {
    let catalog = value.require(Object)?
    let packages = selected_object(
      if "packages" in catalog {
        intent.field(catalog, "packages")
      } else {
        {}
      },
      component_names,
    )?
    mirror = mirror.set(key, catalog.set("packages", packages))
  }

  var trimmed = cache.set("results", results).set("sources", sources)
  if "mirror" in cache { trimmed = trimmed.set("mirror", mirror) }
  files = files.set("enrichment.json", json_value(trimmed)? + "\n")
  let rows: Object = {key: value for {key, value} in observed if key in selected}
  files = files.set("status.json", json_value(rows)? + "\n")
  files = files.set("meta.json", json_value({rendered_at: rendered_at, repositories: names})? + "\n")
  Ok(files)
}

## Replace a fixture only after its complete plan has been built and validated.
export proc write(fixture: Path, files: Map[Str, Str]) [fs, error] -> Result[Unit, Error] {
  store.refuse_symlinks(fixture)
  for {key, value: _} in files {
    fail "invalid preview output path" when key.starts_with("/") or ".." in key.split("/") or "" in key.split("/")
    store.refuse_symlinks(fixture / key)
  }

  if fixture.exists() { fixture.remove() }
  for {key, value} in files {
    let target = fixture / key
    target.parent().mkdir()
    target.write_atomic(value)
  }

  Ok(())
}
