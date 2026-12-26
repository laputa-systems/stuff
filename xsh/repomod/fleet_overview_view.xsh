##! The landing page: where the fleet is going, what holds it up, and what needs attention.
use dependency_insights as insights
use dependency_preview as preview
use dependency_triage as triage
use dependency_ui as ui
use fleet_campaigns_view as campaigns
use fleet_data
use fleet_eras_view as eras
use fleet_evidence as evidence
use fleet_history as history
use fleet_markup as markup
use fleet_migration_view as migration
use fleet_portfolio as portfolio
use fleet_progress_view as progress
use fleet_text as text
use fleet_tiers_view as tiers

## Observations from the dependency analysis that the landing page summarizes.
export type Attention = {
  cards: List[insights.Scorecard]?,
  actions: List[triage.Action],
  status: Map[Str, List[preview.StatusItem]]?,
}

pure failing(attention: Attention, area: Str) -> List[Str] {
  guard let all = attention.status else { return [] }
  [entry.key for entry in all if ! [row for row in entry.value if row.level == "31" and row.area in area.split(" ")].is_empty()]
}

pure tiles(data: fleet_data.Fleet, attention: Attention) -> Str {
  let open = [row for row in data.portfolio.campaigns if row.disposition == .Active]
  let blocked = [row for row in open if portfolio.blocked(row)].len()
  let ready = [row for row in open if row.ready].len()
  let urgent = [row for row in attention.actions if row.kind == .Security].len()
  let red = failing(attention, "CI workflows").len()
  let waiting = [used for row in data.evidence.replacements for used in row.incumbents].len()
  var files: Map[Str, Int] = {}
  files = evidence.tally([row.orchestration for row in data.evidence.languages if ! portfolio.upstream(data.portfolio, row.name)])
  ui.status_strip([
    ui.Tile(
      value: f"{open.len()}",
      label: "Active campaigns",
      note: if data.portfolio.observed { f"{ready} ready, unstaffed" } else { "readiness not observed" },
      href: "campaigns.html",
      tone: null,
    ),
    ui.Tile(
      value: if blocked == 0 and ! data.portfolio.observed { "–" } else { f"{blocked}" },
      label: "Blocked",
      note: if data.portfolio.observed { "active campaigns" } else if blocked == 0 { "not observed" } else { "by recorded decisions" },
      href: "campaigns.html#blocked",
      tone: if blocked > 0 { .ToneWarn } else { null },
    ),
    ui.Tile(value: f"{waiting}", label: "Incumbents in use", note: "despite an owned tool", href: "migration.html#retirement", tone: if waiting > 0 { .ToneWarn } else { null }),
    ui.Tile(
      value: markup.share(files.get("xsh") ?? 0, evidence.sum(files)),
      label: "Files in XSH",
      note: "of orchestration",
      href: "migration.html",
      tone: null,
    ),
    ui.Tile(
      value: if attention.status == null { "–" } else { f"{red}" },
      label: "CI failing",
      note: if attention.status == null { "not observed" } else { "repositories" },
      href: "repositories.html",
      tone: if red > 0 { .ToneBad } else { null },
    ),
    ui.Tile(
      value: if attention.cards == null { "–" } else { f"{urgent}" },
      label: "Security",
      note: if attention.cards == null { "not checked" } else { "fixes to make" },
      href: "security.html",
      tone: if urgent > 0 { .ToneBad } else { null },
    ),
  ])
}

pure active(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows = [row for row in data.portfolio.campaigns if row.disposition == .Active]
    |> sort-by {
  {a_tier: [@portfolio.tiers(., data.portfolio), 4][0], b_priority: .priority ?? 100, c_id: .id}
}
    |> collect()
  let table = markup.table(
    [markup.column("Campaign"), markup.column("Tier"), markup.column("Eras"), markup.column("State"), markup.column("Evidence"), markup.column("Next")],
    [
      markup.Row(
        cells: [
          f"{markup.campaign(row.id)}<div class=\"cell-note\">{ui.escape(row.objective)}</div>",
          markup.tier_badges(portfolio.tiers(row, data.portfolio)),
          markup.eras(row.eras),
          markup.readiness(row),
          markup.stages(portfolio.recorded_stages(row)),
          f"<div class=\"clamp\">{ui.escape(row.next)}</div>",
        ],
        tiers: portfolio.tiers(row, data.portfolio),
        id: "",
        href: f"campaigns.html#campaign-{row.id}",
      )
      for row in rows
    ],
    "Active campaigns",
  )?
  Ok(ui.panel("Active campaigns", ui.scope(table, limit: 10, total: rows.len()), meta: "<a href=\"campaigns.html\">All campaigns</a>", flush: true))
}

pure item(primary: Str, detail: Str, tiers: List[Int]) -> Str {
  f"<li data-item{markup.tier_attribute(tiers)}><span>{primary}</span>{markup.tier_badges(tiers)}<span class=\"line-detail\">{detail}</span></li>"
}

pure adoption(data: fleet_data.Fleet) -> Str {
  let rows: List[Str] = collect {
    for row in data.evidence.replacements {
      let reached = migration.retirement(row)
      continue unless reached == .Adopting or reached == .Unused
      let detail = if row.incumbents.is_empty() {
        "approved release with no consumer"
      } else {
        f"{markup.plural(row.incumbents.len(), "repository", "repositories")} still on {ui.escape(row.label)}; {migration.moved(row)} fully moved"
      }
      yield item(markup.repository(data, row.producer), detail, [fleet_data.tier(data, row.producer)])
    }
  }
  return "<p class=\"zero\">No replacement is without a consumer or seen beside its incumbent.</p>" when rows.is_empty()
  ui.scope(f"<ul class=\"lines\">{rows.join("")}</ul>", limit: 6, total: rows.len())
}

