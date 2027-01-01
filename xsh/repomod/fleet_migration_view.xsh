##! XSH adoption, what is left to port, and the incumbents owned replacements have yet to retire.
use dependency_ui as ui
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup
use fleet_portfolio as portfolio
use fleet_text as text

type Slice = {key: Str, label: Str, mark: ui.Mark}

const languages = [
  Slice(key: "xsh", label: "XSH", mark: .MarkAccent),
  Slice(key: "shell", label: "Shell", mark: .MarkWarn),
  Slice(key: "python", label: "Python", mark: .MarkPypi),
  Slice(key: "typescript", label: "TypeScript", mark: .MarkSky),
  Slice(key: "javascript", label: "JavaScript", mark: .MarkPurple),
  Slice(key: "make", label: "Make", mark: .MarkOther),
]
const shapes = [
  Slice(key: "xsh", label: "Runs XSH", mark: .MarkAccent),
  Slice(key: "make", label: "Calls Make", mark: .MarkOther),
  Slice(key: "graph", label: "Only prerequisites", mark: .MarkGhost),
  Slice(key: "tool", label: "Runs one tool", mark: .MarkSky),
  Slice(key: "script", label: "Inline shell", mark: .MarkWarn),
  Slice(key: "legacy", label: "Runs a script", mark: .MarkBad),
]
const roles = [
  Slice(key: "application", label: "application code", mark: .MarkGhost),
  Slice(key: "vendored", label: "vendored", mark: .MarkGhost),
  Slice(key: "oracle", label: "oracles and test fixtures", mark: .MarkGhost),
  Slice(key: "config", label: "tool configuration", mark: .MarkGhost),
  Slice(key: "build", label: "native build files", mark: .MarkGhost),
]
const unmeasured = "<span class=\"unknown\">not measured</span>"
const compiler = "laputa-systems/xsh"

pure segments(slices: List[Slice], found: Map[Str, Int]) -> List[ui.Segment] {
  [ui.Segment(slice.label, found.get(slice.key) ?? 0, slice.mark) for slice in slices]
}

pure bar(label: Str, note: Str, slices: List[Slice], found: Map[Str, Int]) -> ui.Bar {
  ui.Bar(label: ui.escape(label), parts: segments(slices, found), note: ui.escape(note), tip: "", tail: "", href: "", value: "")
}

pure key(slices: List[Slice]) -> Str {
  ui.legend([ui.LegendItem(slice.label, slice.mark) for slice in slices])
}

# The compiler's own repository builds programs to qualify it, which isn't use.
pure compiled(data: fleet_data.Fleet, rows: List[evidence.Language]) -> Str {
  let known = [row for row in rows if row.native_builds != null]
  return unmeasured when known.is_empty()
  let found = [row for row in known if (row.native_builds ?? 0) > 0]
  let users = [markup.repository(data, row.name) for row in found if row.name != compiler]
  let used = if users.is_empty() { "no repository builds a program natively to use it" } else { "built natively in " + users.join(", ") }
  let qualified = if [row for row in found if row.name == compiler].is_empty() { "" } else { f"; {markup.repository(data, compiler)} builds some to qualify the compiler" }
  f"{used}{qualified}."
}

# The language snapshot leaves out archived, ignored and pending repositories.
pure managed(data: fleet_data.Fleet, name: Str) -> Bool {
  guard let repo = data.portfolio.repositories.get(name) else { return false }
  repo.management == "managed" and ! repo.archived
}

pure runtimes(rows: List[evidence.Language]) -> Str {
  let known = [row.legacy_runtimes ?? [] for row in rows if row.legacy_runtimes != null]
  return unmeasured when known.is_empty()
  let counts = evidence.tally([{[name]: 1 for name in names} for names in known])
  return "no orchestration needs one." when counts.is_empty()
  let ranked = counts.keys() |> sort-by { |name| {a_count: -(counts.get(name) ?? 0), b_name: name} } |> collect()
  "orchestration needs " + [f"{name} in {markup.plural(counts.get(name) ?? 0, "repository", "repositories")}" for name in ranked].join(", ") + "."
}

