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
const unapproved = "workflow differs from the approved template or uses an unverified policy revision"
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

type Inputs = {template: Str, actions: Str, reader: Str}

proc inputs(name: Str = "fleet-policy.yml") -> Result[Inputs, Error] {
  let policy = policy_root()
  Ok({template: (policy / name).read_text()?, actions: (policy / "actions.toml").read_text()?, reader: work_reader.reader_commit})
}

# The files that produced a workflow at the revision it pins, or none when that revision lacks them.
proc pinned_inputs(checkout: Path, revision: Str) -> Result[Inputs?, Error] {
  let files = collect {
    for name in ["fleet/policy/fleet-policy.yml", "fleet/policy/actions.toml", "xsh/fleet/work_reader.xsh"] {
      let shown = run.capture --text git -C $checkout show f"{revision}:{name}"
      return Ok(null) unless shown.status.ok
      yield shown.stdout
    }
  }
  let reader = rx"(?m)^export const reader_commit = .([0-9a-f]{40}).$".captures(files[2])
  return Ok(null) unless reader.len() == 2
  Ok({template: files[0], actions: files[1], reader: reader[1]})
}

proc render(root: Path, revision: Str, given: Inputs) -> Result[Str, Error] {
  let pins = actions_pins.parse(given.actions)?
  guard let branch = ci_workflow.default_branch(root)? else { fail "cannot determine the default branch" }
  fail "unsupported default branch" unless rx"^[A-Za-z0-9_][A-Za-z0-9_./-]*$".matches(branch)
  fail "expected an immutable Stuff revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let template = given.template.replace("WORK_READER_REVISION", with: given.reader)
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

## Only an exact predecessor is eligible for a reviewed upgrade.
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
  let current = refs.len() == 2 and source == render(root, refs[1], inputs()?)?
  let previous = ! current and refs.len() == 2 and source == render(root, refs[1], inputs("fleet-policy.pre-reader")?)?
  if refs.len() == 2 {
    if (current or previous) and (root / lock).kind()? != null {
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
        if ! current and ! previous {
          let origin = pinned_inputs(checkout, refs[1])?
          if origin != null and source == render(root, refs[1], origin)? {
            return Ok([finding.finding(repository, id, path, "the approved workflow changed after the pinned Stuff policy", fixable: true)])
          }
          return Ok([finding.finding(repository, id, path, unapproved)])
        }
        if previous {
          return Ok([finding.finding(repository, id, path, "upgrade the pinned fleet-policy workflow to include the decision reader", fixable: true)])
        }
        if refs[1] != git.commit_id(checkout, "HEAD")? {
          let minimum = (policy_root() / "fleet-policy.minimum").read_text()?.trim()
          fail "expected a commit in fleet-policy.minimum" unless rx"^[0-9a-f]{40}$".matches(minimum)
          let published = run.capture --text git -C $checkout merge-base --is-ancestor $minimum HEAD
          fail "fleet-policy.minimum is not in this Stuff history" unless published.status.ok
          let recent = run.capture --text git -C $checkout merge-base --is-ancestor $minimum refs[1]
          if ! recent.status.ok {
            return Ok([finding.finding(repository, id, path, f"the pinned Stuff policy is older than {minimum[..12]}", fixable: true)])
          }
        }
        let same = run.capture --text git -C $checkout diff --quiet refs[1] HEAD -- fleet/policy/fleet-policy.yml
        return Ok([]) when same.status.ok
      }
    }
  }
  Ok([finding.finding(repository, id, path, unapproved)])
}

## The published-policy guard in fix protects the Stuff revision used for new installations.
export proc plan(root: Path, repository: Str, private: Bool) -> Result[Map[Str, Str], Error] {
  let rows = check(root, repository, private)?
  fail "expected one fixable fleet-policy workflow" unless rows.len() == 1 and rows[0].fixable
  let checkout = policy_root().parent().parent()
  let source = render(root, git.commit_id(checkout, "HEAD")?, inputs()?)?
  let files: Map[Str, Str] = {".github/workflows/fleet-policy.yml": source}
  if (root / lock).kind()? == null { Ok(files) } else { workflow_plan.lock(root, files) }
}
