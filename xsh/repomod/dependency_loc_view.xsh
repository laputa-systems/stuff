##! Read line-count snapshots and render fleet and repository views.
use casefold
use dependency_ui as ui
use fleet.intent

## Line counts for a language.
export type Language = {name: Str, files: Int, code: Int, comment: Int, blank: Int, shebang: Int}

## Snapshot result state.
export enum SnapshotState { Complete, Failed, Unavailable }

## Whether the default branch was counted at a date. Absent means it had no commit yet.
export enum BaselineState { Counted, Absent, Unknown }

## A repository's code lines by language at the start of its history.
export type Baseline = {date: Str, state: BaselineState, code: Map[Str, Int]}

## Code lines by language from the start of a date until the next step, null when that tree could not be counted.
export type Step = {date: Str, code: Map[Str, Int]?}

## The default branch's daily history, oldest step first. Before the first step it had no commit.
export type History = {since: Str, steps: List[Step]}

## The days a snapshot's histories cover, both included.
export type Span = {since: Str, through: Str}

## One repository's recorded line counts. An older snapshot has no history.
export type Repository = {
  name: Str,
  commit: Str?,
  state: SnapshotState,
  languages: List[Language],
  error: Str?,
  history: History?,
}

## A repository's code lines at the baseline date, null when its default branch had no commit yet, and now.
export type Change = {name: Str, before: Int?, after: Int}

## Loaded snapshot, producer version and the days it covers.
export type Data = {repositories: List[Repository], version: Str, span: Span?, missing: Bool}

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

pure language_rows(payload: Any) -> List[Language] {
  guard let loc = payload.require(intent.Object) else { return [] }
  guard let items = field(loc, "languages").require(List[Any]) else { return [] }
  collect { for item in items { if let row = language(item) { yield row } } }
}

pure parse_history(value: Any) -> History? {
  guard let raw = value.require(intent.Object) else { return null }
  guard let since = text(field(raw, "since")) else { return null }
  guard let items = field(raw, "steps").require(List[intent.Object]) else { return null }
  let steps: List[Step] = collect {
    for item in items {
      guard let date = text(field(item, "date")) else { return null }
      if field(item, "code") == null {
        yield {date, code: null}
        continue
      }

      guard let code = field(item, "code").require(Map[Str, Int]) else { return null }
      yield {date, code}
    }
  }

  {since, steps}
}

pure parse_span(value: Any) -> Span? {
  guard let raw = value.require(intent.Object) else { return null }
  guard let since = text(field(raw, "since")) else { return null }
  guard let through = text(field(raw, "through")) else { return null }
  {since, through}
}

## A repository's code lines at the start of its history.
export pure baseline(repository: Repository) -> Baseline? {
  guard let history = repository.history else { return null }
  let date = history.since
  if history.steps.is_empty() or history.steps[0].date > date { return Baseline(date:, state: .Absent, code: {}) }
  if let code = history.steps[0].code { Baseline(date:, state: .Counted, code:) } else { Baseline(date:, state: .Unknown, code: {}) }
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
  Ok(
    Repository(
      name:,
      commit: text(field(raw, "commit")),
      state:,
      languages: language_rows(field(raw, "loc")),
      error: text(field(raw, "error")),
      history: parse_history(field(raw, "history")),
    ),
  )
}

pure pathname(item: Path) -> Str { f"{item}" }

