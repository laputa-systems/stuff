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

pure legend(caption: Str) -> Str {
  ui.legend([ui.LegendItem(language.short, mark(language.key)) for language in weight.LANGUAGES], caption)
}

pure hidden(condition: Bool) -> Str { if condition { "" } else { " hidden" } }

pure ratio(value: Int, scale: Int) -> Str {
  let number = if scale > 0 { value.float() / scale.float() } else { 0.0 }
  number.format_number("f", precision: 4) ?? "0.0000"
}

pure segments(row: weight.Repository) -> Str {
  var result = ""
  for language in weight.LANGUAGES {
    let bytes = get_total(row, weight.DEFAULT_VARIANT, language.key).bytes
    result += f"<span class=\"seg mark-{language.key}\" data-seg=\"{language.key}\" style=\"flex-grow:{bytes}\"{hidden(bytes > 0)}></span>"
  }

  result
}

pure rank(row: weight.Repository) -> Rank {
  let total = sum(row, all_languages())
  Rank(a_bytes: 0 - total.bytes, b_packages: 0 - total.packages, c_name: row.repository.lower())
}

pure dependency_attributes(item: weight.Dependency) -> Str {
  let package = item.package
  var result = f" data-lang=\"{package.language}\" data-name=\"{ui.escape(package.name)}\" data-repo=\"{ui.escape(item.repository)}\""
  for variant in weight.variants() {
    let key = weight.variant_key(variant)
    let frees = variant_total(item.frees, variant)
    let shared = variant_total(item.shared, variant)
    result += f" data-f-{key}=\"{frees.bytes},{frees.packages},{frees.unknown}\" data-s-{key}=\"{shared.bytes},{shared.packages},{shared.unknown}\""
  }

  result
}

pure dependency_name(item: weight.Dependency) -> Str {
  let dev = if item.package.dev_only { " " + ui.badge("dev") } else { "" }
  links.package_link(item.package.purl, "", label(item)) + dev
}

pure dependency_row(item: weight.Dependency, visible: Bool, scale: Int) -> Str {
  let frees = variant_total(item.frees)
  let shared = variant_total(item.shared)
  let drawn = frees.bytes + shared.bytes
  let package = item.package
  let number_class = if frees.bytes > 0 { "" } else { " weight-none" }
  f"<li class=\"weight-row\" data-dep data-label=\"{ui.escape(label(item))}\"{dependency_attributes(item)}{hidden(visible)}>"
    + f"<div class=\"weight-summary weight-static\" data-tip=\"{ui.escape(dependency_tip(item))}\">"
    + f"<span class=\"weight-name\"><span class=\"weight-repo\">{dependency_name(item)}</span>"
    + f"<span class=\"weight-note\"><a href=\"#{hash_for(item.repository)}\">{ui.escape(item.repository)}</a> · "
    + f"<span data-dep-note>{ui.escape(dependency_note(frees, shared))}</span></span></span>"
    + f"<span class=\"weight-bar\"><span class=\"fill fill-bar\" data-fill style=\"--r:{ratio(drawn, scale)}\"{hidden(drawn > 0)} aria-hidden=\"true\">"
    + f"<span class=\"seg mark-{package.language}\" data-frees style=\"flex-grow:{frees.bytes}\"{hidden(frees.bytes > 0)}></span>"
    + f"<span class=\"seg mark-{package.language}-soft\" data-shared style=\"flex-grow:{shared.bytes}\"{hidden(shared.bytes > 0)}></span></span>"
    + f"<span class=\"weight-value{number_class}\" data-value>{ui.escape(value_text(frees))}</span></span></div></li>"
}

## Describe the number of displayed direct dependencies.
export pure dependency_count(shown: Int, total: Int) -> Str {
  return "No direct dependency in the selection brings in third-party packages." when total == 0
  if shown < total { f"Top {shown} of {total} direct dependencies." } else { f"{total} direct dependencies." }
}

pure dep_panel(rows: List[weight.Repository]) -> Str {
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

  var items = ""
  for index, item in ordered { items += dependency_row(item, index < shown, scale) }
  for item in unlisted { items += dependency_row(item, false, scale) }
  let caption = "Direct dependencies in every repository, by what removing one frees. Frees is colored by the dependency's language; the hatched segment is Shared, the part another dependency also brings in."
  let content = legend(caption) + f"<p class=\"weight-count\" data-dep-count>{ui.escape(dependency_count(shown, ordered.len()))}</p>" + f"<ul class=\"weight-list\" data-dep-list aria-label=\"Direct dependencies by what removing them frees\">{items}</ul>"
  ui.panel("By dependency", content)
}

