##! Inventory external commands in tracked source surfaces.

use command_scan as scan
use command_surface as surface
use dependency_model as model
use git_tree

## Command surfaces, tracked inputs and coverage issues decoded from Git blobs.
export type RepositoryFiles = {files: List[surface.SurfaceFile], inputs: List[Str], issues: List[model.Issue]}

## Command components, surface-specific instances and distinct argument strings.
export type Inventory = {
  components: List[model.Component],
  instances: List[model.Instance],
  arguments: Map[Str, List[Str]],
}

## Select candidate Git blobs without reading files from the checkout.
export pure select(entries: List[git_tree.TreeEntry]) -> List[git_tree.TreeEntry] {
  [entry for entry in entries if entry.kind == "blob" and surface.candidate_path(entry.path)]
}

## Decode selected blobs and report non-UTF-8 recognized surfaces.
export pure repository_files(entries: List[git_tree.TreeEntry], blobs: Map[Str, Bytes]) -> RepositoryFiles {
  var files: List[surface.SurfaceFile] = []
  var inputs = []
  var issues: List[model.Issue] = []
  for entry in select(entries) {
    guard let data = blobs.get(entry.object_id) else { continue }
    if let Ok(text) = data.utf8() {
      if let found = surface.surface_file(entry.path, text) {
        files += [found]
        inputs += [entry.path]
      }
    } else if surface.surface_file(entry.path, "") != null {
      inputs += [entry.path]
      issues += [model.issue("non_utf8", "dependency input is not UTF-8", path: entry.path)]
    }
  }

  {files, inputs, issues}
}

pure identity(value: Str) -> Str { value }

## Assemble command identities and sorted distinct arguments from scanner matches.
export pure inventory(assembly: surface.Assembly, matches: List[scan.RawMatch]) -> Result[Inventory, Error] {
  let found = scan.file_commands(assembly, matches)?
  var kinds: Map[Str, Set[Str]] = {}
  var arguments: Map[Str, Set[Str]] = {}
  for {key: _, value: entry} in found {
    for {key: name, value: _} in entry.counts {
      kinds = kinds.set(name, (kinds.get(name) ?? set.empty()).add(entry.kind))
      let identifier = model.purl("command", name)? + "#" + entry.kind
      var values = arguments.get(identifier) ?? set.empty()
      for value in entry.arguments.get(name) ?? set.empty() { values = values.add(value) }
      arguments = arguments.set(identifier, values)
    }
  }

  let names = [key for {key, value: _} in kinds] |> sort-by(identity) |> collect()
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var result: Map[Str, List[Str]] = {}
  for name in names {
    let id = model.purl("command", name)?
    components += [{purl: id, ecosystem: "command", name, display_name: name}]
    let categories = kinds.get(name) ?? set.empty() |> sort-by(identity) |> collect()
    for category in categories {
      let identifier = id + "#" + category
      instances += [model.instance(identifier, id, id, null, "path", context: category)]
      let values = arguments.get(identifier) ?? set.empty() |> sort-by(identity) |> collect()
      result = result.set(identifier, values)
    }
  }

  Ok({components, instances, arguments: result})
}

## Scan each surface separately and construct its command inventory.
export proc extract(files: List[surface.SurfaceFile]) -> Result[Inventory, Error] {
  let scanned = scan.scan_files(files)?
  inventory(scanned.assembly, scanned.matches)
}
