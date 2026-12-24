##! Assemble the dependency dashboard's overview page.
use dependency_insights as insights
use dependency_repositories as repositories
use dependency_triage as triage
use dependency_ui as ui
use fleet.intent

## Summary of changes from a previous inventory baseline.
export type Changes = {
  baseline: Bool,
  repositories: Int,
  upgraded: Int,
  downgraded: Int,
  changed: Int,
  added: Int,
  removed: Int,
  source_changes: Int,
  new_issues: Int,
  resolved_issues: Int,
}

pure plural(number: Int, one: Str, many: Str) -> Str { f"{number} " + (if number == 1 { one } else { many }) }

## Render the date of the last registry enrichment in UTC.
export proc enrichment_stamp(fetched_at: Float?) [time, error] -> Result[Str, Error] {
  guard let fetched = fetched_at else { return Ok("no registry data") }
  let seconds = fetched.floor()?
  let date = time.format(seconds * 1000000000, "%Y-%m-%d", utc: true)?
  Ok("registry data from " + date)
}

pure metric(summary: intent.Object, name: Str) -> Result[Int, Error] {
  let item = intent.field(summary, name).require(intent.Object)?
  intent.field(item, "value").require()
}

## Convert a native deps diff JSON object into overview counts.
export pure changes_from_diff(value: intent.Object) -> Result[Changes, Error] {
  let baseline = intent.field(value, "baseline").require(Bool)?
  let summary = intent.field(value, "summary").require(intent.Object)?
  Ok({
    baseline,
    repositories: metric(summary, "repositories")?,
    upgraded: metric(summary, "versions_upgraded")?,
    downgraded: metric(summary, "versions_downgraded")?,
    changed: metric(summary, "versions_changed")?,
    added: metric(summary, "versions_added")?,
    removed: metric(summary, "versions_removed")?,
    source_changes: metric(summary, "sources_changed")?,
    new_issues: metric(summary, "issues_new")?,
    resolved_issues: metric(summary, "issues_resolved")?,
  })
}

## Summarize the baseline diff for the overview and changes page.
export pure summary_metrics(value: Changes) -> Str {
  return "no changes" when value.repositories == 0
  var parts = [plural(value.repositories, "repository", "repositories")]
  if value.upgraded != 0 { parts += [f"{value.upgraded} upgraded"] }
  if value.downgraded != 0 { parts += [f"{value.downgraded} downgraded"] }
  if value.changed != 0 { parts += [f"{value.changed} changed"] }
  if value.added != 0 { parts += [f"{value.added} added"] }
  if value.removed != 0 { parts += [f"{value.removed} removed"] }
  if value.source_changes != 0 { parts += [f"{value.source_changes} source changes"] }
  if value.new_issues != 0 { parts += [f"{value.new_issues} new issues"] }
  if value.resolved_issues != 0 { parts += [f"{value.resolved_issues} resolved issues"] }
  parts.join(" · ")
}

## Render the link to changes or the absent-baseline message.
export pure changes_line(value: Changes?) -> ui.Html {
  var label = "no change baseline"
  if let changes = value { if changes.baseline { label = "changes: " + summary_metrics(changes) } }
  ui.html("<a href=\"changes.html\">{}</a>", [ui.escape(label)])
}

## Build the overview status tiles from typed analysis results.
export pure tiles(
  checked: Bool,
  actions: List[triage.Action],
  outdated_count: Int,
  drift_count: Int,
  roles: List[insights.RoleUse],
) -> List[ui.Tile] {
  let security = [item for item in actions if item.kind == .Security]
  let blocked = [item for item in security if item.blocked].len()
  var affected: Set[Str] = set.empty()
  for action in security { for name in action.repositories { affected = affected.add(name) } }
  let locks = [item for item in actions if item.kind == .Lockfile]
  let missing = if locks.is_empty() { 0 } else { locks[0].repositories.len() }
  var contested = 0
  var off: Set[Str] = set.empty()
  for role in roles {
    let overlaps = insights.overlapping(role)
    let preferred = insights.off_preferred(role)
    if ! overlaps.is_empty() or ! preferred.is_empty() {
      contested += 1
      for name in preferred { off = off.add(name) }
    }
  }

  let security_note = if checked {
    f"{plural(affected.len(), "repository", "repositories")} · {blocked} with no clean upgrade"
  } else {
    "not checked"
  }
  [
    {
      value: if checked { f"{security.len()}" } else { "—" },
      label: "Security",
      note: security_note,
      href: "security.html",
      tone: if security.is_empty() { null } else { .ToneBad },
    },
    {
      value: if checked { f"{outdated_count}" } else { "—" },
      label: "Upgrades",
      note: if checked { "direct dependencies behind" } else { "not checked" },
      href: "outdated.html",
      tone: null,
    },
    {
      value: f"{missing}",
      label: "No lockfile",
      note: "repositories with unknown versions",
      href: "coverage.html",
      tone: if missing != 0 { .ToneWarn } else { null },
    },
    {
      value: f"{drift_count}",
      label: "Version drift",
      note: "packages upgrades will not align",
      href: "alignment.html",
      tone: null,
    },
    {
      value: f"{contested}",
      label: "Role conflicts",
      note: f"{plural(off.len(), "repository", "repositories")} off preferred",
      href: "choices.html",
      tone: null,
    },
  ]
}

