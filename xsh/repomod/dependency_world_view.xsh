##! Render the dependency world dashboard body.
use casefold
use dependency_links as links
use dependency_model as model
use dependency_ui as ui
use dependency_world as world

type Package = world.Package

type Bucket = {low: Int, high: Int?}

type Count = {name: Str, count: Int}

pure plural(count: Int, one: Str, many: Str) -> Str { if count == 1 { f"{count} {one}" } else { f"{count} {many}" } }

pure pct(part: Int, total: Int) -> Str {
  return "0%" when total == 0
  let numerator = part * 100
  let whole = numerator / total
  let rem = numerator % total
  let rounded = if rem * 2 > total or (rem * 2 == total and whole % 2 == 1) { whole + 1 } else { whole }
  f"{rounded}%"
}

pure origin_label(value: world.Origin) -> Str {
  if value == .Yours { "Yours" } else if value == .ThirdParty { "Third-party" } else { "Owner unknown" }
}

pure origin_name(value: world.Origin) -> Str {
  if value == .Yours { "yours" } else if value == .ThirdParty { "third-party" } else { "unknown" }
}

pure origin_mark(value: world.Origin) -> ui.Mark {
  if value == .Yours { .MarkAccent } else if value == .ThirdParty { .MarkGhost } else { .MarkUnknown }
}

pure mirror_label(value: world.Mirror) -> Str {
  if value == .Mirrored {
    "On stuff"
  } else if value == .Partial {
    "Versions missing"
  } else if value == .Missing {
    "Not on stuff"
  } else if value == .NotServed {
    "not served"
  } else {
    "not checked"
  }
}

pure mirror_name(value: world.Mirror) -> Str {
  if value == .Mirrored {
    "mirrored"
  } else if value == .Partial {
    "partial"
  } else if value == .Missing {
    "missing"
  } else if value == .NotServed {
    "not-served"
  } else {
    "unchecked"
  }
}

pure mirror_mark(value: world.Mirror) -> ui.Mark {
  if value == .Mirrored {
    .MarkAccent
  } else if value == .Partial {
    .MarkWarn
  } else if value == .Missing {
    .MarkGhost
  } else {
    .MarkUnknown
  }
}

pure origins() -> List[world.Origin] { [.Yours, .ThirdParty, .Unknown] }

pure mirror_states() -> List[world.Mirror] { [.Mirrored, .Partial, .Missing] }

pure tile(value: Str, label: Str, note: Str, href: Str) -> ui.Tile { {value, label, note, href, tone: null} }

pure bar(label: ui.Html, parts: List[ui.Segment], note = "", tip = "", href = "") -> ui.Bar {
  {label, parts, note: ui.escape(note), tip, tail: ui.blank, href, value: ""}
}

pure segment(label: Str, value: Int, mark: ui.Mark) -> ui.Segment { {label, value, mark} }

pure origin_parts(packages: List[Package], uses: Bool) -> List[ui.Segment] {
  [segment(
    origin_label(kind),
    [if uses { item.repositories.len() } else { 1 } for item in packages if item.origin == kind] |> sum,
    origin_mark(kind),
  ) for kind in origins()]
}

pure mirror_parts(packages: List[Package], uses: Bool) -> List[ui.Segment] {
  [segment(
    mirror_label(kind),
    [if uses { item.repositories.len() } else { 1 } for item in packages if item.mirror == kind] |> sum,
    mirror_mark(kind),
  ) for kind in mirror_states()]
}

pure origin_legend(caption = "") -> ui.Html {
  ui.legend([ui.LegendItem(origin_label(kind), origin_mark(kind)) for kind in origins()], caption:)
}

pure mirror_legend() -> ui.Html {
  ui.legend([ui.LegendItem(mirror_label(kind), mirror_mark(kind)) for kind in mirror_states()])
}

pure eligible(packages: List[Package]) -> List[Package] {
  [item for item in packages if item.mirror in mirror_states()]
}

