##! Validate TODO.md with the owned `todo` tool, as it is and as a merge would leave it. Two branches
##! can file the same ticket ID, or move one ticket to two places, and still merge cleanly in Git.
##! A repository whose tickets are typed records has no TODO.md and nothing to check here.

type Verdict = {ok: Bool, errors: List[Str]}

proc errors(directory: Path) -> Result[List[Str], Error] {
  let out = cd (directory) { run.capture --text --timeout=30s todo --file TODO.md check --json }?
  let answer = json.decode(out.stdout) ?? null
  guard let verdict = answer.require(Verdict) else { fail f"todo check: {out.stderr.trim()}" }
  fail "todo check failed without naming an error" when ! verdict.ok and verdict.errors.is_empty()
  Ok(verdict.errors)
}

proc merged(root: Path, onto: Str) -> Result[Str?, Error] {
  let tree = run.capture --text --timeout=60s git -C $root merge-tree --write-tree --name-only $onto HEAD
  if ! tree.status.ok {
    fail f"cannot merge HEAD into {onto}:\n{tree.stdout}{tree.stderr}".trim()
  }

  let id = tree.stdout.trim()
  let listed = run.capture --text --timeout=60s git -C $root ls-tree --name-only $id -- TODO.md
  fail f"cannot inspect the tree merged into {onto}: {listed.stderr.trim()}" unless listed.status.ok
  return Ok(null) when listed.stdout == ""
  let shown = run.capture --text --timeout=60s git -C $root show f"{id}:TODO.md"
  fail f"cannot read TODO.md merged into {onto}: {shown.stderr.trim()}" unless shown.status.ok
  Ok(shown.stdout)
}

## Every problem in the checkout's TODO.md and, given a revision, in the TODO.md that merging HEAD
## into it would produce.
export proc problems(root: Path, onto: Str?) [fs, process, env, error] -> Result[List[Str], Error] {
  let current = if fp"{root}/TODO.md".exists() { [f"TODO.md: {item}" for item in errors(root)?] } else { [] }
  guard let target = onto else { return Ok(current) }
  guard let landed = merged(root, target)? else { return Ok(current) }
  let scratch = fs.tempdir()?
  scratch.write(p"TODO.md", landed)
  Ok(current + [f"TODO.md merged into {target}: {item}" for item in errors(scratch.host_path()?)?])
}
