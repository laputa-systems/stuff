##! Select and run isolated benchmark workloads.
use suite

cli main(action: Str) [fs, process, env, time, error, io] {
  if action == "list" {
    print "selection\tedit\tharness selection and preflight self-tests\testimated seconds"
    print "preview-render\tchange\tcanonical preview render and golden content\testimated seconds"
    exit 0
  }

  if action not in ["check", "run"] {
    eprint f"bench: unknown action: {action}"
    exit 2
  }

  let selected = suite.select(e"TIER" ?? "edit", e"WORKLOAD" ?? "", (e"ALLOW_FULL" ?? "") == "1") ?? {
    eprint f"bench: {.message}"
    exit 1
  }
  let root = p".".resolve()?
  suite.preflight(root, selected) ?? {
    eprint f"bench: {.message}"
    exit 1
  }
  for name in selected { print f"selected: {name} ({if name == "selection" { "edit" } else { "change" }})" }
  if action == "check" {
    print "preflight passed; dry selection only"
    exit 0
  }

  for name in selected {
    let result = if name == "selection" { suite.run_selection() } else { suite.run_preview(root) }
    if let Err(problem) = result {
      eprint f"bench: {problem.message}"
      exit 1
    }
  }
}
