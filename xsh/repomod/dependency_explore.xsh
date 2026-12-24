##! Explore and package dashboard page bodies.

use casefold
use dependency_atlas as atlas
use dependency_enrichment as enrichment
use dependency_graph as graph
use dependency_links as links
use dependency_model as model
use dependency_ui as ui
use fleet.intent

## A package search index entry.
export type SearchEntry = {purl: Str, name: Str, ecosystem: Str, label: Str}

type Object = intent.Object

type BarOrder = {negative: Int, order: Int}

type Count = {ecosystem: Str, count: Int, order: Int}

type VersionOrder = {version: Str, id: Str}

pure version_order(item: model.Instance) -> VersionOrder { {version: item.version ?? "", id: item.id} }

pure bar_order(item: Count) -> BarOrder { {negative: 0 - item.count, order: item.order} }

pure fold(value: Str) -> Str { casefold.fold(value) }

## Build the package search index in stable purl order.
export pure package_index(g: graph.Graph) -> List[SearchEntry] {
  [{purl: key, name: value.name, ecosystem: value.ecosystem, label: value.display_name} for {key, value} in g.components]
}

const stage = "\n<div class=\"atlas\" id=\"atlas\">\n  <div class=\"atlas-toolbar\" role=\"toolbar\" aria-label=\"Graph controls\">\n    <button type=\"button\" id=\"atlas-fleet\" class=\"atlas-fleet\" hidden>← Fleet</button>\n    <div class=\"atlas-searchbox\">\n      <label class=\"ui-search atlas-search\" for=\"atlas-search\">\n        <span class=\"ui-sr-only\">Search repositories and packages</span>\n        <svg class=\"ui-icon\" width=\"16\" height=\"16\" viewBox=\"0 0 16 16\" fill=\"none\" aria-hidden=\"true\">\n          <circle cx=\"7\" cy=\"7\" r=\"4.5\" stroke=\"currentColor\" stroke-width=\"1.4\"/>\n          <path d=\"M10.5 10.5 14 14\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\"/>\n        </svg>\n        <input id=\"atlas-search\" type=\"search\" placeholder=\"Search repositories and packages  /\"\n               autocomplete=\"off\" role=\"combobox\" aria-expanded=\"false\"\n               aria-controls=\"atlas-search-results\" aria-autocomplete=\"list\">\n      </label>\n      <div class=\"atlas-search-results\" id=\"atlas-search-results\" role=\"listbox\" hidden></div>\n    </div>\n    <label class=\"atlas-select\" for=\"atlas-ecosystem\"><span class=\"atlas-select-label\">Ecosystem</span>\n      <select id=\"atlas-ecosystem\">\n        <option value=\"all\">All ecosystems</option>\n        {}\n      </select>\n    </label>\n    <div class=\"atlas-relation\" id=\"atlas-relation\" role=\"group\" aria-label=\"Relation\">\n      <button type=\"button\" data-relation=\"all\" aria-pressed=\"true\">All</button>\n      <button type=\"button\" data-relation=\"direct\" aria-pressed=\"false\">Direct</button>\n      <button type=\"button\" data-relation=\"transitive\" aria-pressed=\"false\">Transitive</button>\n    </div>\n    <button type=\"button\" id=\"atlas-fit\" class=\"atlas-button\">Fit</button>\n    <button type=\"button\" id=\"atlas-reset\" class=\"atlas-button\">Reset view</button>\n  </div>\n  <div class=\"atlas-stage\">\n    <div class=\"atlas-canvas\">\n      <div id=\"atlas-graph\" class=\"atlas-graph\" role=\"img\"\n           aria-label=\"Fleet dependency graph. Use the search field to find and focus\n           repositories and packages. Press Escape to clear a selection or return to the fleet overview.\"></div>\n      <div id=\"atlas-loading\" class=\"atlas-message\" role=\"status\">Rendering the dependency graph…</div>\n      <noscript>\n        <style>#atlas-loading{display:none}</style>\n        <div class=\"atlas-message\">\n          <p><strong>The Explore graph needs JavaScript.</strong> The inventory is still readable\n            without it:</p>\n          <ul class=\"plain-list\">\n            <li><a href=\"repositories.html\">Repositories</a> — every visible repository and its state</li>\n            <li><a href=\"world.html\">World</a> — who maintains the packages you reach</li>\n            <li><a href=\"packages.html\">Packages</a> — every package with versions and consumers</li>\n          </ul>\n        </div>\n      </noscript>\n      <div id=\"atlas-fallback\" class=\"atlas-message atlas-message-fallback\" hidden>\n        <p><strong>The graph needs WebGL2.</strong> This browser did not provide a usable\n          WebGL2 context (or the GPU context was lost). The dependency data is intact —\n          browse it without the graph:</p>\n        <ul class=\"plain-list\">\n          <li><a href=\"repositories.html\">Repositories</a> — every visible repository and its state</li>\n          <li><a href=\"world.html\">World</a> — who maintains the packages you reach</li>\n          <li><a href=\"packages.html\">Packages</a> — every package with versions and consumers</li>\n        </ul>\n      </div>\n      <div id=\"atlas-empty\" class=\"atlas-message\" hidden>\n        <p><strong>No repositories are visible.</strong> The catalog hides every repository from\n          dashboards, or the inventory is empty.</p>\n        <ul class=\"plain-list\">\n          <li><a href=\"coverage.html\">Coverage</a> — why inputs could not be read</li>\n        </ul>\n      </div>\n      <div class=\"atlas-caption\" id=\"atlas-caption\" aria-live=\"polite\">Fleet overview</div>\n    </div>\n    <aside id=\"atlas-inspector\" class=\"atlas-inspector\" aria-label=\"Selection inspector\" aria-live=\"polite\">\n      <h2 class=\"atlas-inspector-title\">Inspector</h2>\n      <p class=\"atlas-inspector-empty\">Selection details appear here with JavaScript enabled.</p>\n    </aside>\n  </div>\n  <div class=\"atlas-legend\" aria-hidden=\"true\">\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#2a78d6\"></span>repository</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#eb6834\"></span>repository with\n      coverage errors</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#1c1c1a\"></span>project</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#d55e00\"></span>cargo</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#2a78d6\"></span>npm</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#009e73\"></span>pypi</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#e69f00\"></span>golang</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-dot\" style=\"--dot:#9a9992\"></span>other ecosystem</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-line\"></span>exact edge</span>\n    <span class=\"atlas-legend-item\"><span class=\"atlas-line atlas-line-strong\"></span>aggregate\n      (repository → ecosystem)</span>\n  </div>\n\n  <p class=\"atlas-footnote\">Aggregate edges between a repository and an ecosystem sum every edge whose\n    target belongs to the ecosystem; they are not runtime linkage. Exact edges appear after you focus a\n    repository. Records with unknown or declared-only resolution are called out in the inspector, not\n    counted as zeros. The inventory excludes the repositories the catalog hides from dashboards.</p>\n</div>\n<script src=\"assets/vendor/atlas.vendor.js\"></script>\n<script src=\"assets/atlas-data.js\"></script>\n<script src=\"assets/atlas.js\"></script>\n"