pure mirror_tip(package: Package) -> Str {
  if package.mirror == .Partial {
    "stuff lacks " + package.unmirrored_versions.join(", ")
  } else if package.mirror == .Missing {
    "not on stuff"
  } else if package.mirror == .Mirrored {
    "on stuff"
  } else if package.mirror == .NotServed {
    "stuff mirror not served"
  } else {
    "stuff mirror not checked"
  }
}

## Summarize the mirror coverage for the world and overview status strips.
export pure mirror_tile(value: world.World) -> ui.Tile {
  let candidates = eligible(value.packages)
  return tile("—", "On stuff", "run deps enrich to read the stuff catalogs", "#mirror") when value.mirrors.is_empty()
  let mirrored = [item for item in candidates if item.mirror == .Mirrored].len()
  let partial = [item for item in candidates if item.mirror == .Partial].len()
  let note = f"{pct(mirrored, candidates.len())} of {candidates.len()} Cargo, npm, and PyPI packages" + (if partial > 0 { f" · {partial} missing versions" } else { "" })
  tile(f"{mirrored}", "On stuff", note, "#mirror")
}

pure ecosystem_groups(packages: List[Package]) -> Map[Str, List[Package]] {
  var groups: Map[Str, List[Package]] = {}
  for item in packages {
    groups = groups.set(item.component.ecosystem, (groups.get(item.component.ecosystem) ?? []) + [item])
  }

  groups
}

pure ecosystems(groups: Map[Str, List[Package]]) -> List[Str] {
  var names = []
  for name in groups.keys() {
    var index = 0
    while index < names.len() and (groups[names[index]].len() > groups[name].len() or (groups[names[index]].len() == groups[name].len() and names[index] < name)) {
      index += 1
    }

    names = [@names[..index], name, @names[index..]]
  }

  names
}

pure short_versions(instances: List[model.Instance]) -> Str {
  var counts: Map[Str, Int] = {}
  for item in instances {
    let version = if item.version == null or item.version == "" { "unknown" } else { item.version }
    counts = counts.set(version, (counts.get(version) ?? 0) + 1)
  }

  var sorted: List[Count] = []
  for {key: name, value: count} in counts {
    var index = 0
    while index < sorted.len() and (sorted[index].count > count or (sorted[index].count == count and sorted[index].name < name)) {
      index += 1
    }

    sorted = [@sorted[..index], {name, count}, @sorted[index..]]
  }

  let shown = if sorted.len() < 3 { sorted } else { sorted[..3] }
  var parts = [links.short_ref(item.name) + (if item.count > 1 { f" ({item.count})" } else { "" }) for item in shown]
  if sorted.len() > 3 { parts += [f"+{sorted.len() - 3}"] }
  parts.join(", ")
}

pure column(label: Str, numeric = false, wrap = false, mono = false) -> ui.Column { {label, numeric, wrap, mono} }

pure drilldowns(groups: Map[Str, List[Package]], instances: List[model.Instance]) -> Result[ui.Html, Error] {
  let panels = collect {
    for ecosystem in ecosystems(groups) {
      var rows: List[Package] = []
      for candidate in groups[ecosystem] {
        var index = 0
        while index < rows.len() and (rows[index].repositories.len() > candidate.repositories.len() or (rows[index].repositories.len() == candidate.repositories.len() and casefold.fold(
          rows[index].component.purl,
        ) <= casefold.fold(candidate.component.purl))) { index += 1 }

        rows = [@rows[..index], candidate, @rows[index..]]
      }

      let shown = if rows.len() > 30 { rows[..30] } else { rows }
      let table = ui.static_table(
        [
          column("Package", wrap: true, mono: true),
          column("Versions", wrap: true),
          column("Owner"),
          column("Origin"),
          column("Repos", numeric: true),
          column("Direct"),
        ],
        [
          [
            links.package_link(item.component.purl, "", item.component.display_name),
            ui.escape(short_versions([instance for instance in instances if instance.component == item.component.purl])),
            ui.escape(world.display_owner(item.owner)),
            ui.escape(
              if item.origin == .Yours {
                "yours"
              } else if item.origin == .ThirdParty {
                "third-party"
              } else {
                "owner unknown"
              },
            ),
            ui.escape(f"{item.repositories.len()}"),
            ui.escape(if item.direct { "yes" } else { "" }),
          ]
          for item in shown
        ],
        f"Packages in {ecosystem}",
      )?
      let more = if rows.len() > 30 {
        ui.html(
          "<p class=\"change-group\">+{} more — search them in <a href=\"packages.html\">Packages</a></p>",
          [ui.escape(f"{rows.len() - 30}")],
        )
      } else {
        ui.blank
      }
      let yours = [item for item in rows if item.origin == .Yours].len()
      let meta = f"{yours} yours · {rows.len() - yours} third-party or unknown"
      yield ui.collapsed_panel(
        f"{ecosystem} · {plural(rows.len(), "package", "packages")}",
        ui.join([table, more]),
        meta: ui.escape(meta),
        panel_id: f"ecosystem-{ecosystem}",
        flush: true,
      )
    }
  }
  Ok(ui.join(panels))
}

