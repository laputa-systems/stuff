##! Markup shared by the fleet, engineering and repository pages.
use dependency_ui as ui
use fleet_data
use fleet_portfolio as portfolio
use fleet_text as text

## One filterable table row; cells are trusted markup.
export type Row = {cells: List[Str], tiers: List[Int], id: Str, href: Str}

## A labelled fact; the value is trusted markup.
export type Fact = {label: Str, value: Str}

## Text shown where a value has no recorded evidence.
export const unrecorded = "<span class=\"unknown\">not recorded</span>"

## The attribute the tier filter reads; an item without tiers is always shown.
export pure tier_attribute(tiers: List[Int]) -> Str {
  if tiers.is_empty() { "" } else { f" data-tiers=\"{[f"{tier}" for tier in tiers].join(" ")}\"" }
}

## A compact tier marker.
export pure tier_badge(tier: Int) -> Str { f"<span class=\"tier tier-{tier}\" data-tip=\"Tier {tier}\">T{tier}</span>" }

## Tier markers for several tiers.
export pure tier_badges(tiers: List[Int]) -> Str { [tier_badge(tier) for tier in tiers].join("") }

## The repository name without its owner.
export pure short(name: Str) -> Str { name.split("/")[-1] }

## Link to a repository page, or to GitHub when the dashboard has no page for it.
export pure repository(data: fleet_data.Fleet, name: Str, prefix = "") -> Str {
  let href = if name in data.pages { f"{prefix}repos/{name}/index.html" } else { f"https://github.com/{name}" }
  f"<a href=\"{ui.escape(href)}\" title=\"{ui.escape(name)}\">{ui.escape(short(name))}</a>"
}

## Links to repositories, folding all but the first few.
export pure repositories(data: fleet_data.Fleet, names: List[Str], prefix = "", limit = 4) -> Str {
  let links = [repository(data, name, prefix) for name in names]
  return "<span class=\"zero\">none</span>" when links.is_empty()
  return links.join(", ") when links.len() <= limit + 1
  f"{links[..limit].join(", ")} <details class=\"more\"><summary>+{links.len() - limit} more</summary>{links[limit..].join(", ")}</details>"
}

## Link to a campaign record.
export pure campaign(id: Str, prefix = "") -> Str {
  f"<a class=\"mono\" href=\"{prefix}campaigns.html#campaign-{ui.escape(id)}\">{ui.escape(id)}</a>"
}

## Link to an era.
export pure era(number: Int, prefix = "") -> Str {
  f"<a class=\"era-mark\" href=\"{prefix}eras.html#era-{number}\" data-tip=\"Era {number}\">E{number}</a>"
}

## Era links, or a plain statement that the catalog records none.
export pure eras(numbers: List[Int], prefix = "") -> Str {
  if numbers.is_empty() { "<span class=\"zero\">no era</span>" } else { [era(number, prefix) for number in numbers].join("") }
}

## The recorded disposition; completed work is only green when its outcome was accepted.
export pure disposition(campaign: portfolio.Campaign) -> Str {
  let word = portfolio.disposition_name(campaign.disposition)
  if campaign.disposition == .Active {
    ui.badge(word, .ToneNeutral, dot: true)
  } else if campaign.disposition == .Paused {
    ui.badge(word, .ToneWarn)
  } else if campaign.disposition != .Completed {
    ui.badge(word)
  } else if campaign.outcome == .Met {
    ui.badge(word, .ToneOk)
  } else {
    ui.badge(f"{word}, unmet")
  }
}

## A readable readiness reason.
export pure reason(row: portfolio.Reason) -> Str {
  let reference = if row.reference.starts_with("https://") {
    text.link(row.reference.split("/")[-1], row.reference)
  } else {
    ui.escape(row.reference)
  }
  match row.code {
    "investment_excluded" => "No repository in the selected scope is eligible for autonomous work"
    "management_excluded" => f"{reference} is archived or unmanaged"
    "scope_review_required" => f"{reference} has a scoped hold"
    "repository_unverified" => f"{reference} was not observed"
    "dependency_blocked" => if reference == portfolio.not_shown { f"needs {reference}" } else { f"needs campaign {reference}" }
    "environment_required" => f"needs the {reference} environment"
    "decision_needed" => "needs an owner decision"
    "source_review_required" => "its plan changed since the last review"
    "work_unobserved" => "open pull requests and agents weren't observed in this render"
    "coordinate_assignment" => f"assigned: {reference}"
    "coordinate_agent" => "an agent is working on it"
    "coordinate_pull_request" => f"open pull request {reference}"
    else => ui.escape(row.code)
  }
}