pure surfaces(data: fleet_data.Fleet, rows: List[evidence.Language]) -> Str {
  let files = evidence.tally([row.orchestration for row in rows])
  let runs = evidence.tally([row.runs for row in rows])
  let recipes = evidence.tally([row.recipes for row in rows])
  let kept = evidence.tally([row.roles for row in rows])
  let excluded = [
    f"{markup.thousands(kept.get(role.key) ?? 0)} {role.label}"
    for role in roles
    if (kept.get(role.key) ?? 0) > 0
  ].join(" · ")
  let first = [markup.repository(data, name) for name in data.evidence.surfaces].join(", ")
  ui.panel(
    "What runs the fleet",
    ui.bar_list([bar("Orchestration files", markup.thousands(evidence.sum(files)) + " files", languages, files)], null, "Orchestration files by language")
      + key(languages)
      + ui.bar_list(
        [
          bar("CI steps", markup.thousands(evidence.sum(runs)) + " run blocks", shapes, runs),
          bar("Make recipes", markup.thousands(evidence.sum(recipes)) + " recipes", shapes, recipes),
        ],
        null,
        "Entry points by what they run",
      )
      + key(shapes)
      + markup.facts([
        markup.Fact(label: "Not counted", value: if excluded == "" { "" } else { excluded + " files. None of these are migration work." }),
        markup.Fact(label: "XSH-first", value: if first == "" { "none recorded" } else { first + ": new scripting in another language fails their checks." }),
        markup.Fact(label: "Interpreted XSH", value: f"{markup.plural(files.get("xsh") ?? 0, "file", "files")}, started by {markup.plural((runs.get("xsh") ?? 0) + (recipes.get("xsh") ?? 0), "CI step or Make recipe", "CI steps and Make recipes")}."),
        markup.Fact(label: "Compiled XSH", value: compiled(data, rows)),
        markup.Fact(label: "Transitional launchers", value: f"{markup.plural(kept.get("bootstrap") ?? 0, "file", "files")} that only fetch or start XSH."),
        markup.Fact(label: "Legacy runtimes", value: runtimes(rows)),
        markup.Fact(label: "Not measured", value: [markup.repository(data, name) for name in data.evidence.unmeasured if managed(data, name)].join(", ")),
      ]),
    meta: markup.plural(rows.len(), "repository", "repositories"),
    panel_id: "surfaces",
  )
}

pure delivery(data: fleet_data.Fleet, row: evidence.Replacement) -> Str {
  let found = [
    campaign
    for campaign in data.portfolio.campaigns
    if row.producer in campaign.repositories and portfolio.open(campaign)
  ]
  if found.is_empty() { "" } else { [markup.campaign(campaign.id) for campaign in found].join(", ") }
}

## The furthest retirement stage the inventories prove for an owned replacement.
export enum Retirement { Unapproved, Unused, Adopting, Undetectable, Excepted, Retired }

## Classify a replacement by its approved releases, consumers and remaining incumbents.
export pure retirement(row: evidence.Replacement) -> Retirement {
  if row.releases.is_empty() and row.adopters.is_empty() {
    .Unapproved
  } else if row.adopters.is_empty() {
    .Unused
  } else if ! row.incumbents.is_empty() {
    .Adopting
  } else if ! row.detectable {
    .Undetectable
  } else if ! row.exempt.is_empty() {
    .Excepted
  } else {
    .Retired
  }
}

pure retirement_mark(row: evidence.Replacement) -> Str {
  match retirement(row) {
    Unapproved => ui.badge("no approved release")
    Unused => ui.badge("no consumer", .ToneWarn)
    Adopting => ui.badge("incumbent in use", .ToneWarn)
    Undetectable => ui.badge("incumbent not detectable")
    Excepted => ui.badge("only exceptions left")
    Retired => ui.badge("incumbent not seen", .ToneOk)
  }
}

pure incumbents(data: fleet_data.Fleet, row: evidence.Replacement) -> Str {
  return "<span class=\"unknown\">not measured</span>" when ! row.detectable
  return "<span class=\"zero\">none seen</span>" when row.incumbents.is_empty()
  let items = [
    f"{markup.repository(data, item.consumer)} <span class=\"cell-note\">{ui.escape(item.names.join(", "))}{if portfolio.upstream(data.portfolio, item.consumer) { ", upstream fork" } else { "" }}</span>"
    for item in row.incumbents
  ]
  if items.len() <= 3 {
    items.join("<br>")
  } else {
    f"{items[..2].join("<br>")}<br><details class=\"more\"><summary>+{items.len() - 2} more</summary>{items[2..].join("<br>")}</details>"
  }
}

