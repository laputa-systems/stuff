##! Render repository and direct-dependency weight views.
use dependency_links as links
use dependency_ui as ui
use dependency_weight as weight

const EMPTY_NAMES = 12
const DEPENDENCY_ROWS = 30

type Rank = {a_bytes: Int, b_packages: Int, c_name: Str}

type Cell = {text: Str, note: Str}

pure all_languages() -> List[Str] { [language.key for language in weight.LANGUAGES] }

pure zero() -> weight.Total { weight.Total(bytes: 0, packages: 0, unknown: 0) }

pure get_total(row: weight.Repository, variant: weight.Variant, language: Str) -> weight.Total {
  (row.totals.get(weight.variant_key(variant)) ?? {}).get(language) ?? zero()
}

pure sum(row: weight.Repository, keys: List[Str], variant: weight.Variant = weight.DEFAULT_VARIANT) -> weight.Total {
  weight.total(row, keys, variant) ?? zero()
}

pure variant_total(values: Map[Str, weight.Total], variant: weight.Variant = weight.DEFAULT_VARIANT) -> weight.Total {
  values.get(weight.variant_key(variant)) ?? zero()
}

pure number(value: Int) -> ui.Html { ui.escape(f"{value}") }

pure plural(count: Int) -> Str { if count == 1 { "" } else { "s" } }

pure hash_for(repository: Str) -> Str { "repo=" + links.repository_fragment(repository) }

## Format a total's known size, unknown size, or empty state.
export pure value_text(total: weight.Total) -> Str {
  if total.bytes > 0 { weight.format_bytes(total.bytes) } else if total.packages > 0 { "size unknown" } else { "none" }
}

## Describe package count and unknown sizes.
export pure note_text(total: weight.Total) -> Str {
  return "no packages" when total.packages == 0
  let count = f"{total.packages} package{plural(total.packages)}"
  if total.unknown > 0 { f"{count} · {total.unknown} size unknown" } else { count }
}

## Tooltip for a repository's selected language totals.
export pure tip_text(row: weight.Repository, keys: List[Str], variant: weight.Variant = weight.DEFAULT_VARIANT) -> Str {
  let total = sum(row, keys, variant)
  let split = [
    f"{language.short} {weight.format_bytes(get_total(row, variant, language.key).bytes)}"
    for language in weight.LANGUAGES
    if language.key in keys and get_total(row, variant, language.key).bytes > 0
  ]
  let detail = if split.len() > 1 { " (" + split.join(", ") + ")" } else { "" }
  f"{row.repository}: {value_text(total)}{detail}, {note_text(total)}"
}

pure lower(name: Str) -> Str { name.lower() }

## Compact list of repositories without packages in the selected languages.
export pure empty_text(
  rows: List[weight.Repository],
  keys: List[Str],
  variant: weight.Variant = weight.DEFAULT_VARIANT,
  names = EMPTY_NAMES,
) -> Str {
  let empty = [row.repository for row in rows if sum(row, keys, variant).packages == 0] |> sort-by(lower) |> collect()
  return "" when empty.is_empty()
  let what = if keys.len() == weight.LANGUAGES.len() {
    "third-party"
  } else {
    [language.short for language in weight.LANGUAGES if language.key in keys].join(" or ")
  }
  let verb = if empty.len() == 1 { "repository has" } else { "repositories have" }
  let count = if names < empty.len() { names } else { empty.len() }
  let more = if empty.len() > names { f" and {empty.len() - names} more" } else { "" }
  f"{empty.len()} {verb} no {what} dependencies: {empty[..count].join(", ")}{more}."
}

## Describe exclusive and shared removal impact.
export pure dependency_note(frees: weight.Total, shared: weight.Total) -> Str {
  let count = f"{frees.packages} package{plural(frees.packages)} only via it"
  return count when shared.packages == 0
  let amount = if shared.bytes > 0 {
    weight.format_bytes(shared.bytes)
  } else {
    f"{shared.packages} package{plural(shared.packages)}"
  }
  f"{count} · {amount} shared"
}

pure label(dependency: weight.Dependency) -> Str {
  let package = dependency.package
  if let version = package.version { f"{package.name}@{version}" } else { package.name }
}

## Tooltip for removing one direct dependency.
export pure dependency_tip(dependency: weight.Dependency, variant: weight.Variant = weight.DEFAULT_VARIANT) -> Str {
  let frees = variant_total(dependency.frees, variant)
  let shared = variant_total(dependency.shared, variant)
  f"{label(dependency)} in {dependency.repository}: removing it frees {value_text(frees)}, {dependency_note(frees, shared)}"
}

