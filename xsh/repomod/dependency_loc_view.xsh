##! Read line-count snapshots and render fleet and repository views.
use casefold
use dependency_ui as ui
use fleet.intent

## Line counts for a language.
export type Language = {name: Str, files: Int, code: Int, comment: Int, blank: Int, shebang: Int}

## Snapshot result state.
export enum SnapshotState { Complete, Failed, Unavailable }

## One repository's recorded line counts.
export type Repository = {name: Str, commit: Str?, state: SnapshotState, languages: List[Language], error: Str?}

## Loaded snapshot and producer version.
export type Data = {repositories: List[Repository], version: Str, missing: Bool}

## Broad category of language lines.
export enum Kind { Code, Docs, DataKind }

## Aggregated language counts.
export type LanguageTotal = {name: Str, kind: Kind, files: Int, code: Int, comment: Int, blank: Int, repositories: Int}

pure field(value: intent.Object, name: Str) -> Any { value.get(name) ?? null }

pure text(value: Any) -> Str? { if let Ok(item) = value.require(Str) { item } else { null } }

pure language(value: Any) -> Language? {
  guard let raw = value.require(intent.Object) else { return null }
  guard let name = field(raw, "name").require(Str) else { return null }
  guard let files = field(raw, "file_count").require(Int) else { return null }
  guard let lines = field(raw, "lines").require(intent.Object) else { return null }
  guard let _ = field(lines, "total").require(Int) else { return null }
  guard let code = field(lines, "code").require(Int) else { return null }
  guard let comment = field(lines, "comment").require(Int) else { return null }
  guard let blank = field(lines, "blank").require(Int) else { return null }
  guard let shebang = field(lines, "shebang").require(Int) else { return null }
  {name, files, code, comment, blank, shebang}
}

proc load_repository(file: Path, owner: Str) -> Result[Repository?, Error] {
  return Ok(null) when file.is_symlink() or ! file.name().ends_with(".json")
  guard let source = file.read_text() else { return Ok(null) }
  guard let value = codec.decode("json", source) else { return Ok(null) }
  guard let raw = value.require(intent.Object) else { return Ok(null) }
  guard let name = field(raw, "repository").require(Str) else { return Ok(null) }
  let filename = file.name()
  return Ok(null) unless name == owner + "/" + filename[..filename.count_chars() - 5]
  guard let state_text = field(raw, "state").require(Str) else { return Ok(null) }
  let state: SnapshotState = if state_text == "complete" {
    .Complete
  } else if state_text == "failed" {
    .Failed
  } else if state_text == "unavailable" {
    .Unavailable
  } else {
    return Ok(null)
  }
  var languages: List[Language] = []
  if let Ok(loc) = field(raw, "loc").require(intent.Object) {
    if let Ok(items) = field(loc, "languages").require(List[Any]) {
      for item in items { if let row = language(item) { languages += [row] } }
    }
  }

  Ok({name, commit: text(field(raw, "commit")), state, languages, error: text(field(raw, "error"))})
}

pure pathname(item: Path) -> Str { f"{item}" }

## Load a snapshot without following repository or owner symlinks.
export proc load(root: Path) [fs, error] -> Result[Data, Error] {
  let index = root / "index.json"
  return Ok({repositories: [], version: "unknown", missing: true}) unless index.exists()
  let bytes = index.read_bytes()?
  guard let source = bytes.utf8() else { return Ok({repositories: [], version: "unknown", missing: true}) }
  guard let decoded = codec.decode("json", source) else {
    return Ok({repositories: [], version: "unknown", missing: true})
  }
  var version = "unknown"
  if let Ok(raw) = decoded.require(intent.Object) { version = text(field(raw, "loc_version")) ?? "unknown" }
  let directory = root / "repos"
  let repositories: List[Repository] = collect {
    if directory.is_dir() {
      let owners = [item.path for item in fs.children(directory)?] |> sort-by(pathname) |> collect()
      for owner in owners {
        continue when owner.is_symlink() or ! owner.is_dir()
        let files = [item.path for item in fs.children(owner)?] |> sort-by(pathname) |> collect()
        for file in files { if let row = load_repository(file, owner.name())? { yield row } }
      }
    }
  }
  Ok({repositories, version, missing: false})
}