pure ownership_panel(packages: List[Package], instances: List[model.Instance]) -> Result[ui.Html, Error] {
  let groups = ecosystem_groups(packages)
  let names = ecosystems(groups)
  let totals = [
    bar(ui.escape("Packages"), origin_parts(packages, false), note: "each package counted once"),
    bar(
      ui.escape("Package uses"),
      origin_parts(packages, true),
      note: "each package counted once per repository that reaches it",
    ),
  ]
  let bars = [bar(ui.escape(name), origin_parts(groups[name], false), href: f"#ecosystem-{name}") for name in names]
  var scale = 0
  for item in totals {
    var n = 0
    for part in item.parts { n += part.value }
    if n > scale { scale = n }
  }

  let ecosystem_scale = groups[names[0]].len()
  let body = [
    origin_legend(),
    ui.bar_list(totals, scale, "Ownership"),
    ui.html("<p class=\"change-group\">Packages by ecosystem</p>"),
    ui.bar_list(bars, ecosystem_scale, "Ownership by ecosystem"),
    drilldowns(groups, instances)?,
  ]
  Ok(ui.panel("How much is yours", ui.join(body)))
}

pure world_map(value: world.World, vulnerable: Set[Str]) -> Result[ui.Html, Error] {
  var groups: Map[Str, Map[Str, List[Package]]] = {}
  var owners_in_order: Map[Str, List[Str]] = {}
  let ecosystems_in_order: List[Str] = collect {
    for item in value.packages {
      let eco = item.component.ecosystem
      yield eco when eco not in groups
      let owners = groups.get(eco) ?? {}
      let key = if item.owner == null { "" } else { "o" + item.owner }
      if key not in owners { owners_in_order = owners_in_order.set(eco, [@owners_in_order.get(eco) ?? [], key]) }
      groups = groups.set(eco, owners.set(key, (owners.get(key) ?? []) + [item]))
    }
  }
  let blocks: List[ui.Block] = collect {
    for eco in ecosystems_in_order {
      let owners = groups[eco]
      var count = 0
      let children: List[Any] = collect {
        for key in owners_in_order[eco] {
          let rows = owners[key]
          count += rows.len()
          let name = world.display_owner(rows[0].owner)
          let cells: List[Any] = collect {
            for item in rows {
              let repo_count = item.repositories.len()
              let repo_word = if repo_count == 1 { "repository" } else { "repositories" }
              let use_type = if item.direct { "direct" } else { "transitive" }
              let is_vulnerable = item.component.purl in vulnerable
              let message = f"{item.component.display_name} · {name} · {repo_count} {repo_word} · {use_type}" + (if is_vulnerable { " · vulnerable" } else { "" }) + " · " + mirror_tip(
                item,
              )
              let classes = "tm-" + origin_name(item.origin) + (if item.direct { " tm-direct" } else { " tm-transitive" }) + " tm-m-" + mirror_name(
                item.mirror,
              ) + (if is_vulnerable { " tm-vulnerable" } else { "" })
              yield ui.Cell(
                label: item.component.display_name,
                value: repo_count,
                href: "packages.html#pkg=" + item.component.purl,
                tip: message,
                classes:,
              )
            }
          }
          yield ui.Block(label: name, tip: f"{name} · {rows.len()} packages", children: cells)
        }
      }
      yield ui.Block(label: f"{eco} · {count}", tip: f"{eco} · {count} packages", children:)
    }
  }
  let ownership = ui.legend(
    [
      ui.LegendItem("Yours, direct", .MarkAccent),
      ui.LegendItem("Third-party, direct", .MarkGhost),
      ui.LegendItem("Owner unknown", .MarkUnknown),
      ui.LegendItem("Vulnerable", .MarkBad),
    ],
    caption: "Area is repositories reached. Lighter cells are transitive only. Select a cell to open the package.",
  )
  let mirror = ui.legend(
    [
      @[ui.LegendItem(mirror_label(kind), mirror_mark(kind)) for kind in mirror_states()],
      ui.LegendItem("Not served or not checked", .MarkUnknown),
    ],
    caption: "Area is repositories reached. stuff serves Cargo, npm, and PyPI packages.",
  )
  let modes = ui.html(
    "<div class=\"map-modes\" role=\"radiogroup\" aria-label=\"Color the map by\"><label><input type=\"radio\" name=\"map-mode\" checked> Ownership</label><label><input type=\"radio\" name=\"map-mode\" id=\"map-mirror\"> Mirrored on stuff</label></div>",
  )
  let chart = ui.treemap(blocks, 1200, 760, f"{value.packages.len()} packages by ecosystem and owner")?
  let body = ui.html(
    "<div class=\"world-map\">{}<div class=\"legend-ownership\">{}</div><div class=\"legend-mirror\">{}</div><div class=\"treemap-frame\">{}</div></div><p class=\"note map-narrow\">The map needs a wider screen. The ecosystem, owner and package lists on this page hold the same packages.</p>",
    [modes, ownership, mirror, chart],
  )
  Ok(ui.panel("Map", body, panel_id: "map"))
}

