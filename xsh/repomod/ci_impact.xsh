##! Render a change-aware wrapper for a reviewed single-job workflow.
use actions_pins

type Object = Map[Str, Any]

## Wrap a reviewed job while retaining its required check name.
export pure render(source: Str, job: Str, name: Str, baseline: Str, excluded: List[Str], action: Str, checkout: Str) -> Result[Str, Error] {
  fail "invalid baseline" unless rx"^[0-9a-f]{40}$".matches(baseline)
  fail "invalid job" unless rx"^[A-Za-z0-9_-]+$".matches(job)
  fail "invalid check name" unless rx"^[A-Za-z0-9 _()-]+$".matches(name)
  fail "no reviewed paths" when excluded.is_empty()
  for item in excluded {
    fail "invalid reviewed path" unless rx"^[A-Za-z0-9_./-]+$".matches(item) and ! item.starts_with("/") and ".." not in item.split("/") and "." not in item.split("/")
  }
  let doc = yaml.decode(source)?.require(Object)?
  let jobs = (doc.get("jobs") ?? null).require(Object)?
  fail "workflow is not a single job" unless jobs.len() == 1 and job in jobs
  let data = jobs.get(job)?.require(Object)?
  fail "unsupported job" when "if" in data or "needs" in data or "strategy" in data or "uses" in data
  fail "unexpected check name" unless (data.get("name") ?? null) == name
  let marker = f"  {job}:\n    name: {name}\n"
  fail "unsupported workflow layout" unless source.split(marker).len() == 2
  let excluded_inputs = [@excluded, ".github/ci-changed-paths.txt", ".github/workflows/ci.yml", ".github/workflows/actions.lock"]
  let exclude_args = [f"':(exclude){item}'" for item in excluded_inputs].join(" ")
  let changed = r"""  changes:
    runs-on: ubuntu-26.04-arm
    permissions:
      contents: read
      actions: read
    outputs:
      build: ${{ fromJSON(steps.filter.outputs.groups).build }}
      clean: ${{ steps.boundary.outputs.clean }}
    steps:
      - uses: CHECKOUT
        with:
          fetch-depth: 0
          persist-credentials: false
      - id: boundary
        run: |
          if git diff --quiet BASELINE HEAD -- . EXCLUDES; then
            echo 'clean=true' >> "$GITHUB_OUTPUT"
          else
            echo 'clean=false' >> "$GITHUB_OUTPUT"
          fi
      - id: filter
        uses: ACTION
        with:
          mode: changes
          table: .github/ci-changed-paths.txt
""".replace("CHECKOUT", with: checkout).replace("BASELINE", with: baseline).replace("EXCLUDES", with: exclude_args).replace("ACTION", with: action)
  let condition = r"""    needs: changes
    if: ${{ needs.changes.outputs.build != 'false' || needs.changes.outputs.clean != 'true' }}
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
          skippable: ${{ needs.changes.result == 'success' && needs.changes.outputs.build == 'false' && needs.changes.outputs.clean == 'true' && 'impact-JOB' || '' }}
      - if: ${{ needs.changes.result != 'success' || (needs.impact-JOB.result != 'success' && !(needs.changes.outputs.build == 'false' && needs.changes.outputs.clean == 'true' && needs.impact-JOB.result == 'skipped')) }}
        run: exit 1
""".replace("JOB", with: job).replace("NAME", with: name).replace("ACTION", with: action)
  let replacement = changed + f"  impact-{job}:\n    name: {name} (full)\n" + condition
  let output = source.replace(marker, with: replacement) + gate
  let _ = yaml.decode(output)?.require(Object)?
  Ok(output)
}

## Reviewed workflow and paths outside its product inputs.
export type Scope = {name: Str, baseline: Str, workflow: Str, job: Str, check: Str, excluded: List[Str]}

type Policy = {repository: List[Scope]}

proc references() -> Result[List[Str]] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let pins = actions_pins.parse((catalog.parent() / "policy/actions.toml").read_text()?)?
  let filter = pins.get("laputa-systems/buildlib/ci-filter")?
  fail "ci-filter must be an inline SHA pin" unless actions_pins.lock_policy(filter) == "inline-sha"
  Ok([actions_pins.action_ref("laputa-systems/buildlib/ci-filter", filter, false), actions_pins.action_ref("actions/checkout", pins.get("actions/checkout")?, false)])
}