## Classify documentation, data, and programming languages.
export pure kind_of(name: Str) -> Kind {
  if name in [
    "JSON",
    "JSON with Comments",
    "JSON5",
    "XML",
    "YAML",
    "TOML",
    "INI",
    "CSV",
    "TSV",
    "SVG",
    "Protocol Buffers",
    "Plain Text",
    "Text",
    "Lockfile",
    "Nix",
  ] {
    return .DataKind
  }

  if name in ["Markdown", "reStructuredText", "AsciiDoc", "Org", "TeX", "Typst", "Groff", "Man"] { return .Docs }
  .Code
}

## Compute total counts for every language, largest first.
export pure language_totals(repositories: List[Repository]) -> List[LanguageTotal] {
  var totals: Map[Str, LanguageTotal] = {}
  for repository in repositories {
    for item in repository.languages {
      let old: LanguageTotal = totals.get(item.name) ?? {
        name: item.name,
        kind: kind_of(item.name),
        files: 0,
        code: 0,
        comment: 0,
        blank: 0,
        repositories: 0,
      }
      totals = totals.set(
        item.name,
        {
          name: old.name,
          kind: old.kind,
          files: old.files + item.files,
          code: old.code + item.code,
          comment: old.comment + item.comment,
          blank: old.blank + item.blank,
          repositories: old.repositories + (if item.code != 0 { 1 } else { 0 }),
        },
      )
    }
  }

  var result: List[LanguageTotal] = []
  for {key: _, value: item} in totals {
    var index = 0
    while index < result.len() and (result[index].code > item.code or (result[index].code == item.code and casefold.fold(
      result[index].name,
    ) <= casefold.fold(item.name))) { index += 1 }

    result = [@result[..index], item, @result[index..]]
  }

  result
}

pure code_languages(repository: Repository) -> List[Language] {
  var result: List[Language] = []
  for item in repository.languages {
    continue unless kind_of(item.name) == .Code and item.code != 0
    var index = 0
    while index < result.len() and (result[index].code > item.code or (result[index].code == item.code and result[index].name <= item.name)) {
      index += 1
    }

    result = [@result[..index], item, @result[index..]]
  }

  result
}

## Assign language colors by per-repository code share.
export pure palette(repositories: List[Repository]) -> Map[Str, ui.Mark] {
  var shares: Map[Str, Float] = {}
  for repository in repositories {
    let languages = code_languages(repository)
    var total = 0
    for item in languages { total += item.code }
    for item in languages {
      shares = shares.set(item.name, (shares.get(item.name) ?? 0.0) + item.code.float() / total.float())
    }
  }

  let known: Map[Str, ui.Mark] = {Rust: .MarkCargo, TypeScript: .MarkNpm, Python: .MarkPypi, Go: .MarkGo}
  var result: Map[Str, ui.Mark] = {}
  var candidates = []
  for {key: name, value: share} in shares {
    if let Ok(mark) = known.get(name) {
      result = result.set(name, mark)
    } else {
      var index = 0
      while index < candidates.len() and ((shares.get(candidates[index]) ?? 0.0) > share or ((shares.get(
        candidates[index],
      ) ?? 0.0) == share and candidates[index] < name)) { index += 1 }

      candidates = [@candidates[..index], name, @candidates[index..]]
    }
  }

  if ! candidates.is_empty() { result = result.set(candidates[0], .MarkSky) }
  if candidates.len() > 1 { result = result.set(candidates[1], .MarkPurple) }
  result
}

pure count(value: Int) -> Str {
  let rendered = f"{value}"
  let negative = rendered.starts_with("-")
  let digits = if negative { rendered[1..] } else { rendered }
  var result = ""
  for index in range(digits.count_chars()) {
    if index > 0 and (digits.count_chars() - index) % 3 == 0 { result += "," }
    result += digits[index..index + 1]
  }

  if negative { "-" + result } else { result }
}

pure short(value: Int) -> Str {
  if value >= 1000000 {
    let number = (value.float() / 1000000.0).format_number("f", precision: 1) ?? "0.0"
    return number + "M"
  }

  if value >= 10000 {
    let number = (value.float() / 1000.0).format_number("f", precision: 0) ?? "0"
    return number + "k"
  }

  if value >= 1000 {
    let number = (value.float() / 1000.0).format_number("f", precision: 1) ?? "0.0"
    return number + "k"
  }

  f"{value}"
}