pure package_anchor(item: Package) -> ui.Html {
  let {purl, display_name, ..} = item.component
  ui.html("<a href=\"packages.html#pkg={}\">{}</a>", [ui.escape(purl), ui.escape(display_name)])
}

proc mirror_panel(value: world.World) -> Result[ui.Html, Error] {
  return Ok(
    ui.panel(
      "Mirrored on stuff",
      ui.html("<p class=\"unknown\">not checked: run <span class=\"mono\">fleet/repomod deps enrich</span></p>"),
      panel_id: "mirror",
      flush: true,
    ),
  ) when value.mirrors.is_empty()
  let candidates = eligible(value.packages)
  if candidates.is_empty() {
    let empty = ui.html("<p class=\"zero\">no Cargo, npm, or PyPI packages</p>")
    return Ok(ui.panel("Mirrored on stuff", empty, panel_id: "mirror"))
  }

  var totals = [
    bar(ui.escape("Packages"), mirror_parts(candidates, false), note: "each package counted once"),
    bar(ui.escape("Package uses"), mirror_parts(candidates, true), note: "once per repository that reaches it"),
  ]
  for origin in origins() {
    let rows = [item for item in candidates if item.origin == origin]
    if ! rows.is_empty() { totals += [bar(ui.escape(origin_label(origin)), mirror_parts(rows, false))] }
  }

  for ecosystem in ["cargo", "npm", "pypi"] {
    let rows = [item for item in candidates if item.component.ecosystem == ecosystem]
    if ! rows.is_empty() { totals += [bar(ui.escape(ecosystem), mirror_parts(rows, false))] }
  }

  let gaps = [item for item in candidates if item.mirror != .Mirrored]
  let bars = [
    bar(
      if item.mirror == .Partial {
        ui.join([package_anchor(item), ui.badge("versions missing", .ToneWarn)], " ")
      } else {
        package_anchor(item)
      },
      [segment("Repositories", item.repositories.len(), mirror_mark(item.mirror))],
      note: item.component.ecosystem + " · " + world.display_owner(item.owner) + (if item.mirror == .Partial {
        " · missing " + item.unmirrored_versions.join(", ")
      } else {
        ""
      }),
      tip: item.repositories.join(", "),
    )
    for item in gaps
  ]
  var total_scale = 0
  for item in totals {
    var count = 0
    for part in item.parts { count += part.value }
    if count > total_scale { total_scale = count }
  }

  var body = [mirror_legend(), ui.bar_list(totals, total_scale, "Mirror coverage")]
  if ! bars.is_empty() {
    var scale = 0
    for item in gaps { if item.repositories.len() > scale { scale = item.repositories.len() } }
    body += [
      ui.html(
        "<p class=\"change-group\">Not fully on stuff · {}, by repositories reached</p>",
        [ui.escape(f"{bars.len()}")],
      ),
      ui.scope(
        ui.bar_list(bars, scale, "Packages not fully on stuff"),
        search: "Filter packages",
        limit: 25,
        total: bars.len(),
      ),
    ]
  }

  var checked = null
  for entry in value.mirrors {
    if let current = checked {
      if entry.value.fetched_at < current { checked = entry.value.fetched_at }
    } else {
      checked = entry.value.fetched_at
    }
  }

  let millis = ((checked ?? 0.0) * 1000.0).floor()?
  let stamp = time.format_ms(millis, "%Y-%m-%d %H:%M", utc: true)?
  Ok(ui.panel("Mirrored on stuff", ui.join(body), meta: ui.escape(f"catalogs read {stamp} UTC"), panel_id: "mirror"))
}

