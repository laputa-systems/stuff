##! Read and update dependency inventory snapshots.

use dependency_model as model
use dependency_wire as wire
use fleet.intent

## One inspected repository and the commit observed during inspection.
export type Inspection = {data: model.RepositoryData, commit: Str?}

## A snapshot's data, index rows and filesystem changes.
export type Snapshot = {
  inventory: Path,
  repositories: List[model.RepositoryData],
  entries: Map[Str, model.IndexEntry],
  written: List[Path],
  deleted: List[Path],
}

## A read-only inventory comparison.
export type Check = {repositories: List[model.RepositoryData], entries: Map[Str, model.IndexEntry], drifted: List[Path]}

pure inspection_name(item: Inspection) -> Str { item.data.repository }

pure pathname(path: Path) -> Str { f"{path}" }

## Derive the inventory path for a catalogued repository.
export pure repository_file(inventory: Path, repository: Str) -> Result[Path, Error] {
  let parts = repository.split("/")
  let valid = rx"^[A-Za-z0-9_.-]+$"
  fail f"invalid repository identifier: {repository}" unless parts.len() == 2 and valid.matches(parts[0]) and valid.matches(
    parts[1],
  ) and parts[0] not in [".", ".."] and parts[1] not in [".", ".."]
  Ok(inventory / "repos" / parts[0] / (parts[1] + ".json"))
}

## Refuse existing symbolic links in an inventory path before opening it.
export proc refuse_symlinks(path: Path) [fs, error] -> Result[Unit, Error] {
  var current = path
  while true {
    if current.exists(follow_symlinks: false) {
      fail f"inventory path contains a symlink: {current}" when current.is_symlink()
    }

    let parent = current.parent()
    break when parent == current
    current = parent
  }

  Ok(())
}

proc preflight(inventory: Path, inspections: List[Inspection]) {
  refuse_symlinks(inventory / "index.json")
  for item in inspections { refuse_symlinks(repository_file(inventory, item.data.repository)?) }
  Ok(())
}

proc recorded_entries(inventory: Path) -> Result[Map[Str, model.IndexEntry], Error] {
  let file = inventory / "index.json"
  return Ok({}) unless file.exists()
  let contents = file.read_bytes()?
  guard let source = contents.utf8() else { return Ok({}) }
  guard let raw = codec.decode("json", source) else { return Ok({}) }
  let document = raw.require(intent.Object) ?? {}
  let repositories = intent.field(document, "repositories").require(intent.Object) ?? {}
  var entries: Map[Str, model.IndexEntry] = {}
  for row in repositories {
    guard let value = row.value.require(intent.Object) else { continue }
    guard let fingerprint = intent.field(value, "inputs_fingerprint").require(Str) else { continue }
    guard let state = intent.field(value, "state").require(Str) else { continue }
    continue unless state in ["complete", "partial", "failed", "unavailable"]
    let commit = if let Ok(text) = intent.field(value, "commit").require(Str) { text } else { null }
    entries = entries.set(row.key, model.IndexEntry(commit:, inputs_fingerprint: fingerprint, state:))
  }

  Ok(entries)
}

proc index_entries(inventory: Path, inspections: List[Inspection]) -> Result[Map[Str, model.IndexEntry], Error] {
  let previous = recorded_entries(inventory)?
  var entries: Map[Str, model.IndexEntry] = {}
  for item in inspections {
    let state = model.state(item.data.issues)
    let name = item.data.repository
    var commit = item.commit
    if let Ok(prior) = previous.get(name) {
      if prior.commit != null and prior.inputs_fingerprint == item.data.inputs_fingerprint and prior.state == state {
        commit = prior.commit
      }
    }

    entries = entries.set(name, model.IndexEntry(commit:, inputs_fingerprint: item.data.inputs_fingerprint, state:))
  }

  Ok(entries)
}

