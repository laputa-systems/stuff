##! Collect checkout, CI, release, upstream and pull request status, and render what needs attention.

use fleet.cache
use fleet.checkout
use fleet.facts
use fleet.github
use fleet.intent
use fleet.remote_status
use fleet.views
use selection

const escape = "\u{1b}"
const nanoseconds = 1000000000
const visibility_ttl = 3600

## The status command's options. `checkout_override` needs one selected repository.
export type Options = {
  filters: selection.Filters,
  offline: Bool,
  refresh: Bool,
  checkout_override: Path?,
}

## Status rows with the checks behind each row's CI state.
export type Report = {rows: List[intent.Object], checks: Map[Str, List[github.Check]]}

pure fresh_private(entry: intent.Object, offline: Bool, now: Int) -> Bool? {
  let private = intent.field(entry, "private")
  let fetched = cache.epoch_ns(intent.field(entry, "fetched_at"))
  return null when fetched < 0
  return null unless offline or now - fetched < visibility_ttl * nanoseconds
  if let Ok(value) = private.require(Bool) { value } else { null }
}

pure cached_private(entry: intent.Object) -> Bool? {
  return null when cache.epoch_ns(intent.field(entry, "fetched_at")) < 0
  if let Ok(value) = intent.field(entry, "private").require(Bool) { value } else { null }
}

type Visibility = {private: Set[Str]}

proc visibility(names: List[Str], remotes: intent.Object, offline: Bool, now: Int) -> Result[Visibility] {
  let file = cache.forge_file(github.api_base(), "visibility.json")
  let cached = cache.read(file)
  var private: Set[Str] = set.empty()
  var expired = []
  for name in names {
    let known = fresh_private(intent.object_at(cached.entries, name) ?? {}, offline, now)
    if known == null {
      expired = [@expired, name]
    } else if known is true {
      private = private.add(name)
    }
  }

  return Ok({private}) when expired.is_empty()
  if offline {
    let reason = if cached.problem == null { "" } else { f" ({cached.problem})" }
    fail f"visibility is not cached for {expired.join(", ")}{reason}; run once without --offline"
  }

  var entries = cached.entries
  for name in expired {
    let remote = intent.object_at(remotes, name)?
    let previous = cached_private(intent.object_at(cached.entries, name) ?? {})
    var value = false
    if let Ok(reported) = intent.field(remote, "private").require(Bool) {
      value = reported
      entries = entries.set(name, {private: reported, fetched_at: now.float() / 1000000000.0})
    } else if previous != null {
      value = previous is true
    } else if (intent.field(remote, "error").require(Str) ?? "") != github.inaccessible {
      let problem = intent.field(remote, "error").require(Str) ?? "GitHub did not report it"
      fail f"cannot read the visibility of {name}: {problem}"
    }

    if value {
      private = private.add(name)
    }
  }

  cache.update(file, cached.entries, entries)
  Ok({private})
}

## Observe the selected repositories without fetching from Git remotes.
export proc collect(
  data: intent.Object,
  options: Options,
) [fs, net, process, env, time, error] -> Result[Report, Error] {
  let inventory = views.inventory(data)?
  let selected = selection.repositories(inventory, options.filters)?
  let offline = options.offline
  let now = time.now() * 1000000
  var connection = github.Client(base: "", token: "")
  var remotes: intent.Object = {}
  if ! offline and ! selected.is_empty() {
    connection = github.client()
    if let Err(problem) = github.authorization(connection) {
      fail f"cannot read the visibility of {selected[0]}: {problem.message}"
    }

    remotes = github.metadata(selected, connection, hidden_is_inaccessible: true)?
  }

  let hidden = visibility(selected, remotes, offline, now)?.private
  let named = ! options.filters.repos.is_empty()
  let names = [name for name in selected if options.filters.include_private or named or ! (name in hidden)]
  var override = null
  let requested = options.checkout_override
  if requested != null {
    fail "--checkout requires exactly one --repo that selects one repository" when options.filters.repos.len() != 1
      or names.len() != 1
    override = checkout.validated(requested, names[0])?
  }

  var forks: Set[Str] = set.empty()
  for name in names {
    if "fork" in intent.field(inventory.get(name)?, "tags").require(List[Str])? {
      forks = forks.add(name)
    }
  }

  let listed: intent.Object = {name: intent.field(remotes, name) for name in names if name in remotes}
  var pulls: github.Pulls? = null
  var observed: remote_status.Observed? = null
  if offline {
    observed = remote_status.offline(names, forks, options.refresh, now)?
  } else if ! names.is_empty() {
    pulls = github.pull_requests(names, connection)?
    observed = remote_status.live(connection, names, forks, listed, options.refresh, now)?
  }

  let report = facts.status_report(data, inventory, names, listed, now, offline, pulls, override, observed)?
  var checks: Map[Str, List[github.Check]] = {}
  if observed != null {
    for item in observed.ci {
      checks = checks.set(item.key, item.value.checks)
    }
  }

  Ok({rows: report.rows, checks})
}