pure percentage(part: Int, total: Int) -> Str {
  return "0" when total == 0
  (100.0 * part.float() / total.float()).format_number("f", precision: 0) ?? "0"
}

pure kinds(repository: Repository, kind: Kind) -> Int {
  var result = 0
  for item in repository.languages { if kind_of(item.name) == kind { result += item.code } }
  result
}

pure parts(languages: List[Language], colors: Map[Str, ui.Mark]) -> List[ui.Segment] {
  var other = 0
  let result: List[ui.Segment] = collect {
    for item in languages {
      if let Ok(mark) = colors.get(item.name) {
        yield {label: item.name, value: item.code, mark}
      } else {
        other += item.code
      }
    }

    yield {label: "other languages", value: other, mark: .MarkGhost} when other != 0
  }
  result
}

pure repository_count(value: Int) -> Str { f"{value} " + (if value == 1 { "repository" } else { "repositories" }) }

pure file_count(value: Int) -> Str { count(value) + " " + (if value == 1 { "file" } else { "files" }) }

pure para(content: Str) -> ui.Html { ui.html("<p class=\"note\">{}</p>", [ui.escape(content)]) }

pure mix(languages: List[Language], total: Int) -> Str {
  return "no code" when total == 0
  let names: List[Str] = collect {
    for index in range(if languages.len() < 3 { languages.len() } else { 3 }) {
      let item = languages[index]
      yield f"{item.name} {percentage(item.code, total)}%"
    }

    yield f"{languages.len() - 3} more" when languages.len() > 3
  }
  names.join(" · ")
}

pure make_bar(label: Str, segments: List[ui.Segment], note: Str, tip: Str, value: Str, href = "") -> ui.Bar {
  {label: ui.escape(label), parts: segments, note: ui.escape(note), tip, tail: ui.blank, href, value}
}

pure make_tile(value: Str, label: Str, note: Str, href: Str) -> ui.Tile { {value, label, note, href, tone: null} }

pure make_column(label: Str, numeric = false) -> ui.Column { {label, numeric, wrap: false, mono: false} }

pure language_sum(languages: List[Language]) -> Int {
  var total = 0
  for item in languages { total += item.code }
  total
}

pure ranked_repositories(repositories: List[Repository]) -> List[Repository] {
  var result: List[Repository] = []
  for item in repositories {
    let size = language_sum(code_languages(item))
    var index = 0
    while index < result.len() {
      let other = result[index]
      let other_size = language_sum(code_languages(other))
      break when other_size < size or (other_size == size and other.name > item.name)
      index += 1
    }

    result = [@result[..index], item, @result[index..]]
  }

  result
}

pure legend_items(colors: Map[Str, ui.Mark]) -> List[ui.LegendItem] {
  var result: List[ui.LegendItem] = []
  for name in ["Rust", "TypeScript", "Python", "Go"] {
    if let Ok(mark) = colors.get(name) { result += [{label: name, mark}] }
  }

  let spares: List[ui.Mark] = [.MarkSky, .MarkPurple]
  for mark in spares {
    for {key: name, value} in colors { if value == mark { result += [{label: name, mark}] } }
  }

  result += [{label: "other languages", mark: .MarkGhost}]
  result
}

