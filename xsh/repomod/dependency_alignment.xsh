##! Render upgrade, version alignment and curated role choices pages.
use casefold
use dependency_insights as insights
use dependency_links as links
use dependency_migrations as migrations
use dependency_ui as ui

type CountRank = {count: Int, name: Str}

type VersionRank = {count: Int, version: Str}

type RoleRank = {a_off: Int, b_mixed: Int, c_name: Str}

type OptionRank = {a_preferred: Int, b_count: Int, c_name: Str}

pure folded(value: Str) -> Str { casefold.fold(value) }

pure short(name: Str) -> Str { name.split("/")[-1] }

pure plural(count: Int, word: Str, many: Str = "") -> Str {
  if count == 1 { f"{count} {word}" } else { f"{count} {if many == "" { word + "s" } else { many }}" }
}

pure upgrade_names(row: insights.Outdated) -> List[Str] {
  set.from(
    [
      name
      for item in row.uses
      for name in item.repositories
    ],
  )
    .to_list() |> sort-by(folded) |> collect()
}

pure repo_names(repositories: List[Str]) -> Str {
  let count = if repositories.len() < 4 { repositories.len() } else { 4 }
  let shown = [f"<a href=\"repos/{ui.escape(name)}/index.html\">{ui.escape(short(name))}</a>" for name in repositories[..count]].join(
    ", ",
  )
  return shown when count == repositories.len()
  let rest = [f"<a href=\"repos/{ui.escape(name)}/index.html\">{ui.escape(short(name))}</a>" for name in repositories[count..]].join(
    ", ",
  )
  f"{shown} <details><summary>+{repositories.len() - count} more</summary>{rest}</details>"
}

pure migration_panel(items: List[migrations.Pair]) -> Str {
  let cards = collect {
    for pair in items {
      let {migration, row, ..} = pair
      let change = [item.version for item in row.uses].join(", ") + " → " + (migration.target ?? "remove")
      let foot = plural(insights.outdated_repositories(row), "repository", "repositories") + ": " + repo_names(
        upgrade_names(row),
      )
      let command = if let cmd = migration.command {
        f"<div class=\"command-line\"><code>{ui.escape(cmd)}</code>{ui.copy_button(cmd)}</div>"
      } else {
        f"<div class=\"card-foot\">{ui.escape(migration.reason)}</div>"
      }
      let body = f"<div class=\"card-change\">{ui.escape(change)}</div>{command}<div class=\"card-foot\">{foot}</div>"
      yield ui.card(
        links.package_link(row.component.purl, "", row.component.display_name),
        body,
        meta: ui.badge("Migrate", .ToneNeutral, dot: true),
      )
    }
  }
  ui.group_section(
    "Migrate, don't bump",
    ui.card_grid(cards, wide: true),
    count: cards.len(),
    note: "The fleet replaces these; a release bump is not the fix",
    group_id: "migrate",
  )
}

pure count_rank(item: CountRank) -> CountRank { item }

