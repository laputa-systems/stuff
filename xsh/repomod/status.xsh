##! Collect local checkout, cached CI, and GitHub repository status.

use fleet.facts
use fleet.github
use fleet.intent
use fleet.views

## Repository selectors accepted by the status command.
export type Selection = {repos: List[Str], tags: List[Str], include_private: Bool}

pure select(rows: Map[Str, intent.Object], filters: Selection) -> Result[List[Str]] {
  let managed = [
    row.key
    for row in rows
    if intent.field(row.value, "management") is "managed" and ! (intent.field(row.value, "recorded_archived") is true)
  ]
  var selected = managed
  if ! filters.repos.is_empty() {
    selected = []
    for raw in filters.repos {
      let name = raw.lower()
      let candidates = [
        repo
        for repo in managed
        if repo.lower() == name or (! ("/" in name) and repo.split("/")[-1].lower() == name)
      ]
      fail f"repository is not catalogued: {raw}" when candidates.is_empty()
      fail f"repository is ambiguous: {raw}" when candidates.len() > 1
      selected = [@selected, candidates[0]]
    }
  }

  Ok(
    [
      name
      for name in selected
      if [tag for tag in filters.tags if ! (tag in intent.field(rows.get(name)?, "tags").require(List[Str])?)].is_empty()
    ],
  )
}

proc visibility() -> intent.Object {
  let home = e"HOME" ?? ""
  let cache = e"XDG_CACHE_HOME" ?? f"{home}/.cache"
  let file = fp"{cache}/repomod/visibility.json"
  if let Ok(document) = codec.read("json", file) {
    if let Ok(root) = document.require(intent.Object) {
      return intent.object_at(root, "entries") ?? {}
    }
  }

  {}
}

## Observe selected repositories without fetching from Git checkouts.
export proc collect(
  data: intent.Object,
  filters: Selection,
  offline: Bool,
  override: Path?,
) [fs, net, process, env, time, error] -> Result[List[intent.Object], Error] {
  let inventory = views.inventory(data)?
  let selected = select(inventory, filters)?
  var remotes: intent.Object = {}
  var observed_pulls: github.Pulls? = null
  if ! offline and ! selected.is_empty() {
    let result = github.metadata(selected, github.client())?
    remotes = result
  }

  let cached = visibility()
  var missing = []
  var names = []
  for name in selected {
    let private = intent.field(intent.object_at(remotes, name)?, "private").require(Bool)
    let fallback = intent.field(intent.object_at(cached, name)?, "private").require(Bool)
    var value = null
    if let Ok(public_flag) = private {
      value = public_flag
    } else if let Ok(cached_flag) = fallback {
      value = cached_flag
    }

    if value == null {
      missing = [@missing, name]
    } else if ! (value is true) or filters.include_private or ! filters.repos.is_empty() {
      names = [@names, name]
    }
  }

  fail f"visibility is not cached for {missing.join(", ")}; run once without --offline" when offline and ! missing.is_empty()
  fail f"cannot read the visibility of {missing[0]}: GitHub did not report it" unless missing.is_empty()
  if override != null {
    fail "--checkout requires exactly one --repo that selects one repository" when filters.repos.len() != 1 or names.len() != 1
  }

  if ! offline and ! names.is_empty() {
    observed_pulls = github.pull_requests(names, github.client())?
  }

  let report = facts.status_report(
    data,
    inventory,
    names,
    remotes,
    time.now() * 1000000,
    offline,
    observed_pulls,
    override,
  )?
  if override != null {
    fail f"{override} is not a valid checkout of {names[0]}" unless intent.field(report.rows[0], "origin_valid") is true
  }

  Ok(report.rows)
}

## Filter attention rows by local dirtiness or a failing observation.
export pure matches(row: intent.Object, dirty: Bool, failed: Bool) -> Bool {
  return false when dirty and ! (intent.field(row, "dirty") is true)
  return true unless failed
  let workflows = intent.field(row, "workflows").require(List[intent.Object]) ?? []
  let pulls = intent.field(row, "open_prs").require(List[intent.Object]) ?? []
  let upstream = intent.field(row, "upstream").require(intent.Object) ?? {}
  let ci_failed = intent.field(row, "ci_state") is "failed" or ! [item for item in workflows if intent.field(
    item,
    "state",
  ) is "failed"].is_empty()
  (! (intent.field(row, "ci_exempt") is true) and ci_failed)
    or ! [pull for pull in pulls if intent.field(pull, "mergeable") is "CONFLICTING"].is_empty()
    or (intent.field(upstream, "behind_by").require(Int) ?? 0) > 0
}

## Render local and CI attention in human output.
export proc render(rows: List[intent.Object], details: Bool) [error, io] {
  var first = true
  for row in rows {
    let name = intent.field(row, "repository").require(Str)?
    let local = intent.field(row, "local").require(Str)?
    let ci = intent.field(row, "ci").require(Str)?
    let state = intent.field(row, "ci_state").require(Str)?
    let exempt = intent.field(row, "ci_exempt") is true
    var items = []
    if local != "clean" and local != "missing" {
      items = [@items, f"  local: {local}"]
    }

    if ! exempt and ! (state in ["passed", "none"]) {
      items = [@items, f"  ci: {ci}"]
    }

    if ! exempt and intent.field(row, "workflows") is null {
      items = [@items, "  workflows: unavailable"]
    }

    if ! items.is_empty() {
      if ! first { print "" }
      print $name
      for item in items { print $item }
      first = false
    }

    if details and ! exempt {
      if let Ok(problem) = intent.field(row, "ci_error").require(Str) {
        io.write_stderr(f"  {name}: CI detail: {problem}\n")
      }
    }
  }

  Ok()
}
