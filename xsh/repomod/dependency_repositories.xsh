##! Repository dashboard views and shared status/coverage helpers.
use casefold
use dependency_insights as insights
use dependency_model as model
use dependency_preview as preview
use dependency_ui as ui

## Segments used by repository work bars.
export pure work_parts(card: insights.Scorecard) -> List[ui.Segment] {
  [ui.Segment(label: "Vulnerable", value: card.vulnerable, mark: .MarkBad), ui.Segment(label: "Upgrades", value: card.behind, mark: .MarkGhost)]
}
## Total visible work for a repository.
export pure work_total(card: insights.Scorecard) -> Int { card.vulnerable + card.behind }

## Coverage issues which the repository owner can act on.
export pure actionable_issues(forks: Set[Str], name: Str, data: model.RepositoryData) -> List[model.Issue] {
  [item for item in data.issues if item.kind not in ["unsupported_format", "dynamic_value", "vendored_unknown", "submodule"] and (name not in forks or item.kind in ["checkout_missing", "origin_mismatch", "default_ref_missing", "git_failure"])]
}
## Human-readable coverage problem label.
export pure coverage_label(kind: Str) -> Str {
  match kind {
    "checkout_missing" => "No checkout",
    "origin_mismatch" => "Wrong remote",
    "default_ref_missing" => "Default branch missing",
    "git_failure" => "Git read failed",
    "parse_error" => "File does not parse",
    "lock_mismatch" => "Manifest and lock disagree",
    "missing_lock" => "No lockfile",
    "symlink_skipped" => "Symlinked file skipped",
    "non_utf8" => "Not UTF-8 text",
    else => kind,
  }
}

pure status_age(seconds: Int) -> Str {
  if seconds < 120 { f"{seconds}s" } else if seconds < 7200 { f"{seconds / 60} min" } else if seconds < 172800 { f"{seconds / 3600} h" } else { f"{seconds / 86400} d" }
}
## Make raw status labels readable while retaining all observations.
export pure status_text(label: Str) -> Str {
  var text = label
  while true {
    let found = rx"\b([0-9a-f]{12})[0-9a-f]{28}\b".captures(text)
    break when found.is_empty()
    text = text.replace(found[0], with: found[1])
  }
  while true {
    let found = rx"\(?cached ([0-9]+)s\)?".captures(text)
    break when found.is_empty()
    let seconds = found[1].parse_int() ?? 0
    text = text.replace(found[0], with: f"checked {status_age(seconds)} ago")
  }
  let chunks = text.split(" ")
  if chunks.len() > 1 and chunks[0] in ["RUN", "FAIL", "PASS"] {
    let suffix = if chunks[0] == "RUN" { "running" } else if chunks[0] == "FAIL" { "failed" } else { "passed" }
    text = chunks[1..].join(" ") + " " + suffix
  }
  rx"(?u)\s+".replace(text.trim(), with: " ").replace(" · checked", with: ", checked")
}
pure status_rank(level: Str) -> Int { if level == "31" { 3 } else if level == "33" { 2 } else if level == "32" { 1 } else { 0 } }
pure status_tone(level: Str) -> ui.Tone { if level == "31" { .ToneBad } else if level == "33" { .ToneWarn } else if level == "32" { .ToneOk } else { .ToneNeutral } }
pure status_label(item: preview.StatusItem) -> Str {
  let text = ui.escape(status_text(item.label))
  if let url = item.url {
    if url.starts_with("https://") { return f"<a href=\"{ui.escape(url)}\">{text}</a>" }
  }
  text
}
## Group status observations by area, showing each area's most severe state.
export pure status_lines(items: List[preview.StatusItem]) -> Str {
  var areas: List[Str] = []
  for item in items { areas += [item.area] when item.area not in areas }
  var rows: List[Str] = []
  for area in areas {
    let grouped = [item for item in items if item.area == area]
    var worst = "90"
    var running = false
    var labels: List[Str] = []
    for item in grouped {
      worst = item.level when status_rank(item.level) > status_rank(worst)
      running = true when item.running
      labels += [status_label(item)]
    }
    let joined = labels.join(" · ")
    rows += [f"<dt>{ui.state(area, status_tone(worst), running:)}</dt><dd>{joined}</dd>"]
  }
  let joined = rows.join("")
  f"<dl class=\"status-rows\">{joined}</dl>"
}
## Repository status panel, omitted when status was not collected.
export pure repository_status_panel(status: Map[Str, List[preview.StatusItem]]?, name: Str) -> Str {
  guard let collected = status else { return "" }
  let items = collected.get(name) ?? []
  ui.panel("Status", if items.is_empty() { "<p class=\"zero\">nothing flagged</p>" } else { status_lines(items) }, panel_id: "status")
}

