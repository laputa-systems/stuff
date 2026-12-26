##! Six eras: what each unlocks, the work that serves it, and what is only an ambition.
use dependency_ui as ui
use fleet_data
use fleet_docs as docs
use fleet_markup as markup
use fleet_portfolio as portfolio
use fleet_text as text

const star = "docs/north-star.md"
const roadmap = "docs/roadmap.md"

## Campaigns the catalog records under an era.
export pure members(data: fleet_data.Fleet, number: Int) -> List[portfolio.Campaign] {
  [row for row in data.portfolio.campaigns if number in row.eras]
}

## A short account of an era's recorded work.
export pure standing(rows: List[portfolio.Campaign]) -> Str {
  let active = [row for row in rows if row.disposition == .Active].len()
  let paused = [row for row in rows if row.disposition == .Paused].len()
  let done = [row for row in rows if row.disposition == .Completed and row.outcome == "accepted"].len()
  let parts: List[Str] = collect {
    yield f"{active} active" when active > 0
    yield f"{paused} paused" when paused > 0
    yield f"{done} accepted" when done > 0
  }
  if ! parts.is_empty() { parts.join(" · ") } else if rows.is_empty() { "no approved campaign" } else { "no open campaign" }
}

## Whether the strategic focus names an era as part of the current transition.
export pure focal(focus: Str, era: docs.Era) -> Bool {
  era.name.split(" ")[0].lower() in focus.split(". ")[0].lower()
}

pure chips(data: fleet_data.Fleet, rows: List[portfolio.Campaign]) -> Str {
  let items = [
    f"<li data-item{markup.tier_attribute(portfolio.tiers(row, data.portfolio))}><span>{markup.campaign(row.id)}</span>{markup.tier_badges(portfolio.tiers(row, data.portfolio))}{markup.stages(portfolio.recorded_stages(row))}{markup.readiness(row)}{markup.disposition(row)}<span class=\"line-detail\">{ui.escape(row.objective)}</span></li>"
    for row in rows
  ]
  ui.scope(f"<ul class=\"lines campaign-lines\">{items.join("")}</ul>")
}

pure steps(data: fleet_data.Fleet, number: Int) -> Result[Str, Error] {
  let rows = [step for step in data.docs.steps if step.era == number]
  return "" when rows.is_empty()
  let table = markup.table(
    [markup.column("Step"), markup.column("Done when")],
    [
      markup.Row(
        cells: [f"<span class=\"mono\">{ui.escape(step.id)}</span> {text.inline(step.title, star)}", text.inline(step.done, star)],
        tiers: [],
        id: "",
        href: "",
      )
      for step in rows
    ],
    f"Prospective steps toward era {number}",
  )?
  Ok(ui.collapsed_panel("Prospective steps", table, meta: ui.badge("ambition, not approved work"), flush: true))
}

pure phases(data: fleet_data.Fleet) -> Result[Str, Error] {
  let table = markup.table(
    [markup.column("Phase"), markup.column("Done when"), markup.column("What is approved")],
    [
      markup.Row(cells: [text.inline(row.title, star), text.inline(row.done, star), text.inline(row.work, star)], tiers: [], id: "", href: "")
      for row in data.docs.phases
    ],
    "Phases toward a self-evolving system",
  )?
  Ok(ui.panel("Phases", table, meta: text.link("North star", "https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md#phases"), flush: true))
}

pure waiting(rows: List[portfolio.Campaign]) -> Str {
  let held = [row for row in rows if portfolio.blocked(row)]
  return "" when held.is_empty()
  [
    f"{markup.campaign(row.id)} {[markup.reason(reason) for reason in portfolio.reasons(row, .Blocks)].join("; ")}"
    for row in held
  ].join("<br>")
}

pure accepted(rows: List[portfolio.Campaign]) -> Str {
  let found: List[Str] = collect {
    for row in rows {
      for item in row.evidence {
        continue unless item.stage == .Accepted or item.stage == .Adopted
        yield f"{markup.campaign(row.id)} {portfolio.stage_name(item.stage)}: {if item.detail == "" { text.link(item.source.replace("https://github.com/", with: ""), item.source) } else { ui.escape(item.detail) }}"
      }
    }
  }
  if found.is_empty() { "none recorded in the catalog" } else { found.join("<br>") }
}

pure section(data: fleet_data.Fleet, era: docs.Era) -> Result[Str, Error] {
  let rows = members(data, era.number)
  let repositories = set.from([name for row in rows for name in row.repositories]).to_list() |> sort |> collect()
  let facts = markup.facts([
    markup.Fact(label: "Unlocks", value: text.inline(era.progress, star)),
    markup.Fact(label: "Existing work", value: text.inline(era.existing, roadmap)),
    markup.Fact(label: "Repositories", value: if rows.is_empty() { "" } else { markup.repositories(data, repositories, limit: 12) }),
    markup.Fact(label: "Accepted evidence", value: if rows.is_empty() { "" } else { accepted(rows) }),
    markup.Fact(label: "Blocked on", value: waiting(rows)),
  ])
  let work = if rows.is_empty() {
    "<p class=\"zero\">No catalogued campaign records this era. Nothing here is approved work.</p>"
  } else {
    chips(data, rows)
  }
  let extra = if era.number == 4 { phases(data)? } else { steps(data, era.number)? }
  let mark = if focal(data.docs.focus, era) { ui.badge("current focus", .ToneOk) } else { "" }
  Ok(
    f"<section class=\"era\" id=\"era-{era.number}\"><header class=\"era-head\"><span class=\"era-number\">{era.number}</span><div><h2>{ui.escape(era.name)}</h2><p>{text.inline(era.objective, star)}</p></div><span class=\"era-state\">{mark}{ui.badge(standing(rows))}</span></header>{facts}{work}</section>{extra}",
  )
}

## Six linked cells that place the fleet across its eras.
export pure strip(data: fleet_data.Fleet, prefix = "") -> Str {
  let cells = [
    f"<li{if focal(data.docs.focus, era) { " class=\"era-focus\"" } else { "" }}><a href=\"{prefix}eras.html#era-{era.number}\"><span class=\"era-number\">{era.number}</span><span class=\"era-name\">{ui.escape(era.name)}</span><span class=\"era-note\">{ui.escape(standing(members(data, era.number)))}</span></a></li>"
    for era in data.docs.eras
  ].join("")
  f"<ol class=\"era-strip\">{cells}</ol>"
}

## Render the eras page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let unmapped = [row for row in data.portfolio.campaigns if row.eras.is_empty()]
  let subtitle = f"{text.inline(data.docs.focus, star)}<br>Eras are overlapping lenses, not gates: a campaign can serve several, and none is a percentage complete."
  Ok(
    [
      ui.page_header("Eras", subtitle),
      strip(data),
      [section(data, era)? for era in data.docs.eras].join("\n"),
      ui.collapsed_panel(
        "Campaigns with no recorded era",
        "<p class=\"note\">The catalog records an era only where the roadmap's framing names the work.</p>" + chips(data, unmapped),
        meta: f"{unmapped.len()}",
        panel_id: "no-era",
      ),
    ].join("\n"),
  )
}