pure repository_dependencies(row: weight.Repository) -> Str {
  return "" when row.dependencies.is_empty()
  let ordered = dependency_order(row.dependencies, all_languages())
  let rest = [item for item in row.dependencies if ! weight.dependency_counts(item, weight.DEFAULT_VARIANT)]
  var lines = ""
  for index, item in ordered {
    let frees = variant_total(item.frees)
    let shared = variant_total(item.shared)
    lines += f"<tr data-dep{dependency_attributes(item)}{hidden(index < weight.TOP_PER_LANGUAGE)}><td>{dependency_name(item)}</td><td class=\"numeric\" data-frees-text>{ui.escape(value_text(frees))}</td><td data-dep-note>{ui.escape(dependency_note(frees, shared))}</td></tr>"
  }

  for item in rest {
    let frees = variant_total(item.frees)
    let shared = variant_total(item.shared)
    lines += f"<tr data-dep{dependency_attributes(item)} hidden><td>{dependency_name(item)}</td><td class=\"numeric\" data-frees-text>{ui.escape(value_text(frees))}</td><td data-dep-note>{ui.escape(dependency_note(frees, shared))}</td></tr>"
  }

  f"<div class=\"ui-data-table-scroll\" tabindex=\"0\" role=\"region\" aria-label=\"Direct dependencies to drop in {ui.escape(row.repository)}\"><table class=\"ui-data-table weight-packages\"><thead><tr><th scope=\"col\">Direct dependency</th><th scope=\"col\" class=\"numeric\">Removing it frees</th><th scope=\"col\">Brings in</th></tr></thead><tbody data-deps>{lines}</tbody></table></div>"
}

pure control(caption: Str, buttons: Str) -> Str {
  f"<div class=\"weight-control\"><span class=\"weight-control-label\">{ui.escape(caption)}</span><div class=\"ui-segmented\" role=\"group\" aria-label=\"{ui.escape(caption)}\">{buttons}</div></div>"
}

pure filters() -> Str {
  var languages = ""
  var measures = ""
  for language in weight.LANGUAGES {
    let hint = if language.sized { "" } else { " <span class=\"weight-hint\">count only</span>" }
    languages += f"<button type=\"button\" class=\"ui-segment\" aria-pressed=\"true\" data-lang-toggle=\"{language.key}\">{ui.escape(language.label)}{hint}</button>"
    measures += f"<li data-lang-show=\"{language.key}\"><span class=\"weight-lang\">{ui.escape(language.label)}</span> {ui.escape(language.measure)}</li>"
  }

  var platforms = ""
  for platform in weight.PLATFORMS {
    let pressed = if platform.key == weight.DEFAULT_PLATFORM { "true" } else { "false" }
    platforms += f"<button type=\"button\" class=\"ui-segment\" aria-pressed=\"{pressed}\" data-platform-toggle=\"{platform.key}\">{ui.escape(platform.label)}</button>"
  }

  let scope = "<button type=\"button\" class=\"ui-segment\" aria-pressed=\"false\" data-dev-toggle>Include dev dependencies</button>"
  "<div class=\"weight-filters\"><div class=\"weight-controls\" data-weight-controls hidden>" + control(
    "Languages",
    languages,
  ) + control("npm platform", platforms) + control("Scope", scope) + f"</div><ul class=\"weight-measures\">{measures}</ul>" + "<p class=\"weight-caption\">These are different measures, so a total that spans languages adds unlike sizes: compare repositories on one language, or read a mixed total as a rough scale. Each package counts once per repository, however many lockfiles list it. The platform applies to npm packages that only an optional dependency brings in and whose os, cpu, or libc fields exclude it; everything else always counts. Dev-only means reached only through dev, test, build, or CI dependencies. Lockfiles list every platform's packages, so All platforms is an upper bound.</p></div>"
}

pure package_row(package: weight.Package, visible: Bool) -> Str {
  let role = if package.direct { "direct" } else { "<span class=\"cell-note\">transitive</span>" }
  let platforms = (package.platforms |> sort |> collect()).join(" ")
  let dev = if package.dev_only { " data-dev=\"1\"" } else { "" }
  let bytes = package.bytes ?? 0
  f"<tr data-lang=\"{package.language}\" data-bytes=\"{bytes}\" data-platforms=\"{platforms}\"{dev}{hidden(visible)}><td>{links.package_link(package.purl, "", package.name)}</td><td class=\"mono\">{ui.escape(package.version ?? "")}</td><td>{ui.escape(package.ecosystem)}</td><td class=\"numeric\">{ui.escape(weight.format_bytes(bytes))}</td><td>{ui.escape(weight.kind_label(package.kind))}</td><td>{role}</td></tr>"
}