## Render the upgrades page body from partitioned migration and release rows.
export pure upgrades(
  outdated: List[insights.Outdated],
  migrating: List[migrations.Pair],
  checked: Bool,
  enrichment_stamp: Str,
) -> Result[Str, Error] {
  let header = ui.page_header("Upgrades", f"Direct dependencies behind the registry · {ui.escape(enrichment_stamp)}")
  var body = [header]
  if ! migrating.is_empty() { body += [migration_panel(migrating)] }
  if outdated.is_empty() {
    let message = if ! checked {
      "<p class=\"unknown\">not checked</p>"
    } else if ! migrating.is_empty() {
      "<p class=\"zero\">nothing left to upgrade; the migration candidates above supersede release bumps</p>"
    } else {
      "<p class=\"zero\">every checked direct dependency is on its latest release</p>"
    }
    return Ok([@body, ui.panel("Upgrades", message, flush: true)].join("\n"))
  }

  var counts: Map[Str, Int] = {}
  for row in outdated { counts = counts.set(row.component.ecosystem, (counts.get(row.component.ecosystem) ?? 0) + 1) }
  let sorted = [CountRank(0 - entry.value, entry.key) for entry in counts] |> sort-by(count_rank) |> collect()
  let by_ecosystem = [f"{0 - entry.count} {entry.name}" for entry in sorted].join(" · ")
  body += [
    ui.notice(
      "Apply upgrades with <span class=\"mono\">fleet/repomod fix --rule audit-upgrades</span>, which opens one pull request per repository.",
    ),
  ]
  let rows: List[List[Str]] = collect {
    for row in outdated {
      let versions = [item.version for item in row.uses].join(", ") + " → " + row.latest
      let repositories = set.from(
        [
          short(name)
          for item in row.uses
          for name in item.repositories
        ],
      )
        .to_list() |> sort-by(folded) |> collect()
      yield [
        links.package_link(row.component.purl, "", row.component.display_name),
        ui.escape(versions),
        ui.escape(repositories.join(", ")),
      ]
    }
  }
  let columns = [
    ui.Column(label: "Package", numeric: false, wrap: false, mono: false),
    ui.Column(label: "Change", numeric: false, wrap: true, mono: true),
    ui.Column(label: "Repositories", numeric: false, wrap: true, mono: false),
  ]
  let table = ui.static_table(columns, rows, "Direct dependencies behind the registry")?
  let meta = f"{outdated.len()} direct dependencies · {by_ecosystem} · most repositories first"
  body += [ui.panel("Upgrades", ui.scope(table, search: "Filter upgrades"), meta:, panel_id: "upgrades")]
  Ok(body.join("\n"))
}

## Shorten digest and commit references for display in a version lane.
export pure lane_label(version: Str) -> Str {
  if "@sha256:" in version {
    let parts = version.split("@sha256:")
    let digest = parts[1..].join("@sha256:")
    let n = if digest.count_chars() < 7 { digest.count_chars() } else { 7 }
    return parts[0] + "@" + digest[..n]
  }

  if rx"^[0-9a-f]{40}$".matches(version) { version[..7] } else { version }
}

pure basis_name(basis: insights.TargetBasis) -> Str {
  if basis == .ApprovedPin {
    "approved pin"
  } else if basis == .Latest {
    "latest release"
  } else if basis == .NewestInUse {
    "newest in use; latest release not confirmed"
  } else {
    "most common ref; latest release not confirmed"
  }
}

pure version_line(item: insights.VersionUse, tone: ui.Tone, text: Str) -> Str {
  let names = [short(name) for name in item.repositories] |> sort-by(folded) |> collect()
  let suffix = if names.is_empty() { "" } else { " · " + ui.escape(names.join(", ")) }
  f"<li>{ui.state(lane_label(item.version), tone)} <span class=\"line-detail\">{text}{suffix}</span></li>"
}

pure version_rank(item: insights.VersionUse) -> VersionRank { VersionRank(0 - item.repositories.len(), item.version) }

pure drift_rank(item: insights.Split) -> CountRank {
  CountRank(0 - set.from(insights.off_target(item)).len(), folded(item.component.name))
}

pure drift_row(row: insights.Split) -> Str {
  let targets = [item for item in row.uses if item.version == row.target]
  let target = if targets.is_empty() { insights.VersionUse(row.target, []) } else { targets[0] }
  let others = [item for item in row.uses if item.version != row.target] |> sort-by(version_rank) |> collect()
  let versions = version_line(target, .ToneOk, "target") + [version_line(item, .ToneNeutral, "move") for item in others].join(
    "",
  )
  let count = set.from(insights.off_target(row)).len()
  let note = f"{ui.escape(row.component.ecosystem)} · {plural(count, "repository", "repositories")} off target · target is the {basis_name(row.basis)}"
  f"<li class=\"change-repo\" data-item><div>{links.package_link(row.component.purl, "", row.component.display_name)}<div class=\"note\">{note}</div></div><ul class=\"plain-list\">{versions}</ul></li>"
}

