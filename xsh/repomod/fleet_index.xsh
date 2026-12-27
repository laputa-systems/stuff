##! The browser's index of pages, repositories and campaigns, and the tiers the filter reads.
use dependency_ui as ui
use fleet_data
use fleet_docs as docs
use fleet_portfolio as portfolio

type Entry = {label: Str, kind: Str, href: Str}

const places = [
  Entry(label: "Overview", kind: "page", href: "index.html"),
  Entry(label: "Eras", kind: "page", href: "eras.html"),
  Entry(label: "Tiers", kind: "page", href: "tiers.html"),
  Entry(label: "Campaigns", kind: "page", href: "campaigns.html"),
  Entry(label: "Prerequisites", kind: "page", href: "campaigns.html#prerequisites"),
  Entry(label: "Stack", kind: "page", href: "stack.html"),
  Entry(label: "Repositories", kind: "page", href: "repositories.html"),
  Entry(label: "Migration", kind: "page", href: "migration.html"),
  Entry(label: "Incumbent retirement", kind: "page", href: "migration.html#retirement"),
  Entry(label: "CI", kind: "page", href: "ci.html"),
  Entry(label: "Progress", kind: "page", href: "progress.html"),
  Entry(label: "World", kind: "page", href: "world.html"),
  Entry(label: "Explore", kind: "page", href: "explore.html"),
  Entry(label: "Packages", kind: "page", href: "packages.html"),
  Entry(label: "Licenses", kind: "page", href: "licenses.html"),
  Entry(label: "Convergence", kind: "page", href: "convergence.html"),
  Entry(label: "Weight", kind: "page", href: "weight.html"),
  Entry(label: "To do", kind: "page", href: "todo.html"),
  Entry(label: "Security", kind: "page", href: "security.html"),
  Entry(label: "Upgrades", kind: "page", href: "outdated.html"),
  Entry(label: "Alignment", kind: "page", href: "alignment.html"),
  Entry(label: "Choices", kind: "page", href: "choices.html"),
  Entry(label: "Coverage", kind: "page", href: "coverage.html"),
  Entry(label: "Lines", kind: "page", href: "lines.html"),
  Entry(label: "Changes", kind: "page", href: "changes.html"),
]

pure era(row: docs.Era) -> Entry {
  Entry(label: f"Era {row.number}: {row.name}", kind: "era", href: f"eras.html#era-{row.number}")
}

## Render the index as a script. It holds only what the pages already show.
export pure script(data: fleet_data.Fleet) -> Result[Str, Error] {
  let repositories = data.portfolio.repositories
  let entries = [
    @places,
    @[
      Entry(label: name, kind: f"tier {repo.tier} repository", href: f"repos/{name}/index.html")
      for {key: name, value: repo} in repositories
      if name in data.pages
    ],
    @[
      Entry(label: row.id, kind: f"{portfolio.disposition_name(row.disposition)} campaign", href: f"campaigns.html#campaign-{row.id}")
      for row in data.portfolio.campaigns
    ],
    @[era(row) for row in data.docs.eras],
  ]
  let tiers = {name: repo.tier for {key: name, value: repo} in repositories}
  Ok("window.fleetIndex = " + ui.dump_js({
    tiers: tiers,
    entries: [{label: row.label, kind: row.kind, href: row.href} for row in entries],
  })? + ";\n")
}