type Urgent = {tier: Int, name: Str, html: Str}

pure attention_list(data: fleet_data.Fleet, attention: Attention) -> Str {
  let fixes = [row for row in attention.actions if row.kind == .Security]
  let broken: List[Urgent] = collect {
    for name in failing(attention, "CI workflows") {
      let items = (attention.status ?? {}).get(name) ?? []
      let labels = [row.label.replace("FAIL ", with: "") for row in items if row.level == "31" and row.area in ["CI", "workflows"]]
      let named = [label for label in labels if ! label.starts_with("failed")]
      let tier = fleet_data.tier(data, name)
      yield Urgent(
        tier:,
        name:,
        html: item(markup.repository(data, name), if named.is_empty() { "CI failed" } else { "CI failing: " + ui.escape(named.join(", ")) }, [tier]),
      )
    }

    for row in fixes {
      let tiers = [tier for tier in [1, 2, 3, 4] if ! [name for name in row.repositories if fleet_data.tier(data, name) == tier].is_empty()]
      yield Urgent(
        tier: [@tiers, 4][0],
        name: row.subject,
        html: item(
          f"<a href=\"security.html\">{ui.escape(row.subject)}</a>",
          f"vulnerable, {ui.escape(row.change)} · {markup.repositories(data, row.repositories, limit: 3)}",
          tiers,
        ),
      )
    }
  }
  let rows = [row.html for row in broken |> sort-by { {a_tier: .tier, b_name: .name} } |> collect()]
  let missing = if attention.status == null { "<p class=\"note panel-note\">CI and checkouts were not observed. Run <span class=\"mono\">make deps</span> to include them.</p>" } else { "" }
  let unchecked = if attention.cards == null { "<p class=\"note panel-note\">Vulnerabilities were not checked. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.</p>" } else { "" }
  let gaps = missing + unchecked
  return gaps when rows.is_empty() and gaps != ""
  return "<p class=\"zero\">Nothing urgent.</p>" when rows.is_empty()
  gaps + ui.scope(f"<ul class=\"lines\">{rows.join("")}</ul>", limit: 6, total: rows.len())
}

pure milestones(data: fleet_data.Fleet) -> Str {
  let found = [
    event
    for event in data.history.events
    if event.change == .Moved or event.stage == .Accepted or event.stage == .Adopted or event.stage == .Published or event.stage == .Qualified
  ]
  progress.timeline(data, found, 4)
}

pure freshness(data: fleet_data.Fleet, stamp: Str) -> Result[Str, Error] {
  let rows: List[List[Str]] = collect {
    for {key, value} in data.history.dates {
      yield [ui.escape(key), if value == "" { "<span class=\"unknown\">unknown</span>" } else { f"snapshot committed {ui.escape(value)}" }, "tracked"]
    }

    yield ["Registry versions and advisories", ui.escape(stamp), "cached"]
    for source in data.portfolio.sources {
      let state = if source.complete {
        ui.state("complete", .ToneOk)
      } else {
        ui.state(markup.plural(source.errors, "gap", "gaps"), .ToneWarn)
      }
      yield [
        ui.escape(source.name.replace("_", with: " ").replace(".", with: " ")),
        if source.newest == "" { "<span class=\"unknown\">not observed</span>" } else { ui.escape(source.newest[..16].replace("T", with: " ") + " UTC") },
        state,
      ]
    }
  }
  let gaps = [source for source in data.portfolio.sources if ! source.complete].len()
  let meta = if ! data.portfolio.observed {
    ui.state("campaign observations not collected", .ToneWarn)
  } else if gaps > 0 {
    ui.state(f"{gaps} of {data.portfolio.sources.len()} live sources have gaps", .ToneWarn)
  } else {
    ui.state("every live source answered", .ToneOk)
  }
  Ok(
    ui.collapsed_panel(
      "How fresh this is",
      ui.static_table([markup.column("Source"), markup.column("Newest"), markup.column("Coverage")], rows, "Freshness")?,
      meta:,
      panel_id: "freshness",
      flush: true,
    ),
  )
}

## Render the landing page.
export pure page(data: fleet_data.Fleet, attention: Attention, stamp: Str) -> Result[Str, Error] {
  let sentences = data.docs.focus.split(". ")
  let rows = tiers.totals(data, attention.cards)
  let focus = text.inline(sentences[0] + (if sentences.len() > 1 { "." } else { "" }), "docs/north-star.md")
  Ok(
    [
      ui.page_header("Fleet"),
      f"<p class=\"focus\">{focus} <a href=\"eras.html\">Six eras</a></p>",
      eras.strip(data),
      tiles(data, attention),
      "<div class=\"answers\"><div class=\"answer-column\">"
        + ui.panel("What would unblock the most", campaigns.unblocks(data), meta: "<a href=\"campaigns.html#prerequisites\">Prerequisites</a>", flush: true)
        + ui.panel("Built, not adopted everywhere", adoption(data), meta: "<a href=\"migration.html#retirement\">Retirement</a>", flush: true)
        + "</div><div class=\"answer-column\">"
        + ui.panel("Needs attention", attention_list(data, attention), meta: "<a href=\"todo.html\">To do</a>", flush: true)
        + ui.panel("Recent milestones", milestones(data), meta: "<a href=\"progress.html\">Progress</a>", flush: true)
        + "</div></div>",
      active(data)?,
      ui.panel("Investment by tier", tiers.comparison(data, rows)?, meta: "<a href=\"tiers.html\">Tiers</a>", flush: true),
      freshness(data, stamp)?,
    ].join("\n"),
  )
}
