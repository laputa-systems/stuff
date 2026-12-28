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

pure spend(rows: List[evidence.Pipeline]) -> Str {
  let colors: List[ui.Mark] = [.MarkAccent, .MarkPypi, .MarkPurple, .MarkGo, .MarkSky]
  var parts: List[ui.Segment] = []
  var rest = 0
  var total = 0
  for row in rows {
    let value = daily(row)
    continue when value <= 0
    total += value
    if parts.len() < colors.len() {
      parts += [ui.Segment(markup.short(row.name), value, colors[parts.len()])]
    } else {
      rest += value
    }
  }
  return "<p class=\"zero\">No runner minutes were measured.</p>" when total == 0
  if rest > 0 { parts += [ui.Segment("Others", rest, .MarkGhost)] }
  let legend = [ui.LegendItem(f"{part.label} {markup.share(part.value, total)}", part.mark) for part in parts]
  ui.segments(parts, total) + ui.legend(legend)
}

pure metric(value: Int, scale: Int, mark: ui.Mark, text: Str) -> Str {
  let width = if scale == 0 { "0%" } else { markup.share(value, scale) }
  f"<span class=\"ci-metric mark-{ui.mark_name(mark)}\">{text}<span class=\"ci-track\"><span style=\"width:{width}\"></span></span></span>"
}

pure passing(row: evidence.Pipeline) -> Str {
  return "<span class=\"cell-note\">Too few commits</span>" unless row.sufficient
  guard let success = row.success else { return "<span class=\"cell-note\">Not measured</span>" }
  let color: ui.Mark = if success < 0.8 { .MarkBad } else if success < 0.95 { .MarkWarn } else { .MarkOk }
  metric((success * 100.0).round() ?? 0, 100, color, rate(success))
}

pure pipeline(data: fleet_data.Fleet, row: evidence.Pipeline, minutes: Int, seconds: Int) -> Str {
  let tier = fleet_data.tier(data, row.name)
  let runner = if row.minutes == null {
    "<span class=\"cell-note\">Not measured</span>"
  } else {
    let value = daily(row)
    metric(value, minutes, .MarkAccent, markup.thousands(value))
  }
  let latency = if let time = row.green_p90 {
    metric(time.round() ?? 0, seconds, .MarkPurple, markup.duration(time))
  } else {
    "<span class=\"cell-note\">Not measured</span>"
  }
  let label = f"<span>{markup.tier_badge(tier)} {markup.repository(data, row.name)}</span>"
  let detail = markup.facts([
    markup.Fact(label: "Slowest job", value: ui.escape(row.job) + " · " + markup.duration(row.job_p90) + " p90"),
    markup.Fact(label: "Median to green", value: markup.duration(row.green_p50)),
    markup.Fact(label: "Queue p90", value: markup.duration(row.queue_p90)),
    markup.Fact(label: "Flaky", value: rate(row.flakes)),
    markup.Fact(label: "Window", value: f"{row.window_days} days"),
  ])
  f"<details class=\"ci-row\" data-item{markup.tier_attribute([tier])}><summary data-row class=\"ci-grid\">{label}{runner}{latency}{passing(row)}</summary>{detail}</details>"
}

## Render the CI page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows = order(data.evidence.pipelines)
  if rows.is_empty() {
    return Ok(ui.page_header("CI") + ui.panel("CI", ui.empty_state("No CI aggregates for the visible repositories")))
  }
  var seconds = 0
  var minutes = 0.0
  for row in rows {
    minutes += per_day(row)
    let time = (row.green_p90 ?? 0.0).round() ?? 0
    if time > seconds { seconds = time }
  }
  let header = "<div class=\"ci-grid ci-labels\"><span>Repository</span><span>Runner min/day</span><span>Time to green · p90</span><span>Passing</span></div>"
  let items = [pipeline(data, row, daily(rows[0]), seconds) for row in rows]
  let subtitle = f"{data.evidence.ci_since} to {data.evidence.ci_until} · {markup.plural(rows.len(), "repository", "repositories")} · quiet repositories use a longer window"
  Ok([
    ui.page_header("CI", subtitle),
    ui.panel("Runner usage", spend(rows), meta: f"{markup.thousands(minutes.round() ?? 0)} minutes per day across all tiers", panel_id: "spend"),
    ui.panel(
      "By repository",
      ui.scope("<div>" + header + items.join("") + "</div>", search: "Filter by repository or job", limit: 12, total: rows.len()),
      meta: "Expand a row for job, queue and flake details",
      panel_id: "pipelines",
      flush: true,
    ),
  ].join("\n"))
}
