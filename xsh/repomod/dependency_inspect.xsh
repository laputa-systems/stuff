##! Inspect the default Git commit without reading uncommitted dependency files.

use dependency_adapters as adapters
use dependency_commands as commands
use dependency_discovery as discovery
use dependency_model as model
use dependency_store as store
use dependency_wire as wire
use fleet.checkout
use fleet.intent
use git_reads
use registry_report
use stdlib.git

## Catalog identity and tags retained in the inventory.
export type Repository = {name: Str, tags: List[Str]}

pure unavailable(repo: Repository, kind: Str, message: Str, commit: Str? = null) -> Result[store.Inspection, Error] {
  let data = wire.repository_data(repo.name, repo.tags, [], [model.issue(kind, message)])?
  Ok(store.Inspection(data:, commit:))
}

pure vendored(path: Str, roots: List[Str]) -> Bool {
  for root in roots { return true when path.starts_with(root + "/") }
  false
}

pure entry_path(entry: git.TreeEntry) -> Str { entry.path }

pure identity(value: Str) -> Str { value }

proc inspect_tree(
  repo: Repository,
  root: Path,
  commit: Str,
  tree: git.Tree,
  policy: registry_report.Policy,
) -> Result[store.Inspection, Error] {
  let entries = discovery.without_fixtures(tree.entries) |> sort-by(entry_path) |> collect()
  let found = discovery.discover(entries)
  var labels: Map[Str, Str] = {}
  for item in found.inputs + found.symlinks { labels = labels.set(item.path, item.label) }

  var links: List[model.Gitlink] = []
  var issues: List[model.Issue] = []
  var candidates: List[git.TreeEntry] = []
  var inputs: List[model.InputFile] = []
  var paths: Set[Str] = set.empty()
  var objects: Set[Str] = set.empty()
  for name in tree.undecodable {
    issues += [model.issue("non_utf8", f"path is not UTF-8 and was not inspected: {name.decode_lossy()}")]
  }

  for entry in entries {
    let path = entry.path
    if entry.kind == .Gitlink {
      links += [model.Gitlink(path:, object_id: entry.object_id)]
      issues += [model.issue("submodule", "gitlink content is not inspected", path:)]
      continue
    }

    continue unless path in labels or ! adapters.matching(path).is_empty()
    inputs += [model.InputFile(path:, blob: entry.object_id)]
    paths = paths.add(path)
    if entry.kind == .Symlink {
      issues += [model.issue("symlink_skipped", "dependency input is a symlink", path:)]
    } else {
      candidates += [entry]
      objects = objects.add(entry.object_id)
    }
  }

  for path in found.vendored_unknown {
    issues += [model.issue("vendored_unknown", "vendored tree has no recognized manifest", path:)]
  }

  let surfaces = commands.select(entries)
  for entry in surfaces { objects = objects.add(entry.object_id) }
  let batch = git.read_blobs(root, objects |> sort-by(identity) |> collect())
  if let Err(problem) = batch {
    issues += [model.issue("git_failure", problem.message)]
    return Ok(store.Inspection(data: wire.repository_data(repo.name, repo.tags, inputs, issues)?, commit:))
  }

  let blobs = batch?
  let files = commands.repository_files(surfaces, blobs)
  for issue in files.issues {
    issues += [issue] unless (issue.path ?? "") in paths
  }

  let recognized = set.from(files.inputs)
  for entry in surfaces {
    if entry.path in recognized and ! (entry.path in paths) {
      inputs += [model.InputFile(path: entry.path, blob: entry.object_id)]
    }
  }

  var contents: List[model.InputContent] = []
  for entry in candidates {
    guard let bytes = blobs.get(entry.object_id) else { fail f"missing blob {entry.object_id}" }
    if let Ok(text) = bytes.utf8() {
      contents += [model.input_content(entry.path, text, vendored(entry.path, found.vendored_roots), links)]
    } else {
      issues += [model.issue("non_utf8", "dependency input is not UTF-8", path: entry.path)]
    }
  }

  let result = adapters.extract(contents, labels, policy)
  let external = commands.extract(files.files)?
  let data = wire.repository_data(
    repo.name,
    repo.tags,
    inputs,
    issues + result.issues,
    result.projects,
    result.components + external.components,
    result.instances + external.instances,
    result.edges,
  )?
  Ok(store.Inspection(data:, commit:))
}

## Inspect a resolved catalog path and retain checkout failures as coverage data.
export proc inspect(repo: Repository, root: Path, policy: registry_report.Policy) -> Result[store.Inspection, Error] {
  if (root.is_symlink() ?? false) or ! (root.is_dir() ?? false) {
    return unavailable(repo, "checkout_missing", "no checkout at the catalogued path")
  }

  let marker = fp"{root}/.git"
  let inside = checkout.git(root, ["rev-parse", "--is-inside-work-tree"])
  if let Err(problem) = inside { return unavailable(repo, "git_failure", problem.message) }
  let status = inside?
  if ! ((marker.exists() ?? false) and ! (marker.is_symlink() ?? true) and status.ok and status.stdout.trim() == "true") {
    return unavailable(repo, "checkout_missing", "the catalogued path is not a Git work tree")
  }

  let origin = checkout.git(root, ["config", "--get-all", "remote.origin.url"])
  if let Err(problem) = origin { return unavailable(repo, "git_failure", problem.message) }
  let remote = origin?
  let urls = [line.trim() for line in remote.stdout.split("\n") if line.trim() != ""]
  if ! (remote.ok and urls.len() == 1 and checkout.origin_problem(repo.name, urls[0]) == null) {
    return unavailable(repo, "origin_mismatch", "origin does not match the catalogued repository")
  }

  let head = git_reads.default_commit(root)
  if let Err(problem) = head { return unavailable(repo, "default_ref_missing", problem.message) }
  let commit = head?
  let tree = git.tree(root, commit)
  if let Err(problem) = tree { return unavailable(repo, "git_failure", problem.message, commit) }
  inspect_tree(repo, root, commit, tree?, policy)
}

proc inspect_catalog(
  data: intent.Object,
  repo: Repository,
  policy: registry_report.Policy,
) -> Result[store.Inspection, Error] {
  let location = checkout.location(data, repo.name)
  if let Err(problem) = location {
    return unavailable(repo, "checkout_missing", f"cannot resolve the checkout path: {problem.message}")
  }

  inspect(repo, location?, policy)
}

pure name(repo: Repository) -> Str { repo.name }

## Return ordered inspection results before performing any inventory writes.
export proc all(
  data: intent.Object,
  repos: List[Repository],
  policy: registry_report.Policy,
  workers: Int,
) -> Result[List[store.Inspection], Error] {
  fail "workers must be at least one" when workers < 1
  return Ok([]) when repos.is_empty()
  let jobs = if workers < repos.len() { workers } else { repos.len() }
  let rows = repos |> sort-by(name) |> par-map(jobs:) { |repo| inspect_catalog(data, repo, policy) } |> collect()
  var results: List[store.Inspection] = [row? for row in rows]
  Ok(results)
}
