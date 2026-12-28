##! Build the static dependency dashboard from a visibility-filtered inventory.

use actions_pins
use casefold
use dependency_alignment as alignment
use dependency_analysis as analysis
use dependency_assets as assets
use dependency_atlas as atlas
use dependency_changes as changes
use dependency_convergence_view as convergence
use dependency_detail as detail
use dependency_enrichment as enrichment
use dependency_explore as explore
use dependency_graph as graph
use dependency_insights as insights
use dependency_licenses as licenses
use dependency_load as load
use dependency_loc_view as loc
use dependency_migrations as migrations
use dependency_model as model
use dependency_overview as overview
use dependency_preview as preview
use dependency_repositories as repos
use dependency_risk as risk
use dependency_roles as roles
use dependency_security as security
use dependency_store as store
use dependency_triage as triage
use dependency_weight as weight
use dependency_weight_view as weight_view
use dependency_world as world
use dependency_world_view as world_view
use fleet.intent
use fleet_campaigns_view as campaigns_view
use fleet_ci_view as ci_view
use fleet_data
use fleet_dependencies_view as fleet_dependencies
use fleet_eras_view as eras_view
use fleet_index
use fleet_markup as markup
use fleet_migration_view as migration_view
use fleet_overview_view as fleet_overview
use fleet_portfolio as portfolio
use fleet_progress_view as progress_view
use fleet_repository_view as repository_view
use fleet_stack_view as stack_view
use fleet_tiers_view as tiers_view
use python_project_edit

## The static output including repository pages and shared assets.
export type Dashboard = {pages: List[Path], bytes: Int}

type Page = {id: Str, title: Str, body: Str}

## Retain the visibility-filtered baseline for paired provider counts.
export type Delta = {changes: intent.Object, previous: Map[Str, model.RepositoryData]}

pure work(
  data: graph.Graph,
  vulnerable: List[insights.Vulnerable],
  outdated: List[insights.Outdated],
  forks: Set[Str],
) -> List[triage.Action] {
  var unreadable = []
  var missing = []
  for {key, value} in data.repositories {
    if model.state(value.issues) in ["failed", "unavailable"] { unreadable += [key] }
    if key not in forks and "missing_lock" in [item.kind for item in value.issues] { missing += [key] }
  }

  triage.actions(
    vulnerable,
    outdated,
    forks,
    unreadable,
    missing |> sort-by(casefold.fold) |> collect(),
    set.from(python_project_edit.tools),
  )
}

