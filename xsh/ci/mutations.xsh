##! Replay specific native decision changes against their committed XSHT witnesses.

type Change = {shard: Str, source: Str, witness: Str, before: Str, after: Str}

const changes = [
  Change(
    shard: "matrix",
    source: "repomod/workflow_checks",
    witness: "matrix_combinations_test.xsh::excludes_match_only_present_axes",
    before: "key not in combo.values or !cell_equal",
    after: "key in combo.values and !cell_equal",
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

proc trial(change: Change) {
  let source = fp"xsh/{change.source}.xsh"
  let text = source.read_text()?
  fail f"{change.shard} requires exactly one mutation site" unless text.split(change.before).len() == 2
  exercise(change, false)
  source.write_atomic(text.replace(change.before, with: change.after))
  exercise(change, true)
  print f"{change.shard}: detected by {change.witness}"
}

cli main(shard = "all") [fs, process, env, time, error, io] with {
  name: "repomod-mutants",
  help: "Replay the native mutation controls for HEAD, optionally selecting --shard NAME.",
} {
  let selected = [item for item in changes if shard == "all" or item.shard == shard]
  fail f"unknown mutation shard: {shard}" when selected.is_empty()
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let directory = tmp.host_path()?
  let archive = directory / "source.tar"
  let packed = run.capture --text git archive -o $archive HEAD xsh xsht-config.ini fleet/policy
  fail packed.stderr unless packed.status.ok
  for item in selected {
    let root = directory / item.shard
    root.mkdir()
    let unpacked = run.capture --text tar -xf $archive -C $root
    fail unpacked.stderr unless unpacked.status.ok
    cd (root) { trial(item) }
  }
}
