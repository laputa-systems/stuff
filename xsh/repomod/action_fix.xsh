##! Prepare action pin and lockfile edits in a disposable worktree.

use action_graph
use action_lock
use action_plan
use action_policy
use action_uses
use actions_pins
use fleet.intent
use workflows

const lock_path = ".github/workflows/actions.lock"

type Context = {repository: Str, paths: List[Str], pins: Map[Str, actions_pins.Pin]}

proc prepare(scratch: Path, context: Any) [fs, process, env, error] {
  let input = context.require(Context)?
  let previous = action_lock.read_lock(scratch)?
  let directory = fs.open_root(scratch)?
  defer { directory.close() }
  var targets = []
  var changed = []
  var sources: Map[Str, Str] = {}
  for path in input.paths {
    let relative = fp"{path}".require(RelPath)?
    let source = directory.read_text(relative)?
    let workflow = action_graph.workflow(path)
    guard let rewritten = action_uses.rewrite(source, workflow, input.pins, null) else { |problem|
      fail f"cannot rewrite {path}: {problem.message}"
    }
    if rewritten.source != source {
      directory.write_atomic(relative, rewritten.source, replace: "regular_or_absent")
      if ! workflow { changed += [path] }
    }

    if rewritten.lock_needed or (rewritten.source != source and path in previous.workflows) { targets += [path] }
    sources = sources.set(path, rewritten.source)
  }

  let locked = (scratch / lock_path).is_file() ?? false
  if ! targets.is_empty() or locked {
    var uses: Map[Str, List[action_uses.Use]] = {}
    for path in input.paths {
      uses = uses.set(path, action_uses.discover(sources.get(path)?, action_graph.workflow(path))?)
    }

    let graph = action_graph.build(input.paths, uses)
    for migration in action_graph.migrations(graph, input.paths) {
      if action_graph.workflow(migration.path) and migration.invocation.rewritable { targets += [migration.path] }
    }

    for entry in graph.local {
      continue unless entry.key.starts_with(".github/actions/")
      let original = sources.get(entry.key)?
      let migrated = action_graph.rewrite(original, entry.value)?
      if original != migrated {
        directory.write_atomic(fp"{entry.key}".require()?, migrated, replace: "regular_or_absent")
        changed += [entry.key]
      }
    }

    if ! locked { changed += graph.remote }
    for path in action_graph.affected(graph, changed) {
      if action_graph.workflow(path) { targets += [path] }
    }
  }

  var lock = previous
  if ! targets.is_empty() {
    lock = action_plan.generate(scratch, intent.sorted(set.from(targets).to_list()), input.pins, true)?
  }

  let approved = action_lock.ActionPins(pins: input.pins, lock:)
  let rows = action_policy.approvals(scratch, input.repository, input.paths, approved)?
  let remaining = [f"{row.file ?? "None"}: {row.message}" for row in rows if row.fixable or row.kind == "operational"]
  fail remaining.join("; ") unless remaining.is_empty()
  Ok()
}

## Refuse incomplete file inventories before creating a scratch checkout.
export proc plan(root: Path, repository: Str, fork: Bool) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let files = workflows.action_files(root, repository, fork)?
  if ! files.problems.is_empty() {
    fail [f"{row.file ?? "None"}: {row.message}" for row in files.problems].join("; ")
  }

  return Ok({}) when files.paths.is_empty()
  let pins = action_policy.read(root)?
  let input = Context(repository:, paths: intent.sorted(files.paths), pins: pins.pins)
  action_plan.scratch_plan(root, set.from([@files.paths, lock_path]), prepare, input)
}