## Ranked direct dependencies with a counted exclusive impact.
export pure dependency_order(
  dependencies: List[weight.Dependency],
  keys: List[Str],
  variant: weight.Variant = weight.DEFAULT_VARIANT,
) -> List[weight.Dependency] {
  [item for item in dependencies if item.package.language in keys and weight.dependency_counts(item, variant)]
    |> sort-by { |item| weight.dependency_rank(item, variant) }
    |> collect()
}

## Table cell text and optional secondary note.
export pure cell_text(sized: Bool, total: weight.Total) -> Cell {
  if total.packages == 0 {
    Cell(text: "—", note: "")
  } else if sized and total.bytes > 0 {
    Cell(text: weight.format_bytes(total.bytes), note: f"{total.packages}")
  } else {
    Cell(text: f"{total.packages}", note: "no size")
  }
}

pure mark(key: Str) -> ui.Mark {
  if key == "npm" {
    .MarkNpm
  } else if key == "cargo" {
    .MarkCargo
  } else if key == "pypi" {
    .MarkPypi
  } else if key == "go" {
    .MarkGo
  } else {
    .MarkOther
  }
}

pure legend(caption: Str) -> ui.Html {
  ui.legend([ui.LegendItem(language.short, mark(language.key)) for language in weight.LANGUAGES], caption)
}

pure hidden(condition: Bool) -> ui.Html { if condition { ui.blank } else { ui.html(" hidden") } }

pure ratio(value: Int, scale: Int) -> ui.Html {
  let share = if scale > 0 { value.float() / scale.float() } else { 0.0 }
  ui.escape(share.format_number("f", precision: 4) ?? "0.0000")
}

pure segments(row: weight.Repository) -> ui.Html {
  let parts = collect {
    for language in weight.LANGUAGES {
      let bytes = get_total(row, weight.DEFAULT_VARIANT, language.key).bytes
      let key = ui.escape(language.key)
      yield ui.html(
        "<span class=\"seg mark-{}\" data-seg=\"{}\" style=\"flex-grow:{}\"{}></span>",
        [key, key, number(bytes), hidden(bytes > 0)],
      )
    }
  }
  ui.join(parts)
}

pure rank(row: weight.Repository) -> Rank {
  let total = sum(row, all_languages())
  Rank(a_bytes: 0 - total.bytes, b_packages: 0 - total.packages, c_name: row.repository.lower())
}

pure counts_attribute(total: weight.Total) -> ui.Html { ui.escape(f"{total.bytes},{total.packages},{total.unknown}") }

pure dependency_attributes(item: weight.Dependency) -> ui.Html {
  let package = item.package
  var parts = [
    ui.html(
      " data-lang=\"{}\" data-name=\"{}\" data-repo=\"{}\"",
      [ui.escape(package.language), ui.escape(package.name), ui.escape(item.repository)],
    ),
  ]
  for variant in weight.variants() {
    let key = ui.escape(weight.variant_key(variant))
    let frees = counts_attribute(variant_total(item.frees, variant))
    let shared = counts_attribute(variant_total(item.shared, variant))
    parts += [ui.html(" data-f-{}=\"{}\" data-s-{}=\"{}\"", [key, frees, key, shared])]
  }

  ui.join(parts)
}

pure dependency_name(item: weight.Dependency) -> ui.Html {
  let link = links.package_link(item.package.purl, "", label(item))
  if item.package.dev_only { ui.join([link, ui.badge("dev")], " ") } else { link }
}

