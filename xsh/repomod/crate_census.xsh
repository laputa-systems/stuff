##! Classify Cargo packages at dependency inventory revisions without executing their build scripts.
use dependency_loc_view as loc
use dependency_model as model
use fleet.checkout
use fleet.intent
use stdlib.git

## Whether the whole crate can move, must split, or supplies a native mechanism.
export enum Action: Str { Port = "port", Split = "split", Retain = "retain", Exclude = "exclude" }

## An explicit review keyed by repository and package manifest.
export type Review = {action: Action, responsibility: Str, requirement: Str, blocker: Str}
type Group = {manifests: List[Str], action: Action, responsibility: Str, requirement: Str, blocker: Str}
type Policy = {review: List[Group]}

## Every package needs an exact path. A newly added sibling gets no inherited decision.
export pure reviews(source: Str) -> Result[Map[Str, Review], Error] {
  let policy = toml.decode(source)?.require(Policy)?
  var by_path: Map[Str, Review] = {}
  for group in policy.review {
    let {manifests, action, responsibility, requirement, blocker} = group
    fail "crate review without manifests" if manifests.is_empty()
    for path in manifests {
      fail f"duplicate crate review: {path}" if by_path.get(path) is Ok(_)
      by_path = by_path.set(path, {action, responsibility, requirement, blocker})
    }
  }
  by_path
}

type Manifest = {package: Package?}
type Package = {name: Str}
type Snapshot = {repository: Str, schema: Int, inputs_fingerprint: Str, inputs: List[model.InputFile]}
type Index = {schema: Int, repositories: Map[Str, model.IndexEntry]}

## Only code measured at the same revision may accompany a package.
export pure rust_lines(row: loc.Repository, commit: Str) -> Int? {
  return null when row.commit != commit or row.state != .Complete
  loc.code_lines(row.languages, "Rust")
}

## A workspace with no package is a build boundary, not a crate.
export pure package_name(source: Str) -> Result[Str?, Error] {
  let manifest = toml.decode(source)?.require(Manifest)?
  guard let package = manifest.package else { return null }
  fail "empty Cargo package name" if package.name.is_empty()
  package.name
}

## Read manifest bytes from the exact Git objects tracked by the dependency snapshot.
export proc collect(catalog: intent.Object, reviews: Map[Str, Review]) {
  let root = p"fleet/dependencies/v1"
  let index = json.read(root / "index.json")?.require(Index)?
  fail "unsupported dependency schema" unless index.schema == 1
  let lines = {row.name: row for row in loc.load(p"fleet/loc/v1")?.repositories}
  var reviewed: Set[Str] = set.from([])
  for {key: repository, value: pin} in index.repositories {
    let directory = checkout.location(catalog, repository)?
    let data = json.read(fp"{root}/repos/{repository}.json")?.require(Snapshot)?
    fail f"{repository}: mismatched dependency inventory" unless data.schema == index.schema and data.repository == repository and data.inputs_fingerprint == pin.inputs_fingerprint
    let files = [item for item in data.inputs if item.path.split("/")[-1] == "Cargo.toml"]
    continue when files.is_empty()
    guard let commit = pin.commit else { fail f"{repository}: missing revision" }
    let count = if let Ok(row) = lines.get(repository) { rust_lines(row, commit) } else { null }
    let wanted = set.from([file.blob for file in files]).to_list()
    let available = git.blob_sizes(directory, wanted)?
    let blobs = git.read_blobs(directory, [id for id in wanted if id in available])?
    for file in files {
      let path = file.path
      let key = f"{repository}/{path}"
      guard let blob = blobs.get(file.blob) else {
        print json.encode({repository, commit, path, missing_blob: file.blob})?
        continue
      }
      let name = ctx key { package_name(blob as Str)? }
      continue when name == null
      let review = reviews.get(key) ?? null
      if review != null { reviewed = reviewed.add(key) }
      print json.encode({repository, commit, path, name, review, repository_rust_lines: count, dependency_state: pin.state})?
    }
  }
  for key in reviews.keys() { fail f"stale crate review: {key}" unless key in reviewed }
}