pure exemptions(data: fleet_data.Fleet, row: evidence.Replacement) -> Str {
  return "" when row.exempt.is_empty()
  let items = [
    f"<li>{markup.repository(data, item.consumer)}: {ui.escape(item.reason)} <span class=\"cell-note\">{ui.escape(item.reassess)}</span></li>"
    for item in row.exempt
  ].join("")
  f"<details class=\"more\"><summary>{row.exempt.len()} accepted</summary><ul class=\"plain-list\">{items}</ul></details>"
}

## Consumers of a replacement that no longer declare its incumbent.
export pure moved(row: evidence.Replacement) -> Int {
  let waiting = set.from([item.consumer for item in row.incumbents])
  [name for name in row.adopters if name not in waiting].len()
}

pure adoption(row: evidence.Replacement) -> Str {
  let both = row.adopters.len() - moved(row)
  if both == 0 { f"{row.adopters.len()}" } else { f"{row.adopters.len()} <span class=\"cell-note\">{both} beside it</span>" }
}

# Gates come from the evidence of campaigns that name the producer.
pure gates_passed(data: fleet_data.Fleet, row: evidence.Replacement) -> Str {
  let gates: List[portfolio.Gate] = [.Parity, .Performance]
  let found: List[Str] = collect {
    for gate in gates {
      let campaigns = [
        campaign
        for campaign in data.portfolio.campaigns
        if row.producer in campaign.repositories and gate in [item.gate for item in campaign.evidence]
      ]
      yield f"{portfolio.gate_name(gate)} <span class=\"cell-note\">{[markup.campaign(campaign.id) for campaign in campaigns].join(", ")}</span>" unless campaigns.is_empty()
    }
  }
  if found.is_empty() { markup.unrecorded } else { found.join("<br>") }
}

## The retirement ladder for every owned replacement.
export pure replacements(data: fleet_data.Fleet, rows: List[evidence.Replacement]) -> Result[Str, Error] {
  markup.table(
    [
      markup.column("Owned replacement"),
      markup.column("Stage"),
      markup.column("Approved release"),
      markup.column("Qualified"),
      markup.numeric("Declared canaries"),
      markup.numeric("Adopted by"),
      markup.column("Still on the incumbent"),
      markup.column("Exceptions"),
      markup.column("Open campaign"),
    ],
    [
      markup.Row(
        cells: [
          f"{markup.repository(data, row.producer)}<div class=\"cell-note\">replaces {ui.escape(row.label)}</div>",
          retirement_mark(row),
          if row.releases.is_empty() {
            markup.unrecorded
          } else {
            [f"{ui.escape(release.tool)} <span class=\"cell-note\">{ui.escape(release.version)}</span>" for release in row.releases].join("<br>")
          },
          gates_passed(data, row),
          f"{row.canaries.len()}",
          adoption(row),
          incumbents(data, row),
          exemptions(data, row),
          delivery(data, row),
        ],
        tiers: [fleet_data.tier(data, row.producer)],
        id: f"replacement-{markup.short(row.producer)}",
        href: "",
      )
      for row in rows
    ],
    "Owned replacements",
  )
}

pure remaining(data: fleet_data.Fleet, rows: List[evidence.Language]) -> Result[Str, Error] {
  let order = rows |> sort-by { {a_fork: portfolio.upstream(data.portfolio, .name), b_left: -(.files_left + .entries_left), c_name: .name} } |> collect()
  let languages_left = ["python", "shell", "typescript", "javascript"]
  let table = markup.table(
    [markup.column("Repository"), markup.column("Tier")] + [markup.numeric(name) for name in ["Python", "Shell", "TS", "JS"]]
      + [markup.numeric("Entry points"), markup.numeric("XSH files"), markup.column("Legacy runtimes"), markup.column("Build tasks")],
    [
      markup.Row(
        cells: [f"{markup.repository(data, row.name)}{if portfolio.upstream(data.portfolio, row.name) { " <span class=\"cell-note\">upstream fork</span>" } else { "" }}", markup.tier_badge(fleet_data.tier(data, row.name)), @[f"{row.orchestration.get(language) ?? 0}" for language in languages_left], f"{row.entries_left}", f"{row.orchestration.get("xsh") ?? 0}", if let names = row.legacy_runtimes { ui.escape(names.join(", ")) } else { unmeasured }, build(data, row.name)],
        tiers: [fleet_data.tier(data, row.name)],
        id: "",
        href: if row.name in data.pages { f"repos/{row.name}/index.html" } else { "" },
      )
      for row in order
    ],
    "Orchestration left to port",
  )?
  Ok(
    ui.panel(
      "Left to port, by repository",
      ui.scope(table, search: "Filter repositories", limit: 25, total: order.len()),
      meta: "orchestration only",
      panel_id: "remaining",
      flush: true,
    ),
  )
}

