##! Discover and inspect dependency registry sources.

use checkout_tree
use finding
use fleet.intent
use registry_packages
use registry_plan
use registry_report
use workspace

## Validated registry policy supplied by the caller.
export type Policy = registry_report.Policy

const lock_names = ["Cargo.lock", "pnpm-lock.yaml", "package-lock.json", "uv.lock"]

pure key(row: finding.Finding) -> Str { (row.file ?? "") + "\0" + row.message }

proc locks(root: Path) -> Result[List[Path], Error] {
  let excluded = workspace.workspace_excluded(root) + workspace.ignored_directories(root)
  let entries = checkout_tree.walk(root, [".git", ".venv", ".work", "node_modules", "target", "vendor"], excluded)?
  Ok([root / entry.relative for entry in entries if entry.name in lock_names])
}

proc findings(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  policy: Policy,
) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let files = locks(root)?
  var rows = []
  let cargos = [path for path in files if path.name() == "Cargo.lock"]
  let pnpms = [path for path in files if path.name() == "pnpm-lock.yaml"]
  let npms = [path for path in files if path.name() == "package-lock.json"]
  let pythons = [path for path in files if path.name() == "uv.lock"]
  for lock in cargos {
    rows += registry_packages.cargo_config(root, repository, lock.parent(), ignored, policy)?
    rows += registry_packages.cargo_lock(root, repository, ignored, lock, policy)?
  }

  var npm_dirs = [path.parent() for path in [@pnpms, @npms]]
  if (root / "package.json").kind()? == "file" { npm_dirs += [root] }
  for directory in set.from(npm_dirs).to_list() {
    rows += registry_packages.npm_config(root, repository, directory, policy)?
  }

  for lock in pnpms { rows += registry_packages.pnpm_lock(root, repository, ignored, lock, policy)? }
  for lock in npms { rows += registry_packages.package_lock(root, repository, ignored, lock, policy)? }
  var python_dirs = [path.parent() for path in pythons]
  if (root / "pyproject.toml").kind()? == "file" { python_dirs += [root] }
  for directory in set.from(python_dirs).to_list() {
    rows += registry_packages.python_config(root, repository, directory, policy)?
  }

  for lock in pythons { rows += registry_packages.uv_lock(root, repository, ignored, lock, policy)? }
  var unique: List[finding.Finding] = []
  for row in rows { if row not in unique { unique += [row] } }
  Ok(unique |> sort-by(key) |> collect())
}

## Check registry sources under the supplied fleet policy.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  policy: Policy,
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  if policy.enforce { findings(root, repository, tags, ignored, policy) } else { Ok([]) }
}

## Plan registry configuration changes and, when requested, isolated uv relocks.
export proc plan(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  policy: Policy,
  relock = true,
  cargo_catalog: intent.Object? = null,
  npm_catalog: intent.Object? = null,
) [fs, net, process, env, error] -> Result[Map[Str, Str], Error] {
  let rows = findings(root, repository, tags, ignored, policy)?
  registry_plan.plan(root, rows, ignored, policy, relock, cargo_catalog, npm_catalog)
}
