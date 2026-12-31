##! Synchronize selected checkouts, prepare mirrors and publish checked repairs.

use deps
use fix_batch
use fix_push
use fleet.github
use fleet.intent
use fleet.views
use handoff_model as model
use lint
use rule
use selection
use sync

## Consumer migrations require explicit selection.
export pure select_fixers(rules: List[Str]) -> Result[List[Str], Error] {
  lint.validate_rules(rules)
  let fixers = [
    entry.id
    for entry in rule.registry()
    if entry.fixer
      and (entry.id in rules or (rules.is_empty() and entry.id not in ["compile-cache", "fleet-policy"]))
  ]
  fail "selected rules have no automatic fixer" when fixers.is_empty()
  Ok(fixers)
}

## Refuse unpublished policy before synchronizing or modifying any consumer checkout.
export pure published(status: fix_push.PolicyStatus) -> Result[Unit, Error] {
  let files = status.paths
  if ! files.is_empty() {
    let more = if files.len() > 8 { f" and {files.len() - 8} more" } else { "" }
    let shown = if files.len() > 8 { files[..8] } else { files }
    fail f"refusing to fix: these policy and rule sources differ from {status.branch}: {shown.join(", ")}{more}; merge the policy change to {status.branch} and sync this checkout before publishing fixes"
  }

  Ok()
}

## Share the publication boundary with resolved release handoffs.
export proc repair(
  data: intent.Object,
  repositories: List[rule.Repo],
  selected: List[Str],
  workers: Int,
  mirror: Bool,
  auto_merge: Bool,
  explicit: Bool,
  cap: Int,
  connection: github.Client,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  fail "the pull request cap must be between 1 and 8" unless cap >= 1 and cap <= 8
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  published(fix_push.unpublished_policy(root, pin_head: "fleet-policy" in selected)?)
  let names = [repo.name for repo in repositories]
  let before = github.metadata(names, connection)?
  let targets = collect {
    for name in names {
      let remote = intent.object_at(before, name)?
      yield name unless intent.field(remote, "archived") is true
    }
  }
  let synced = sync.run_checkouts(data, targets, workers, connection)?
  let remotes = github.metadata(names, connection)?
  let mirrored = if mirror and ("python-standard" in selected or "audit-upgrades" in selected) {
    deps.mirror_selected(data, views.inventory(data)?, targets, remotes, false, workers, "mirror: ")?
  } else {
    0
  }
  let status = fix_batch.run_batch(
    data,
    repositories,
    selected,
    remotes,
    workers,
    auto_merge,
    cap,
    connection,
    explicit,
    released,
  )?
  Ok(if synced == 0 and mirrored == 0 and status == 0 { 0 } else { 1 })
}

## Dry runs validate selectors and rule availability without accessing remotes or writing.
export proc run_fix(
  data: intent.Object,
  filters: selection.Filters,
  workers: Int,
  dry_run: Bool,
  mirror: Bool,
  auto_merge: Bool,
  cap: Int,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  fail "the pull request cap must be between 1 and 8" unless cap >= 1 and cap <= 8
  let inventory = views.inventory(data)?
  let matches = selection.repositories(inventory, filters)?
  let names = selection.tiered(inventory, matches, .Maintenance, ! filters.repos.is_empty())?
  let selected = select_fixers(filters.rules)?
  if dry_run {
    print f"selected fixers: {selected.join(", ")}"
    print f"selected repositories: {names.join(", ")}"
    return Ok(0)
  }

  let connection = github.client()
  let remotes = github.metadata(names, connection)?
  let repositories: List[rule.Repo] = collect {
    for name in names {
      let remote = intent.object_at(remotes, name)?
      guard let private = intent.field(remote, "private").require(Bool) else {
        fail f"visibility unavailable for {name}"
      }
      yield lint.target(name, inventory.get(name)?, private)?
    }
  }
  repair(data, repositories, selected, workers, mirror, auto_merge, ! filters.repos.is_empty(), cap, connection)
}