pure source(row: evidence.Language, path: Str, line: Int) -> Str {
  let encoded = path.replace("%", with: "%25").replace("#", with: "%23").replace("?", with: "%3F").replace(" ", with: "%20")
  f"https://github.com/{ui.escape(row.name)}/blob/{ui.escape(row.commit)}/{ui.escape(encoded)}#L{line}"
}

pure observation(row: evidence.Language) -> Str {
  if let head = row.default_head {
    let status = if head.sha == row.commit { "current" } else { "stale" }
    let origin = if head.age_seconds > 0 { "cached" } else { "fresh or recently cached" }
    return f"{status} at default-branch observation {ui.escape(head.observed_at)} ({origin}; age {head.age_seconds}s)"
  }
  if let commit = row.comparison_commit {
    if commit == row.commit { "matches dependency snapshot" } else { "different from dependency snapshot; freshness unobserved" }
  } else { "unobserved in dependency snapshot" }
}

## Render each measured eligible source at its pinned revision.
export pure drill(row: evidence.Language, tier: Int) -> Str {
  let files = [f"<li><a href=\"{source(row, file.path, 1)}\">{ui.escape(file.path)}</a> · {ui.escape(file.language)} · {file.lines} lines</li>" for file in row.eligible_files]
  let entries = [f"<li><a href=\"{source(row, entry.path, entry.line)}\">{ui.escape(entry.path)}:{entry.line}</a> · {evidence.entry_kind(entry.kind)} · {ui.escape(entry.name)} <code>{ui.escape(entry.command)}</code></li>" for entry in row.eligible_entries]
  f"<details data-item{markup.tier_attribute([tier])}><summary>{ui.escape(row.name)} · {observation(row)} · {row.files_left} files · {row.entries_left} entries</summary><ul class=\"plain-list\">{(files + entries).join("")}</ul></details>"
}

pure displacement(data: fleet_data.Fleet, rows: List[evidence.Language], all_rows: List[evidence.Language]) -> Str {
  let files = evidence.tally([row.eligible_files_by_language for row in rows])
  let lines = evidence.tally([row.eligible_lines_by_language for row in rows])
  let names = set.from(files.keys() + lines.keys()).to_list() |> sort |> collect()
  let summary = [f"{ui.escape(name)}: {markup.thousands(files.get(name) ?? 0)} files, {markup.thousands(lines.get(name) ?? 0)} lines" for name in names].join(" · ")
  let ci = [row.eligible_ci_runs for row in rows] |> sum()
  let make = [row.eligible_make_recipes for row in rows] |> sum()
  let desktop = if let members = data.evidence.desktop {
    let selected = [row for row in rows if row.name in members]
    let desktop_files = evidence.tally([row.eligible_files_by_language for row in selected])
    let desktop_lines = evidence.tally([row.eligible_lines_by_language for row in selected])
    let revision = data.evidence.desktop_revision ?? "unknown"
    let breakdown = [f"{ui.escape(name)}: {markup.thousands(desktop_files.get(name) ?? 0)} files, {markup.thousands(desktop_lines.get(name) ?? 0)} lines" for name in desktop_files.keys() |> sort |> collect()].join(" · ")
    f"Laputa Desktop profile ({ui.escape(revision)}): {selected.len()} measured repositories · {breakdown} · {[row.eligible_ci_runs for row in selected] |> sum()} CI blocks · {[row.eligible_make_recipes for row in selected] |> sum()} Make recipes · {runtimes(selected)}"
  } else { "Laputa Desktop profile unobserved." }
  let current = [row for row in rows if if let head = row.default_head { head.sha == row.commit } else { false }].len()
  let stale = [row for row in rows if if let head = row.default_head { head.sha != row.commit } else { false }].len()
  ui.panel("Eligible orchestration left to displace", f"<p>{summary}</p><p>{ci} CI run blocks · {make} Make recipes · {runtimes(rows)}</p><p>{desktop}</p><p>{current} current · {stale} stale · {rows.len() - current - stale} default heads unobserved</p><p class=\"note\">Full fleet totals exclude upstream forks; source details include them. Default-branch comparisons use timestamped GitHub metadata and may be cached; status is current only at that observation. Without it, dependency snapshot comparison does not establish freshness. Unmeasured repositories are listed below.</p>" + [drill(row, fleet_data.tier(data, row.name)) for row in all_rows if row.files_left > 0 or row.entries_left > 0 or (if let head = row.default_head { head.sha != row.commit } else { true })].join(""), meta: markup.plural(rows.len(), "measured repository", "measured repositories"), panel_id: "displacement")
}

