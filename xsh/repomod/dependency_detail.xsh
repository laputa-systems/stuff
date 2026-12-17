##! Render repository details and actionable per-repository work.
use dependency_insights as insights
use dependency_links as links
use dependency_loc_view as loc_view
use dependency_migrations as migrations
use dependency_model as model
use dependency_repositories as repositories
use dependency_ui as ui
use dependency_weight as weight
use dependency_weight_view as weight_view

const prefix = "../../../"

## A todo group with already escaped or linked row fragments.
export type Section = {title: Str, tone: ui.Tone, lines: List[ui.Line]}

pure line(primary: Str, detail: Str, tip = "") -> ui.Line { {primary, detail, badge: "", tip} }

pure plural(count: Int, one: Str, many: Str) -> Str { f"{count} " + (if count == 1 { one } else { many }) }

pure issue_key(item: model.Issue) -> Str { (item.path ?? "") + "\0" + item.kind }

## Link source evidence at a specific repository commit, or show escaped text without one.
export pure evidence_path(repository: Str, commit: Str?, path: Str?, locator: Str? = null) -> Str {
  guard let value = path else { return "" }
  let label = ui.escape(value) + (if let item = locator {
    if item == "" { "" } else { f" <span class=\"mono\">{ui.escape(item)}</span>" }
  } else { "" })
  guard let hash = commit else { return label }
  let url = "https://github.com/" + model.quote(repository, true) + "/blob/" + model.quote(hash, false) + "/" + model.quote(
    value,
    true,
  )
  f"<a href=\"{ui.escape(url)}\">{label}</a>"
}

## Build the ordered todo sections from prefiltered actionable issues and analysis results.
export pure todo_sections(
  name: Str,
  commit: Str?,
  issues: List[model.Issue],
  vulnerable: List[insights.Vulnerable],
  outdated: List[insights.Outdated],
  migrating: List[migrations.Pair],
  drift: List[insights.Split],
  roles: List[insights.RoleUse],
) -> List[Section] {
  let coverage: List[ui.Line] = collect {
    for issue in (issues |> sort-by(issue_key) |> collect()) {
      let label = repositories.coverage_label(issue.kind)
      let path = evidence_path(name, commit, issue.path, null)
      yield line(if path == "" { ui.escape(label) } else { path }, ui.escape(label) + " · " + ui.escape(issue.message))
    }
  }
  let security: List[ui.Line] = collect {
    for row in vulnerable {
      continue when name not in row.direct_in and name not in row.transitive_in
      let text = row.component.display_name + "@" + row.version
      let relation = if name in row.direct_in { "declared" } else { "locked" }
      let label = plural(row.advisories.len(), "advisory", "advisories")
      yield line(
        links.package_link(row.component.purl, prefix, text),
        relation + " · " + label,
        tip: row.advisories.join(", "),
      )
    }
  }
  var behind: Set[Str] = set.empty()
  let upgrades: List[ui.Line] = collect {
    for row in outdated {
      for used in row.uses {
        continue when name not in used.repositories
        behind = behind.add(row.component.purl)
        yield line(
          links.package_link(row.component.purl, prefix, row.component.display_name),
          ui.escape(used.version) + " → " + ui.escape(row.latest),
        )
      }
    }
  }
  let migrated: List[ui.Line] = collect {
    for pair in migrating {
      for used in pair.row.uses {
        continue when name not in used.repositories
        let target = pair.migration.target ?? "remove"
        yield line(
          links.package_link(pair.row.component.purl, prefix, pair.row.component.display_name),
          ui.escape(used.version) + " → " + ui.escape(target),
        )
      }
    }
  }
  let drifting: List[ui.Line] = collect {
    for split in drift {
      continue when name not in insights.off_target(split) or split.component.purl in behind
      for used in split.uses {
        continue when name not in used.repositories
        yield line(
          links.package_link(split.component.purl, prefix, split.component.display_name),
          ui.escape(links.short_ref(used.version)) + " → " + ui.escape(links.short_ref(split.target)),
        )
        break
      }
    }
  }
  var conflicts: List[ui.Line] = []
  for used in roles {
    continue when name not in insights.overlapping(used) and name not in insights.off_preferred(used)
    let options = [option for option in used.role.option_order if name in (used.options.get(option) ?? [])].join(", ")
    let preferred = if let value = used.role.preferred { " · preferred " + ui.escape(value) } else { "" }
    let label = ui.escape(used.role.name)
    conflicts += [
      line(f"<a href=\"{prefix}choices.html#role-{label}\">{label}</a>", "uses " + ui.escape(options) + preferred),
    ]
  }

  let sections = [
    Section("Security", .ToneBad, security),
    Section("Coverage", .ToneWarn, coverage),
    Section("Migrate", .ToneNeutral, migrated),
    Section("Role conflicts", .ToneNeutral, conflicts),
    Section("Version drift", .ToneNeutral, drifting),
    Section("Upgrades", .ToneNeutral, upgrades),
  ]
  [section for section in sections if ! section.lines.is_empty()]
}

