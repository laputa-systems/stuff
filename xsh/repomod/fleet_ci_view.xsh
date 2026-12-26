##! CI latency, reliability and compute, by tier and repository.
use dependency_ui as ui
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup

pure per_day(row: evidence.Pipeline) -> Float { (row.minutes ?? 0.0) / row.window_days.float() }

pure daily(row: evidence.Pipeline) -> Int { per_day(row).round() ?? 0 }

pure rate(value: Float?) -> Str {
  guard value != null else { return "unknown" }
  f"{(value * 100.0).round() ?? 0}%"
}

pure order(rows: List[evidence.Pipeline]) -> List[evidence.Pipeline] {
  rows |> sort-by { {a_spend: -((per_day(.) * 10.0).round() ?? 0), b_name: .name} } |> collect()
}

## Share of measured runner minutes, heaviest repositories first.
export pure heaviest(rows: List[evidence.Pipeline], limit: Int) -> List[evidence.Pipeline] {
  order(rows)[..if rows.len() < limit { rows.len() } else { limit }]
}

pure spend(data: fleet_data.Fleet, rows: List[evidence.Pipeline]) -> Str {
  var total = 0.0
  for row in rows { total += per_day(row) }
  let bars = [
    ui.Bar(
      label: f"{markup.tier_badge(fleet_data.tier(data, row.name))} {markup.repository(data, row.name)}",
      parts: [ui.Segment("Runner minutes per day", daily(row), .MarkAccent)],
      note: f"{markup.share(daily(row), total.round() ?? 0)} of measured",
      tip: "",
      tail: "",
      href: "",
      value: markup.thousands(daily(row)),
    )
    for row in heaviest(rows, 10)
    if daily(row) > 0
  ]
  return "<p class=\"zero\">No runner minutes were measured.</p>" when bars.is_empty()
  ui.scope(ui.bar_list(bars, daily(heaviest(rows, 1)[0]), "Runner minutes per day"))
}

pure state(row: evidence.Pipeline) -> Str {
  let success = row.success
  if ! row.sufficient {
    "<span class=\"unknown\">too few commits to judge</span>"
  } else if success == null {
    "<span class=\"unknown\">not measured</span>"
  } else if success < 0.8 {
    ui.state(rate(success), .ToneBad)
  } else if success < 0.95 {
    ui.state(rate(success), .ToneWarn)
  } else {
    ui.state(rate(success), .ToneOk)
  }
}

## Render the CI page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows = data.evidence.pipelines
  if rows.is_empty() {
    return Ok(ui.page_header("CI") + ui.panel("CI", ui.empty_state("No CI aggregates for the visible repositories")))
  }
  let table = markup.table(
    [
      markup.column("Repository"),
      markup.column("Tier"),
      markup.column("Slowest job"),
      markup.numeric("Job p90"),
      markup.numeric("Green p50"),
      markup.numeric("Green p90"),
      markup.column("Passing"),
      markup.numeric("Flaky"),
      markup.numeric("Queue p90"),
      markup.numeric("Min/day"),
      markup.numeric("Window"),
    ],
    [
      markup.Row(
        cells: [
          markup.repository(data, row.name),
          markup.tier_badge(fleet_data.tier(data, row.name)),
          ui.escape(row.job),
          markup.duration(row.job_p90),
          markup.duration(row.green_p50),
          markup.duration(row.green_p90),
          state(row),
          rate(row.flakes),
          markup.duration(row.queue_p90),
          markup.thousands(daily(row)),
          f"{row.window_days} d",
        ],
        tiers: [fleet_data.tier(data, row.name)],
        id: "",
        href: if row.name in data.pages { f"repos/{row.name}/index.html" } else { "" },
      )
      for row in order(rows)
    ],
    "CI by repository",
  )?
  let judged = [row for row in rows if row.sufficient].len()
  let subtitle = f"{data.evidence.ci_since} to {data.evidence.ci_until} · {markup.plural(rows.len(), "public repository", "public repositories")} measured, {judged} with enough commits · quiet repositories use a longer window"
  Ok(
    [
      ui.page_header("CI", subtitle),
      ui.panel("Heaviest use of runners", spend(data, rows), meta: "runner minutes per day", panel_id: "spend"),
      ui.panel(
        "By repository",
        ui.scope(table, search: "Filter CI", limit: 30, total: rows.len()),
        meta: "current runs are on each repository page",
        panel_id: "pipelines",
        flush: true,
      ),
    ].join("\n"),
  )
}
