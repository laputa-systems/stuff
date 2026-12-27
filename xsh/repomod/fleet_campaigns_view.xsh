##! Campaigns: what is blocked, what unblocks it, and each campaign's recorded evidence.
use dependency_ui as ui
use fleet.intent
use fleet_data
use fleet_docs as docs
use fleet_markup as markup
use fleet_portfolio as portfolio
use fleet_text as text
use upgrades.graph

const roadmap = "docs/roadmap.md"

pure campaign_tiers(data: fleet_data.Fleet, campaign: portfolio.Campaign) -> List[Int] {
  portfolio.tiers(campaign, data.portfolio)
}

enum Answer { Blocks, Observations, Stages, Resume, Next }

pure listed(data: fleet_data.Fleet, rows: List[portfolio.Campaign], detail: Answer, empty: Str) -> Str {
  return f"<p class=\"zero\">{ui.escape(empty)}</p>" when rows.is_empty()
  let items = [
    f"<li data-item{markup.tier_attribute(campaign_tiers(data, row))}><span>{markup.campaign(row.id)}</span>{markup.tier_badges(campaign_tiers(data, row))}<span class=\"line-detail\">{answer(row, detail)}</span></li>"
    for row in rows
  ]
  ui.scope(f"<ul class=\"lines\">{items.join("")}</ul>", limit: 8, total: rows.len())
}

pure answer(campaign: portfolio.Campaign, detail: Answer) -> Str {
  match detail {
    Blocks => [markup.reason(reason) for reason in portfolio.reasons(campaign, .Blocks)].join("; ")
    Observations => [markup.reason(reason) for reason in portfolio.reasons(campaign, .Unobserved)].join("; ")
    Stages => "recorded: " + [portfolio.stage_name(item) for item in portfolio.recorded_stages(campaign)].join(", ")
    Resume => "resumes on " + ui.escape(campaign.pause?.resume ?? "an unrecorded condition")
    Next => ui.escape(campaign.next)
  }
}

pure panel(title: Str, body: Str, count: Int, id: Str) -> Str {
  ui.panel(title, body, meta: f"{count}", panel_id: id, flush: true)
}

## What several campaigns wait for, by how many active campaigns each holds.
export pure unblocks(data: fleet_data.Fleet) -> Str {
  let rows = portfolio.prerequisites(data.portfolio)
  return "<p class=\"zero\">No active campaign records a blocker.</p>" + chains(data) when rows.is_empty()
  let held = {row.id: campaign_tiers(data, row) for row in data.portfolio.campaigns}
  let items: List[Str] = collect {
    for row in rows {
      let reason = markup.reason(portfolio.Reason(code: row.kind, reference: row.reference, hold: .Blocks))
      let links = [markup.campaign(id) for id in row.campaigns].join(", ")
      let tiers = [tier for tier in [1, 2, 3, 4] if ! [id for id in row.campaigns if tier in (held.get(id) ?? [])].is_empty()]
      yield f"<li data-item{markup.tier_attribute(tiers)}><span>{reason}</span>{markup.tier_badges(tiers)}<span class=\"line-detail\">holds {links}</span></li>"
    }
  }
  ui.scope(f"<ul class=\"lines\">{items.join("")}</ul>", limit: 8, total: rows.len()) + chains(data)
}

pure sources(url: Str) -> Str {
  if url.starts_with("https://") { text.link(url.replace("https://github.com/", with: ""), url) } else { ui.escape(url) }
}

pure evidence(campaign: portfolio.Campaign) -> Result[Str, Error] {
  return "<p class=\"zero\">No delivery evidence is recorded in the catalog.</p>" when campaign.evidence.is_empty()
  markup.table(
    [markup.column("Stage"), markup.column("What it shows"), markup.column("Source"), markup.column("Revision")],
    [
      markup.Row(
        cells: [
          portfolio.stage_name(row.stage) + (if let gate = row.gate { f": {portfolio.gate_name(gate)}" } else { "" }),
          ui.escape(row.detail),
          sources(row.source),
          f"<span class=\"mono\" title=\"{ui.escape(row.revision)}\">{ui.escape(if row.revision.count_chars() > 12 { row.revision[..12] } else { row.revision })}</span>",
        ],
        tiers: [],
        id: "",
        href: "",
      )
      for row in campaign.evidence
    ],
    f"{campaign.id} evidence",
  )
}

pure hold(pause: portfolio.Pause?) -> Str {
  guard pause != null else { return "" }
  f"{ui.escape(pause.reason)}. Covers {ui.escape(pause.scope)}. Resumes on {ui.escape(pause.resume)}. {sources(pause.source)}"
}

