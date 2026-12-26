##! The owned stack in layers, and how its repositories consume each other.
use dependency_ui as ui
use fleet_data
use fleet_docs as docs
use fleet_evidence as evidence
use fleet_markup as markup
use fleet_text as text

const source = "docs/stack.md"

## A documented layer and the visible repositories its contents name.
export type Band = {layer: docs.Layer, repositories: List[Str]}

pure words(contents: Str) -> Set[Str] {
  let coded = [hit.text.replace("`", with: "") for hit in rx"`[^`]+`".find(contents)]
  let bare = rx"\([^)]*\)".replace(contents, with: ",").replace("`", with: "").replace(":", with: ",").replace("/", with: ",").replace(
    " and ",
    with: ",",
  )
  set.from([name.trim().replace("~", with: "").lower() for name in coded + bare.split(",")] + [name.split("/")[-1].lower() for name in coded])
}

## Place each visible repository in the first layer whose contents name it.
export pure bands(data: fleet_data.Fleet) -> List[Band] {
  var placed: Set[Str] = set.empty()
  let rows: List[Band] = collect {
    for layer in data.docs.layers {
      let named = words(layer.contents)
      let found = [
        entry.key
        for entry in data.portfolio.repositories
        if entry.key not in placed and ! entry.value.archived and markup.short(entry.key).lower() in named
      ]
        |> sort-by { |name| {a_tier: fleet_data.tier(data, name), b_name: markup.short(name).lower()} }
        |> collect()
      placed = set.from(placed.to_list() + found)
      yield Band(layer:, repositories: found)
    }
  }

  rows
}

## The documented layer that names a repository.
export pure layer_of(data: fleet_data.Fleet, name: Str) -> docs.Layer? {
  for band in bands(data) { return band.layer when name in band.repositories }
  null
}

pure chip(data: fleet_data.Fleet, name: Str) -> Str {
  let tier = fleet_data.tier(data, name)
  let users = set.from([row.consumer for row in data.evidence.links if row.provider == name and row.tie != .Unadopted]).len()
  let count = if users == 0 { "" } else { f"<span class=\"chip-count\">{users}</span>" }
  let href = if name in data.pages { f"repos/{name}/index.html" } else { f"https://github.com/{name}" }
  f"<a class=\"stack-chip\" data-item data-repo=\"{ui.escape(name)}\"{markup.tier_attribute([tier])} href=\"{ui.escape(href)}\" title=\"{ui.escape(name)}, tier {tier}, {markup.plural(users, "user", "users")}\"><span class=\"tier-dot tier-{tier}\"></span>{ui.escape(markup.short(name))}{count}</a>"
}

pure layers(data: fleet_data.Fleet) -> Str {
  let rows = bands(data)
  let body = [
    f"<section class=\"band\"><header><h3>{ui.escape(band.layer.name)}</h3><p>{text.inline(band.layer.slot, source)}</p></header><div class=\"band-chips\">{if band.repositories.is_empty() { "<span class=\"zero\">no visible repository</span>" } else { [chip(data, name) for name in band.repositories].join("") }}</div></section>"
    for band in rows
  ].join("")
  let placed = set.from([name for band in rows for name in band.repositories])
  let rest = [
    entry.key
    for entry in data.portfolio.repositories
    if entry.key not in placed and entry.value.management == "managed" and ! entry.value.archived
  ] |> sort-by { |name| {a_tier: fleet_data.tier(data, name), b_name: markup.short(name).lower()} } |> collect()
  let other = if rest.is_empty() {
    ""
  } else {
    f"<details class=\"band band-rest\"><summary>{markup.plural(rest.len(), "managed repository", "managed repositories")} the stack map doesn't name</summary><div class=\"band-chips\">{[chip(data, name) for name in rest].join("")}</div></details>"
  }
  f"<div class=\"bands\" data-table-scope>{body}{other}<div class=\"ui-empty-state\" data-empty hidden><p class=\"ui-empty-detail\">Nothing matches this view.</p></div></div>"
}