pure dependency_row(item: weight.Dependency, visible: Bool, scale: Int) -> ui.Html {
  let frees = variant_total(item.frees)
  let shared = variant_total(item.shared)
  let drawn = frees.bytes + shared.bytes
  let language = ui.escape(item.package.language)
  let number_class = ui.escape(if frees.bytes > 0 { "" } else { " weight-none" })
  ui.join(
    [
      ui.html(
        "<li class=\"weight-row\" data-dep data-label=\"{}\"{}{}>",
        [ui.escape(label(item)), dependency_attributes(item), hidden(visible)],
      ),
      ui.html("<div class=\"weight-summary weight-static\" data-tip=\"{}\">", [ui.escape(dependency_tip(item))]),
      ui.html("<span class=\"weight-name\"><span class=\"weight-repo\">{}</span>", [dependency_name(item)]),
      ui.html(
        "<span class=\"weight-note\"><a href=\"#{}\">{}</a> · ",
        [ui.escape(hash_for(item.repository)), ui.escape(item.repository)],
      ),
      ui.html("<span data-dep-note>{}</span></span></span>", [ui.escape(dependency_note(frees, shared))]),
      ui.html(
        "<span class=\"weight-bar\"><span class=\"fill fill-bar\" data-fill style=\"--r:{}\"{} aria-hidden=\"true\">",
        [ratio(drawn, scale), hidden(drawn > 0)],
      ),
      ui.html(
        "<span class=\"seg mark-{}\" data-frees style=\"flex-grow:{}\"{}></span>",
        [language, number(frees.bytes), hidden(frees.bytes > 0)],
      ),
      ui.html(
        "<span class=\"seg mark-{}-soft\" data-shared style=\"flex-grow:{}\"{}></span></span>",
        [language, number(shared.bytes), hidden(shared.bytes > 0)],
      ),
      ui.html(
        "<span class=\"weight-value{}\" data-value>{}</span></span></div></li>",
        [number_class, ui.escape(value_text(frees))],
      ),
    ],
  )
}

## Describe the number of displayed direct dependencies.
export pure dependency_count(shown: Int, total: Int) -> Str {
  return "No direct dependency in the selection brings in third-party packages." when total == 0
  if shown < total { f"Top {shown} of {total} direct dependencies." } else { f"{total} direct dependencies." }
}

pure dep_panel(rows: List[weight.Repository]) -> ui.Html {
  let pooled = [
    dependency
    for row in rows
    for dependency in row.dependencies
  ]
  let ordered = dependency_order(pooled, all_languages())
  let unlisted = [dependency for dependency in pooled if ! weight.dependency_counts(dependency, weight.DEFAULT_VARIANT)]
  let shown = if ordered.len() < DEPENDENCY_ROWS { ordered.len() } else { DEPENDENCY_ROWS }
  var scale = 0
  for item in ordered {
    let amount = variant_total(item.frees).bytes + variant_total(item.shared).bytes
    if amount > scale { scale = amount }
  }

  let items = collect {
    for index, item in ordered { yield dependency_row(item, index < shown, scale) }
    for item in unlisted { yield dependency_row(item, false, scale) }
  }
  let caption = "Direct dependencies in every repository, by what removing one frees. Frees is colored by the dependency's language; the hatched segment is Shared, the part another dependency also brings in."
  let content = ui.html(
    "{}<p class=\"weight-count\" data-dep-count>{}</p><ul class=\"weight-list\" data-dep-list aria-label=\"Direct dependencies by what removing them frees\">{}</ul>",
    [legend(caption), ui.escape(dependency_count(shown, ordered.len())), ui.join(items)],
  )
  ui.panel("By dependency", content)
}

pure dependency_line(item: weight.Dependency, visible: Bool) -> ui.Html {
  let frees = variant_total(item.frees)
  let note = dependency_note(frees, variant_total(item.shared))
  ui.html(
    "<tr data-dep{}{}><td>{}</td><td class=\"numeric\" data-frees-text>{}</td><td data-dep-note>{}</td></tr>",
    [
      dependency_attributes(item),
      hidden(visible),
      dependency_name(item),
      ui.escape(value_text(frees)),
      ui.escape(note),
    ],
  )
}

pure repository_dependencies(row: weight.Repository) -> ui.Html {
  return ui.blank when row.dependencies.is_empty()
  let ordered = dependency_order(row.dependencies, all_languages())
  let rest = [item for item in row.dependencies if ! weight.dependency_counts(item, weight.DEFAULT_VARIANT)]
  let lines = collect {
    for index, item in ordered { yield dependency_line(item, index < weight.TOP_PER_LANGUAGE) }
    for item in rest { yield dependency_line(item, false) }
  }
  ui.html(
    "<div class=\"ui-data-table-scroll\" tabindex=\"0\" role=\"region\" aria-label=\"Direct dependencies to drop in {}\"><table class=\"ui-data-table weight-packages\"><thead><tr><th scope=\"col\">Direct dependency</th><th scope=\"col\" class=\"numeric\">Removing it frees</th><th scope=\"col\">Brings in</th></tr></thead><tbody data-deps>{}</tbody></table></div>",
    [ui.escape(row.repository), ui.join(lines)],
  )
}

