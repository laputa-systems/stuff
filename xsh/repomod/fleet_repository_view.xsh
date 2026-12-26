##! What a repository is for, how the fleet uses it, and what it still owes.
use dependency_ui as ui
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup
use fleet_migration_view as migration
use fleet_portfolio as portfolio
use fleet_stack_view as stack
use fleet_text as text

pure distinct(names: List[Str]) -> List[Str] { set.from(names).to_list() |> sort |> collect() }

pure campaign_rows(rows: List[portfolio.Campaign], prefix: Str) -> Str {
  let items = [
    f"<li>{markup.campaign(row.id, prefix)} {markup.disposition(row)} {markup.readiness(row)} {markup.stages(portfolio.recorded_stages(row))}<div class=\"line-detail\">{ui.escape(row.objective)}</div></li>"
    for row in rows
  ]
  f"<ul class=\"campaign-lines\">{items.join("")}</ul>"
}

pure ties(data: fleet_data.Fleet, name: Str, provides: Bool, prefix: Str) -> Str {
  let found = [link for link in data.evidence.links if (if provides { link.provider } else { link.consumer }) == name]
  let rows: List[Str] = collect {
    for tie in evidence.ties {
      let names = distinct([if provides { link.consumer } else { link.provider } for link in found if link.tie == tie])
      continue when names.is_empty()
      yield f"<div class=\"tie-row\"><span class=\"tie tie-{evidence.tie_key(tie)}\">{evidence.tie_label(tie)}</span> {markup.repositories(data, names, prefix, limit: 8)}</div>"
    }
  }
  rows.join("")
}

pure obligations(data: fleet_data.Fleet, name: Str, prefix: Str) -> List[Str] {
  collect {
    let link = f"{prefix}migration.html"
    for row in data.evidence.replacements {
      for item in row.incumbents {
        continue when item.consumer != name
        yield f"Still declares {ui.escape(item.names.join(", "))}; the fleet owns a replacement in {markup.repository(data, row.producer, prefix)}"
      }
      for item in row.exempt {
        continue when item.consumer != name
        yield f"Accepted exception to {ui.escape(row.label)}: {text.inline(item.reason, "fleet/policy/owned-substitutes.toml")}"
      }
    }

    if ! migration.upstream(data, name) {
      for row in data.evidence.languages {
        continue when row.name != name or row.files_left + row.entries_left == 0
        yield f"<a href=\"{link}#remaining\">{markup.plural(row.files_left, "file", "files")} and {markup.plural(row.entries_left, "entry point", "entry points")}</a> of orchestration not yet in XSH"
      }
    }

    for row in data.evidence.pipelines {
      continue when row.name != name or ! row.sufficient or row.job == ""
      yield f"Slowest CI job: <span class=\"mono\">{ui.escape(row.job)}</span>, {markup.duration(row.job_p90)} at p90"
    }
  }
}

## The panel that places a repository in the fleet, above its dependency work.
export pure panel(data: fleet_data.Fleet, name: Str, prefix: Str) -> Str {
  guard let repo = data.portfolio.repositories.get(name) else {
    return ui.panel("In the fleet", "<p class=\"unknown\">not in the fleet catalog</p>", panel_id: "fleet", flush: true)
  }
  let layer = stack.layer_of(data, name)
  let campaigns = [row for row in data.portfolio.campaigns if name in row.repositories]
  let open = [row for row in campaigns if portfolio.open(row)]
  let closed = [row for row in campaigns if ! portfolio.open(row)]
  let eras = [era for era in [1, 2, 3, 4, 5, 6] if ! [row for row in open if era in row.eras].is_empty()]
  let blockers: List[Str] = collect {
    for row in open {
      for item in portfolio.reasons(row, .Blocks) { yield f"{markup.campaign(row.id, prefix)}: {markup.reason(item)}" }
    }
  }
  let plans = distinct([row.plan for row in open if row.plan != ""])
  let owed = obligations(data, name, prefix)
  let hold = if let pause = repo.pause {
    f"{ui.escape(pause.reason)}{if pause.resume == "" { "" } else { " Resumes when: " + ui.escape(pause.resume) }}"
  } else {
    ""
  }
  let role = if layer == null {
    "<span class=\"unknown\">docs/stack.md gives it no layer</span>"
  } else {
    f"<a href=\"{prefix}stack.html\">{ui.escape(layer.name)}</a>{if layer.slot == "" { "" } else { ": " + text.inline(layer.slot, "docs/stack.md") }}"
  }
  let facts = markup.facts([
    markup.Fact(label: "Role", value: role),
    markup.Fact(
      label: "Tier",
      value: f"<a href=\"{prefix}tiers.html#tier-{repo.tier}\">{markup.tier_badge(repo.tier)}</a> {ui.escape(repo.standing)}{if repo.archived { ", archived" } else { "" }}",
    ),
    markup.Fact(label: "Not managed", value: ui.escape(repo.exclusion)),
    markup.Fact(label: "Hold", value: hold),
    markup.Fact(label: "Eras", value: if open.is_empty() { "" } else { markup.eras(eras, prefix) }),
    markup.Fact(
      label: "Plan",
      value: if plans.is_empty() {
        "<span class=\"unknown\">no open campaign links one</span>"
      } else {
        [text.link(plan.split("/")[-1], plan) for plan in plans].join(", ")
      },
    ),
    markup.Fact(label: "Blocked by", value: blockers.join("<br>")),
    markup.Fact(
      label: "Campaigns",
      value: if open.is_empty() { "<span class=\"zero\">none open</span>" } else { campaign_rows(open, prefix) },
    ),
    markup.Fact(label: "Earlier", value: [markup.campaign(row.id, prefix) for row in closed].join(", ")),
    markup.Fact(label: "Builds on", value: ties(data, name, false, prefix)),
    markup.Fact(label: "Used by", value: ties(data, name, true, prefix)),
    markup.Fact(
      label: "Still owed",
      value: if owed.is_empty() { "<span class=\"zero\">nothing recorded</span>" } else { "<ul class=\"campaign-lines\">" + ["<li>" + row + "</li>" for row in owed].join("") + "</ul>" },
    ),
  ])
  ui.panel("In the fleet", facts, meta: ui.escape(repo.tags.join(", ")), panel_id: "fleet", flush: true)
}