## Render the version alignment page body.
export pure alignment(rows: List[insights.Split]) -> Str {
  let header = ui.page_header("Alignment", "Version drift that upgrading will not fix. Upgrades covers the rest.")
  return header + ui.panel(
    "Version drift",
    "<p class=\"zero\">no drift is left once pending upgrades are applied</p>",
    flush: true,
  ) when rows.is_empty()
  let ordered = rows |> sort-by(drift_rank) |> collect()
  let body = [drift_row(row) for row in ordered].join("")
  let meta = plural(rows.len(), "package") + " · most repositories off target first"
  let panel = ui.panel(
    "Version drift",
    ui.scope(f"<ul class=\"change-list\">{body}</ul>", search: "Filter packages"),
    meta:,
    flush: true,
  )
  header + "\n" + panel
}

pure role_rank(row: insights.RoleUse) -> RoleRank {
  RoleRank(
    a_off: 0 - insights.off_preferred(row).len(),
    b_mixed: 0 - insights.overlapping(row).len(),
    c_name: folded(row.role.name),
  )
}

pure option_rank(row: insights.RoleUse, option: Str) -> OptionRank {
  OptionRank(
    a_preferred: if row.role.preferred == option {
      0
    } else {
      1
    },
    b_count: 0 - (row.options.get(option) ?? []).len(),
    c_name: option,
  )
}

pure role_option(row: insights.RoleUse, option: Str) -> Str {
  let repositories = row.options.get(option) ?? [] |> sort-by(folded) |> collect()
  let preferred = row.role.preferred == option
  let banned = ! [item for item in row.role.bans if item.option == option].is_empty()
  let tone: ui.Tone = if preferred { .ToneOk } else if banned { .ToneBad } else { .ToneWarn }
  let label = if preferred { "preferred" } else if banned { "banned" } else { "other option" }
  var packages: Set[Str] = set.empty()
  for repository in repositories {
    let options = row.packages.get(repository) ?? {}
    for package in options.get(option) ?? [] { if package != option { packages = packages.add(package) } }
  }

  let found = packages.to_list() |> sort |> collect()
  let via = if ! found.is_empty() and ! preferred { " · via " + found.join(", ") } else { "" }
  let names = if preferred {
    if repositories.is_empty() { "not used yet" } else { plural(repositories.len(), "repository", "repositories") }
  } else {
    [links.repo_link(name, "") for name in repositories].join(", ")
  }
  f"<li>{ui.state(option, tone)} <span class=\"line-detail\">{label} · {names}{ui.escape(via)}</span></li>"
}

pure role_row(row: insights.RoleUse) -> Str {
  var options = insights.in_use(row) |> sort-by { |option| option_rank(row, option) } |> collect()
  if let preferred = row.role.preferred { if preferred not in options { options = [preferred, @options] } }
  let off = insights.off_preferred(row).len()
  let mixed = insights.overlapping(row).len()
  let pressures = collect {
    yield f"{off} off preferred" when off > 0
    yield f"{mixed} mixed" when mixed > 0
  }
  let action = if let preferred = row.role.preferred { f"move to {preferred}" } else { "pick one option" }
  let entries = [role_option(row, option) for option in options].join("")
  f"<li class=\"change-repo\" data-item id=\"role-{ui.escape(row.role.name)}\"><div><h3 class=\"row-title\">{ui.escape(row.role.name)}</h3><div class=\"note\">{ui.escape(row.role.ecosystem)} · {ui.escape(pressures.join(" · "))} · {ui.escape(action)}</div></div><ul class=\"plain-list\">{entries}</ul></li>"
}

## Render the curated role choices page body.
export pure choices(rows: List[insights.RoleUse]) -> Str {
  let contested = [
    row
    for row in rows
    if ! insights.overlapping(row).is_empty() or ! insights.off_preferred(row).is_empty()
  ]
  let in_use = [row for row in rows if ! insights.in_use(row).is_empty()].len()
  let header = ui.page_header(
    "Choices",
    f"{contested.len()} roles need a change · {in_use - contested.len()} settled · forks left out",
  )
  if contested.is_empty() {
    return header + "\n" + ui.panel("Choices", ui.empty_state("Nothing to change"), flush: true)
  }

  let ordered = contested |> sort-by(role_rank) |> collect()
  let items = [role_row(row) for row in ordered].join("")
  let content = ui.scope(f"<ul class=\"change-list\">{items}</ul>", search: "Filter roles")
  header + "\n" + ui.panel(
    "Roles to settle",
    content,
    meta: "most repositories off the preferred option first",
    flush: true,
  )
}