pure conflicting(row: intent.Object) -> List[intent.Object] {
  let pulls = intent.field(row, "open_prs").require(List[intent.Object]) ?? []
  [pull for pull in pulls if intent.field(pull, "mergeable") is "CONFLICTING"]
}

pure behind_upstream(row: intent.Object) -> Bool {
  let upstream = intent.field(row, "upstream").require(intent.Object) ?? {}
  (intent.field(upstream, "behind_by").require(Int) ?? 0) > 0
}

## Keep rows that pass the local-changes and failing-observation filters.
export pure matches(row: intent.Object, dirty: Bool, failed: Bool) -> Bool {
  return false when dirty and ! (intent.field(row, "dirty") is true)
  return true unless failed
  let workflows = intent.field(row, "workflows").require(List[intent.Object]) ?? []
  let ci_failed = intent.field(row, "ci_state") is "failed" or ! [item for item in workflows if intent.field(
    item,
    "state",
  ) is "failed"].is_empty()
  (! (intent.field(row, "ci_exempt") is true) and ci_failed) or ! conflicting(row).is_empty() or behind_upstream(row)
}

enum Area {
    Local,
    Ci,
    Workflows,
    Pulls,
    Upstream,
    Release,
}

enum Level { Good, Attention, Failing, Muted }

type Item = {area: Area, label: Str, level: Level, url: Str?, running: Bool}

## One workflow or repository status for the dashboard and its frozen preview.
export type StatusItem = {area: Str, label: Str, level: Str, url: Str?, running: Bool}

pure observation(area: Area, label: Str, level: Level, url: Str? = null, running = false) -> Item {
  {area, label, level, url: if url == "" { null } else { url }, running}
}

pure area_label(area: Area) -> Str {
  match area {
    Local => "local"
    Ci => "CI"
    Workflows => "workflows"
    Pulls => "PRs"
    Upstream => "upstream"
    Release => "release"
  }
}

## Share the terminal's visibility and severity policy with the static dashboard.
export pure dashboard_items(row: intent.Object) -> List[StatusItem] {
  [StatusItem(
    area: area_label(item.area),
    label: item.label,
    level: level_code(item.level),
    url: item.url,
    running: item.running,
  ) for item in status_items(row)]
}

pure level_code(level: Level) -> Str {
  match level {
    Good => "32"
    Attention => "33"
    Failing => "31"
    Muted => "90"
  }
}

pure state_level(state: Str) -> Level {
  if state == "passed" {
    .Good
  } else if state == "failed" {
    .Failing
  } else if state in [
    "pending",
    "cancelled",
    "unknown",
    "stale",
  ] {
    .Attention
  } else {
    .Muted
  }
}

pure workflow_label(state: Str) -> Str {
  match state {
    "passed" => "PASS"
    "failed" => "FAIL"
    "pending" => "RUN"
    "cancelled" => "CANCEL"
    "skipped" => "SKIP"
    "neutral" => "NEUTRAL"
    "none" => "NONE"
    "stale" => "STALE"
    else => "UNKNOWN"
  }
}

pure string(row: intent.Object, key: Str) -> Str? {
  if let Ok(value) = intent.field(row, key).require(Str) { value } else { null }
}

pure integer(row: intent.Object, key: Str) -> Int? {
  if let Ok(value) = intent.field(row, key).require(Int) { value } else { null }
}

pure cached_suffix(row: intent.Object) -> Str {
  let age = integer(row, "age_seconds")
  if intent.field(row, "cached") is true and age != null { f" (cached {age}s)" } else { "" }
}

pure local_surfaced(row: intent.Object) -> Bool {
  let local = string(row, "local") ?? ""
  intent.field(row, "stale_local_work") is true or ! [prefix for prefix in [
    "missing",
    "invalid",
    "detached",
    "dirty",
    "diverged",
    "ahead",
    "behind",
    "not observed",
  ] if local.starts_with(prefix)].is_empty()
}

pure local_level(local: Str, stale: Bool) -> Level {
  if local.starts_with("missing") or local.starts_with("invalid") or stale {
    .Failing
  } else if ! [prefix for prefix in [
    "dirty",
    "diverged",
    "ahead",
    "behind",
    "detached",
    "not observed",
  ] if local.starts_with(prefix)].is_empty() {
    .Attention
  } else {
    .Good
  }
}

