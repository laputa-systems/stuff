##! Lock generated workflows in a disposable worktree and return validated changes.

use action_graph
use action_lock
use action_plan
use action_uses
use actions_pins

type Context = {workflows: List[Str], changes: Map[Str, Str], pins: Map[Str, actions_pins.Pin]}
const lock_path = ".github/workflows/actions.lock"

proc prepare(scratch: Path, context: Any) [fs, process, env, error] -> Result[Unit, Error] {
  let input = context.require(Context)?
  let _ = action_lock.read_lock(scratch)?
  for relative in input.workflows {
    let file = scratch / relative
    file.parent().mkdir()
    file.write_atomic(input.changes.get(relative)?)
  }
  let updated = action_plan.generate(scratch, input.workflows, input.pins, false)?
  let approved = action_lock.ActionPins(pins: input.pins, lock: updated)
  for relative in input.workflows {
    let source = input.changes.get(relative)?
    fail f"gh actions-lock unexpectedly rewrote {relative}" unless (scratch / relative).read_text()? == source
    for item in action_uses.discover(source, true)? {
      guard let reference = item.reference else { continue }
      guard let pin = input.pins.get(action_lock.action_name(reference)) else { continue }
      if reference.lockable and reference.ref == pin.version {
        if let issue = action_lock.issue(approved, reference, relative) { fail f"{relative}: {issue.message}" }
      }
    }
  }
  Ok()
}

pure workflow(path: Str) -> Bool {
  let parts = [part for part in path.split("/") if part != "" and part != "."]
  ! path.starts_with("/") and action_graph.workflow(parts.join("/"))
}

## Preserve unrelated planned changes and lock any planned workflows.
export proc lock(root: Path, changes: Map[Str, Str]) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  let workflows = [entry.key for entry in changes if workflow(entry.key)] |> sort |> collect()
  return Ok(changes) when workflows.is_empty()
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = catalog.parent() / "policy/actions.toml"
  let source = policy.read_text() ?? { fail f"cannot read approved action pins at {policy}: {.message}" }
  let pins = actions_pins.parse(source)?
  let allowed = set.from([@workflows, lock_path])
  let updated = action_plan.scratch_plan(root, allowed, prepare, Context(workflows:, changes:, pins:))?
  var result = changes
  for entry in updated { result = result.set(entry.key, entry.value) }
  Ok(result)
}