pure control(caption: Str, buttons: ui.Html) -> ui.Html {
  ui.html(
    "<div class=\"weight-control\"><span class=\"weight-control-label\">{}</span><div class=\"ui-segmented\" role=\"group\" aria-label=\"{}\">{}</div></div>",
    [ui.escape(caption), ui.escape(caption), buttons],
  )
}

pure filters() -> ui.Html {
  var languages: List[ui.Html] = []
  var measures: List[ui.Html] = []
  for language in weight.LANGUAGES {
    let key = ui.escape(language.key)
    let name = ui.escape(language.label)
    let hint = if language.sized { ui.blank } else { ui.html(" <span class=\"weight-hint\">count only</span>") }
    languages += [
      ui.html(
        "<button type=\"button\" class=\"ui-segment\" aria-pressed=\"true\" data-lang-toggle=\"{}\">{}{}</button>",
        [key, name, hint],
      ),
    ]
    measures += [
      ui.html(
        "<li data-lang-show=\"{}\"><span class=\"weight-lang\">{}</span> {}</li>",
        [key, name, ui.escape(language.measure)],
      ),
    ]
  }

  let platforms = collect {
    for platform in weight.PLATFORMS {
      let pressed = if platform.key == weight.DEFAULT_PLATFORM { "true" } else { "false" }
      yield ui.html(
        "<button type=\"button\" class=\"ui-segment\" aria-pressed=\"{}\" data-platform-toggle=\"{}\">{}</button>",
        [ui.escape(pressed), ui.escape(platform.key), ui.escape(platform.label)],
      )
    }
  }

  let scope = ui.html(
    "<button type=\"button\" class=\"ui-segment\" aria-pressed=\"false\" data-dev-toggle>Include dev dependencies</button>",
  )
  let controls = [
    control("Languages", ui.join(languages)),
    control("npm platform", ui.join(platforms)),
    control("Scope", scope),
  ]
  ui.html(
    "<div class=\"weight-filters\"><div class=\"weight-controls\" data-weight-controls hidden>{}</div><ul class=\"weight-measures\">{}</ul><p class=\"weight-caption\">These are different measures, so a total that spans languages adds unlike sizes: compare repositories on one language, or read a mixed total as a rough scale. Each package counts once per repository, however many lockfiles list it. The platform applies to npm packages that only an optional dependency brings in and whose os, cpu, or libc fields exclude it; everything else always counts. Dev-only means reached only through dev, test, build, or CI dependencies. Lockfiles list every platform's packages, so All platforms is an upper bound.</p></div>",
    [ui.join(controls), ui.join(measures)],
  )
}

pure package_row(package: weight.Package, visible: Bool) -> ui.Html {
  let role = if package.direct { ui.escape("direct") } else { ui.note(ui.escape("transitive")) }
  let platforms = (package.platforms |> sort |> collect()).join(" ")
  let dev = if package.dev_only { ui.html(" data-dev=\"1\"") } else { ui.blank }
  let bytes = package.bytes ?? 0
  ui.html(
    "<tr data-lang=\"{}\" data-bytes=\"{}\" data-platforms=\"{}\"{}{}><td>{}</td><td class=\"mono\">{}</td><td>{}</td><td class=\"numeric\">{}</td><td>{}</td><td>{}</td></tr>",
    [
      ui.escape(package.language),
      number(bytes),
      ui.escape(platforms),
      dev,
      hidden(visible),
      links.package_link(package.purl, "", package.name),
      ui.escape(package.version ?? ""),
      ui.escape(package.ecosystem),
      ui.escape(weight.format_bytes(bytes)),
      ui.escape(weight.kind_label(package.kind)),
      role,
    ],
  )
}

pure packages(row: weight.Repository, total: weight.Total) -> ui.Html {
  let counted = [item for item in row.heaviest if weight.counts(item, weight.DEFAULT_VARIANT)]
  if row.heaviest.is_empty() {
    return ui.html("<p class=\"weight-count\" data-count>The selected languages report no package sizes.</p>")
  }

  let shown = if counted.len() < weight.TOP_PER_LANGUAGE { counted.len() } else { weight.TOP_PER_LANGUAGE }
  let note = if total.unknown > 0 { f", {total.unknown} without a size." } else { "." }
  let count = if counted.is_empty() {
    "The selected languages report no package sizes."
  } else {
    f"Heaviest {shown} of {total.packages} packages{note}"
  }
  var visible = 0
  let lines = collect {
    for item in row.heaviest {
      let include = weight.counts(item, weight.DEFAULT_VARIANT) and visible < shown
      if include { visible += 1 }
      yield package_row(item, include)
    }
  }
  ui.html(
    "<p class=\"weight-count\" data-count>{}</p><div class=\"ui-data-table-scroll\" tabindex=\"0\" role=\"region\" aria-label=\"Heaviest packages in {}\"><table class=\"ui-data-table weight-packages\"><thead><tr><th scope=\"col\">Package</th><th scope=\"col\">Version</th><th scope=\"col\">Registry</th><th scope=\"col\" class=\"numeric\">Size</th><th scope=\"col\">Measure</th><th scope=\"col\">Role</th></tr></thead><tbody data-packages>{}</tbody></table></div>",
    [ui.escape(count), ui.escape(row.repository), ui.join(lines)],
  )
}