pure plural(count: Int, noun: Str) -> Str { if count == 1 { f"{count} {noun}" } else if noun == "repository" { f"{count} repositories" } else { f"{count} {noun}s" } }
pure short_name(name: Str) -> Str { name.split("/")[-1] }
pure repo_names(names: List[Str]) -> Str {
  var links: List[Str] = []
  for name in names { links += [f"<a href=\"repos/{ui.escape(name)}/index.html\">{ui.escape(short_name(name))}</a>"] }
  if links.len() <= 4 { return links.join(", ") }
  let shown = links[..4].join(", ")
  let rest = links[4..].join(", ")
  let extra = links.len() - 4
  f"{shown} <details><summary>+{extra} more</summary>{rest}</details>"
}
pure coverage_action(kind: Str) -> Str {
  match kind {
    "checkout_missing" => "Run `repomod sync`, or fix the path in the catalog.",
    "origin_mismatch" => "Fix the remote or the catalog entry, then re-sync.",
    "default_ref_missing" => "Fetch the default branch and set `origin/HEAD`.",
    "git_failure" => "Run the git command in that checkout to see the raw error.",
    "parse_error" => "Fix the syntax. The repository page links the file.",
    "lock_mismatch" => "Regenerate the lockfile and commit it.",
    "missing_lock" => "Generate the lockfile for the ecosystem in use and commit it.",
    "symlink_skipped" => "Replace the symlink with the real file.",
    "non_utf8" => "Convert the file to UTF-8.",
    else => "",
  }
}
pure coverage_card(kind: Str, names: List[Str]) -> Str {
  let title = ui.escape(coverage_label(kind))
  let action = ui.escape(coverage_action(kind))
  let foot = repo_names(names)
  let tone: ui.Tone = if model.severity(kind) == "error" { .ToneBad } else { .ToneWarn }
  ui.card(f"<span>{title}</span>", f"<div class=\"card-change\">{action}</div><div class=\"card-foot\">{foot}</div>", meta: ui.badge(plural(names.len(), "repository"), tone))
}
## Coverage page body; risk_section is provided by the shared source-risk renderer.
export pure coverage(repositories: Map[Str, model.RepositoryData], forks: Set[Str], risk_section: Str) -> Str {
  var states: Map[Str, Int] = {}
  var kinds: Map[Str, Int] = {}
  var affected: Map[Str, List[Str]] = {}
  var order: List[Str] = []
  for entry in repositories {
    let state = model.state(entry.value.issues)
    states = states.set(state, (states.get(state) ?? 0) + 1)
    for issue in entry.value.issues { kinds = kinds.set(issue.kind, (kinds.get(issue.kind) ?? 0) + 1) }
    for issue in actionable_issues(forks, entry.key, entry.value) {
      if issue.kind not in affected { order += [issue.kind]; affected = affected.set(issue.kind, []) }
      let names = affected.get(issue.kind) ?? []
      if entry.key not in names { affected = affected.set(issue.kind, names + [entry.key]) }
    }
  }
  var limits: List[Str] = []
  let limit_names = ["unsupported_format", "dynamic_value", "vendored_unknown", "submodule"]
  let limit_labels = ["files in formats with no parser", "computed versions", "vendored trees with no manifest", "submodules not inspected"]
  for i in range(limit_names.len()) {
    let count = kinds.get(limit_names[i]) ?? 0
    limits += [f"{count} {limit_labels[i]}"] when count > 0
  }
  let complete = states.get("complete") ?? 0
  let partial = states.get("partial") ?? 0
  let failed = states.get("failed") ?? 0
  let unavailable = states.get("unavailable") ?? 0
  var subtitle = f"{repositories.len()} repositories · {complete} complete · {partial} partial · {failed} failed · {unavailable} unavailable"
  if ! limits.is_empty() { subtitle += "<br>Known limits: " + limits.join(" · ") }
  var sorted: List[Str] = []
  for kind in order {
    var pos = 0
    let count = (affected.get(kind) ?? []).len()
    while pos < sorted.len() {
      let other = sorted[pos]
      let sev = model.severity(kind)
      let other_sev = model.severity(other)
      break when sev < other_sev or (sev == other_sev and count > (affected.get(other) ?? []).len())
      pos += 1
    }
    sorted = [@sorted[..pos], kind, @sorted[pos..]]
  }
  var cards: List[Str] = []
  for kind in sorted {
    let names = ordered_names(affected.get(kind) ?? [])
    cards += [coverage_card(kind, names)]
  }
  let body = if cards.is_empty() { ui.panel("What to fix", ui.empty_state("Nothing to fix"), flush: true) } else { ui.group_section("What to fix", ui.card_grid(cards, wide: true), count: cards.len()) }
  [ui.page_header("Coverage", subtitle), body, risk_section].join("\n")
}
pure ordered_names(names: List[Str]) -> List[Str] {
  var result: List[Str] = []
  for name in names {
    var pos = 0
    while pos < result.len() and casefold.fold(result[pos]) <= casefold.fold(name) { pos += 1 }
    result = [@result[..pos], name, @result[pos..]]
  }
  result
}