## Load a snapshot without following repository or owner symlinks.
export proc load(root: Path) [fs, error] -> Result[Data, Error] {
  let index = root / "index.json"
  return Ok({repositories: [], version: "unknown", span: null, missing: true}) unless index.exists()
  let bytes = index.read_bytes()?
  guard let source = bytes.utf8() else {
    return Ok({repositories: [], version: "unknown", span: null, missing: true})
  }
  guard let decoded = codec.decode("json", source) else {
    return Ok({repositories: [], version: "unknown", span: null, missing: true})
  }
  var version = "unknown"
  var span: Span? = null
  if let Ok(raw) = decoded.require(intent.Object) {
    version = text(field(raw, "loc_version")) ?? "unknown"
    span = parse_span(field(raw, "history"))
  }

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
  Ok({repositories, version, span, missing: false})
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

pure para(content: Str) -> Str { f"<p class=\"note\">{content}</p>" }

pure mix(languages: List[Language], total: Int) -> Str {
  return "no code" when total == 0
  let names: List[Str] = collect {
    for index in range(if languages.len() < 3 { languages.len() } else { 3 }) {
      let item = languages[index]
      yield f"{ui.escape(item.name)} {percentage(item.code, total)}%"
    }

    yield f"{languages.len() - 3} more" when languages.len() > 3
  }
  names.join(" · ")
}

pure make_bar(label: Str, segments: List[ui.Segment], note: Str, tip: Str, value: Str, href = "") -> ui.Bar {
  {label, parts: segments, note, tip, tail: "", href, value}
}

pure make_tile(value: Str, label: Str, note: Str, href: Str) -> ui.Tile { {value, label, note, href, tone: null} }

pure make_column(label: Str, numeric = false) -> ui.Column { {label, numeric, wrap: false, mono: false} }

pure ranked_repositories(repositories: List[Repository]) -> List[Repository] {
  var result: List[Repository] = []
  for item in repositories {
    let size = code_lines(item.languages)
    var index = 0
    while index < result.len() {
      let other = result[index]
      let other_size = code_lines(other.languages)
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

## The newest baseline date among repositories, empty when none has one.
export pure baseline_date(repositories: List[Repository]) -> Str {
  var newest = ""
  for item in repositories { if let known = item.history { newest = known.since when known.since > newest } }
  newest
}

## Count lines of one programming language, or of all of them when none is named.
export pure code_lines(languages: List[Language], only: Str? = null) -> Int {
  var total = 0
  for item in languages {
    total += item.code when kind_of(item.name) == .Code and (only == null or item.name == only)
  }
  total
}

## Count lines of one programming language, or of all of them when none is named, in recorded sizes.
export pure recorded_lines(code: Map[Str, Int], only: Str? = null) -> Int {
  var total = 0
  for {key: name, value} in code {
    total += value when kind_of(name) == .Code and (only == null or name == only)
  }
  total
}

## Code line changes since a date, largest first. Repositories without a count at that date are left out.
export pure code_changes(repositories: List[Repository], date: Str) -> List[Change] {
  let rows: List[Change] = collect {
    for item in repositories {
      guard let known = baseline(item) else { continue }
      continue when item.state != .Complete or known.date != date or known.state == .Unknown
      let before = if known.state == .Counted { recorded_lines(known.code) } else { null }
      yield Change(name: item.name, before:, after: code_lines(item.languages))
    }
  }
  rows |> sort-by .name |> sort-by(desc: true) { magnitude(.after - (.before ?? 0)) } |> collect()
}

pure magnitude(value: Int) -> Int { if value < 0 { -value } else { value } }

pure signed(value: Int) -> Str { if value > 0 { "+" + count(value) } else { count(value) } }

pure change_panel(repositories: List[Repository]) -> Result[Str, Error] {
  let date = baseline_date(repositories)
  return Ok("") when date == ""
  let changes = code_changes(repositories, date)
  let moved = [row for row in changes if row.after != (row.before ?? 0)]
  let shown = moved |> take(20) |> collect()
  var existing = 0
  var created = 0
  var added = 0
  for row in changes {
    if let before = row.before {
      existing += row.after - before
    } else {
      created += row.after
      added += 1
    }
  }

  let notes: List[Str] = collect {
    yield f"{signed(existing)} code lines in {repository_count(changes.len() - added)} that existed on {ui.escape(date)}"
    yield f"{signed(created)} in {repository_count(added)} whose default branch began later" when added > 0
    yield f"{moved.len() - shown.len()} smaller changes not listed" when moved.len() > shown.len()
    let unknown = repositories.len() - changes.len()
    yield f"{repository_count(unknown)} without a count for that date" when unknown > 0
  }
  let rows = [
    [
      f"<a href=\"repos/{ui.escape(row.name)}/index.html\">{ui.escape(row.name)}</a>",
      if let before = row.before { count(before) } else { "new" },
      count(row.after),
      signed(row.after - (row.before ?? 0)),
    ]
    for row in shown
  ]
  let columns = [
    make_column("Repository"),
    make_column("Then", numeric: true),
    make_column("Now", numeric: true),
    make_column("Change", numeric: true),
  ]
  let table = if rows.is_empty() { "" } else { ui.static_table(columns, rows, "Largest changes in code lines")? }
  Ok(
    ui.panel(
      f"Change since {date}",
      para(notes.join(" · ")) + table,
      meta: "code lines on the default branch, largest change first",
      panel_id: "change",
    ),
  )
}

pure trend_group(key: Str, label: Str, pressed: Bool) -> Str {
  f"<button type=\"button\" class=\"ui-segment\" data-trend-by=\"{key}\" aria-pressed=\"{pressed}\">{label}</button>"
}

pure trend_select(key: Str, label: Str, any: Str) -> Str {
  f"<label class=\"weight-control\"><span class=\"weight-control-label\">{label}</span><select data-trend-{key}><option value=\"\">{any}</option></select></label>"
}

pure trend_panel(span: Span?) -> Str {
  guard let days = span else {
    let empty = ui.empty_state(
      "No daily history",
      "Run <span class=\"mono\">fleet/repomod loc snapshot</span> to count the past three months.",
    )
    return ui.panel("Code over time", empty, panel_id: "trend", flush: true)
  }
  let groups = trend_group("tier", "Tier", true) + trend_group("language", "Language", false) + trend_group("repository", "Repository", false)
  let controls = f"<div class=\"weight-controls\"><div class=\"weight-control\"><span class=\"weight-control-label\">Split by</span><div class=\"ui-segmented\" role=\"group\" aria-label=\"Split by\">{groups}</div></div>{trend_select("language", "Language", "All languages")}{trend_select("repository", "Repository", "All repositories")}<label class=\"trend-forks\"><input type=\"checkbox\" data-trend-forks> Show forks</label></div>"
  let chart = "<p class=\"trend-summary\" data-trend-summary></p><div class=\"trend-chart\" data-trend-chart tabindex=\"0\" role=\"group\" aria-label=\"Daily code lines. Left and Right move by day.\"></div><ul class=\"trend-legend\" data-trend-legend></ul><p class=\"note\" data-trend-gaps hidden></p>"
  let explained = "Each day is the default branch at 00:00 UTC. Tier 1 to 3 repositories only; the page's tier filter applies here too. A fork's lines are mostly its upstream's, so they are drawn as a separate band and never added to the fleet's own code."
  ui.panel(
    "Code over time",
    f"<div class=\"trend\">{controls}{chart}{para(explained)}</div>",
    meta: f"daily code lines, {ui.escape(days.since)} to {ui.escape(days.through)}",
    panel_id: "trend",
  ) + "\n<script src=\"assets/lines-data.js\"></script>\n<script src=\"assets/lines.js\"></script>"
}

## Daily code lines of visible repositories in tiers 1 to 3, for the chart on the Lines page. A repository missing from `tiers` is left out.
export pure script_data(data: Data, forks: List[Str], hidden: List[Str], tiers: Map[Str, Int]) -> Result[Str, Error] {
  guard let span = data.span else { return Ok("window.fleetLines = undefined;\n") }
  let upstream = set.from(forks)
  let private = set.from(hidden)
  let shown = [
    item
    for item in data.repositories
    if item.name not in private and item.state == .Complete and (tiers.get(item.name) ?? 4) < 4
  ]
  var positions: Map[Str, Int] = {}
  var names = []
  let repositories: List[Map[Str, Any]] = collect {
    for item in shown {
      var steps: List[List[Any]] = []
      if let history = item.history {
        steps += [[span.since, null]] when history.since > span.since
        for step in history.steps {
          continue when step.date > span.through
          guard let code = step.code else {
            steps += [[step.date, null]]
            continue
          }
          var sizes = []
          for {key: name, value} in code {
            continue when kind_of(name) != .Code or value == 0
            if name not in positions {
              positions = positions.set(name, names.len())
              names += [name]
            }

            sizes += [positions[name], value]
          }

          steps += [[step.date, sizes]]
        }
      } else {
        steps += [[span.since, null]]
      }
      yield {name: item.name, tier: tiers[item.name], fork: item.name in upstream, steps}
    }
  }
  let colors = palette(
    [
      item
      for item in data.repositories
      if item.name not in private and item.name not in upstream and item.state == .Complete
    ],
  )
  let languages: List[Map[Str, Any]] = [
    {name, mark: if let Ok(mark) = colors.get(name) { ui.mark_name(mark) } else { null }}
    for name in names
  ]
  let wire: Map[Str, Any] = {since: span.since, through: span.through, languages, repositories}
  Ok(f"window.fleetLines = {ui.dump_js(wire)?};\n")
}

## Render the fleet LOC page after excluding forks and hidden repositories.
export pure page(data: Data, forks: List[Str], hidden: List[Str]) -> Result[Str, Error] {
  let title = "Lines"
  if data.missing {
    let header = ui.page_header(title, "lines of code, by language and repository")
    let empty = ui.empty_state(
      "No line counts",
      "Run <span class=\"mono\">fleet/repomod loc snapshot</span> and re-render the dashboard.",
    )
    return Ok(header + "\n" + ui.panel("Lines of code", empty, flush: true))
  }

  let excluded = set.from(forks + hidden)
  let visible = [item for item in data.repositories if item.name not in excluded and item.state == .Complete]
  if visible.is_empty() {
    let header = ui.page_header(title, "lines of code, by language and repository")
    let empty = ui.empty_state("Nothing to count", "Every repository is a fork or hidden by privacy settings.")
    return Ok(header + "\n" + ui.panel("Lines of code", empty, flush: true))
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
  var withheld = false
  var failed = 0
  for item in data.repositories {
    if item.name in forkset { fork_count += 1 }
    if item.name in hiddenset { withheld = true }
    if item.state != .Complete and item.name not in excluded { failed += 1 }
  }

  var notes = [f"{visible.len()} repositories", f"counted by {ui.escape(data.version)}"]
  if fork_count > 0 { notes += [f"{fork_count} forks left out"] }
  if withheld { notes += ["private repositories left out"] }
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
      language_rest += [f"{ui.escape(item.name)} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, colors.get(item.name) ?? .MarkGhost)
    language_bars += [
      make_bar(
        ui.escape(item.name),
        [
          segment,
        ],
        f"{repository_count(item.repositories)} · {file_count(item.files)}",
        f"{item.name}: {count(item.code)} code lines, {count(item.comment)} comment lines, {count(item.blank)} blank",
        short(item.code),
      ),
    ]
  }

  let rest_note = if language_rest.is_empty() { "" } else { para(language_rest.join(" · ")) }
  let ranked = ranked_repositories(visible)
  var repository_bars: List[ui.Bar] = []
  for repository in ranked {
    let languages = code_languages(repository)
    let size = code_lines(languages)
    let prose = kinds(repository, .Docs)
    let data_size = kinds(repository, .DataKind)
    let extra: List[Str] = collect {
      yield short(prose) + " docs" when prose != 0
      yield short(data_size) + " data" when data_size != 0
    }
    let suffix = if extra.is_empty() { "" } else { " · + " + extra.join(", ") }
    repository_bars += [
      make_bar(
        ui.escape(repository.name),
        parts(languages, colors),
        mix(languages, size) + suffix,
        f"{repository.name}: {count(size)} code lines",
        short(size),
        href: f"repos/{ui.escape(repository.name)}/index.html",
      ),
    ]
  }

  var format_bars: List[ui.Bar] = []
  var format_rest = []
  for index in range(formats.len()) {
    let item = formats[index]
    if index >= 8 {
      format_rest += [f"{ui.escape(item.name)} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, .MarkGhost)
    let type_label = if item.kind == .Docs { "docs" } else { "data" }
    format_bars += [
      make_bar(
        ui.escape(item.name),
        [
          segment,
        ],
        f"{type_label} · {repository_count(item.repositories)}",
        f"{item.name}: {count(item.code)} lines in {file_count(item.files)}",
        short(item.code),
      ),
    ]
  }

  let format_note = if format_rest.is_empty() { "" } else { para(format_rest.join(" · ")) }
  let rows: List[List[Str]] = collect {
    for item in totals {
      let suffix = if item.kind == .Code {
        ""
      } else if item.kind == .Docs {
        " <span class=\"cell-note\">docs</span>"
      } else {
        " <span class=\"cell-note\">data</span>"
      }
      yield [ui.escape(item.name) + suffix, count(item.files), count(item.code), count(item.comment), count(item.blank)]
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
    ui.bar_list(language_bars, language_scale, "Code lines by language") + rest_note,
    meta: "code lines, docs and data excluded",
    panel_id: "languages",
  )
  let repository_section = ui.panel(
    "Repositories by size",
    ui.legend(legend_items(colors), "each bar is one repository's code; its size is on the right") + ui.bar_list(
      repository_bars,
      null,
      "Repositories by code lines",
    ),
    meta: f"{ranked.len()} repositories, largest first",
    panel_id: "repositories",
  )
  let format_panel = ui.panel(
    "Docs and data",
    ui.bar_list(format_bars, format_scale, "Lines by documentation and data format") + format_note,
    meta: "counted apart from code: lockfiles, fixtures, manifests and prose",
    panel_id: "formats",
  )
  Ok(
    [
      ui.page_header(title, notes.join(" · ")),
      ui.status_strip(tiles),
      trend_panel(data.span),
      language_panel,
      @[panel for panel in [change_panel(visible)?] if panel != ""],
      repository_section,
      format_panel,
      language_group,
    ].join("\n"),
  )
}

## Render one repository's LOC panel.
export pure repository_panel(repository: Repository, prefix = "") -> Str {
  guard repository.state == .Complete else {
    let detail = ui.escape(repository.error ?? "not counted")
    return ui.panel("Code", f"<p class=\"unknown\">not counted: {detail}</p>", panel_id: "code")
  }
  let languages = code_languages(repository)
  let total = code_lines(languages)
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
      rest += [f"{ui.escape(item.name)} {short(item.code)}"]
      continue
    }

    let segment: ui.Segment = ui.Segment(item.name, item.code, colors.get(item.name) ?? .MarkGhost)
    bars += [
      make_bar(
        ui.escape(item.name),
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
    ""
  } else {
    para(rest.join(" · ") + f" · <a href=\"{prefix}lines.html#all-languages\">every language</a>")
  }
  let extra_note = if extra.is_empty() { "" } else { para(extra.join(" · ")) }
  let since = if let known = baseline(repository) {
    match known.state {
      Counted => {
        let before = recorded_lines(known.code)
        para(f"{signed(total - before)} code lines since {ui.escape(known.date)}, from {count(before)}")
      }
      Absent => para(f"default branch began after {ui.escape(known.date)}")
      Unknown => para(f"not counted for {ui.escape(known.date)}")
    }
  } else {
    ""
  }
  let maximum = if languages.is_empty() { 0 } else { languages[0].code }
  let body = ui.segments(parts(languages, colors), total) + ui.bar_list(bars, maximum, "Code lines by language") + more + extra_note + since
  ui.panel("Code", body, meta: f"{count(total)} code lines", panel_id: "code")
}