pure row_markup(row: weight.Repository, scale: Int) -> ui.Html {
  let total = sum(row, all_languages())
  let attributes = collect {
    for variant in weight.variants() {
      let key = ui.escape(weight.variant_key(variant))
      for language in weight.LANGUAGES {
        let counts = counts_attribute(get_total(row, variant, language.key))
        yield ui.html(" data-t-{}-{}=\"{}\"", [key, ui.escape(language.key), counts])
      }
    }
  }
  let repository = ui.escape(row.repository)
  let number_class = ui.escape(if total.bytes > 0 { "" } else { " weight-none" })
  ui.join(
    [
      ui.html(
        "<li class=\"weight-row\" id=\"repo-{}\" data-weight-row data-repo=\"{}\"{}{}><details class=\"weight-details\">",
        [repository, repository, ui.join(attributes), hidden(total.packages > 0)],
      ),
      ui.html(
        "<summary class=\"weight-summary\" data-summary data-tip=\"{}\"><span class=\"weight-name\"><span class=\"weight-repo\">{}</span><span class=\"weight-note\" data-note>{}</span></span>",
        [ui.escape(tip_text(row, all_languages())), repository, ui.escape(note_text(total))],
      ),
      ui.html(
        "<span class=\"weight-bar\"><span class=\"fill fill-bar\" data-fill style=\"--r:{}\"{} aria-hidden=\"true\">{}</span><span class=\"weight-value{}\" data-value>{}</span></span></summary>",
        [ratio(total.bytes, scale), hidden(total.bytes > 0), segments(row), number_class, ui.escape(value_text(total))],
      ),
      ui.html(
        "<div class=\"weight-body\">{}{}<p class=\"weight-open\"><a href=\"repos/{}/index.html\">Open {}</a></p></div></details></li>",
        [repository_dependencies(row), packages(row, total), repository, repository],
      ),
    ],
  )
}

pure table_cell(language: weight.Language, total: weight.Total) -> ui.Html {
  let result = cell_text(language.sized, total)
  let key = ui.escape(language.key)
  var text = ui.escape(result.text)
  if result.note != "" { text = ui.join([text, ui.note(ui.escape(result.note))], " ") }
  ui.html("<td class=\"numeric\" data-lang-show=\"{}\" data-cell=\"{}\">{}</td>", [key, key, text])
}

pure table(rows: List[weight.Repository]) -> ui.Html {
  let head = [
    ui.html(
      "<th scope=\"col\" class=\"numeric\" data-lang-show=\"{}\">{}</th>",
      [ui.escape(language.key), ui.escape(language.label)],
    )
    for language in weight.LANGUAGES
  ]
  let body = collect {
    for row in rows {
      let total = sum(row, all_languages())
      let name = ui.escape(row.repository)
      let cells = [
        table_cell(language, get_total(row, weight.DEFAULT_VARIANT, language.key))
        for language in weight.LANGUAGES
      ]
      yield ui.html(
        "<tr data-weight-table-row data-repo=\"{}\"><td><a href=\"repos/{}/index.html\">{}</a></td>{}<td class=\"numeric\" data-total-bytes>{}</td><td class=\"numeric\" data-total-packages>{}</td><td class=\"numeric\" data-total-unknown>{}</td></tr>",
        [name, name, name, ui.join(cells), ui.escape(value_text(total)), number(total.packages), number(total.unknown)],
      )
    }
  }
  ui.html(
    "<div class=\"ui-data-table-scroll\" role=\"region\" aria-label=\"Third-party weight table\" tabindex=\"0\"><table class=\"ui-data-table weight-table\"><thead><tr><th scope=\"col\">Repository</th>{}<th scope=\"col\" class=\"numeric\">Total</th><th scope=\"col\" class=\"numeric\">Packages</th><th scope=\"col\" class=\"numeric\">Size unknown</th></tr></thead><tbody data-weight-table>{}</tbody></table></div>",
    [ui.join(head), ui.join(body)],
  )
}

