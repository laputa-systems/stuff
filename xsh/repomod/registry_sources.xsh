##! Discover and inspect dependency registry sources.

use finding
use registry_packages
use registry_plan
use registry_report
use workspace

## Validated registry policy supplied by the caller.
export type Policy = registry_report.Policy

pure key(row: finding.Finding) -> Str { (row.file ?? "") + "\0" + row.message }

proc walk(root: Path, directory: Path, excludes: List[Str]) -> List[Path] {
  guard let children = fs.children(directory) else { return [] }
  collect {
    for child in children {
      let path = child.path
      let name = path.name()
      let relative = f"{path.relative_to(root)}"
      if path.is_dir() ?? false {
        continue when name in [".git", ".venv", ".work", "node_modules", "target", "vendor"] or (path.is_symlink() ?? false) or workspace.excluded(
          excludes,
          relative,
        )
        yield @walk(root, path, excludes)
      } else if name in ["Cargo.lock", "pnpm-lock.yaml", "package-lock.json", "uv.lock"] {
        yield path
      }
    }
  }
}

# Build output and caches hold other projects' lockfiles that no change here can fix.
proc ignored_directories(root: Path) [fs, process] -> List[Str] {
  return [] unless (root / ".git").exists() ?? false
  let listed = try run.capture --text --timeout=120s GIT_OPTIONAL_LOCKS=0 git -C $root ls-files -z \
    --others --ignored --exclude-standard --directory
  guard let result = listed else { return [] }
  return [] unless result.status.ok
  [item for item in result.stdout.split("\0") if item.ends_with("/")]
}

proc findings(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
  policy: Policy,
) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let files = walk(root, root, [@workspace.workspace_excluded(root), @ignored_directories(root)])
  var rows = []
  let cargos = [path for path in files if path.name() == "Cargo.lock"]
  let pnpms = [path for path in files if path.name() == "pnpm-lock.yaml"]
  let npms = [path for path in files if path.name() == "package-lock.json"]
  let pythons = [path for path in files if path.name() == "uv.lock"]
  for lock in cargos {
    rows += registry_packages.cargo_config(root, repository, lock.parent(), policy)?
    rows += registry_packages.cargo_lock(root, repository, ignored, lock, policy)?
  }

  var npm_dirs = [path.parent() for path in [@pnpms, @npms]]
  if (root / "package.json").is_file() ?? false { npm_dirs += [root] }
  for directory in set.from(npm_dirs).to_list() {
    rows += registry_packages.npm_config(root, repository, directory, policy)?
  }

  for lock in pnpms { rows += registry_packages.pnpm_lock(root, repository, ignored, lock, policy)? }
  for lock in npms { rows += registry_packages.package_lock(root, repository, ignored, lock, policy)? }
  var python_dirs = [path.parent() for path in pythons]
  if (root / "pyproject.toml").is_file() ?? false { python_dirs += [root] }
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
) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  registry_plan.plan(root, findings(root, repository, tags, ignored, policy)?, policy, relock)
}