## Render the Explore page body for an already-filtered graph.
export pure explore(g: graph.Graph, forks: Set[Str], hidden: Set[Str]) -> ui.Html {
  let direct = [row for row in g.edges if row.edge.relation == "direct"].len()
  let transitive = g.edges.len() - direct
  let complete = [item for {key: _, value: item} in g.repositories if model.state(item.issues) == "complete"].len()
  let partial = [item for {key: _, value: item} in g.repositories if model.state(item.issues) == "partial"].len()
  let trouble = [item for {key: _, value: item} in g.repositories if model.state(item.issues) in [
    "failed",
    "unavailable",
  ]].len()
  let owned = g.repositories.len() - forks.len()
  let fork_note = if forks.is_empty() { "" } else if forks.len() == 1 { "1 fork" } else { f"{forks.len()} forks" }
  let hidden_note = if hidden.is_empty() { "" } else { f"{hidden.len()} private hidden" }
  let repo_note = [item for item in [f"{owned} owned", fork_note, hidden_note] if item != ""].join(" · ")
  let coverage = if trouble > 0 { f"{partial} partial · {trouble} failed" } else { f"{partial} partial" }
  let tiles: List[ui.Tile] = [
    {
      value: f"{g.repositories.len()}",
      label: "Repositories",
      note: repo_note,
      href: "repositories.html",
      tone: null,
    },
    {
      value: f"{g.components.len()}",
      label: "Packages",
      note: f"{g.instances.len()} recorded versions",
      href: "packages.html",
      tone: null,
    },
    {
      value: f"{g.edges.len()}",
      label: "Dependency edges",
      note: f"{direct} direct · {transitive} transitive",
      href: "packages.html",
      tone: null,
    },
    {
      value: f"{complete}",
      label: "Fully covered",
      note: coverage,
      href: "coverage.html",
      tone: if partial > 0 or trouble > 0 { .ToneWarn } else { null },
    },
  ]
  let options = [
    ui.html("<option value=\"{}\">{}</option>", [ui.escape(name), ui.escape(name)])
    for name in atlas.ecosystems(g)
  ]
  let notice = if g.edges.is_empty() {
    ui.notice(
      ui.html(
        "No dependency edges are recorded for the visible inventory. Check the <a href=\"coverage.html\">coverage</a> page for the inputs that could not be read.",
      ),
      tone: .ToneWarn,
    )
  } else {
    ui.blank
  }
  let subtitle = "Actual dependency relationships across the fleet. Focus a repository to follow its direct and transitive dependencies."
  let parts = [
    ui.page_header("Explore", ui.escape(subtitle)),
    ui.status_strip(tiles),
    notice,
    ui.html(stage, [ui.join(options, "\n        ")]),
  ]
  ui.join([item for item in parts if item != ui.blank], "\n")
}