## The next thing that decides whether an active campaign can move.
export pure readiness(campaign: portfolio.Campaign) -> Str {
  return "" when campaign.disposition != .Active
  if campaign.ready {
    ui.state("ready", .ToneOk)
  } else if portfolio.blocked(campaign) {
    ui.state("blocked", .ToneBad)
  } else if portfolio.unobserved_only(campaign) {
    let stale = "source_review_required" in [row.code for row in campaign.reasons]
    ui.state(if stale { "plan changed" } else { "not observed" }, .ToneWarn)
  } else if campaign.staffed_live or "coordinate_agent" in [row.code for row in campaign.reasons] {
    ui.state("in progress", .ToneNeutral)
  } else if "coordinate_pull_request" in [row.code for row in campaign.reasons] {
    ui.state("open pull request", .ToneNeutral)
  } else {
    ui.state("assigned", .ToneNeutral)
  }
}

## Six delivery stages; filled marks are recorded evidence and hollow marks are unrecorded, not failed.
export pure stages(found: List[portfolio.Stage]) -> Str {
  var marks = ""
  for stage in portfolio.stages {
    let known = stage in found
    let cls = if known { "stage stage-on" } else { "stage" }
    let word = if known { "recorded" } else { "not recorded" }
    marks += f"<span class=\"{cls}\" data-tip=\"{portfolio.stage_name(stage)}: {word}\"></span>"
  }

  let label = if found.is_empty() { "no delivery evidence recorded" } else { "recorded: " + [portfolio.stage_name(item) for item in found].join(", ") }
  f"<span class=\"stages\" role=\"img\" aria-label=\"{label}\">{marks}</span>"
}

## Render a table whose rows the tier filter can hide.
export pure table(columns: List[ui.Column], rows: List[Row], label: Str) -> Result[Str, Error] {
  var html = ui.static_table(columns, [row.cells for row in rows], label)?
  let parts = html.split("<tr data-item>")
  fail f"{label}: table row markup changed" unless parts.len() == rows.len() + 1
  html = parts[0]
  for index in range(rows.len()) {
    let row = rows[index]
    let id = if row.id == "" { "" } else { f" id=\"{ui.escape(row.id)}\"" }
    let target = if row.href == "" { "" } else { f" data-row data-href=\"{ui.escape(row.href)}\"" }
    html += f"<tr data-item{tier_attribute(row.tiers)}{id}{target}>" + parts[index + 1]
  }

  Ok(f"<div class=\"fleet-table\">{html}</div>")
}

## A plain text column.
export pure column(label: Str) -> ui.Column { ui.Column(label:, numeric: false, wrap: true, mono: false) }

## A right-aligned number column.
export pure numeric(label: Str) -> ui.Column { ui.Column(label:, numeric: true, wrap: false, mono: false) }

## Render labelled facts, leaving out empty values.
export pure facts(rows: List[Fact]) -> Str {
  let body = [f"<dt>{ui.escape(row.label)}</dt><dd>{row.value}</dd>" for row in rows if row.value != ""].join("")
  f"<dl class=\"facts\">{body}</dl>"
}

## Group thousands.
export pure thousands(value: Int) -> Str {
  let digits = f"{if value < 0 { -value } else { value }}"
  var output = ""
  for index in range(digits.count_chars()) {
    output += "," when index > 0 and (digits.count_chars() - index) % 3 == 0
    output += digits[index..index + 1]
  }

  if value < 0 { "-" + output } else { output }
}

## A duration for a person.
export pure duration(seconds: Float?) -> Str {
  guard seconds != null else { return "unknown" }
  let whole = seconds.round() ?? 0
  if whole < 60 {
    f"{whole} s"
  } else if whole < 3600 {
    let rest = whole % 60
    if rest == 0 { f"{whole / 60} min" } else { f"{whole / 60} min {rest} s" }
  } else {
    let minutes = whole % 3600 / 60
    if minutes == 0 { f"{whole / 3600} h" } else { f"{whole / 3600} h {minutes} min" }
  }
}

## A whole percentage of a total, or an explicit absence.
export pure share(part: Int, total: Int) -> Str {
  if total == 0 { "none" } else { f"{(part * 200 + total) / (total * 2)}%" }
}

## A count with its noun.
export pure plural(count: Int, one: Str, many: Str) -> Str { f"{thousands(count)} {if count == 1 { one } else { many }}" }