pure need_text(item: portfolio.Need) -> Str {
  let name = if item.campaign == portfolio.not_shown { ui.escape(item.campaign) } else { markup.campaign(item.campaign) }
  let point = if item.before == .Start { "to start" } else { f"before it is {intent.point_name(item.before)}" }
  f"{name} {point}{if item.met { ", accepted" } else { "" }}"
}

pure record(data: fleet_data.Fleet, campaign: portfolio.Campaign) -> Result[Str, Error] {
  let tiers = campaign_tiers(data, campaign)
  let observed = data.portfolio.observed
  let live = if campaign.staffed_live {
    ui.state("agent active", .ToneOk, running: true)
  } else if observed {
    "no agent seen; that isn't proof of idle capacity"
  } else {
    "<span class=\"unknown\">not observed in this render</span>"
  }
  let pulls = if ! campaign.pulls.is_empty() {
    [text.link(url.split("/")[-1], url) for url in campaign.pulls].join(", ")
  } else if observed {
    "none naming its tickets"
  } else {
    "<span class=\"unknown\">not observed in this render</span>"
  }
  let open = campaign.disposition == .Active or campaign.disposition == .Proposed
  let body = markup.facts([
    markup.Fact(label: "Scope", value: ui.escape(campaign.scope)),
    markup.Fact(label: "Next", value: ui.escape(campaign.next)),
    markup.Fact(label: "Waiting on", value: if campaign.disposition == .Active { [markup.reason(row) for row in campaign.reasons].join("; ") } else { "" }),
    markup.Fact(label: "Hold", value: hold(campaign.pause)),
    markup.Fact(label: "Decision", value: if campaign.decision == "" { "" } else { f"{ui.escape(campaign.decision)}. {sources(campaign.decision_source)}" }),
    markup.Fact(label: "Repositories", value: markup.repositories(data, campaign.repositories, limit: 12)),
    markup.Fact(label: "Eras", value: if campaign.eras.is_empty() { "none recorded; the roadmap framing doesn't name this work" } else { markup.eras(campaign.eras) }),
    markup.Fact(label: "Needs campaigns", value: if campaign.requires.is_empty() { "none recorded" } else { [need_text(item) for item in campaign.requires].join("; ") }),
    markup.Fact(label: "Environment", value: ui.escape(campaign.environment)),
    markup.Fact(label: "Assigned to", value: if campaign.assignment != "" { ui.escape(campaign.assignment) } else if open { "nobody recorded" } else { "" }),
    markup.Fact(label: "Observed work", value: if open { live } else { "" }),
    markup.Fact(label: "Open pull requests", value: if open { pulls } else { "" }),
    markup.Fact(label: "Unresolved", value: ui.escape(campaign.unresolved)),
    markup.Fact(label: "Plan", value: sources(campaign.plan)),
  ])
  let summary = f"<span class=\"record-id mono\">{ui.escape(campaign.id)}</span><span class=\"record-title\">{ui.escape(campaign.objective)}</span><span class=\"record-marks\">{markup.tier_badges(tiers)}{markup.eras(campaign.eras)}{markup.stages(portfolio.recorded_stages(campaign))}{markup.readiness(campaign)}{markup.disposition(campaign)}</span>"
  Ok(
    f"<details class=\"record\" data-item data-state=\"{portfolio.disposition_name(campaign.disposition)}\" id=\"campaign-{ui.escape(campaign.id)}\"{markup.tier_attribute(tiers)}><summary data-row>{summary}</summary><div class=\"record-body\">{body}{evidence(campaign)?}</div></details>",
  )
}

pure records(data: fleet_data.Fleet) -> Result[Str, Error] {
  let groups: List[Str] = collect {
    for state in portfolio.dispositions {
      let rows = [row for row in data.portfolio.campaigns if row.disposition == state]
        |> sort-by { {a_tier: [@campaign_tiers(data, .), 4][0], b_priority: .priority ?? 100, c_id: .id} }
        |> collect()
      continue when rows.is_empty()
      let body = [record(data, row)? for row in rows].join("")
      let name = portfolio.disposition_name(state)
      yield ui.group_section(name[..1].upper() + name[1..], f"<div class=\"records\">{body}</div>", count: rows.len(), group_id: name)
    }
  }
  Ok(ui.scope(groups.join(""), search: "Filter campaigns"))
}

type Node = {id: Str, anchor: Str, wave: Int, row: Int}

pure edge(provider: Str, consumer: Str) -> graph.Edge {
  graph.Edge(
    provider:,
    consumer:,
    kind: "prerequisite",
    status: "declared",
    product: null,
    path: roadmap,
    locator: "Sequence",
    resolved: null,
    revision: null,
    digests: [],
    conditions: [],
    reason: null,
  )
}