## Read the explicitly reviewed consumer scope.
export proc scope(repository: Str) [fs, env, error] -> Result[Scope?, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = toml.decode((catalog.parent() / "policy/ci-impact.toml").read_text()?)?.require(Policy)?
  let matches = [entry for entry in policy.repository if entry.name == repository]
  fail f"duplicate impact scope: {repository}" when matches.len() > 1
  return Ok(null) when matches.is_empty()
  let selected = matches[0]
  fail f"invalid reviewed revisions for {repository}" unless rx"^[0-9a-f]{40}$".matches(selected.baseline) and rx"^[0-9a-f]{40}$".matches(selected.workflow)
  Ok(selected)
}

## Plan only the exact reviewed workflow; drift requires requalification.
export proc plan(root: Path, repository: Str) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  guard let selected = scope(repository)? else { return Ok({}) }
  let relative = ".github/workflows/ci.yml"
  let file = root / relative
  for item in [".github", ".github/workflows", relative, ".github/ci-changed-paths.txt"] {
    fail f"unsafe CI path: {item}" when (root / item).kind()? == "symlink"
  }
  return Ok({}) unless file.is_file()
  let revision = f"{selected.workflow}:{relative}"
  let original = run.capture --text git -C $root show $revision
  return Ok({}) unless original.status.ok
  let source = file.read_text()?
  let table = "@groups build\n.github/** *\n" + [f"{item} -\n" for item in selected.excluded].join("")
  let refs = references()?
  let desired = render(original.stdout, selected.job, selected.check, selected.baseline, selected.excluded, refs[0], refs[1])?
  let mapping = root / ".github/ci-changed-paths.txt"
  if source == original.stdout {
    return Ok({}) when mapping.exists()
    return Ok({[relative]: desired, ".github/ci-changed-paths.txt": table})
  }
  return Ok({}) unless mapping.is_file() and mapping.read_text()? == table
  let matches = rx"git diff --quiet ([0-9a-f]{40}) HEAD --".captures(source)
  return Ok({}) when matches.is_empty()
  let prior = render(original.stdout, selected.job, selected.check, matches[1], selected.excluded, refs[0], refs[1])?
  return Ok({}) unless source == prior and source != desired
  Ok({[relative]: desired})
}

## Detect product changes since the reviewed input baseline.
export proc stale(root: Path, repository: Str) [fs, process, env, error] -> Result[Bool, Error] {
  guard let selected = scope(repository)? else { return Ok(false) }
  let excluded = [@selected.excluded, ".github/ci-changed-paths.txt", ".github/workflows/ci.yml", ".github/workflows/actions.lock"]
  let paths = [f":(exclude){item}" for item in excluded]
  let result = run.capture --text git -C $root diff --quiet $selected.baseline HEAD -- . @paths
  let status = result.status.exit_code()?
  fail "cannot compare the reviewed input baseline" when status != 0 and status != 1
  Ok(status == 1)
}

## Verify that a registered consumer still uses its reviewed generated gate and table.
export proc qualified(root: Path, repository: Str) [fs, process, env, error] -> Result[Bool, Error] {
  guard let selected = scope(repository)? else { return Ok(false) }
  let relative = ".github/workflows/ci.yml"
  let revision = f"{selected.workflow}:{relative}"
  let original = run.capture --text git -C $root show $revision
  fail f"cannot load reviewed workflow {revision}" unless original.status.ok
  let refs = references()?
  let expected = render(original.stdout, selected.job, selected.check, selected.baseline, selected.excluded, refs[0], refs[1])?
  let table = "@groups build\n.github/** *\n" + [f"{item} -\n" for item in selected.excluded].join("")
  let workflow = root / relative
  let mapping = root / ".github/ci-changed-paths.txt"
  return Ok(false) unless workflow.is_file() and mapping.is_file()
  Ok(workflow.read_text()? == expected and mapping.read_text()? == table)
}