proc index_payload(
  inventory: Path,
  entries: Map[Str, model.IndexEntry],
  filtered: Bool,
) -> Result[intent.Object, Error] {
  return Ok(wire.index_dict(entries, wire.PARSER_VERSION)) unless filtered
  let file = inventory / "index.json"
  return Ok(wire.index_dict(entries, wire.PARSER_VERSION)) unless file.exists()
  let source = file.read_text()?
  guard let decoded = codec.decode("json", source) else { fail f"cannot read the dependency inventory index: {file}" }
  guard let document = decoded.require(intent.Object) else {
    fail f"cannot read the dependency inventory index: {file}"
  }
  guard let version = intent.field(document, "parser_version").require(Int) else {
    fail f"cannot read the dependency inventory index: {file}"
  }
  guard let repositories = intent.field(document, "repositories").require(intent.Object) else {
    fail f"cannot read the dependency inventory index: {file}"
  }
  fail f"cannot read the dependency inventory index: {file}" unless intent.field(document, "schema") is 1
  fail f"dependency inventory at {inventory} uses parser version {version}; run an unfiltered snapshot" when version != wire.PARSER_VERSION
  var merged = repositories
  for item in entries {
    let entry: intent.Object = {
      commit: item.value.commit,
      inputs_fingerprint: item.value.inputs_fingerprint,
      state: item.value.state,
    }
    merged = merged.set(item.key, entry)
  }

  Ok({schema: model.SCHEMA_VERSION, parser_version: wire.PARSER_VERSION, repositories: merged})
}

proc matches(file: Path, content: Str) -> Result[Bool, Error] {
  return Ok(false) unless file.exists()
  Ok(file.read_bytes()? == bytes.from_text(content))
}

proc unselected(inventory: Path, selected: Set[Str]) -> Result[List[Path], Error] {
  let root = inventory / "repos"
  return Ok([]) unless root.exists()
  fail f"inventory path contains a symlink: {root}" when root.is_symlink()
  return Ok([]) unless root.is_dir()
  var paths = []
  let owners = [item.path for item in fs.children(root)?] |> sort-by(pathname) |> collect()
  for owner in owners {
    continue when owner.is_symlink() or ! owner.is_dir()
    let files = [item.path for item in fs.children(owner)?] |> sort-by(pathname) |> collect()
    for file in files {
      let name = file.name()
      continue unless name.ends_with(".json")
      continue when file.is_symlink() or ! file.is_file()
      let id = owner.name() + "/" + name[..name.count_chars() - 5]
      if id not in selected { paths = [@paths, file] }
    }
  }

  Ok(paths)
}

proc delete_unselected(inventory: Path, selected: Set[Str]) -> Result[List[Path], Error] {
  let paths = unselected(inventory, selected)?
  for file in paths { file.unlink() }
  let root = inventory / "repos"
  if root.exists() and root.is_dir() {
    for child in fs.children(root)? {
      let owner = child.path
      continue when owner.is_symlink() or ! owner.is_dir()
      if (fs.children(owner)? |> collect()).is_empty() { owner.remove_dir() }
    }
  }

  Ok(paths)
}

## Write changed repository and index documents and remove unselected files for full snapshots.
export proc snapshot(
  inventory: Path,
  inspections: List[Inspection],
  filtered: Bool,
) [fs, error] -> Result[Snapshot, Error] {
  let ordered = inspections |> sort-by(inspection_name) |> collect()
  preflight(inventory, ordered)
  let entries = index_entries(inventory, ordered)?
  let index = wire.serialize(index_payload(inventory, entries, filtered)?)?
  var written = []
  for item in ordered {
    let path = repository_file(inventory, item.data.repository)?
    let content = wire.serialize(wire.repository_dict(item.data))?
    if ! matches(path, content) {
      path.parent().mkdir()
      path.write_atomic(content)
      written = [@written, path]
    }
  }

  let index_path = inventory / "index.json"
  if ! matches(index_path, index) {
    inventory.mkdir()
    index_path.write_atomic(index)
    written = [@written, index_path]
  }

  let deleted = if filtered { [] } else { delete_unselected(inventory, set.from(entries.keys()))? }
  Ok({inventory, repositories: [item.data for item in ordered], entries, written, deleted})
}

## Report inventory drift without writing files.
export proc check(inventory: Path, inspections: List[Inspection], filtered: Bool) [fs, error] -> Result[Check, Error] {
  let ordered = inspections |> sort-by(inspection_name) |> collect()
  preflight(inventory, ordered)
  let entries = index_entries(inventory, ordered)?
  let index = wire.serialize(index_payload(inventory, entries, filtered)?)?
  var drifted = []
  for item in ordered {
    let path = repository_file(inventory, item.data.repository)?
    if ! matches(path, wire.serialize(wire.repository_dict(item.data))?) { drifted = [@drifted, path] }
  }

  let index_path = inventory / "index.json"
  if ! matches(index_path, index) { drifted = [@drifted, index_path] }
  if ! filtered { drifted = drifted + unselected(inventory, set.from(entries.keys()))? }
  Ok({repositories: [item.data for item in ordered], entries, drifted})
}