pure upstream_item(upstream: intent.Object) -> Item? {
  let parent = string(upstream, "parent") ?? ""
  let state = string(upstream, "state") ?? "unknown"
  let behind = integer(upstream, "behind_by")
  let ahead = integer(upstream, "ahead_by")
  let failed = intent.field(upstream, "error") != null or state == "unknown"
  return null unless (behind ?? 0) > 0 or failed or parent == ""
  let suffix = cached_suffix(upstream)
  let label = if parent == "" {
    f"unavailable{suffix}"
  } else if failed {
    f"{parent} unavailable{suffix}"
  } else if state == "identical" {
    f"{parent} in sync{suffix}"
  } else if state == "ahead" and ahead != null {
    f"{parent} ahead {ahead}{suffix}"
  } else if behind != null and ahead != null and ahead > 0 {
    f"{parent} behind {behind} · ahead {ahead}{suffix}"
  } else if behind != null {
    f"{parent} behind {behind}{suffix}"
  } else {
    f"{parent} {state}{suffix}"
  }

  let level: Level = if parent != "" and ! failed and state == "identical" { .Good } else { .Attention }
  observation(.Upstream, label, level)
}

pure release_item(release: intent.Object) -> Item? {
  let state = string(release, "state") ?? "unknown"
  let commits = integer(release, "commits_since")
  let failed = intent.field(release, "error") != null or state == "unknown"
  return null unless failed or state == "diverged" or (state == "behind" and (commits ?? 0) >= remote_status.release_stale_commits)
  let suffix = cached_suffix(release)
  let tag = string(release, "tag") ?? ""
  let name = if intent.field(release, "prerelease") is true { f"{tag} (prerelease)" } else { tag }
  var level: Level = .Attention
  let label = if failed {
    f"unavailable{suffix}"
  } else if state == "no-releases" {
    f"no releases{suffix}"
  } else if tag == "" {
    f"unavailable{suffix}"
  } else if state == "up-to-date" {
    level = .Good
    f"{name} · up to date{suffix}"
  } else if state == "diverged" and commits != null {
    f"{name} · {commits} since (diverged){suffix}"
  } else if commits != null {
    f"{name} · {commits} since{suffix}"
  } else {
    f"{name} {state}{suffix}"
  }

  observation(.Release, label, level, string(release, "url"))
}

pure status_items(row: intent.Object) -> List[Item] {
  var items: List[Item] = []
  if local_surfaced(row) {
    let local = string(row, "local") ?? ""
    items = [@items, observation(.Local, local, local_level(local, intent.field(row, "stale_local_work") is true))]
  }

  if ! (intent.field(row, "ci_exempt") is true) {
    let state = string(row, "ci_state") ?? "unknown"
    let known = intent.field(row, "workflows")
    let workflows = known.require(List[intent.Object]) ?? []
    let failed_workflows = ! [item for item in workflows if intent.field(item, "state") is "failed"].is_empty()
    if ! (state in ["passed", "none"]) and ! (state == "failed" and failed_workflows) {
      items = [@items, observation(.Ci, string(row, "ci") ?? state, state_level(state), running: state == "pending")]
    }

    if known == null {
      items = [@items, observation(.Workflows, "unavailable", .Attention)]
    } else {
      for workflow in workflows {
        let result = string(workflow, "state") ?? "unknown"
        if ! (result in ["passed", "skipped"]) {
          let name = string(workflow, "name") ?? ""
          items = [
            @items,
            observation(
              .Workflows,
              f"{workflow_label(result)} {name}",
              state_level(result),
              string(workflow, "url"),
              result == "pending",
            ),
          ]
        }
      }
    }
  }

  for pull in conflicting(row) {
    let number = integer(pull, "number")
    let shown = if number == null { "?" } else { f"{number}" }
    let mergeable = string(pull, "mergeable") ?? "UNKNOWN"
    let merge_state = string(pull, "merge_state") ?? "UNKNOWN"
    items = [@items, observation(.Pulls, f"#{shown} {mergeable}·{merge_state}", .Failing, string(pull, "url"))]
  }

  if let Ok(upstream) = intent.field(row, "upstream").require(intent.Object) {
    let item = upstream_item(upstream)
    if item != null {
      items = [@items, item]
    }
  }

  if let Ok(release) = intent.field(row, "release").require(intent.Object) {
    let item = release_item(release)
    if item != null {
      items = [@items, item]
    }
  }

  items
}

## Whether standard output takes color, by the same rules as the Python engine.
export proc color_enabled() [process, env] -> Bool {
  let color = unix.isatty(fd: 1) and (e"TERM" ?? "") != "dumb" and (e"NO_COLOR" ?? "\0unset") == "\0unset"
    and (e"CLICOLOR" ?? "") != "0"
  color
}

type Terminal = {color: Bool, width: Int}

proc terminal() -> Terminal {
  let color = color_enabled()
  var columns = (e"COLUMNS" ?? "").parse_int() ?? 0
  if columns <= 0 {
    if let Ok(size) = unix.window_size(fd: 1) {
      columns = size.cols
    }
  }

  if columns <= 0 {
    columns = 80
  }

  {color, width: if columns < 40 { 40 } else { columns }}
}