pure build(data: fleet_data.Fleet, name: Str) -> Str {
  for row in data.evidence.builds {
    return if row.python { "Buildlib, Python" } else { "Buildlib, XSH" } when row.consumer == name
  }

  if name in data.evidence.build_exempt { "exempt" } else { "" }
}

pure closed(rows: List[evidence.Replacement]) -> Int { [row for row in rows if retirement(row) == .Retired].len() }

## Render the migration and retirement page.
export pure page(data: fleet_data.Fleet) -> Result[Str, Error] {
  let rows = data.evidence.languages
  let owned = [row for row in rows if ! portfolio.upstream(data.portfolio, row.name)]
  let files = evidence.tally([row.orchestration for row in owned])
  let runs = evidence.sum(evidence.tally([row.runs for row in owned])) + evidence.sum(evidence.tally([row.recipes for row in owned]))
  let xsh_runs = (evidence.tally([row.runs for row in owned]).get("xsh") ?? 0) + (evidence.tally([row.recipes for row in owned]).get("xsh") ?? 0)
  var left = 0
  var entries = 0
  for row in owned {
    left += row.files_left
    entries += row.entries_left
  }

  let replaced = data.evidence.replacements
  let waiting = [item for row in replaced for item in row.incumbents].len()
  let excepted = [item for row in replaced for item in row.exempt].len()
  let measured = data.history.dates.get("Language inventory") ?? ""
  let forks = rows.len() - owned.len()
  let subtitle = f"{if measured == "" { "Language inventory date unknown" } else { f"Languages measured {measured}" }} · {markup.plural(forks, "upstream fork", "upstream forks")} left out of the totals"
  let builds = data.evidence.builds
  let native = [row for row in builds if ! row.python].len()
  Ok(
    [
      ui.page_header("Migration", subtitle),
      displacement(data, owned, rows),
      ui.status_strip([
        ui.Tile(value: markup.share(files.get("xsh") ?? 0, evidence.sum(files)), label: "Files in XSH", note: "of orchestration", href: "#surfaces", tone: null),
        ui.Tile(value: markup.share(xsh_runs, runs), label: "Steps through XSH", note: "of CI and Make", href: "#surfaces", tone: null),
        ui.Tile(value: markup.thousands(left), label: "Files to port", note: "orchestration", href: "#remaining", tone: null),
        ui.Tile(value: markup.thousands(entries), label: "Entry points to port", note: "scripts and inline shell", href: "#remaining", tone: null),
        ui.Tile(value: f"{waiting}", label: "Incumbents in use", note: markup.plural(excepted, "accepted exception", "accepted exceptions"), href: "#retirement", tone: if waiting > 0 { .ToneWarn } else { null }),
      ]),
      ui.panel(
        "Incumbents awaiting retirement",
        "<p class=\"note panel-note\">A replacement is finished when its incumbent is gone, not when it ships. Qualified lists the parity and performance gates that campaign evidence records as passed. A declared canary names a qualification workload; it isn't proof that a gate passed. Only the repositories shown here are counted.</p>"
          + ui.scope(replacements(data, replaced)?),
        meta: f"{closed(replaced)} of {replaced.len()} with no incumbent seen",
        panel_id: "retirement",
        flush: true,
      ),
      surfaces(data, owned),
      remaining(data, rows)?,
      f"<p class=\"note\">Build orchestration: {native} of {markup.plural(builds.len(), "enrolled repository uses", "enrolled repositories use")} only XSH entry points with Buildlib. {markup.plural(data.evidence.build_exempt.len(), "repository is", "repositories are")} exempt by policy.</p>",
    ].join("\n"),
  )
}
