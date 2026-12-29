##! Reject newly observed nonpreferred provider uses against a specified inventory revision.
use dependency_convergence as audit
use deps
use fleet_policy
use owner_gate
use stdlib.git

cli main(base: Str, root = p".", xsh_links = "") [fs, process, env, net, time, error, io] {
  if xsh_links != "" {
    audit.verify_xsh_links(root, fp"{xsh_links}")
    print "Verified both XSH products against the supplied Crabc build evidence."
  }
  if let Ok(previous) = e"FLEET_POLICY_BASE_TREE" {
    let checkout = fp"{previous}"
    let repository = e"GITHUB_REPOSITORY"?
    let expected = e"GITHUB_SHA"?
    fail "policy checkout differs from the base" unless git.commit_id(checkout, "HEAD")? == base
    fail "candidate checkout differs from the event" unless git.commit_id(root, "HEAD")? == expected
    owner_gate.validate_changes(checkout, root, repository, expected)
    let new_gates = owner_gate.regressions(checkout, root, repository)?
    for item in new_gates { eprint f"owner-gate {item.file ?? ""} {item.message}" }
    fail f"{new_gates.len()} owner-gate regressions" unless new_gates.is_empty()
    if let Ok(gates) = owner_gate.check(root, repository) {
      for item in gates { eprint f"owner-gate (report only) {item.file ?? ""} {item.message}" }
    } else {
      eprint "owner-gate (report only) coverage unavailable"
    }
    let violations = audit.source_regressions(repository, checkout, root)? + fleet_policy.conflicts(root, repository)?
    for item in violations { eprint f"{item.rule} {item.file ?? ""} {item.message}" }
    fail f"{violations.len()} source policy regressions" unless violations.is_empty()
    print f"Compared {repository} with the preceding source tree."
    return when repository != "laputa-systems/stuff"
  }
  let policy_root = if e"FLEET_POLICY_BASE_TREE" is Ok(_) { p"." } else { root }
  let {missing, lost, added, unreviewed} = deps.convergence_regressions(root, base, policy_root)?
  let messages = [
    @[f"{name} · missing baseline record" for name in missing],
    @[f"{name} · lost complete coverage" for name in lost],
    @[audit.describe(item) for item in added],
    @[f"{name} · new or changed compile-cache exception needs a specific workflow job, producer ticket and owner review point" for name in unreviewed],
  ]
  for message in messages |> sort |> collect() { eprint $message }
  fail f"{messages.len()} convergence regressions" unless messages.is_empty()
  print "No new recorded provider uses or losses of complete coverage."
}