## How many nodes wait on each one, directly or not.
export pure followers(order: List[Str], edges: List[graph.Edge]) -> Map[Str, Int] {
  {id: graph.descendants([id], edges).len() - 1 for id in order}
}

# The Sequence table records order without completion, so its longest chains are named, never called blockers.
pure chains(data: fleet_data.Fleet) -> Str {
  let order = [item.id for item in data.docs.sequence]
  let downstream = followers(order, prerequisite_edges(data))
  let ranked = data.docs.sequence |> sort-by { {a_held: -(downstream.get(.id) ?? 0), b_id: .id} } |> collect()
  let items = [
    f"<li data-item><span><a class=\"mono\" href=\"campaigns.html#sequence-{item.id}\">{ui.escape(item.id)}</a> {text.inline(item.campaign, roadmap)}</span><span class=\"line-detail\">{markup.plural(downstream.get(item.id) ?? 0, "roadmap row comes", "roadmap rows come")} after it</span></li>"
    for item in ranked[..if ranked.len() < 4 { ranked.len() } else { 4 }]
    if (downstream.get(item.id) ?? 0) > 0
  ]
  return "" when items.is_empty()
  f"<p class=\"note panel-note\">The roadmap's longest chains start here. It doesn't record which rows are done.</p><ul class=\"lines\">{items.join("")}</ul>"
}

## Prerequisite relationships between roadmap Sequence rows and between catalogued campaigns.
export pure prerequisite_edges(data: fleet_data.Fleet) -> List[graph.Edge] {
  collect {
    for item in data.docs.sequence {
      for need in item.requires { yield edge(need, item.id) }
    }

    for campaign in data.portfolio.campaigns {
      for need in campaign.requires { yield edge(need.campaign, campaign.id) unless need.campaign == portfolio.not_shown }
    }
  }
}

pure drawing(nodes: List[Node], edges: List[graph.Edge], downstream: Map[Str, Int]) -> Str {
  let at = {node.id: node for node in nodes}
  var columns = 0
  var rows = 0
  for node in nodes {
    columns = node.wave + 1 when node.wave + 1 > columns
    rows = node.row + 1 when node.row + 1 > rows
  }

  let step = 200
  let pitch = 34
  var body = ""
  for link in edges {
    guard let from = at.get(link.provider) else { continue }
    guard let to = at.get(link.consumer) else { continue }
    let x1 = from.wave * step + 100
    let y1 = from.row * pitch + 17
    let x2 = to.wave * step + 4
    let y2 = to.row * pitch + 17
    let bend = (x2 - x1) / 2
    body += f"<path class=\"prereq-edge\" data-from=\"{link.provider}\" data-to=\"{link.consumer}\" d=\"M{x1} {y1}C{x1 + bend} {y1} {x2 - bend} {y2} {x2} {y2}\"/>"
  }

  for node in nodes {
    let x = node.wave * step + 4
    let y = node.row * pitch + 5
    let held = downstream.get(node.id) ?? 0
    let tip = if held == 0 { f"{node.id}: nothing waits on it" } else { f"{node.id}: {held} wait on it, directly or not" }
    body += f"<a href=\"#{node.anchor}\" data-tip=\"{tip}\"><rect class=\"prereq-node\" x=\"{x}\" y=\"{y}\" width=\"96\" height=\"24\" rx=\"6\"/><text x=\"{x + 9}\" y=\"{y + 16}\">{ui.escape(if node.id.count_chars() > 13 { node.id[..12] + "…" } else { node.id })}</text></a>"
  }

  f"<div class=\"prereq\" role=\"region\" aria-label=\"Prerequisite graph\" tabindex=\"0\"><svg width=\"{columns * step - 24}\" height=\"{rows * pitch + 4}\" role=\"group\" aria-label=\"Prerequisites flow left to right\">{body}</svg></div>"
}