pure source_label(item: model.Instance) -> ui.Html {
  let url = if item.registry_url != null and item.registry_url != "" {
    item.registry_url
  } else if item.vcs_url != null and item.vcs_url != "" {
    item.vcs_url
  } else {
    item.repository_url
  }
  let selected = if url != null { url } else { item.commit }
  let name = ui.escape(item.source_kind)
  if let text = selected { ui.html("{} <span class=\"mono\">{}</span>", [name, ui.escape(text)]) } else { name }
}

pure display(value: Any) -> Str {
  return "None" when value == null
  if let Ok(text) = value.require(Str) { return text }
  if let Ok(boolean) = value.require(Bool) { return if boolean { "True" } else { "False" } }
  codec.encode("json", value) ?? "None"
}

pure enrichment_cell(item: model.Instance, results: Map[Str, Object], now: Float) -> ui.Html {
  let unchecked = ui.html("<span class=\"unknown\">not checked</span>")
  guard let entry = results.get(item.purl) else { return unchecked }
  guard let vulns = intent.field(entry, "vulns").require(List[Any]) else { return unchecked }
  return ui.html("<span class=\"unknown\">stale</span>") unless enrichment.is_fresh(entry, now)
  var parts: List[ui.Html] = []
  if let Ok(latest) = intent.field(entry, "latest").require(Str) { parts += [ui.escape("latest " + latest)] }
  if vulns.is_empty() {
    parts += [ui.escape("no known vulnerabilities")]
  } else {
    let ids: List[Str] = collect {
      for value in vulns {
        guard let data = value.require(Object) else { continue }
        yield display(intent.field(data, "id"))
      }
    }
    let finding = f"{vulns.len()} vulnerabilities: {ids.join(", ")}"
    parts += [ui.html("<span class=\"finding\">{}</span>", [ui.escape(finding)])]
  }

  ui.join(parts, "; ")
}

pure column(label: Str, wrap = false, mono = false) -> ui.Column { {label, numeric: false, wrap, mono} }