pure validate(row: weight.Repository, full: Bool) -> Result[Unit, Error] {
  let variants = if full { weight.variants() } else { [weight.DEFAULT_VARIANT] }
  for variant in variants {
    let key = weight.variant_key(variant)
    let totals = row.totals.get(key)?
    for language in weight.LANGUAGES { let _ = totals.get(language.key)? }
    if full {
      for item in row.dependencies {
        let _ = item.frees.get(key)?
        let _ = item.shared.get(key)?
      }
    }
  }

  Ok(())
}

## Render the weight page body, with `extra` before the table view.
export pure page(rows: List[weight.Repository], extra = ui.blank) -> Result[ui.Html, Error] {
  let header = ui.page_header(
    "Weight",
    ui.escape(
      "How much third-party code each repository carries, and which direct dependencies to drop to shed it. Removing a direct dependency frees it and whatever only it brings in; what another dependency also brings in stays. Your own packages are left out.",
    ),
  )
  if rows.is_empty() {
    let detail = ui.escape("No owned repository in this view has an inventory.")
    return Ok(ui.join([header, ui.empty_state("No repositories", detail)]))
  }

  for row in rows { validate(row, true) }
  let ordered = rows |> sort-by(rank) |> collect()
  var scale = 0
  var sized = false
  for row in ordered {
    let amount = sum(row, all_languages()).bytes
    if amount > scale { scale = amount }
    if ! [item for item in row.heaviest if item.bytes != null].is_empty() { sized = true }
  }

  var intro = [header]
  if ! sized {
    intro += [
      ui.notice(
        ui.html(
          "Package sizes are not looked up yet. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.",
        ),
      ),
    ]
  }

  let items = ui.join([row_markup(row, scale) for row in ordered])
  let empty = all_languages() |> empty_text(ordered, _)
  let repo_panel = ui.panel(
    "By repository",
    ui.html(
      "{}<ul class=\"weight-list\" data-weight-list aria-label=\"Third-party weight by repository\">{}</ul><p class=\"weight-empty\" data-empty-line{}>{}</p>",
      [legend("Each bar stacks one segment per language."), items, hidden(empty != ""), ui.escape(empty)],
    ),
  )
  let collapsed = ui.collapsed_panel("Table view", table(ordered), meta: ui.escape("The same numbers"), flush: true)
  Ok(
    ui.html(
      "<div class=\"weight\" data-weight data-limit=\"{}\" data-names=\"{}\" data-dep-limit=\"{}\">{}</div>",
      [
        number(weight.TOP_PER_LANGUAGE),
        number(EMPTY_NAMES),
        number(DEPENDENCY_ROWS),
        ui.join([@intro, filters(), repo_panel, dep_panel(ordered), extra, collapsed], "\n"),
      ],
    ),
  )
}

## Render the dependency-weight panel embedded in a repository page.
export pure repository_panel(row: weight.Repository, prefix: Str) -> Result[ui.Html, Error] {
  validate(row, false)
  let items = collect {
    for language in weight.LANGUAGES {
      let total = get_total(row, weight.DEFAULT_VARIANT, language.key)
      continue when total.packages == 0
      let count = f"{total.packages} package{plural(total.packages)}"
      if language.sized and total.bytes > 0 {
        let unknown = if total.unknown > 0 { f" · {total.unknown} size unknown" } else { "" }
        let size = ui.escape(weight.format_bytes(total.bytes))
        let note = ui.note(ui.escape(f"{language.unit} · {count}{unknown}"))
        yield ui.html("<li><span>{}</span> <strong>{}</strong> {}</li>", [ui.escape(language.label), size, note])
      } else {
        let note = ui.note(ui.escape(count + " · size unknown"))
        yield ui.html("<li><span>{}</span> {}</li>", [ui.escape(language.label), note])
      }
    }

    yield ui.html("<li class=\"cell-note\">macOS arm64, dev dependencies left out</li>")
  }
  let target = [ui.escape(prefix), ui.escape(hash_for(row.repository))]
  let link = ui.html("<a href=\"{}weight.html#{}\">Compare on Weight</a>", target)
  let body = ui.html("<ul class=\"plain-list\">{}</ul>", [ui.join(items)])
  Ok(ui.panel("Dependency weight", body, meta: link, panel_id: "weight"))
}