## Render the fleet LOC page after excluding forks and hidden repositories.
export pure page(data: Data, forks: List[Str], hidden: List[Str]) -> Result[ui.Html, Error] {
  let title = "Lines"
  if data.missing {
    let header = ui.page_header(title, ui.escape("lines of code, by language and repository"))
    let empty = ui.empty_state(
      "No line counts",
      ui.html("Run <span class=\"mono\">fleet/repomod loc snapshot</span> and re-render the dashboard."),
    )
    return Ok(ui.join([header, ui.panel("Lines of code", empty, flush: true)], "\n"))
  }

  let excluded = set.from(forks + hidden)
  let visible = [item for item in data.repositories if item.name not in excluded and item.state == .Complete]
  if visible.is_empty() {
    let header = ui.page_header(title, ui.escape("lines of code, by language and repository"))
    let empty = ui.empty_state(
      "Nothing to count",
      ui.escape("Every repository is a fork or hidden by privacy settings."),
    )
    return Ok(ui.join([header, ui.panel("Lines of code", empty, flush: true)], "\n"))
  }

  let totals = language_totals(visible)
  let colors = palette(visible)
  let code_totals = [item for item in totals if item.kind == .Code and item.code != 0]
  let formats = [item for item in totals if item.kind != .Code and item.code != 0]
  var code = 0
  var docs = 0
  var data_lines = 0
  var comment = 0
  for item in totals {
    if item.kind == .Code and item.code != 0 {
      code += item.code
      comment += item.comment
    }

    if item.kind == .Docs { docs += item.code }
    if item.kind == .DataKind { data_lines += item.code }
  }

  let forkset = set.from(forks)
  let hiddenset = set.from(hidden)
  var fork_count = 0
  var hidden_count = 0
  var failed = 0
  for item in data.repositories {
    if item.name in forkset { fork_count += 1 }
    if item.name in hiddenset { hidden_count += 1 }
    if item.state != .Complete and item.name not in excluded { failed += 1 }
  }

  var notes = [f"{visible.len()} repositories", f"counted by {data.version}"]
  if fork_count > 0 { notes += [f"{fork_count} forks left out"] }
  if hidden_count > 0 { notes += [f"{hidden_count} private repositories hidden"] }
  if failed > 0 { notes += [f"{failed} not counted"] }
  let tiles = [
    make_tile(count(code), "Code", f"lines in {code_totals.len()} programming languages", "#languages"),
    make_tile(
      percentage(comment, code) + "%",
      "Commented",
      f"{count(comment)} comment lines beside the code",
      "#languages",
    ),
    make_tile(count(docs), "Docs", "lines of Markdown and other prose", "#formats"),
    make_tile(count(data_lines), "Data and config", "JSON, YAML, TOML, lockfiles", "#formats"),
  ]
  var language_bars: List[ui.Bar] = []
  var language_rest = []
  for index in range(code_totals.len()) {
    let item = code_totals[index]
    if index >= 8 {
      language_rest += [f"{item.name} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, colors.get(item.name) ?? .MarkGhost)
    language_bars += [
      make_bar(
        item.name,
        [
          segment,
        ],
        f"{repository_count(item.repositories)} · {file_count(item.files)}",
        f"{item.name}: {count(item.code)} code lines, {count(item.comment)} comment lines, {count(item.blank)} blank",
        short(item.code),
      ),
    ]
  }

  let rest_note = if language_rest.is_empty() { ui.blank } else { para(language_rest.join(" · ")) }
  let ranked = ranked_repositories(visible)
  var repository_bars: List[ui.Bar] = []
  for repository in ranked {
    let languages = code_languages(repository)
    let size = language_sum(languages)
    let prose = kinds(repository, .Docs)
    let data_size = kinds(repository, .DataKind)
    let extra: List[Str] = collect {
      yield short(prose) + " docs" when prose != 0
      yield short(data_size) + " data" when data_size != 0
    }
    let suffix = if extra.is_empty() { "" } else { " · + " + extra.join(", ") }
    repository_bars += [
      make_bar(
        repository.name,
        parts(languages, colors),
        mix(languages, size) + suffix,
        f"{repository.name}: {count(size)} code lines",
        short(size),
        href: f"repos/{repository.name}/index.html",
      ),
    ]
  }

  var format_bars: List[ui.Bar] = []
  var format_rest = []
  for index in range(formats.len()) {
    let item = formats[index]
    if index >= 8 {
      format_rest += [f"{item.name} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, .MarkGhost)
    let type_label = if item.kind == .Docs { "docs" } else { "data" }
    format_bars += [
      make_bar(
        item.name,
        [
          segment,
        ],
        f"{type_label} · {repository_count(item.repositories)}",
        f"{item.name}: {count(item.code)} lines in {file_count(item.files)}",
        short(item.code),
      ),
    ]
  }

  let format_note = if format_rest.is_empty() { ui.blank } else { para(format_rest.join(" · ")) }
  let rows: List[List[ui.Html]] = collect {
    for item in totals {
      let suffix = if item.kind == .Code {
        ui.blank
      } else if item.kind == .Docs {
        ui.html(" <span class=\"cell-note\">docs</span>")
      } else {
        ui.html(" <span class=\"cell-note\">data</span>")
      }
      let counts = [ui.escape(count(value)) for value in [item.files, item.code, item.comment, item.blank]]
      yield [ui.join([ui.escape(item.name), suffix]), @counts]
    }
  }
  let language_scale = if code_totals.is_empty() { 0 } else { code_totals[0].code }
  let format_scale = if formats.is_empty() { 0 } else { formats[0].code }
  let columns = [
    make_column("Language"),
    make_column("Files", numeric: true),
    make_column("Lines", numeric: true),
    make_column("Comment", numeric: true),
    make_column("Blank", numeric: true),
  ]
  let table = ui.static_table(columns, rows, "Every language in the fleet")?
  let language_group = ui.group_section(
    "Every language",
    ui.scope(table, search: "Filter languages"),
    count: rows.len(),
    note: "programming languages, docs and data formats, exact counts for lookup",
    group_id: "all-languages",
  )
  let language_panel = ui.panel(
    "What the fleet is written in",
    ui.join([ui.bar_list(language_bars, language_scale, "Code lines by language"), rest_note]),
    meta: ui.escape("code lines, docs and data excluded"),
    panel_id: "languages",
  )
  let key = ui.legend(legend_items(colors), "each bar is one repository's code; its size is on the right")
  let repository_section = ui.panel(
    "Repositories by size",
    ui.join([key, ui.bar_list(repository_bars, null, "Repositories by code lines")]),
    meta: ui.escape(f"{ranked.len()} repositories, largest first"),
    panel_id: "repositories",
  )
  let format_panel = ui.panel(
    "Docs and data",
    ui.join([ui.bar_list(format_bars, format_scale, "Lines by documentation and data format"), format_note]),
    meta: ui.escape("counted apart from code: lockfiles, fixtures, manifests and prose"),
    panel_id: "formats",
  )
  let header = ui.page_header(title, ui.escape(notes.join(" · ")))
  let sections = [header, ui.status_strip(tiles), language_panel, repository_section, format_panel, language_group]
  Ok(ui.join(sections, "\n"))
}

## Render one repository's LOC panel.
export pure repository_panel(repository: Repository, prefix = "") -> ui.Html {
  guard repository.state == .Complete else {
    let detail = ui.escape(repository.error ?? "not counted")
    return ui.panel("Code", ui.html("<p class=\"unknown\">not counted: {}</p>", [detail]), panel_id: "code")
  }
  let languages = code_languages(repository)
  let total = language_sum(languages)
  let colors = palette([repository])
  let docs = kinds(repository, .Docs)
  let data_lines = kinds(repository, .DataKind)
  let extra: List[Str] = collect {
    yield count(docs) + " docs lines" when docs != 0
    yield count(data_lines) + " data and config lines" when data_lines != 0
  }
  var bars: List[ui.Bar] = []
  var rest = []
  for index in range(languages.len()) {
    let item = languages[index]
    if index >= 6 {
      rest += [f"{item.name} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, colors.get(item.name) ?? .MarkGhost)
    bars += [
      make_bar(
        item.name,
        [
          segment,
        ],
        f"{percentage(item.code, total)}% · {file_count(item.files)}",
        f"{item.name}: {count(item.code)} code lines",
        short(item.code),
      ),
    ]
  }

  let more = if rest.is_empty() {
    ui.blank
  } else {
    ui.html(
      "<p class=\"note\">{} · <a href=\"{}lines.html#all-languages\">every language</a></p>",
      [ui.escape(rest.join(" · ")), ui.escape(prefix)],
    )
  }
  let extra_note = if extra.is_empty() { ui.blank } else { para(extra.join(" · ")) }
  let maximum = if languages.is_empty() { 0 } else { languages[0].code }
  let track = ui.segments(parts(languages, colors), total)
  let body = ui.join([track, ui.bar_list(bars, maximum, "Code lines by language"), more, extra_note])
  ui.panel("Code", body, meta: ui.escape(f"{count(total)} code lines"), panel_id: "code")
}