pure legend(data: fleet_data.Fleet) -> Str {
  let chips = [
    f"<button type=\"button\" class=\"ui-filter-chip chip tie-chip\" data-tie=\"{evidence.tie_key(tie)}\" aria-pressed=\"true\"><span class=\"tie tie-{evidence.tie_key(tie)}\"></span>{evidence.tie_label(tie)}<span class=\"chip-count\">{[row for row in data.evidence.links if row.tie == tie].len()}</span></button>"
    for tie in evidence.ties
  ]
  f"<div class=\"ui-filter-chips\" id=\"stack-ties\" hidden>{chips.join("")}</div>"
}

pure consumers(data: fleet_data.Fleet, name: Str) -> Str {
  let parts: List[Str] = collect {
    for tie in evidence.ties {
      let rows = [row for row in data.evidence.links if row.provider == name and row.tie == tie]
      continue when rows.is_empty()
      let names = [row.consumer for row in rows] |> sort |> collect()
      yield f"<div class=\"tie-row\"><span class=\"tie tie-{evidence.tie_key(tie)}\"></span><span class=\"cell-note\">{evidence.tie_label(tie)}</span> {markup.repositories(data, names, limit: 6)}</div>"
    }
  }
  parts.join("")
}

pure relationships(data: fleet_data.Fleet) -> Result[Str, Error] {
  let providers = set.from([row.provider for row in data.evidence.links]).to_list()
  let reach = {
    name: set.from([row.consumer for row in data.evidence.links if row.provider == name and row.tie != .Unadopted]).len()
    for name in providers
  }
  let order = providers |> sort-by { |name| {a_reach: -(reach.get(name) ?? 0), b_name: name} } |> collect()
  let table = markup.table(
    [markup.column("Provides"), markup.column("Tier"), markup.numeric("Users"), markup.column("Used by")],
    [
      markup.Row(
        cells: [
          markup.repository(data, name),
          markup.tier_badge(fleet_data.tier(data, name)),
          f"{reach.get(name) ?? 0}",
          consumers(data, name),
        ],
        tiers: [fleet_data.tier(data, name)],
        id: "",
        href: if name in data.pages { f"repos/{name}/index.html" } else { "" },
      )
      for name in order
    ],
    "Relationships by provider",
  )?
  Ok(
    ui.panel(
      "Relationships",
      ui.scope(table, search: "Filter relationships", limit: 12, total: order.len()),
      meta: markup.plural(data.evidence.links.len(), "relationship", "relationships"),
      panel_id: "relationships",
      flush: true,
    ),
  )
}

## Relationship data for the interactive layer map.
export pure script_data(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows: List[Map[Str, Any]] = [
    {provider: row.provider, consumer: row.consumer, tie: evidence.tie_key(row.tie), products: row.products}
    for row in data.evidence.links
  ]
  let labels = {[evidence.tie_key(tie)]: evidence.tie_label(tie) for tie in evidence.ties}
  let wire: Map[Str, Any] = {links: rows, labels: labels, pages: [name for name in data.pages]}
  Ok(f"window.fleetStack = {ui.dump_js(wire)?};\n")
}

## Render the stack page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let chains = f"Layers come from {text.link("the stack map", "https://github.com/laputa-systems/stuff/blob/main/docs/stack.md#shape")}. Relationships come from each repository's committed lockfiles, workflows and manifests, so they show use, not intent."
  Ok(
    [
      ui.page_header("Stack", chains),
      legend(data),
      f"<div class=\"stack\">{layers(data)}<aside class=\"ui-panel stack-panel\" id=\"stack-panel\" hidden aria-live=\"polite\"></aside></div>",
      relationships(data)?,
      f"<p class=\"note\">Prerequisites hold between campaigns rather than repositories: see <a href=\"campaigns.html#prerequisites\">cross-repository prerequisites</a>. Third-party packages are in <a href=\"explore.html\">Explore</a>.</p>",
      "<script src=\"assets/stack-data.js\"></script>\n<script src=\"assets/stack.js\"></script>",
    ].join("\n"),
  )
}
