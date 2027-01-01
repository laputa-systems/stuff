##! Progress over time from tracked snapshots, and the campaign transitions the catalog recorded.
use dependency_ui as ui
use fleet_data
use fleet_history as history
use fleet_markup as markup
use fleet_portfolio as portfolio
use fleet_text as text

## Show the latest eligible work alongside the matched historical cohort.
export pure orchestration(rows: List[history.OrchestrationProgress], from: Str, to: Str) -> Result[Str, Error] {
  return Ok(ui.empty_state("No language inventory", "No complete repository observations are available.")) when rows.is_empty()
  markup.table(
    [markup.column("Measure"), markup.numeric("Latest"), markup.numeric("Before, matched"), markup.numeric("After, matched"), markup.numeric("Repositories compared")],
    [markup.Row(cells: [ui.escape(row.metric), markup.thousands(row.current), if let before = row.before { markup.thousands(before) } else { "Not comparable" }, if let after = row.after { markup.thousands(after) } else { "Not comparable" }, f"{row.compared}"], tiers: [], id: "", href: "") for row in rows],
    if from == "" { f"Eligible orchestration, {to}" } else { f"Eligible orchestration, {from} to {to}" },
  )
}

pure value(row: history.Comparison, amount: Float) -> Str {
  if row.unit == "seconds" { markup.duration(amount) } else { markup.thousands(amount.round() ?? 0) }
}

pure change(row: history.Comparison) -> Str {
  let delta = row.after - row.before
  let rounded = delta.round() ?? 0
  return ui.state("no change", .ToneNeutral) when rounded == 0
  let better = if row.better == .Lower { rounded < 0 } else { rounded > 0 }
  let size = if delta < 0.0 { -delta } else { delta }
  let shown = if row.unit == "seconds" { markup.duration(size) } else { markup.thousands(size.round() ?? 0) }
  let direction = if rounded < 0 { "down" } else { "up" }
  let relative = if row.before > 0.0 { f", {(size * 100.0 / row.before).round() ?? 0}%" } else { "" }
  ui.state(f"{direction} {shown}{relative}", if row.better == .Neither { .ToneNeutral } else if better { .ToneOk } else { .ToneBad })
}

## Show paired measurements and their cohort sizes.
export pure comparisons(rows: List[history.Comparison]) -> Result[Str, Error] {
  return Ok(ui.empty_state("No comparable snapshots", "A comparison needs two snapshots measured the same way.")) when rows.is_empty()
  markup.table(
    [
      markup.column("Measure"),
      markup.numeric("Before"),
      markup.numeric("After"),
      markup.column("Change"),
      markup.column("Between"),
      markup.numeric("Repositories compared"),
    ],
    [
      markup.Row(
        cells: [
          f"{ui.escape(row.metric)} <span class=\"cell-note\">{ui.escape(row.group)}</span>",
          value(row, row.before),
          value(row, row.after),
          change(row),
          f"{ui.escape(row.from)} → {ui.escape(row.to)}",
          f"{row.compared}",
        ],
        tiers: [],
        id: "",
        href: "",
      )
      for row in rows
    ],
    "Like-for-like comparisons",
  )
}

pure tone(event: history.Event) -> ui.Tone {
  if event.stage == .Accepted or event.stage == .Adopted {
    .ToneOk
  } else if event.change == .Moved and event.disposition == .Completed {
    .ToneOk
  } else if event.disposition == .Paused {
    .ToneWarn
  } else {
    .ToneNeutral
  }
}

pure word(event: history.Event) -> Str {
  if event.change == .Recorded { "recorded as " + event.label } else { event.label }
}

## Campaign transitions, newest first.
export pure timeline(data: fleet_data.Fleet, events: List[history.Event], limit: Int, prefix = "") -> Str {
  return "<p class=\"zero\">No campaign transitions are recorded.</p>" when events.is_empty()
  let known = {row.id: portfolio.tiers(row, data.portfolio) for row in data.portfolio.campaigns}
  let items: List[Str] = collect {
    for event in events {
      let tiers = known.get(event.campaign) ?? []
      let name = if event.campaign in known { markup.campaign(event.campaign, prefix) } else { f"<span class=\"mono\">{ui.escape(event.campaign)}</span>" }
      let source = if event.source.starts_with("https://") { (if event.detail == "" { "" } else { " · " }) + text.link("source", event.source) } else { "" }
      yield f"<li data-item{markup.tier_attribute(tiers)}><time>{ui.escape(event.date)}</time><span>{name} {ui.badge(word(event), tone(event))}<span class=\"line-detail\">{ui.escape(event.detail)}{source}</span></span></li>"
    }
  }
  ui.scope(f"<ol class=\"timeline\">{items.join("")}</ol>", limit:, total: items.len())
}

## Render the progress page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let past = data.history
  let gaps = if past.gaps.is_empty() {
    ""
  } else {
    ui.panel(
      "Not comparable yet",
      markup.facts([markup.Fact(label: row.metric, value: text.inline(row.reason, "docs/dependency-dashboard.md")) for row in past.gaps]),
      panel_id: "gaps",
      flush: true,
    )
  }
  Ok(
    [
      ui.page_header(
        "Progress",
        "Each comparison covers only repositories measured the same way at both dates, under today's policy. Earlier values come from Stuff's Git history, or for code size from each repository's own.",
      ),
      ui.panel("Eligible orchestration remaining", orchestration(past.orchestration, past.orchestration_from, past.dates.get("Language inventory") ?? "")?, meta: "Latest includes complete observations; historical values include only repositories measured at both dates.", panel_id: "orchestration", flush: true),
      ui.panel("Then and now", comparisons(past.comparisons)?, panel_id: "comparisons", flush: true),
      gaps,
      ui.panel(
        "Campaign transitions",
        timeline(data, past.events, 25),
        meta: "dated by the catalog change that recorded them",
        panel_id: "transitions",
        flush: true,
      ),
    ].join("\n"),
  )
}