## Count exposed fork repositories, not vulnerability instances.
export pure exposed_forks(forks: List[Str], vulnerable: List[insights.Vulnerable]) -> Int {
  let forkset = set.from(forks)
  var exposed: Set[Str] = set.empty()
  for row in vulnerable {
    for name in row.direct_in + row.transitive_in { if name in forkset { exposed = exposed.add(name) } }
  }

  exposed.len()
}

## Render the repository work preview from prioritized scorecards.
export pure work_panel(scorecards: List[insights.Scorecard]) -> ui.Html {
  let working = [card for card in scorecards if repositories.work_total(card) != 0]
  let n = if working.len() < 8 { working.len() } else { 8 }
  let shown = if working.len() > n {
    f"{n} of {working.len()} repositories with work · "
  } else {
    plural(n, "repository", "repositories") + " with work · "
  }
  var scale = 0
  let bars: List[ui.Bar] = collect {
    for card in working[..n] {
      let size = repositories.work_total(card)
      if size > scale { scale = size }
      let short = card.repository.split("/")[-1]
      let label = ui.html("<a href=\"repos/{}/index.html\">{}</a>", [ui.escape(card.repository), ui.escape(short)])
      yield {label, parts: repositories.work_parts(card), note: ui.blank, tip: "", tail: ui.blank, href: "", value: ""}
    }
  }
  let legend: List[ui.LegendItem] = [{label: "Vulnerable", mark: .MarkBad}, {label: "Upgrades", mark: .MarkGhost}]
  ui.panel(
    "Where the work is",
    ui.join([ui.legend(legend), ui.bar_list(bars, scale, "Open work by repository")]),
    meta: ui.html("{}<a href=\"repositories.html\">all repositories</a>", [ui.escape(shown)]),
  )
}

## Render the overview, joining previously rendered security and command fragments.
export proc page(
  repository_count: Int,
  forks: List[Str],
  fetched_at: Float?,
  changes: Changes?,
  actions: List[triage.Action],
  outdated_count: Int,
  drift_count: Int,
  roles: List[insights.RoleUse],
  vulnerable: List[insights.Vulnerable],
  scorecards: List[insights.Scorecard],
  security_groups: List[ui.Html],
  command_group: ui.Html,
) [time, error] -> Result[ui.Html, Error] {
  let checked = fetched_at != null
  let scanned = ui.escape(f"{repository_count - forks.len()} repositories · {enrichment_stamp(fetched_at)?}")
  let subtitle = ui.join([scanned, changes_line(changes)], " · ")
  var body = [
    ui.page_header("To do", subtitle),
    ui.status_strip(tiles(checked, actions, outdated_count, drift_count, roles)),
  ]
  if ! checked {
    body += [
      ui.notice(
        ui.html(
          "Vulnerabilities and upgrades are not checked yet. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.",
        ),
        .ToneWarn,
      ),
    ]
  }

  if actions.is_empty() {
    let empty = ui.empty_state(
      "Nothing to fix",
      ui.escape("No vulnerabilities, unreadable checkouts, missing lockfiles, or pending upgrades."),
    )
    body += [ui.panel("Next", empty, flush: true)]
  } else {
    body += [work_panel(scorecards)]
    body += security_groups
    body += [command_group]
  }

  let exposed = exposed_forks(forks, vulnerable)
  if exposed != 0 {
    body += [
      ui.notice(
        ui.html(
          "{} forks keep upstream's dependency choices and are left out of this list. <a href=\"security.html#forks\">{} carry vulnerable versions</a>.",
          [ui.escape(f"{forks.len()}"), ui.escape(f"{exposed}")],
        ),
      ),
    ]
  }

  Ok(ui.join(body, "\n"))
}