pure paint(screen: Terminal, text: Str, code: Str) -> Str {
  if screen.color { f"{escape}[{code}m{text}{escape}[0m" } else { text }
}

type Piece = {label: Str, level: Level}

proc print_wrapped(screen: Terminal, pieces: List[Piece], prefix = "  ") [io] -> Unit {
  var line = prefix
  var length = prefix.count_chars()
  for piece in pieces {
    let shown = paint(screen, piece.label, level_code(piece.level))
    let separator = if length > prefix.count_chars() { " · " } else { "" }
    let size = piece.label.count_chars()
    if length > prefix.count_chars() and length + separator.count_chars() + size > screen.width {
      print $line
      line = prefix + shown
      length = prefix.count_chars() + size
    } else {
      line = line + separator + shown
      length = length + separator.count_chars() + size
    }
  }

  if length > prefix.count_chars() {
    print $line
  }
}

pure area_items(items: List[Item], area: Area) -> List[Item] {
  [item for item in items if item.area == area]
}

proc print_items(screen: Terminal, items: List[Item], workflows_known: Bool) -> Unit {
  let summary = [item for item in items if item.area == .Local or item.area == .Ci]
  print_wrapped(
    screen,
    [
      Piece((if item.area == .Local { "local " } else { "CI " }) + item.label, item.level)
      for item in summary
    ],
  )
  let workflows = area_items(items, .Workflows)
  if ! workflows_known {
    print f"  workflows {paint(screen, "unavailable", level_code(.Attention))}"
  } else if ! workflows.is_empty() {
    var length = "  workflows ".count_chars() + 3 * (workflows.len() - 1)
    for item in workflows {
      length = length + item.label.count_chars()
    }

    let pieces = [Piece(item.label, item.level) for item in workflows]
    if length > screen.width {
      print "  workflows"
      print_wrapped(screen, pieces, prefix: "    ")
    } else {
      print_wrapped(screen, [Piece(f"workflows {pieces[0].label}", pieces[0].level)] + pieces[1..])
    }
  }

  let requests = area_items(items, .Pulls)
  if ! requests.is_empty() {
    let pieces = [Piece(item.label, item.level) for item in requests]
    print_wrapped(screen, [Piece(f"PRs {pieces[0].label}", pieces[0].level)] + pieces[1..])
  }

  for item in area_items(items, .Upstream) {
    print f"  upstream {paint(screen, item.label, level_code(item.level))}"
  }

  for item in area_items(items, .Release) {
    print f"  release {paint(screen, item.label, level_code(item.level))}"
  }
}

pure name_order(name: Str) -> Str {
  name.lower()
}

proc print_details(rows: List[intent.Object], checks: Map[Str, List[github.Check]]) -> Unit {
  let names = [string(row, "repository") ?? "" for row in rows]
  let unique = [name for name in set.from(names)]
  let ordered = unique |> sort-by(name_order) |> collect()
  for name in ordered {
    let matching = [row for row in rows if string(row, "repository") == name]
    let exempt = ! [row for row in matching if intent.field(row, "ci_exempt") is true].is_empty()
    for row in matching {
      let problem = string(row, "ci_error")
      if ! exempt and problem != null {
        io.write_stderr(f"  {name}: CI detail: {problem}\n")
        break
      }
    }

    for facet in ["upstream", "release"] {
      for row in matching {
        let detail = intent.field(row, facet).require(intent.Object) ?? {}
        let problem = string(detail, "error")
        if problem != null {
          io.write_stderr(f"  {name}: {facet} detail: {problem}\n")
        }
      }
    }

    if ! exempt {
      for check in checks.get(name) ?? [] {
        if check.state in remote_status.failing_checks {
          io.write_stderr(f"  {name}: {check.name} {check.state} {check.url ?? ""}\n")
        }
      }
    }

    for row in matching {
      for pull in conflicting(row) {
        let number = integer(pull, "number") ?? 0
        io.write_stderr(f"  {name}: PR #{number} has merge conflicts {string(pull, "url") ?? ""}\n")
      }
    }
  }
}

## Print the rows that need attention, and with `details` the reasons on standard error.
export proc render(
  rows: List[intent.Object],
  checks: Map[Str, List[github.Check]],
  details: Bool,
) [process, env, error, io] {
  let screen = terminal()
  var first = true
  for row in rows {
    let items = status_items(row)
    continue when items.is_empty()

    if ! first {
      print ""
    }

    first = false
    let title = paint(screen, string(row, "repository") ?? "", "36")
    print $title
    print_items(screen, items, intent.field(row, "workflows") != null)
  }

  if details {
    print_details(rows, checks)
  }
}