pure packages(row: weight.Repository, total: weight.Total) -> Str {
  let counted = [item for item in row.heaviest if weight.counts(item, weight.DEFAULT_VARIANT)]
  return "<p class=\"weight-count\" data-count>The selected languages report no package sizes.</p>" when row.heaviest.is_empty()
  let shown = if counted.len() < weight.TOP_PER_LANGUAGE { counted.len() } else { weight.TOP_PER_LANGUAGE }
  let note = if total.unknown > 0 { f", {total.unknown} without a size." } else { "." }
  let count = if counted.is_empty() {
    "The selected languages report no package sizes."
  } else {
    f"Heaviest {shown} of {total.packages} packages{note}"
  }
  var lines = ""
  var visible = 0
  for item in row.heaviest {
    let include = weight.counts(item, weight.DEFAULT_VARIANT) and visible < shown
    if include { visible += 1 }
    lines += package_row(item, include)
  }

  f"<p class=\"weight-count\" data-count>{ui.escape(count)}</p><div class=\"ui-data-table-scroll\" tabindex=\"0\" role=\"region\" aria-label=\"Heaviest packages in {ui.escape(row.repository)}\"><table class=\"ui-data-table weight-packages\"><thead><tr><th scope=\"col\">Package</th><th scope=\"col\">Version</th><th scope=\"col\">Registry</th><th scope=\"col\" class=\"numeric\">Size</th><th scope=\"col\">Measure</th><th scope=\"col\">Role</th></tr></thead><tbody data-packages>{lines}</tbody></table></div>"
}

pure row_markup(row: weight.Repository, scale: Int) -> Str {
  let total = sum(row, all_languages())
  var attributes = ""
  for variant in weight.variants() {
    let key = weight.variant_key(variant)
    for language in weight.LANGUAGES {
      let item = get_total(row, variant, language.key)
      attributes += f" data-t-{key}-{language.key}=\"{item.bytes},{item.packages},{item.unknown}\""
    }
  }

  let number_class = if total.bytes > 0 { "" } else { " weight-none" }
  f"<li class=\"weight-row\" id=\"repo-{ui.escape(row.repository)}\" data-weight-row data-repo=\"{ui.escape(row.repository)}\"{attributes}{hidden(total.packages > 0)}><details class=\"weight-details\">"
    + f"<summary class=\"weight-summary\" data-summary data-tip=\"{ui.escape(tip_text(row, all_languages()))}\"><span class=\"weight-name\"><span class=\"weight-repo\">{ui.escape(row.repository)}</span><span class=\"weight-note\" data-note>{ui.escape(note_text(total))}</span></span>"
    + f"<span class=\"weight-bar\"><span class=\"fill fill-bar\" data-fill style=\"--r:{ratio(total.bytes, scale)}\"{hidden(total.bytes > 0)} aria-hidden=\"true\">{segments(row)}</span><span class=\"weight-value{number_class}\" data-value>{ui.escape(value_text(total))}</span></span></summary>"
    + f"<div class=\"weight-body\">{repository_dependencies(row)}{packages(row, total)}<p class=\"weight-open\"><a href=\"repos/{ui.escape(row.repository)}/index.html\">Open {ui.escape(row.repository)}</a></p></div></details></li>"
}

pure table_cell(language: weight.Language, total: weight.Total) -> Str {
  let result = cell_text(language.sized, total)
  let note = if result.note == "" { "" } else { f" <span class=\"cell-note\">{result.note}</span>" }
  f"<td class=\"numeric\" data-lang-show=\"{language.key}\" data-cell=\"{language.key}\">{ui.escape(result.text)}{note}</td>"
}

