##! Distribute a read-only, revision-bound policy check to enrolled consumers.

use action_lock
use actions_pins
use ci_workflow
use dependency_convergence
use dependency_store
use finding
use fleet.work_reader
use stdlib.git
use workflow_checks
use workflow_plan
use workflows

const id = "fleet-policy"
## The dedicated policy workflow expected by the repomod merge gate.
export const path = ".github/workflows/fleet-policy.yml"
const lock = ".github/workflows/actions.lock"
const integrated = ["laputa-systems/stuff", "laputa-systems/xsh"]

proc policy_root() [env] -> Path {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  catalog.parent() / "policy"
}

## Whether this repository requires a separate policy workflow.
export proc eligible(repository: Str, private: Bool) [fs, env, error] -> Result[Bool, Error] {
  # These two consumers integrate the source check directly into their aggregate gate.
  return Ok(false) when private or repository in integrated
  let file = policy_root() / "convergence.toml"
  Ok(repository in dependency_convergence.enrollments(file.read_text()?)?)
}

proc render(root: Path, revision: Str) -> Result[Str, Error] {
  let policy = policy_root()
  let pins = actions_pins.parse((policy / "actions.toml").read_text()?)?
  guard let branch = ci_workflow.default_branch(root)? else { fail "cannot determine the default branch" }
  fail "unsupported default branch" unless rx"^[A-Za-z0-9_][A-Za-z0-9_./-]*$".matches(branch)
  fail "expected an immutable Stuff revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let template = (policy / "fleet-policy.yml").read_text()?.replace("WORK_READER_REVISION", with: work_reader.reader_commit)
  let checkout = actions_pins.action_ref("actions/checkout", pins.get("actions/checkout")?, (root / lock).kind()? != null)
  Ok(template.replace("DEFAULT_BRANCH", with: branch).replace("STUFF_REVISION", with: revision).replace("actions/checkout@CHECKOUT_REVISION", with: checkout))
}

## Reserve the dedicated check name across consumer workflows.
export proc conflicts(root: Path, repository: Str) -> Result[List[finding.Finding], Error] {
  return Ok([]) when repository in integrated
  let files = workflows.files(root, repository, id, false)?
  return Ok(files.problems) unless files.problems.is_empty()
  for other in files.paths {
    continue when other == path
    let source = (root / other).read_text()?
    guard let claimed = workflow_checks.declares_check(source, id) else {
      return Ok([finding.finding(repository, id, other, "cannot inspect workflow job names", "operational")])
    }
    if claimed {
      return Ok([finding.finding(repository, id, other, "inspect existing fleet-policy job before enrollment")])
    }
  }
  Ok([])
}

## Require an exact workflow shape and a published policy ancestor. Never replace an existing job.
export proc check(root: Path, repository: Str, private: Bool) -> Result[List[finding.Finding], Error] {
  return Ok([]) unless eligible(repository, private)
  let file = root / path
  dependency_store.refuse_symlinks(file)
  let problems = conflicts(root, repository)?
  return Ok(problems) unless problems.is_empty()
  if file.kind()? == null {
    return Ok([finding.finding(repository, id, path, "missing the pinned fleet-policy workflow", fixable: true)])
  }
  let source = file.read_text()?
  let refs = rx"(?m)^          ref: ([0-9a-f]{40})$".captures(source)
  if refs.len() == 2 and source == render(root, refs[1])? {
    if (root / lock).kind()? != null {
      let approved = action_lock.read(root, policy_root() / "actions.toml")?
      let pin = approved.pins.get("actions/checkout")?
      let reference = action_lock.ActionRef(name: "actions/checkout", ref: pin.version, lockable: true)
      if let issue = action_lock.issue(approved, reference, path) {
        return Ok([finding.finding(repository, id, lock, issue.message)])
      }
    }
    let checkout = policy_root().parent().parent()
    let result = run.capture --text git -C $checkout merge-base --is-ancestor refs[1] HEAD
    if result.status.ok {
      let pinned = run.capture --text git -C $checkout show f"{refs[1]}:fleet/policy/convergence.toml"
      if pinned.status.ok and repository in dependency_convergence.enrollments(pinned.stdout)? {
        return Ok([])
      }
    }
  }
  Ok([finding.finding(repository, id, path, "workflow differs from the approved template or uses an unverified policy revision")])
}

## The published-policy guard in fix protects the Stuff revision used for new installations.
export proc plan(root: Path, repository: Str, private: Bool) -> Result[Map[Str, Str], Error] {
  let rows = check(root, repository, private)?
  fail "expected one missing fleet-policy workflow" unless rows.len() == 1 and rows[0].fixable
  let checkout = policy_root().parent().parent()
  let source = render(root, git.commit_id(checkout, "HEAD")?)?
  let files: Map[Str, Str] = {".github/workflows/fleet-policy.yml": source}
  if (root / lock).kind()? == null { Ok(files) } else { workflow_plan.lock(root, files) }
}