pure yours_panel(packages: List[Package]) -> ui.Html {
  let reused = [item for item in packages if item.origin == .Yours and ! item.in_repo]
  let built = [item for item in packages if item.in_repo].len()
  let meta = ui.escape(f"{built} more are built inside your repositories")
  return ui.panel(
    "Your packages",
    ui.html("<p class=\"zero\">no repository consumes a package you publish</p>"),
    meta:,
    panel_id: "yours",
  ) when reused.is_empty()
  let bars = [
    bar(
      package_anchor(item),
      [segment("Repositories", item.repositories.len(), .MarkAccent)],
      note: item.component.ecosystem + " · " + world.display_owner(item.owner),
      tip: item.repositories.join(", "),
    )
    for item in reused
  ]
  var scale = 0
  for item in reused { if item.repositories.len() > scale { scale = item.repositories.len() } }
  let listing = ui.scope(
    ui.bar_list(bars, scale, "Your packages"),
    search: "Filter your packages",
    limit: 25,
    total: bars.len(),
  )
  ui.panel(f"Your packages your repositories use · {reused.len()}", listing, meta:, panel_id: "yours")
}

pure reach_panel(value: world.World) -> ui.Html {
  let buckets: List[Bucket] = [
    {low: 1, high: 1},
    {low: 2, high: 2},
    {low: 3, high: 5},
    {low: 6, high: 10},
    {low: 11, high: 20},
    {low: 21, high: null},
  ]
  var scale = 0
  let bars: List[ui.Bar] = collect {
    for bucket in buckets {
      break when bucket.low > value.repositories.len()
      let high = bucket.high ?? value.repositories.len()
      let top = if high < value.repositories.len() { high } else { value.repositories.len() }
      let rows = [
        item
        for item in value.packages
        if bucket.low <= item.repositories.len() and item.repositories.len() <= top
      ]
      let label = if bucket.low == top { f"{bucket.low}" } else { f"{bucket.low} to {top}" }
      let suffix = if top == 1 { "repository" } else { "repositories" }
      yield bar(ui.escape(f"{label} {suffix}"), origin_parts(rows, false))
      if rows.len() > scale { scale = rows.len() }
    }
  }
  let legend = origin_legend("Packages by how many of your repositories reach them")
  ui.panel("Reach", ui.join([legend, ui.bar_list(bars, scale, "Packages by reach")]))
}