pure table(rows: List[weight.Repository]) -> Str {
  var head = ""
  for language in weight.LANGUAGES {
    head += f"<th scope=\"col\" class=\"numeric\" data-lang-show=\"{language.key}\">{ui.escape(language.label)}</th>"
  }

  var body = ""
  for row in rows {
    let total = sum(row, all_languages())
    var cells = ""
    for language in weight.LANGUAGES {
      cells += table_cell(language, get_total(row, weight.DEFAULT_VARIANT, language.key))
    }

    body += f"<tr data-weight-table-row data-repo=\"{ui.escape(row.repository)}\"><td><a href=\"repos/{ui.escape(row.repository)}/index.html\">{ui.escape(row.repository)}</a></td>{cells}<td class=\"numeric\" data-total-bytes>{ui.escape(value_text(total))}</td><td class=\"numeric\" data-total-packages>{total.packages}</td><td class=\"numeric\" data-total-unknown>{total.unknown}</td></tr>"
  }

  f"<div class=\"ui-data-table-scroll\" role=\"region\" aria-label=\"Third-party weight table\" tabindex=\"0\"><table class=\"ui-data-table weight-table\"><thead><tr><th scope=\"col\">Repository</th>{head}<th scope=\"col\" class=\"numeric\">Total</th><th scope=\"col\" class=\"numeric\">Packages</th><th scope=\"col\" class=\"numeric\">Size unknown</th></tr></thead><tbody data-weight-table>{body}</tbody></table></div>"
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

## Render the weight page body; `extra` is trusted already-rendered dashboard markup.
export pure page(rows: List[weight.Repository], extra = "") -> Result[Str, Error] {
  let header = ui.page_header(
    "Weight",
    "How much third-party code each repository carries, and which direct dependencies to drop to shed it. Removing a direct dependency frees it and whatever only it brings in; what another dependency also brings in stays. Your own packages are left out.",
  )
  return Ok(header + ui.empty_state("No repositories", "No owned repository in this view has an inventory.")) when rows.is_empty()
  for row in rows { validate(row, true) }
  let ordered = rows |> sort-by(rank) |> collect()
  var scale = 0
  var sized = false
  for row in ordered {
    let amount = sum(row, all_languages()).bytes
    if amount > scale { scale = amount }
    if ! [item for item in row.heaviest if item.bytes != null].is_empty() { sized = true }
  }

  let notice = if sized {
    ""
  } else {
    ui.notice(
      "Package sizes are not looked up yet. Run <span class=\"mono\">fleet/repomod deps enrich</span>, then render again.",
    ) + "\n"
  }
  let items = [row_markup(row, scale) for row in ordered].join("")
  let empty = all_languages() |> empty_text(ordered, _)
  let repo_panel = ui.panel(
    "By repository",
    legend("Each bar stacks one segment per language.") + f"<ul class=\"weight-list\" data-weight-list aria-label=\"Third-party weight by repository\">{items}</ul><p class=\"weight-empty\" data-empty-line{hidden(empty != "")}>{ui.escape(empty)}</p>",
  )
  let collapsed = ui.collapsed_panel("Table view", table(ordered), meta: "The same numbers", flush: true)
  Ok(
    f"<div class=\"weight\" data-weight data-limit=\"{weight.TOP_PER_LANGUAGE}\" data-names=\"{EMPTY_NAMES}\" data-dep-limit=\"{DEPENDENCY_ROWS}\">{header}\n{notice}{filters()}\n{repo_panel}\n{dep_panel(ordered)}\n{extra}\n{collapsed}</div>",
  )
}

## Render the dependency-weight panel embedded in a repository page.
export pure repository_panel(row: weight.Repository, prefix: Str) -> Result[Str, Error] {
  validate(row, false)
  var items = ""
  for language in weight.LANGUAGES {
    let total = get_total(row, weight.DEFAULT_VARIANT, language.key)
    continue when total.packages == 0
    let count = f"{total.packages} package{plural(total.packages)}"
    if language.sized and total.bytes > 0 {
      let unknown = if total.unknown > 0 { f" · {total.unknown} size unknown" } else { "" }
      items += f"<li><span>{ui.escape(language.label)}</span> <strong>{ui.escape(weight.format_bytes(total.bytes))}</strong> <span class=\"cell-note\">{ui.escape(language.unit)} · {count}{unknown}</span></li>"
    } else {
      items += f"<li><span>{ui.escape(language.label)}</span> <span class=\"cell-note\">{count} · size unknown</span></li>"
    }
  }

  items += "<li class=\"cell-note\">macOS arm64, dev dependencies left out</li>"
  let link = f"<a href=\"{prefix}weight.html#{hash_for(row.repository)}\">Compare on Weight</a>"
  Ok(ui.panel("Dependency weight", f"<ul class=\"plain-list\">{items}</ul>", meta: link, panel_id: "weight"))
}