## Check the graph and build all pages before replacing an existing dashboard.
export proc render(
  root: Path,
  output: Path,
  inventory: load.Inventory,
  data: graph.Graph,
  cache: enrichment.Enrichment,
  code: loc.Data,
  now: Float,
  delta: Delta?,
  status: Map[Str, List[preview.StatusItem]]?,
  hidden: Set[Str],
  fleet: fleet_data.Fleet,
) [fs, time, error] -> Result[Dashboard, Error] {
  let names = data.repositories.keys()
  let diff = delta?.changes
  let overlap = [name for name in names if name in hidden]
  fail f"hidden repositories present in the visible graph: {overlap.len()}" unless overlap.is_empty()
  for name in names { let _ = store.repository_file(inventory.path, name)? }
  let closures = codec.read("json", root / "fleet/laputa-closures.json")?.require(loc.Closures)?
  let policy = roles.load_roles(root / "fleet/dependency-roles.toml")?
  let pins = actions_pins.parse((root / "fleet/policy/actions.toml").read_text()?)?
  let report = analysis.report(data, null, 20, cache, now, policy, {})?
  let declared = insights.declarations(data)
  let mine = insights.owned(data, declared)
  let forks = insights.forks(data)
  let excluded = set.from(forks)
  let owned = [name for name in names if name not in excluded]
  let outdated = insights.outdated(mine, cache.results)
  let split = migrations.split(outdated)
  let upgrades = split.rest
  let vulnerable = insights.vulnerable(data, declared, cache.results)
  let versions = insights.splits(mine, cache.results, {pin.key: pin.value.sha for pin in pins})
  let drift = insights.drift(versions, upgrades)
  let uses = insights.role_uses(policy, mine)
  let cards = insights.scorecards(owned, outdated, vulnerable, drift, uses)
  let actions = work(data, vulnerable, outdated, excluded)
  let urgent = [item for item in actions if item.kind == .Security]
  let contested = [
    item
    for item in uses
    if ! insights.overlapping(item).is_empty() or ! insights.off_preferred(item).is_empty()
  ]
  let counts = assets.Counts(
    actions: actions.len(),
    security: urgent.len(),
    outdated: upgrades.len(),
    drift: drift.len(),
    contested_roles: contested.len(),
  )
  let value = world.build(data, owned, cache.sources, cache.mirror)?
  let weights = weight.build(data, owned, cache.results, value)?
  let exposed = set.from([item.component.purl for item in vulnerable])
  let checked_cards = if cache.fetched_at == null { null } else { cards }
  let summary = if diff == null { null } else { overview.changes_from_diff(diff)? }
  let stamp = overview.enrichment_stamp(cache.fetched_at)?
  let packages = atlas.build(data)?
  let todo = overview.page(
    names.len(),
    forks,
    cache.fetched_at,
    summary,
    actions,
    upgrades.len(),
    drift.len(),
    uses,
    vulnerable,
    cards,
    security.security_groups(urgent)?,
    security.command_group(actions),
  )?
  let copied = [item.name for item in code.repositories if item.name in excluded or portfolio.upstream(fleet.portfolio, item.name)]
  let upstream = fleet_dependencies.direct(fleet, mine, uses, value)
  let badges = {card.repository: markup.tier_badge(fleet_data.tier(fleet, card.repository)) for card in cards}
  var pages = [
    Page(
      id: "index",
      title: "Fleet",
      body: fleet_overview.page(fleet, fleet_overview.Attention(cards: checked_cards, actions:, status:), stamp)?,
    ),
    Page(id: "eras", title: "Eras", body: eras_view.page(fleet)?),
    Page(id: "tiers", title: "Tiers", body: tiers_view.page(fleet, checked_cards)?),
    Page(id: "campaigns", title: "Campaigns", body: campaigns_view.page(fleet)?),
    Page(id: "stack", title: "Stack", body: stack_view.page(fleet)?),
    Page(id: "migration", title: "Migration", body: migration_view.page(fleet)?),
    Page(id: "ci", title: "CI", body: ci_view.page(fleet)?),
    Page(id: "progress", title: "Progress", body: progress_view.page(fleet)?),
    Page(id: "todo", title: "To do", body: todo + "\n" + fleet_dependencies.questions(fleet, upstream, uses, drift.len())),
    Page(
      id: "repositories",
      title: "Repositories",
      body: repos.repositories(cards, names.len(), excluded, ! hidden.is_empty(), vulnerable, status, stamp, badges),
    ),
    Page(
      id: "world",
      title: "World",
      body: world_view.page(
        value,
        [
          entry.value
          for entry in data.instances
        ],
        exposed,
        forks.len(),
        ! cache.sources.is_empty(),
      )? + "\n" + fleet_dependencies.panel(fleet, upstream)?,
    ),
    Page(id: "explore", title: "Explore", body: explore.explore(data, excluded, hidden)),
    Page(id: "security", title: "Security", body: security.page(actions, vulnerable, forks, cache.fetched_at)?),
    Page(
      id: "outdated",
      title: "Upgrades",
      body: alignment.upgrades(upgrades, split.migrating, cache.fetched_at != null, stamp)?,
    ),
    Page(id: "alignment", title: "Alignment", body: alignment.alignment(drift)),
    Page(id: "choices", title: "Choices", body: alignment.choices(uses)),
    Page(
      id: "weight",
      title: "Weight",
      body: weight_view.page(weights, risk.duplicate_panel(data))? + "\n<script src=\"assets/weight.js\"></script>",
    ),
    Page(id: "packages", title: "Packages", body: explore.packages(data, cache.results, now)?),
    Page(id: "licenses", title: "Licenses", body: licenses.page(root, data, fleet, excluded)?),
    Page(id: "convergence", title: "Convergence", body: convergence.page(root, data, fleet, policy, delta?.previous ?? {}, inventory.entries)?),
    Page(id: "lines", title: "Lines", body: loc.page(code, copied, hidden.to_list(), closures)?),
    Page(id: "changes", title: "Changes", body: changes.page(diff)?),
    Page(
      id: "coverage",
      title: "Coverage",
      body: repos.coverage(data.repositories, excluded, risk.section(data, excluded, report)),
    ),
  ]
  let scored = {card.repository: card for card in cards}
  let held = {item.repository: item for item in weights}
  let counted = {item.name: item for item in code.repositories}
  for {key: name, value: repo} in data.repositories {
    let index = if let Ok(found) = inventory.entries.get(name) { found } else { null }
    let issues = repos.actionable_issues(excluded, name, repo)
    let sections = detail.todo_sections(name, index?.commit, issues, vulnerable, upgrades, split.migrating, drift, uses)
    let panel = repos.repository_status_panel(status, name)
    let body = detail.repository(
      name,
      repo,
      if let Ok(found) = scored.get(name) {
        found
      } else {
        null
      },
      name in excluded,
      panel,
      repository_view.panel(fleet, name, "../../../") + "\n" + detail.todo_panel(sections),
      if let Ok(found) = held.get(name) {
        found
      } else {
        null
      },
      if let Ok(found) = counted.get(name) {
        found
      } else {
        null
      },
    )?
    pages += [Page(id: "repository", title: name, body:)]
  }

  assets.prepare(output, root)
  let written = collect {
    for page in pages {
      let single = page.id == "repository"
      let file = if single { fp"repos/{page.title}/index.html" } else { fp"{page.id}.html" }
      let html = assets.page(page.title, page.id, if single { "../../../" } else { "" }, page.body, counts)
      yield assets.write_page(output, file, html)?
    }
  }
  assets.write_assets(
    output,
    root,
    {
      "atlas-data.js": packages,
      "lines-data.js": loc.script_data(
        code,
        copied,
        hidden.to_list(),
        {item.name: fleet_data.tier(fleet, item.name) for item in code.repositories},
      )?,
      "stack-data.js": stack_view.script_data(fleet)?,
      "fleet.js": fleet_index.script(fleet)?,
    },
    explore.package_index(data),
  )
  Ok(Dashboard(written, assets.total_bytes(output)?))
}
