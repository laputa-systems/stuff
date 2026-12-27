##! Strategic questions about third-party dependencies, answered by tier and reach.
use casefold
use dependency_insights as insights
use dependency_links as links
use dependency_model as model
use dependency_ownership as ownership
use dependency_ui as ui
use dependency_world as world
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup

## A third-party package that repositories declare directly.
export type Direct = {
  component: model.Component,
  repositories: List[Str],
  tiers: List[Int],
  versions: Int,
  mirror: world.Mirror,
  preferred: Str,
  attributed: Bool,
}

## Direct declarations of packages other people publish, most tier 1 consumers first.
export pure direct(
  data: fleet_data.Fleet,
  found: List[insights.Declaration],
  roles: List[insights.RoleUse],
  value: world.World,
) -> List[Direct] {
  let known = {row.component.purl: row for row in value.packages if row.origin != .Yours and ! row.in_repo and ! ownership.owned_image(row.component) and row.component.name.split("/")[0] not in data.rule.owners}
  var users: Map[Str, Set[Str]] = {}
  var versions: Map[Str, Set[Str]] = {}
  for item in found {
    let purl = item.component.purl
    continue unless purl in known
    users = users.set(purl, (users.get(purl) ?? set.empty()).add(item.repository))
    versions = versions.set(purl, (versions.get(purl) ?? set.empty()).add(item.version))
  }

  var preferred: Map[Str, Str] = {}
  for choices in roles {
    guard let choice = choices.role.preferred else { continue }
    for {key: option, value: names} in choices.role.options {
      continue when option == choice
      for name in names { preferred = preferred.set(f"{choices.role.ecosystem}/{name}", choice) }
    }
  }

  let rows: List[Direct] = collect {
    for {key: purl, value: names} in users {
      let package = known.get(purl) ?? null
      continue when package == null
      let repositories = names.to_list() |> sort-by { |name| {a_tier: fleet_data.tier(data, name), b_name: casefold.fold(name)} } |> collect()
      yield Direct(
        component: package.component,
        repositories:,
        tiers: [tier for tier in [1, 2, 3, 4] if ! [name for name in repositories if fleet_data.tier(data, name) == tier].is_empty()],
        versions: (versions.get(purl) ?? set.empty()).len(),
        mirror: package.mirror,
        preferred: preferred.get(f"{package.component.ecosystem}/{package.component.name}") ?? "",
        attributed: package.origin == .ThirdParty,
      )
    }
  }
  rows |> sort-by { {
    a_strategic: -[name for name in .repositories if fleet_data.tier(data, name) == 1].len(),
    b_reach: -.repositories.len(),
    c_name: casefold.fold(.component.purl),
  } } |> collect()
}

pure mirrored(state: world.Mirror) -> Str {
  if state == .Mirrored {
    ui.state("mirrored", .ToneOk)
  } else if state == .Partial {
    ui.state("some versions", .ToneWarn)
  } else if state == .Missing {
    ui.state("missing", .ToneBad)
  } else if state == .NotServed {
    "<span class=\"zero\">no mirror for this kind</span>"
  } else {
    "<span class=\"unknown\">not checked</span>"
  }
}

## The table of direct third-party dependencies.
export pure panel(data: fleet_data.Fleet, rows: List[Direct]) -> Result[Str, Error] {
  let table = markup.table(
    [
      markup.column("Package"),
      markup.column("Tiers"),
      markup.numeric("Repositories"),
      markup.column("Declared by"),
      markup.numeric("Versions"),
      markup.column("Mirror"),
      markup.column("Fleet prefers"),
    ],
    [
      markup.Row(
        cells: [
          f"{links.package_link(row.component.purl, "", row.component.display_name)} <span class=\"cell-note\">{ui.escape(row.component.ecosystem)}{if row.attributed { "" } else { ", owner unknown" }}</span>",
          markup.tier_badges(row.tiers),
          f"{row.repositories.len()}",
          markup.repositories(data, row.repositories),
          f"{row.versions}",
          mirrored(row.mirror),
          ui.escape(row.preferred),
        ],
        tiers: row.tiers,
        id: "",
        href: "",
      )
      for row in rows
    ],
    "Direct third-party dependencies",
  )?
  Ok(
    ui.panel(
      "Direct third-party dependencies",
      ui.scope(table, search: "Filter packages", limit: 15, total: rows.len()),
      meta: "most tier 1 users first; forks left out",
      panel_id: "direct",
      flush: true,
    ),
  )
}

pure line(label: Str, href: Str, answer: Str) -> ui.Line {
  ui.Line(primary: f"<a href=\"{href}\">{label}</a>", detail: answer, badge: "", tip: "")
}

## Where each strategic dependency question is answered, with its current count.
export pure questions(data: fleet_data.Fleet, rows: List[Direct], roles: List[insights.RoleUse], drift: Int) -> Str {
  let strategic = [row for row in rows if 1 in row.tiers].len()
  let missing = [row for row in rows if row.mirror == .Missing or row.mirror == .Partial].len()
  let waiting = [item for row in data.evidence.replacements for item in row.incumbents].len()
  let doubled = [row for row in roles if ! insights.overlapping(row).is_empty()].len()
  let unproven = [row for row in data.evidence.replacements if ! row.releases.is_empty() and row.canaries.is_empty()].len()
  let widest = if rows.is_empty() {
    "nothing declared"
  } else {
    let top = rows |> sort-by { {a_reach: -.repositories.len(), b_name: .component.purl} } |> collect()
    [f"{ui.escape(row.component.display_name)} in {row.repositories.len()}" for row in top[..if top.len() < 3 { top.len() } else { 3 }]].join(", ")
  }
  var minutes = 0
  for row in data.evidence.pipelines { minutes += ((row.minutes ?? 0.0) / row.window_days.float()).round() ?? 0 }
  ui.panel(
    "Strategic questions",
    ui.lines([
      line("What tier 1 takes from other people", "world.html?tier=1#direct", markup.plural(strategic, "package", "packages")),
      line("Widest reach of one upstream", "world.html#direct", widest),
      line("Owned tools not adopted yet", "migration.html#retirement", markup.plural(waiting, "use of an upstream tool", "uses of an upstream tool") + " with an owned replacement"),
      line("Owned releases with no declared canary", "migration.html#retirement", markup.plural(unproven, "producer", "producers")),
      line("Two packages doing one job", "choices.html", markup.plural(doubled, "role", "roles")),
      line("Versions out of step", "alignment.html", markup.plural(drift, "package", "packages")),
      line("Not on our mirrors", "world.html#mirror", markup.plural(missing, "direct package", "direct packages")),
      line("Where CI time goes", "ci.html#spend", f"{markup.thousands(minutes)} runner minutes a day"),
    ]),
    panel_id: "questions",
  )
}
