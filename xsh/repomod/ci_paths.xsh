##! Paths whose changes need no product CI on a pull request.

type Object = Map[Str, Any]
type Policy = {docs: List[Str], required: List[Str]}

const tickets = "work/tickets"
const policy_workflow = ".github/workflows/fleet-policy.yml"
# The fleet-policy workflow checks these records on every pull request.
const records = "work/**"
const docs = ["AGENTS.md", "TODO.md", "docs/**"]

## The paths one workflow should ignore on pull requests, or none when it must see every change.
export proc expected(root: Path, repository: Str, workflow: Str) [fs, env, error] -> Result[List[Str], Error] {
  return Ok([]) when workflow == policy_workflow or (root / tickets).kind()? != "dir" or (root / policy_workflow).kind()? != "file"
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = toml.decode((catalog.parent() / "policy/ci-paths.toml").read_text()?)?.require(Policy)?
  return Ok([]) when repository in policy.required
  # Lint checks prose too.
  let lint = workflow in [".github/workflows/lint.yml", ".github/workflows/lint.yaml"]
  Ok(if repository in policy.docs and ! lint { [@docs, records] } else { [records] })
}

## Whether a pull request trigger skips nothing but work records and prose.
export pure light(options: Object) -> Bool {
  guard let ignored = (options.get("paths-ignore") ?? null).require(List[Str]) else { return false }
  "paths" not in options and ! ignored.is_empty() and [path for path in ignored if path not in [@docs, records]].is_empty()
}