## Vulnerable package descriptions per tracked fork.
export pure fork_exposure(forks: Set[Str], vulnerable: List[insights.Vulnerable]) -> Map[Str, List[Str]] {
  var exposure: Map[Str, List[Str]] = {}
  for name in forks { exposure = exposure.set(name, []) }
  for row in vulnerable {
    let names = set.from(row.direct_in + row.transitive_in)
    for name in names {
      if name in exposure { exposure = exposure.set(name, (exposure.get(name) ?? []) + [f"{row.component.display_name}@{row.version}"]) }
    }
  }
  exposure
}
pure ordered_exposed(exposure: Map[Str, List[Str]]) -> List[Str] {
  var result: List[Str] = []
  for name in ordered_names([entry.key for entry in exposure if ! entry.value.is_empty()]) {
    let count = (exposure.get(name) ?? []).len()
    var pos = 0
    while pos < result.len() and (exposure.get(result[pos]) ?? []).len() >= count { pos += 1 }
    result = [@result[..pos], name, @result[pos..]]
  }
  result
}
## Collapsed fork exposure section for the security page.
export pure forks_panel(forks: Set[Str], vulnerable: List[insights.Vulnerable]) -> Str {
  let exposure = fork_exposure(forks, vulnerable)
  let names = ordered_exposed(exposure)
  return "" when names.is_empty()
  var chips: List[Str] = []
  for name in names {
    let packages = exposure.get(name) ?? []
    let sorted = packages |> sort |> collect()
    chips += [ui.chip_link(short_name(name), f"repos/{name}/index.html", packages.len(), tip: sorted.join(", "))]
  }
  ui.collapsed_panel("Forks", ui.chip_links(chips), meta: f"{names.len()} of {forks.len()} carry vulnerable versions", panel_id: "forks")
}
pure failing(status: Map[Str, List[preview.StatusItem]]?, name: Str) -> Int {
  guard let all = status else { return 0 }
  let items = all.get(name) ?? []
  var count = 0
  for item in items { count += 1 when item.level == "31" }
  count
}
pure tier(card: insights.Scorecard) -> Str {
  if card.vulnerable > 0 { "Vulnerable" } else if card.behind > 0 or card.off_target > 0 or ! card.mixed_roles.is_empty() or ! card.off_preferred.is_empty() { "Maintenance" } else { "Clean" }
}
pure repository_row(card: insights.Scorecard, scale: Int, status: Map[Str, List[preview.StatusItem]]?) -> Str {
  let roles = set.from(card.mixed_roles + card.off_preferred).len()
  var parts: List[Str] = []
  parts += [plural(card.vulnerable, "vulnerable package")] when card.vulnerable > 0
  parts += [plural(card.behind, "upgrade")] when card.behind > 0
  parts += [f"{card.off_target} off target"] when card.off_target > 0
  parts += [plural(roles, "role conflict")] when roles > 0
  let work = if parts.is_empty() { "clean" } else { ui.escape(parts.join(" · ")) }
  var items: List[preview.StatusItem] = []
  if let collected = status { items = collected.get(card.repository) ?? [] }
  let observations = if items.is_empty() { "<p class=\"note\">nothing flagged</p>" } else { status_lines(items) }
  let bar = if work_total(card) > 0 { ui.segments(work_parts(card), scale) } else { "" }
  let name = ui.escape(card.repository)
  f"<li class=\"change-repo\" data-item data-row data-href=\"repos/{name}/index.html\"><div><a href=\"repos/{name}/index.html\">{name}</a><div class=\"note\">{work}</div>{bar}</div><div>{observations}</div></li>"
}
## Repositories page body. The caller supplies the rendered registry timestamp.
export pure repositories(cards: List[insights.Scorecard], repository_count: Int, forks: Set[Str], hidden_count: Int, vulnerable: List[insights.Vulnerable], status: Map[Str, List[preview.StatusItem]]?, enrichment_stamp: Str) -> Str {
  var scale = 0
  for card in cards { scale = work_total(card) when work_total(card) > scale }
  var panels: List[Str] = []
  var clean_count = 0
  let titles = ["Vulnerable", "Maintenance", "Clean"]
  let notes = ["vulnerable packages first", "upgrades, version drift or role conflicts", "nothing to upgrade or align"]
  for index in range(titles.len()) {
    var selected: List[insights.Scorecard] = []
    for card in cards {
      continue unless tier(card) == titles[index]
      var pos = 0
      while pos < selected.len() and failing(status, selected[pos].repository) >= failing(status, card.repository) { pos += 1 }
      selected = [@selected[..pos], card, @selected[pos..]]
    }
    clean_count = selected.len() when titles[index] == "Clean"
    if ! selected.is_empty() {
      var rows: List[Str] = []
      for card in selected { rows += [repository_row(card, scale, status)] }
      let content = rows.join("")
      let meta = plural(selected.len(), "repository").replace("repositorys", with: "repositories") + " · " + notes[index]
      panels += [ui.panel(titles[index], f"<ul class=\"change-list\">{content}</ul>", meta:, flush: true)]
    }
  }
  let exposure = fork_exposure(forks, vulnerable)
  let exposed = ordered_exposed(exposure)
  if ! exposed.is_empty() {
    var chips: List[Str] = []
    for name in exposed { chips += [ui.chip_link(short_name(name), f"repos/{name}/index.html", (exposure.get(name) ?? []).len(), tip: name)] }
    panels += [ui.panel("Forks with vulnerable versions", ui.chip_links(chips), meta: "tracked only; vulnerable packages per fork")]
  }
  let collected = if status == null { ui.notice("CI, releases, upstreams, and checkouts are not collected. Run <span class=\"mono\">make deps</span> to include them.") } else { "" }
  var subtitle = f"{repository_count - forks.len()} repositories · {clean_count} clean · {forks.len()} forks · {enrichment_stamp}"
  subtitle += f" · {hidden_count} private hidden" when hidden_count > 0
  let legend: List[ui.LegendItem] = [{label: "Vulnerable", mark: .MarkBad}, {label: "Upgrades", mark: .MarkGhost}]
  [ui.page_header("Repositories", subtitle), collected, ui.legend(legend, "open work per repository, one scale"), ui.scope(panels.join(""), search: "Filter repositories")].join("\n")
}