pure owners_panel(value: world.World) -> ui.Html {
  var groups: Map[Str, List[Package]] = {}
  for item in value.packages {
    if let name = item.owner { groups = groups.set(name, (groups.get(name) ?? []) + [item]) }
  }

  let names = ecosystems(groups)
  var scale = 0
  let bars: List[ui.Bar] = collect {
    for name in names {
      let rows = groups[name]
      if rows.len() > scale { scale = rows.len() }
      let reached = set.from(
        [
          repo
          for item in rows
          for repo in item.repositories
        ],
      )
      let direct = [item for item in rows if item.direct].len()
      let ecosystem_names = set.from([item.component.ecosystem for item in rows]) |> sort |> collect()
      var label = ui.escape(world.display_owner(name))
      if name in value.owners { label = ui.join([label, ui.badge("yours")], " ") }
      let note = plural(reached.len(), "repository", "repositories") + " · " + ecosystem_names.join(", ")
      yield bar(
        label,
        [segment("Direct", direct, .MarkAccent), segment("Transitive only", rows.len() - direct, .MarkGhost)],
        note:,
      )
    }
  }
  let unknown = [item for item in value.packages if item.owner == null].len()
  let listing = ui.scope(ui.bar_list(bars, scale, "Owners"), search: "Filter owners", limit: 25, total: bars.len())
  let legend = ui.legend(
    [ui.LegendItem("Direct", .MarkAccent), ui.LegendItem("Transitive only", .MarkGhost)],
    caption: "Packages per owner",
  )
  ui.panel(
    f"Owners · {names.len()}",
    ui.join([legend, listing]),
    meta: ui.escape(f"{unknown} packages have no known owner"),
    panel_id: "owners",
  )
}

## Render the complete world page body from typed inventory data.
export proc page(
  value: world.World,
  instances: List[model.Instance],
  vulnerable: Set[Str],
  forks: Int,
  has_sources: Bool,
) -> Result[ui.Html, Error] {
  let packages = value.packages
  let owners = [world.display_owner(name) for name in value.owners] |> sort |> collect()
  let subtitle = f"Every package your {value.repositories.len()} repositories reach, by who maintains it. " + (if forks > 0 { f"{forks} forks are left out. " } else { "" }) + "Yours means " + owners.join(", ") + "."
  let header = ui.page_header("World", ui.escape(subtitle))
  if packages.is_empty() {
    let detail = ui.escape("No repository in this view declares a dependency.")
    return Ok(ui.join([header, ui.empty_state("No packages", detail)]))
  }

  let direct = [item for item in packages if item.direct].len()
  let in_repo = [item for item in packages if item.in_repo].len()
  let yours = [item for item in packages if item.origin == .Yours].len()
  let third = [item for item in packages if item.origin == .ThirdParty].len()
  let unknown = [item for item in packages if item.origin == .Unknown].len()
  let owners_count = set.from([item.owner ?? "\0" for item in packages if item.origin == .ThirdParty]).len()
  let tiles = [
    tile(
      f"{packages.len()}",
      "Packages",
      f"{direct} declared directly · {packages.len() - direct} transitive only",
      "#map",
    ),
    tile(f"{yours}", "Yours", f"{pct(yours, packages.len())} · {in_repo} built in your repositories", "#yours"),
    tile(f"{third}", "Third-party", f"{pct(third, packages.len())} · {owners_count} owners", "#owners"),
    tile(
      f"{unknown}",
      "Owner unknown",
      if has_sources {
        f"{pct(unknown, packages.len())} · no source URL"
      } else {
        "run deps enrich to find owners"
      },
      "#owners",
    ),
    mirror_tile(value),
  ]
  var body = [header, ui.status_strip(tiles)]
  if ! has_sources {
    body += [
      ui.notice(
        ui.html(
          "Owners of registry packages are not looked up yet. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.",
        ),
      ),
    ]
  }

  body += [
    ownership_panel(packages, instances)?,
    mirror_panel(value)?,
    world_map(value, vulnerable)?,
    yours_panel(packages),
    reach_panel(value),
    owners_panel(value),
  ]
  Ok(ui.join(body, "\n"))
}