pure prerequisites(data: fleet_data.Fleet) -> Result[Str, Error] {
  let edges = prerequisite_edges(data)
  let linked = set.from([name for item in edges for name in [item.provider, item.consumer]])
  let order = [item.id for item in data.docs.sequence if item.id in linked] + [
    campaign.id
    for campaign in data.portfolio.campaigns
    if campaign.id in linked
  ]
  let cycles = [group for group in graph.components(order, edges)? if group.len() > 1]
  let waves = graph.waves(order, edges, cycles)?
  let downstream = followers(order, edges)
  let sequenced = set.from([item.id for item in data.docs.sequence])
  var filled: Map[Int, Int] = {}
  let nodes: List[Node] = collect {
    for id in order {
      let wave = waves.get(id)?
      let row = filled.get(wave) ?? 0
      yield Node(id:, anchor: (if id in sequenced { "sequence-" } else { "campaign-" }) + id, wave:, row:)
      filled = filled.set(wave, row + 1)
    }
  }

  let known = {campaign.id: true for campaign in data.portfolio.campaigns if ! campaign.requires.is_empty()}
  let note = if known.is_empty() {
    " No catalogued campaign records a prerequisite campaign, so every edge below comes from the roadmap's Sequence table."
  } else {
    ""
  }
  let loops = if cycles.is_empty() {
    ""
  } else {
    ui.notice(
      "These prerequisites wait on each other: " + [ui.escape(group.join(" → ")) for group in cycles].join("; "),
      tone: .ToneBad,
    )
  }
  let ranked = data.docs.sequence |> sort-by { {a_held: -(downstream.get(.id) ?? 0), b_id: .id} } |> collect()
  let rows: List[markup.Row] = [
    markup.Row(
      cells: [
        f"<span class=\"mono\">{ui.escape(item.id)}</span>",
        text.inline(item.campaign, roadmap),
        text.inline(item.prerequisites, roadmap),
        f"{downstream.get(item.id) ?? 0}",
        f"<details><summary>acceptance</summary>{text.inline(item.acceptance, roadmap)}</details>",
      ],
      tiers: [],
      id: f"sequence-{item.id}",
      href: "",
    )
    for item in ranked
  ]
  let table = markup.table(
    [
      markup.column("ID"),
      markup.column("Campaign"),
      markup.column("Prerequisites, as written"),
      markup.numeric("Waiting on it"),
      markup.column("Accepted when"),
    ],
    rows,
    "Roadmap sequence",
  )?
  let intro = f"<p class=\"note\">Arrows run from a prerequisite to what needs it. The [Sequence](roadmap) table doesn't record which rows are finished, so read a chain as order, not as a blocker.{note}</p>"
  Ok(
    ui.panel(
      "Cross-repository prerequisites",
      intro.replace("[Sequence](roadmap)", with: text.link("Sequence", "https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#sequence"))
        + loops + drawing(nodes, edges, downstream) + ui.scope(table, search: "Filter prerequisites", limit: 12, total: rows.len()),
      meta: markup.plural(edges.len(), "prerequisite", "prerequisites"),
      panel_id: "prerequisites",
    ),
  )
}

## Render the campaigns page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows = data.portfolio.campaigns
  let active = [row for row in rows if row.disposition == .Active]
  let blocked = [row for row in active if portfolio.blocked(row)]
  let ready = [row for row in active if row.ready]
  let delivered = [row for row in rows if portfolio.awaiting_adoption(row)]
  let unseen = [row for row in active if portfolio.unobserved_only(row)]
  let paused = [row for row in rows if row.disposition == .Paused]
  let withheld = if data.portfolio.withheld {
    "<br>Campaigns that touch a repository not shown here are left out."
  } else {
    ""
  }
  let subtitle = f"{markup.plural(rows.len(), "campaign", "campaigns")} · {active.len()} active · {paused.len()} paused by the owner · readiness is what <span class=\"mono\">fleet ready</span> reports{withheld}"
  let answers = [
    panel("Blocked", listed(
      data,
      blocked,
      .Blocks,
      if data.portfolio.observed { "Nothing active is blocked." } else { "No recorded decision blocks an active campaign. Environments and repositories weren't observed." },
    ), blocked.len(), "blocked"),
    panel("What would unblock the most", unblocks(data), portfolio.prerequisites(data.portfolio).len(), "unblocks"),
    panel(
      "Ready, with nobody on it",
      listed(data, ready, .Next, if data.portfolio.observed { "Every active campaign is assigned, staffed or blocked." } else { "Readiness needs live observations, which this render didn't collect." }),
      ready.len(),
      "ready",
    ),
    panel(
      "Delivered, adoption not recorded",
      listed(data, delivered, .Stages, "Every campaign with delivery evidence also records adoption."),
      delivered.len(),
      "delivered",
    ),
    panel(
      "Held only by a missing observation",
      listed(data, unseen, .Observations, "No campaign is held only by a stale or missing observation."),
      unseen.len(),
      "unobserved",
    ),
    panel("Paused by the owner", listed(data, paused, .Resume, "Nothing is paused."), paused.len(), "holds"),
  ]
  Ok(
    [
      ui.page_header("Campaigns", subtitle),
      f"<div class=\"answers\">{answers.join("")}</div>",
      records(data)?,
      prerequisites(data)?,
    ].join("\n"),
  )
}
