##! Render a change-aware wrapper for a reviewed single-job workflow.
use actions_pins

type Object = Map[Str, Any]

const workflow_path = ".github/workflows/ci.yml"
const table_path = ".github/ci-changed-paths.txt"

pure job_data(source: Str, job: Str) -> Result[Object, Error] {
  let jobs = (yaml.decode(source)?.require(Object)?.get("jobs") ?? null).require(Object)?
  fail "workflow is not a single job" unless jobs.len() == 1 and job in jobs
  jobs.get(job)?.require()
}

# Deleting the excluded files makes every full run prove that no step reads them.
pure without_excluded(source: Str, job: Str, excluded: List[Str]) -> Result[Str, Error] {
  let steps = (job_data(source, job)?.get("steps") ?? null).require(List[Object])?
  let checkouts = [step for step in steps if ((step.get("uses") ?? null).require(Str) ?? "").starts_with("actions/checkout@")]
  fail "the job must check out once, in its first step" unless checkouts.len() == 1 and steps[0] == checkouts[0]
  let options = (steps[0].get("with") ?? {}).require(Object)?
  fail "the job must check out its own revision at the workspace root" when "path" in options or "repository" in options or "ref" in options
  let sections = source.split("    steps:\n")
  fail "unsupported workflow layout" unless sections.len() == 2
  let command = f"rm -f -- {excluded.join(" ")}"
  let entries = sections[1].split("\n      - ")
  fail "the job has no step after its checkout" when entries.len() < 2
  let output = f"{sections[0]}    steps:\n" + [entries[0], f"name: Remove the files that cannot select this job\n        run: {command}", @entries[1..]].join("\n      - ")
  let rendered = (job_data(output, job)?.get("steps") ?? null).require(List[Object])?
  fail "unsupported workflow layout" unless rendered.len() == steps.len() + 1 and rendered[0] == steps[0] and (rendered[1].get("run") ?? null) == command and rendered[2..] == steps[1..]
  Ok(output)
}

## Wrap a reviewed job while retaining its required check name.
export pure render(source: Str, job: Str, name: Str, excluded: List[Str], action: Str, checkout: Str) -> Result[Str, Error] {
  fail "invalid job" unless rx"^[A-Za-z0-9_-]+$".matches(job) and job != "changes"
  fail "invalid check name" unless rx"^[A-Za-z0-9 _()-]+$".matches(name)
  fail "no reviewed paths" when excluded.is_empty()
  for item in excluded {
    fail "work records select the full suite" when item == "work" or item.starts_with("work/")
    fail "invalid reviewed path" unless rx"^[A-Za-z0-9_./-]+$".matches(item) and ! item.starts_with("/") and ".." not in item.split("/") and "." not in item.split("/")
  }
  let data = job_data(source, job)?
  fail "unsupported job" when "if" in data or "needs" in data or "strategy" in data or "uses" in data
  fail "unexpected check name" unless (data.get("name") ?? null) == name
  let marker = f"  {job}:\n    name: {name}\n"
  fail "unsupported workflow layout" unless source.split(marker).len() == 2
  let changed = r"""  changes:
    runs-on: ubuntu-26.04-arm
    permissions:
      contents: read
      actions: read
    outputs:
      build: ${{ fromJSON(steps.filter.outputs.groups).build }}
    steps:
      - uses: CHECKOUT
        with:
          fetch-depth: 2
          persist-credentials: false
      - id: filter
        uses: ACTION
        with:
          mode: changes
          table: TABLE
""".replace("CHECKOUT", with: checkout).replace("ACTION", with: action).replace("TABLE", with: table_path)
  let condition = r"""    needs: changes
    if: ${{ needs.changes.outputs.build != 'false' }}
"""
  let gate = r"""  JOB:
    name: NAME
    if: ${{ always() }}
    needs: [changes, impact-JOB]
    runs-on: ubuntu-26.04-arm
    permissions:
      contents: read
    steps:
      - uses: ACTION
        with:
          mode: aggregate
          needs: ${{ toJSON(needs) }}
          skippable: ${{ needs.changes.result == 'success' && needs.changes.outputs.build == 'false' && 'impact-JOB' || '' }}
""".replace("JOB", with: job).replace("NAME", with: name).replace("ACTION", with: action)
  let replacement = changed + f"  impact-{job}:\n    name: {name} (full)\n" + condition
  let output = without_excluded(source, job, excluded)?.replace(marker, with: replacement) + gate
  let _ = yaml.decode(output)?.require(Object)?
  Ok(output)
}

## Reviewed workflow and paths outside its product inputs.
export type Scope = {name: Str, workflow: Str, job: Str, check: Str, excluded: List[Str]}

type Policy = {repository: List[Scope]}
type Generation = {original: Str, workflow: Str, table: Str}

# Null means the checkout lacks the reviewed revision.
proc generation(root: Path, selected: Scope) -> Result[Generation?, Error] {
  let revision = f"{selected.workflow}:{workflow_path}"
  let original = run.capture --text git -C $root show $revision
  return Ok(null) unless original.status.ok
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let pins = actions_pins.parse((catalog.parent() / "policy/actions.toml").read_text()?)?
  let filter = pins.get("laputa-systems/buildlib/ci-filter")?
  fail "ci-filter must be an inline SHA pin" unless actions_pins.lock_policy(filter) == "inline-sha"
  let action = actions_pins.action_ref("laputa-systems/buildlib/ci-filter", filter, false)
  let checkout = actions_pins.action_ref("actions/checkout", pins.get("actions/checkout")?, false)
  let workflow = render(original.stdout, selected.job, selected.check, selected.excluded, action, checkout)?
  let table = "@groups build\n.github/** *\n" + [f"{item} -\n" for item in selected.excluded].join("")
  Ok(Generation(original: original.stdout, workflow:, table:))
}

## Read the explicitly reviewed consumer scope.
export proc scope(repository: Str) [fs, env, error] -> Result[Scope?, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = toml.decode((catalog.parent() / "policy/ci-impact.toml").read_text()?)?.require(Policy)?
  let matches = [entry for entry in policy.repository if entry.name == repository]
  fail f"duplicate impact scope: {repository}" when matches.len() > 1
  return Ok(null) when matches.is_empty()
  let selected = matches[0]
  fail f"invalid reviewed workflow revision for {repository}" unless rx"^[0-9a-f]{40}$".matches(selected.workflow)
  Ok(selected)
}

## Plan only the exact reviewed workflow; drift requires requalification.
export proc plan(root: Path, repository: Str) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  guard let selected = scope(repository)? else { return Ok({}) }
  for item in [".github", ".github/workflows", workflow_path, table_path] {
    fail f"unsafe CI path: {item}" when (root / item).kind()? == "symlink"
  }
  return Ok({}) unless (root / workflow_path).is_file() and ! (root / table_path).exists()
  guard let desired = generation(root, selected)? else { return Ok({}) }
  return Ok({}) unless (root / workflow_path).read_text()? == desired.original
  Ok({[workflow_path]: desired.workflow, [table_path]: desired.table})
}

## Verify that a registered consumer still uses its reviewed generated gate and table.
export proc qualified(root: Path, repository: Str) [fs, process, env, error] -> Result[Bool, Error] {
  guard let selected = scope(repository)? else { return Ok(false) }
  guard let expected = generation(root, selected)? else { fail f"cannot load reviewed workflow {selected.workflow}:{workflow_path}" }
  let workflow = root / workflow_path
  let table = root / table_path
  return Ok(false) unless workflow.is_file() and table.is_file()
  Ok(workflow.read_text()? == expected.workflow and table.read_text()? == expected.table)
}
