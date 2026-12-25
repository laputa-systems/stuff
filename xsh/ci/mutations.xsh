##! Specific native decision changes and their committed XSHT witnesses.

## One decision change and the test that must detect it.
export type Change = {shard: Str, source: Str, witness: Str, before: Str, after: Str}

## Every protected decision.
export const changes = [
  Change(
    shard: "matrix",
    source: "repomod/workflow_checks",
    witness: "matrix_combinations_test.xsh::excludes_match_only_present_axes",
    before: "key not in combo.values or ! cell_equal",
    after: "key in combo.values and ! cell_equal",
  ),
  Change(
    shard: "snapshot-entries",
    source: "repomod/dependency_store",
    witness: "snapshot_entries_test.xsh::recorded_commit_requires_present_commit_and_matching_state",
    before: " and prior.state == state",
    after: "",
  ),
  Change(
    shard: "fix-publish",
    source: "repomod/fix_push",
    witness: "fix_push_test.xsh::remote_default_advance_blocks_publication",
    before: "remote_head != base_head",
    after: "remote_head == base_head",
  ),
  Change(
    shard: "checkout-path",
    source: "fleet/checkout",
    witness: "checkout_path_test.xsh::resolves_personal_and_organization_paths",
    before: "personal.lower() == parts[0].lower()",
    after: "personal == parts[0]",
  ),
  Change(
    shard: "catalog-load",
    source: "fleet/api",
    witness: "catalog_load_test.xsh::owner_names_tags_and_primary_rules",
    before: "distinct.len() != tags.len()",
    after: "distinct.len() > tags.len()",
  ),
  Change(
    shard: "policy-selection",
    source: "repomod/selection",
    witness: "policy_selection_test.xsh::repository_selection_refuses_ambiguous_unknown_and_invalid_filters",
    before: "candidates.len() > 1",
    after: "candidates.len() > 2",
  ),
  Change(
    shard: "lint-ignored",
    source: "repomod/lint",
    witness: "lint_test.xsh::lint_skips_the_rules_a_repository_ignores",
    before: " and entry.id not in ignored",
    after: "",
  ),
  Change(
    shard: "lint-remote-ignored",
    source: "repomod/lint",
    witness: "lint_test.xsh::lint_skips_the_rules_a_repository_ignores",
    before: " if id not in job.repo.ignored",
    after: "",
  ),
  Change(
    shard: "fix-ignored",
    source: "repomod/fix_batch",
    witness: "fix_batch_test.xsh::a_batch_skips_the_fixers_a_repository_ignores",
    before: " if id not in item.repository.ignored",
    after: "",
  ),
  Change(
    shard: "fix-rebuild-ignored",
    source: "repomod/fix_repository",
    witness: "fix_repository_test.xsh::rebuild_withdraws_ignored_prior_fix",
    before: "id not in repository.ignored and ",
    after: "",
  ),
]

proc exercise(change: Change, mutated: Bool) {
  let id = "xsh/repomod/" + change.witness
  let result = run.capture --text --timeout=90s xsht test --exact-id $id
  let report = result.stdout + result.stderr
  if mutated {
    fail f"{id} survived or failed outside its assertions:\n{report}" unless result.status.shell_code()? == 1
      and f"{id} ... FAILED" in report and "AssertionError.Failed" in report and "0 passed; 1 failed; 0 skipped" in report
  } else {
    fail f"{id} baseline failed:\n{report}" unless result.status.ok and f"{id} ... ok" in report and "1 passed; 0 failed; 0 skipped" in report
  }
}

## Apply one change to the copied source in the current directory and require its witness to fail.
export proc trial(change: Change) {
  let source = fp"xsh/{change.source}.xsh"
  let text = source.read_text()?
  fail f"{change.shard} requires exactly one mutation site" unless text.split(change.before).len() == 2
  exercise(change, false)
  source.write_atomic(text.replace(change.before, with: change.after))
  exercise(change, true)
  print f"{change.shard}: detected by {change.witness}"
}
