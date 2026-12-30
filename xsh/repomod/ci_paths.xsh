##! Paths whose changes need no product CI on a pull request.

type Object = Map[Str, Any]
type Policy = {docs: List[Str], required: List[Str]}

const policy_workflow = ".github/workflows/fleet-policy.yml"
# The fleet-policy workflow checks these records on every pull request, once its pin has the work reader.
const reader = "FLEET_WORK_READER_PATH:"
const records = "work/**"
const docs = ["AGENTS.md", "TODO.md", "docs/**"]

proc read_policy() -> Result[Policy, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  toml.decode((catalog.parent() / "policy/ci-paths.toml").read_text()?)?.require()
}

## The paths one workflow should ignore on pull requests, or none when it must see every change.
export proc expected(root: Path, repository: Str, workflow: Str) [fs, env, error] -> Result[List[Str], Error] {
  return Ok([]) when workflow == policy_workflow or (root / policy_workflow).kind()? != "file"
  let policy = read_policy()?
  return Ok([]) when repository in policy.required
  # Lint checks prose too.
  let lint = workflow in [".github/workflows/lint.yml", ".github/workflows/lint.yaml"]
  let prose = if repository in policy.docs and ! lint { docs } else { [] }
  return Ok(prose) unless reader in (root / policy_workflow).read_text()?
  # Only the policy workflow reads its own file, but lint checks every workflow.
  Ok(if lint { [records] } else { [@prose, records, policy_workflow] })
}

pure listed(value: Any) -> List[Str] {
  if let Ok(single) = value.require(Str) { [single] } else { value.require(List[Str]) ?? [] }
}

## The paths a pull request trigger skips without the policy allowing it. A repository that requires a
## product check may skip nothing; any other may skip its own paths, but records and prose only by policy.
export proc excess(repository: Str, options: Object, allowed: List[Str]) [fs, env, error] -> Result[List[Str], Error] {
  let ignored = listed(options.get("paths-ignore") ?? null)
  return Ok([]) when ignored.is_empty()
  let required = repository in read_policy()?.required
  Ok([path for path in ignored if path not in allowed and (required or path in docs or path.starts_with("work/") or path.starts_with("*"))])
}

## Whether a pull request trigger skips nothing but work records, prose and the policy workflow.
export pure light(options: Object) -> Bool {
  guard let ignored = (options.get("paths-ignore") ?? null).require(List[Str]) else { return false }
  "paths" not in options and ! ignored.is_empty() and [path for path in ignored if path not in [@docs, records, policy_workflow]].is_empty()
}
