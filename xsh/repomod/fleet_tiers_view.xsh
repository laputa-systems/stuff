##! Tiers: where ownership is concentrated, and what each tier carries.
use casefold
use dependency_insights as insights
use dependency_ui as ui
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup
use fleet_portfolio as portfolio

## Totals over one tier's repositories.
export type Total = {
  tier: Int,
  repositories: Int,
  managed: Int,
  campaigns: Int,
  minutes: Float,
  files_left: Int,
  entries_left: Int,
  vulnerable: Int?,
  behind: Int?,
  provided: Int,
}

pure meaning(data: fleet_data.Fleet, tier: Int) -> Str {
  for row in data.docs.tiers { return ui.escape(row.purpose) when row.number == tier }
  ""
}

pure in_tier(data: fleet_data.Fleet, tier: Int) -> List[portfolio.Repo] {
  [entry.value for entry in data.portfolio.repositories if entry.value.tier == tier]
}

## Aggregate each tier from per-repository facts. Without checked scorecards, advisory counts stay unknown.
export pure totals(data: fleet_data.Fleet, cards: List[insights.Scorecard]?) -> List[Total] {
  let scores = {card.repository: card for card in cards ?? []}
  collect {
    for tier in [1, 2, 3, 4] {
      let rows = in_tier(data, tier)
      let names = set.from([row.name for row in rows])
      var minutes = 0.0
      for row in data.evidence.pipelines {
        minutes += (row.minutes ?? 0.0) / row.window_days.float() when row.name in names
      }

      var files = 0
      var entries = 0
      for row in data.evidence.languages {
        continue when row.name not in names or portfolio.upstream(data.portfolio, row.name)
        files += row.files_left
        entries += row.entries_left
      }

      var vulnerable = 0
      var behind = 0
      for name in names {
        if let Ok(card) = scores.get(name) {
          vulnerable += card.vulnerable
          behind += card.behind
        }
      }

      yield Total(
        tier:,
        repositories: rows.len(),
        managed: [row for row in rows if row.management == "managed" and ! row.archived].len(),
        campaigns: [
          row
          for row in data.portfolio.campaigns
          if row.disposition == .Active and tier in portfolio.tiers(row, data.portfolio)
        ].len(),
        minutes:,
        files_left: files,
        entries_left: entries,
        vulnerable: if cards == null { null } else { vulnerable },
        behind: if cards == null { null } else { behind },
        provided: set.from([row.provider for row in data.evidence.links if row.provider in names and row.tie != .Unadopted]).len(),
      )
    }
  }
}

pure known(count: Int?) -> Str { if count == null { "–" } else { f"{count}" } }

## Compare tiers side by side.
export pure comparison(data: fleet_data.Fleet, rows: List[Total]) -> Result[Str, Error] {
  var minutes = 0.0
  for row in rows { minutes += row.minutes }
  markup.table(
    [
      markup.column("Tier"),
      markup.numeric("Repositories"),
      markup.numeric("Active campaigns"),
      markup.numeric("Used by others"),
      markup.numeric("CI min/day"),
      markup.numeric("Files to port"),
      markup.numeric("Entry points to port"),
      markup.numeric("Vulnerable"),
      markup.numeric("Behind"),
    ],
    [
      markup.Row(
        cells: [
          f"<a href=\"tiers.html#tier-{row.tier}\">{markup.tier_badge(row.tier)} Tier {row.tier}</a> <span class=\"cell-note\">{meaning(data, row.tier)}</span>",
          if row.managed == row.repositories { f"{row.managed}" } else { f"{row.managed} <span class=\"cell-note\">+{row.repositories - row.managed} not managed</span>" },
          f"{row.campaigns}",
          f"{row.provided}",
          f"{markup.thousands(row.minutes.round() ?? 0)} <span class=\"cell-note\">{markup.share(row.minutes.round() ?? 0, minutes.round() ?? 0)}</span>",
          markup.thousands(row.files_left),
          markup.thousands(row.entries_left),
          known(row.vulnerable),
          known(row.behind),
        ],
        tiers: [row.tier],
        id: "",
        href: f"tiers.html#tier-{row.tier}",
      )
      for row in rows
    ],
    "Tier comparison",
  )
}