pure package_section(g: graph.Graph, purl: Str, results: Map[Str, Object], now: Float) -> Result[ui.Html, Error] {
  let component = g.components.get(purl)?
  let instances = [value for {key: _, value} in g.instances if value.component == purl]
    |> sort-by(version_order)
    |> collect()
  let identity = ui.html(
    "<div class=\"package-identity\"><span class=\"mono\">{}</span>{}<span>{}</span></div>",
    [ui.escape(purl), ui.copy_button(purl), ui.escape(component.ecosystem)],
  )
  let version_rows = [
    [
      ui.escape(if item.version == null or item.version == "" { "unknown" } else { item.version }),
      source_label(item),
      enrichment_cell(item, results, now),
    ]
    for item in instances
  ]
  let versions = ui.static_table(
    [column("Version", mono: true), column("Source", wrap: true), column("Registry", wrap: true)],
    version_rows,
    "Versions",
  )?
  let consumers: List[List[ui.Html]] = collect {
    for item in instances {
      let repositories = g.instance_repositories.get(item.id) ?? set.empty()
      for repository in (repositories |> sort |> collect()) {
        let incoming = g.incoming.get(repository) ?? {}
        for edge in incoming.get(item.id) ?? [] {
          let label = graph.label(g, edge.from_id) + " → " + graph.label(g, edge.to_id)
          yield [links.repo_link(repository, ""), ui.escape(label), ui.escape(edge.relation), ui.escape(edge.scope)]
        }
      }
    }
  }
  let count = consumers.len()
  let shown = if count > 20 { consumers[..20] } else { consumers }
  let used = if consumers.is_empty() {
    ui.html("<p class=\"zero\">no consumers</p>")
  } else {
    ui.static_table(
      [column("Repository"), column("From", wrap: true, mono: true), column("Relation"), column("Scope")],
      shown,
      "Used by",
    )?
  }
  let heading = if count > 20 { f"Used by · showing 20 of {count}" } else { "Used by" }
  let body = ui.html("{}<div class=\"package-heading\">{}</div>{}", [versions, ui.escape(heading), used])
  let header = ui.page_header(component.display_name)
  Ok(
    ui.html(
      "<section class=\"package\" data-purl=\"{}\">{}{}{}</section>",
      [ui.escape(purl), header, identity, ui.panel("Versions", body, flush: true)],
    ),
  )
}

## Render the packages page body with per-version enrichment and consumer links.
export pure packages(g: graph.Graph, results: Map[Str, Object], now: Float) -> Result[ui.Html, Error] {
  var seen: Set[Str] = set.empty()
  let order: List[Str] = collect {
    for {key: _, value: repository} in g.repositories {
      for item in repository.components {
        if item.purl not in seen {
          yield item.purl
          seen = seen.add(item.purl)
        }
      }
    }

    for {key, value: _} in g.components { yield key when key not in seen }
  }
  var counts: Map[Str, Count] = {}
  for purl in order {
    guard let item = g.components.get(purl) else { continue }
    let current = counts.get(item.ecosystem) ?? Count(ecosystem: item.ecosystem, count: 0, order: counts.len())
    counts = counts.set(item.ecosystem, {ecosystem: current.ecosystem, count: current.count + 1, order: current.order})
  }

  let ordered = [value for {key: _, value} in counts] |> sort-by(bar_order) |> collect()
  let bars: List[ui.Bar] = [
    {
      label: ui.escape(item.ecosystem),
      parts: [{label: "Packages", value: item.count, mark: .MarkAccent}],
      note: ui.blank,
      tip: "",
      tail: ui.blank,
      href: "",
      value: "",
    }
    for item in ordered
  ]
  let scale = if ordered.is_empty() { 0 } else { ordered[0].count }
  let mix = ui.panel("Packages by ecosystem", ui.bar_list(bars, scale, "Packages by ecosystem"))
  let found = f"{g.components.len()} packages in {counts.len()} ecosystems."
  let subtitle = ui.html("{} Press <span class=\"mono\">/</span> to find one.", [ui.escape(found)])
  let header = ui.page_header("Packages", subtitle:)
  let purls = [key for {key, value: _} in g.components] |> sort-by(fold) |> collect()
  let sections = ui.join([package_section(g, purl, results, now)? for purl in purls])
  Ok(ui.html("<div id=\"package-index\" class=\"ui-page-section\">{}{}</div>{}", [header, mix, sections]))
}
