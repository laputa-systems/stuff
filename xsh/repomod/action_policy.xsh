##! Verify remote pins and transitive local action coverage.

use action_graph
use action_lock
use action_uses
use finding
use workflows

const id = "gha-syntax"
const lock_path = ".github/workflows/actions.lock"

## Resolve the action policy relative to the selected catalog.
export proc read(root: Path) [fs, env, error] -> Result[action_lock.ActionPins, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  action_lock.read(root, catalog.parent() / "policy/actions.toml")
}

pure diagnostic(
  repository: Str,
  path: Str,
  item: action_uses.Use,
  message: Str,
  code: Str,
  fixable: Bool,
) -> finding.Finding {
  let row = finding.finding(repository, id, path, message, fixable: fixable and item.rewritable)
  {...row, code: code, line: item.line, column: item.column}
}

## Check a complete set of files, including callers of composite actions.
export proc approvals(
  root: Path,
  repository: Str,
  paths: List[Str],
  pins: action_lock.ActionPins,
) [fs, error] -> Result[List[finding.Finding], Error] {
  var rows: List[finding.Finding] = []
  var uses: Map[Str, List[action_uses.Use]] = {}
  for path in paths {
    guard let source = (root / path).read_text() else { |problem|
      rows += [finding.finding(repository, id, path, problem.message, "operational")]
      continue
    }
    guard let items = action_uses.discover(source, action_graph.workflow(path)) else { continue }
    uses = uses.set(path, items)
    for item in items {
      guard let reference = item.reference else { continue }
      if let issue = action_lock.issue(pins, reference, path) {
        rows += [diagnostic(repository, path, item, issue.message, issue.kind, issue.kind != "unknown-action")]
      }
    }
  }

  if (root / lock_path).is_file() ?? false {
    let files = [path for path in paths if path in uses]
    let graph = action_graph.build(files, uses)
    for migration in action_graph.migrations(graph, files) {
      let {path, invocation: item, ..} = migration
      let message = f"{item.value} uses remote actions. Migrate to $/{item.value[2..]} for lockfile coverage."
      let fixable = action_graph.workflow(path) or path.starts_with(".github/actions/")
      rows += [diagnostic(repository, path, item, message, "unmigrated-local-action", fixable)]
    }
  }

  Ok(rows)
}

## Keep workflow-lint diagnostics before approval failures.
export proc check(
  root: Path,
  repository: Str,
  fork: Bool,
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  let files = workflows.action_files(root, repository, fork)?
  return Ok(files.problems) when files.paths.is_empty()
  let rows = files.problems + workflows.lint(root, repository, files.paths)?
  guard let pins = read(root) else { |problem|
    return Ok([@rows, finding.finding(repository, id, null, problem.message, "operational")])
  }
  Ok(rows + approvals(root, repository, files.paths, pins)?)
}