pure condition(repo: portfolio.Repo) -> Str {
  if repo.archived {
    "archived"
  } else if repo.management != "managed" {
    if repo.exclusion == "" { ui.escape(repo.management) } else { f"{ui.escape(repo.management)}: {ui.escape(repo.exclusion)}" }
  } else if let pause = repo.pause {
    f"{ui.state("held", .ToneWarn)} <span class=\"cell-note\">{ui.escape(pause.scope)}: {ui.escape(pause.reason)}</span>"
  } else {
    "managed"
  }
}

pure name_key(repo: portfolio.Repo) -> Str { casefold.fold(repo.name) }

pure section(data: fleet_data.Fleet, tier: Int, cards: Map[Str, insights.Scorecard]?) -> Result[Str, Error] {
  let repos = in_tier(data, tier) |> sort-by(name_key) |> collect()
  let pipelines = {row.name: row for row in data.evidence.pipelines}
  let languages = {row.name: row for row in data.evidence.languages}
  let rows: List[markup.Row] = collect {
    for repo in repos {
      let campaigns = [row for row in data.portfolio.campaigns if repo.name in row.repositories and row.disposition == .Active]
      let users = set.from([row.consumer for row in data.evidence.links if row.provider == repo.name and row.tie != .Unadopted]).len()
      let job = if let Ok(row) = pipelines.get(repo.name) { markup.duration(row.job_p90) } else { "not measured" }
      let left = if portfolio.upstream(data.portfolio, repo.name) {
        "upstream fork"
      } else if let Ok(row) = languages.get(repo.name) {
        f"{row.files_left}"
      } else {
        "not measured"
      }
      let card = if cards == null { null } else { cards.get(repo.name) ?? null }
      let missing = if cards == null { "–" } else { "" }
      yield markup.Row(
        cells: [
          markup.repository(data, repo.name),
          ui.escape(repo.standing),
          condition(repo),
          if campaigns.is_empty() { "" } else { [markup.campaign(row.id) for row in campaigns].join(", ") },
          f"{users}",
          job,
          left,
          if card == null { missing } else { f"{card.vulnerable}" },
          if card == null { missing } else { f"{card.behind}" },
        ],
        tiers: [tier],
        id: "",
        href: if repo.name in data.pages { f"repos/{repo.name}/index.html" } else { "" },
      )
    }
  }
  let body = if rows.is_empty() {
    ui.empty_state("No visible repositories")
  } else {
    ui.scope(
      markup.table(
        [
          markup.column("Repository"),
          markup.column("Standing"),
          markup.column("State"),
          markup.column("Active campaigns"),
          markup.numeric("Users"),
          markup.numeric("Slowest job p90"),
          markup.numeric("Files to port"),
          markup.numeric("Vulnerable"),
          markup.numeric("Behind"),
        ],
        rows,
        f"Tier {tier} repositories",
      )?,
      limit: 30,
      total: rows.len(),
    )
  }
  Ok(ui.panel(f"Tier {tier}", body, meta: markup.plural(rows.len(), "repository", "repositories"), panel_id: f"tier-{tier}", flush: true))
}

## Render the tiers page.
export pure page(data: fleet_data.Fleet, cards: List[insights.Scorecard]?) -> Result[Str, Error] {
  let rows = totals(data, cards)
  let scores = if cards == null { null } else { {card.repository: card for card in cards} }
  let subtitle = "A tier is the owner's investment priority. It says nothing about maturity, activity or standing, which are separate columns.<br>Archived, ignored and pending repositories resolve to tier 4, as does a managed repository with no recorded tier."
  Ok(
    [
      ui.page_header("Tiers", subtitle),
      ui.panel(
        "Compared",
        comparison(data, rows)? + "<p class=\"note panel-note\">A campaign that spans tiers counts in each. CI minutes are each repository's own window averaged per day. Upstream forks aren't counted as files or entry points to port.</p>",
        flush: true,
      ),
      [section(data, row.tier, scores)? for row in rows].join("\n"),
    ].join("\n"),
  )
}