## Wrap ordered todo groups as the repository's todo panel.
export pure todo_panel(sections: List[Section]) -> Str {
  return ui.panel("To do here", "<p class=\"zero\">nothing flagged</p>", panel_id: "todo", flush: true) when sections.is_empty()
  var body = ""
  var total = 0
  for section in sections {
    total += section.lines.len()
    var items = ""
    for item in section.lines { items += f"<li>{item.primary} <span class=\"line-detail\">{item.detail}</span></li>" }
    body += f"<section class=\"todo-section\"><div class=\"change-group\">{ui.escape(section.title)} · {section.lines.len()}</div><ul class=\"todo-columns\">{items}</ul></section>"
  }

  ui.panel("To do here", body, meta: plural(total, "item", "items"), panel_id: "todo")
}

## Render a repository body from its data and precomputed status and todo panels.
export pure repository(
  name: Str,
  data: model.RepositoryData,
  card: insights.Scorecard?,
  fork: Bool,
  status_panel: Str,
  todo: Str,
  held: weight.Repository?,
  counted: loc_view.Repository?,
) -> Result[Str, Error] {
  let state = model.state(data.issues)
  var body = [
    ui.breadcrumbs(
      [
        ui.Breadcrumb(label: "Repositories", href: "../../../repositories.html"),
        ui.Breadcrumb(label: "To do", href: "../../../index.html"),
      ],
      name,
    ),
    ui.page_header(name, if fork { "fork, tracked only" } else { "" }),
  ]
  if state in ["failed", "unavailable"] {
    body += ["<div class=\"badges\">" + ui.badge(state, .ToneBad, dot: true) + "</div>"]
  }

  if let item = card {
    let tiles = [
      ui.Tile(
        value: f"{item.vulnerable}",
        label: "Vulnerable",
        note: "packages",
        href: "#todo",
        tone: if item.vulnerable > 0 {
          .ToneBad
        } else {
          null
        },
      ),
      ui.Tile(value: f"{item.behind}", label: "Behind", note: "direct dependencies", href: "#todo", tone: null),
      ui.Tile(value: f"{item.off_target}", label: "Off target", note: "version drift", href: "#todo", tone: null),
    ]
    body += [ui.status_strip(tiles)]
  }

  body += [status_panel, todo]
  if let item = held {
    let total = weight.total(item, [language.key for language in weight.LANGUAGES])?
    if total.packages > 0 { body += [weight_view.repository_panel(item, prefix)?] }
  }

  if let item = counted { body += [loc_view.repository_panel(item, prefix)] }
  if data.edges.is_empty() {
    body += [
      if state == "complete" {
        "<p class=\"zero\">complete: zero dependencies</p>"
      } else {
        "<p class=\"unknown\">no dependency edges recorded</p>"
      },
    ]
  }

  Ok(body.join("\n"))
}
