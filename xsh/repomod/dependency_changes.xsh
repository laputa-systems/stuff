##! Render dependency inventory changes from a native diff document.
use dependency_links as links
use dependency_overview as overview
use dependency_ui as ui
use fleet.intent

## Version change direction.
export enum Direction {
    VersionDowngrade,
    VersionChanged,
    VersionUpgrade,
    VersionAdded,
    VersionRemoved,
}

## Repository change status.
export enum ChangeStatus { RepoAdded, RepoRemoved, RepoChanged }

type Version = {name: Str, old: Str?, new: Str?, direction: Direction}

type Source = {component: Str, old: Str, new: Str}

type Issue = {kind: Str, path: Str?}

type Change = {
  repository: Str,
  status: ChangeStatus,
  old_state: Str?,
  new_state: Str?,
  versions: List[Version],
  sources: List[Source],
  new_issues: List[Issue],
  resolved_issues: List[Issue],
}

pure text(record: intent.Object, name: Str) -> Result[Str, Error] { intent.field(record, name).require() }

pure optional(record: intent.Object, name: Str) -> Result[Str?, Error] {
  let value = intent.field(record, name)
  return Ok(null) when value == null
  let result = value.require(Str)?
  Ok(result)
}

pure direction(value: Str) -> Result[Direction, Error] {
  return Ok(.VersionDowngrade) when value == "downgrade"
  return Ok(.VersionChanged) when value == "changed"
  return Ok(.VersionUpgrade) when value == "upgrade"
  return Ok(.VersionAdded) when value == "added"
  return Ok(.VersionRemoved) when value == "removed"
  fail f"unknown version change direction: {value}"
}

pure status(value: Str) -> Result[ChangeStatus, Error] {
  return Ok(.RepoAdded) when value == "added"
  return Ok(.RepoRemoved) when value == "removed"
  return Ok(.RepoChanged) when value == "changed"
  fail f"unknown repository change status: {value}"
}

pure direction_text(value: Direction) -> Str {
  match value {
    VersionDowngrade => "downgrade"
    VersionChanged => "changed"
    VersionUpgrade => "upgrade"
    VersionAdded => "added"
    VersionRemoved => "removed"
  }
}

pure status_text(value: ChangeStatus) -> Str {
  match value {
    RepoAdded => "added"
    RepoRemoved => "removed"
    RepoChanged => "changed"
  }
}

pure issue_rows(rows: List[intent.Object]) -> Result[List[Issue], Error] {
  var result: List[Issue] = [{kind: text(row, "kind")?, path: optional(row, "path")?} for row in rows]
  Ok(result)
}

pure parse_change(value: intent.Object) -> Result[Change, Error] {
  let repository = text(value, "repository")?
  let change_status = status(text(value, "status")?)?
  let states = intent.field(value, "state").require(intent.Object)?
  let old_state = optional(states, "old")?
  let new_state = optional(states, "new")?
  let version_rows = intent.field(value, "versions").require(List[intent.Object])?
  let source_rows = intent.field(value, "sources").require(List[intent.Object])?
  let issues = intent.field(value, "issues").require(intent.Object)?
  let new_issues = issue_rows(intent.field(issues, "new").require()?)?
  let resolved_issues = issue_rows(intent.field(issues, "resolved").require()?)?
  var versions: List[Version] = [
    {
      name: text(row, "name")?,
      old: optional(row, "old")?,
      new: optional(row, "new")?,
      direction: direction(text(row, "direction")?)?,
    }
    for row in version_rows
  ]
  var sources: List[Source] = [
    {component: text(row, "component")?, old: text(row, "old")?, new: text(row, "new")?}
    for row in source_rows
  ]
  Ok({repository, status: change_status, old_state, new_state, versions, sources, new_issues, resolved_issues})
}

pure version_change(item: Version) -> Str {
  let name = f"<span class=\"mono\">{ui.escape(item.name)}</span>"
  return name + " " + ui.escape(item.new ?? "") when item.old == null
  return name + " " + ui.escape(item.old) when item.new == null
  f"{name} {ui.escape(item.old)} → {ui.escape(item.new)}"
}

pure source_change(item: Source) -> Str {
  f"<span class=\"mono\">{ui.escape(item.component)}</span> {ui.escape(item.old)} → {ui.escape(item.new)}"
}

pure issue_change(item: Issue) -> Str {
  if let path = item.path {
    guard path == "" else { return f"{ui.escape(item.kind)} <span class=\"mono\">{ui.escape(path)}</span>" }
  }

  ui.escape(item.kind)
}

pure change_group(title: Str, items: List[Str]) -> Str {
  return "" when items.is_empty()
  let rendered = [f"<li>{item}</li>" for item in items].join("")
  f"<div class=\"change-group\">{title}</div><ul class=\"plain-list\">{rendered}</ul>"
}

pure plural(number: Int, one: Str, many: Str) -> Str { f"{number} " + (if number == 1 { one } else { many }) }

pure metrics(changes: List[Change]) -> overview.Changes {
  var up = 0
  var down = 0
  var changed = 0
  var added = 0
  var removed = 0
  var sources = 0
  var introduced = 0
  var resolved = 0
  for item in changes {
    for version in item.versions {
      match version.direction {
        VersionUpgrade => up += 1
        VersionDowngrade => down += 1
        VersionChanged => changed += 1
        VersionAdded => added += 1
        VersionRemoved => removed += 1
      }
    }

    sources += item.sources.len()
    introduced += item.new_issues.len()
    resolved += item.resolved_issues.len()
  }

  {
    baseline: true,
    repositories: changes.len(),
    upgraded: up,
    downgraded: down,
    changed,
    added,
    removed,
    source_changes: sources,
    new_issues: introduced,
    resolved_issues: resolved,
  }
}

pure render_change(item: Change) -> Str {
  var groups = ""
  let orders: List[Direction] = [.VersionDowngrade, .VersionChanged, .VersionUpgrade, .VersionAdded, .VersionRemoved]
  let names = ["Downgraded", "Changed, not comparable", "Upgraded", "Added", "Removed"]
  for index in range(orders.len()) {
    let values = [version_change(version) for version in item.versions if version.direction == orders[index]]
    groups += change_group(f"{names[index]} · {values.len()}", values)
  }

  let sources = [source_change(source) for source in item.sources]
  let introduced = [issue_change(issue) for issue in item.new_issues]
  let resolved = [issue_change(issue) for issue in item.resolved_issues]
  groups += change_group(f"Sources changed · {sources.len()}", sources)
  groups += change_group(f"New issues · {introduced.len()}", introduced)
  groups += change_group(f"Resolved issues · {resolved.len()}", resolved)
  let counted = item.versions.len() + sources.len() + introduced.len() + resolved.len()
  var notes = [plural(counted, "change", "changes")]
  if item.status != .RepoChanged { notes += ["repository " + status_text(item.status)] }
  if item.old_state != item.new_state {
    let old = if item.old_state == null or item.old_state == "" { "absent" } else { item.old_state }
    let new = if item.new_state == null or item.new_state == "" { "absent" } else { item.new_state }
    notes += [f"scan {ui.escape(old)} → {ui.escape(new)}"]
  }

  let detail = if groups == "" { "<p class=\"note\">only the recorded commit moved</p>" } else { groups }
  f"<li class=\"change-repo\"><div>{links.repo_link(item.repository, "")}<div class=\"note\">{notes.join(" · ")}</div></div><div>{detail}</div></li>"
}

## Render the changes page from a privacy-filtered native diff document.
export pure page(document: intent.Object?) -> Result[Str, Error] {
  guard let value = document else {
    return Ok(
      ui.page_header("Changes") + "<p class=\"unknown\">no baseline: the previous revision has no dependency inventory</p>",
    )
  }
  let baseline = intent.field(value, "baseline").require(Bool)?
  if ! baseline {
    return Ok(
      ui.page_header("Changes") + "<p class=\"unknown\">no baseline: the previous revision has no dependency inventory</p>",
    )
  }

  let from = text(value, "from")?
  let target = text(value, "to")?
  let raw = intent.field(value, "repositories").require(List[intent.Object])?
  var changes: List[Change] = [parse_change(item)? for item in raw]
  let subtitle = f"{ui.escape(from)} → {ui.escape(target)} · {overview.summary_metrics(metrics(changes))}"
  let header = ui.page_header("Changes", subtitle)
  if changes.is_empty() {
    return Ok(header + "\n" + ui.panel("Changes", ui.empty_state("Nothing changed"), flush: true))
  }

  let attention: List[ui.Line] = collect {
    for item in changes {
      let repo = links.repo_link(item.repository, "")
      for version in item.versions {
        if version.direction == .VersionDowngrade or version.direction == .VersionChanged {
          yield {
            primary: repo,
            detail: version_change(version) + " · " + direction_text(version.direction),
            badge: "",
            tip: "",
          }
        }
      }

      for source in item.sources {
        yield {primary: repo, detail: source_change(source) + " · source changed", badge: "", tip: ""}
      }

      for issue in item.new_issues {
        yield {primary: repo, detail: issue_change(issue) + " · new issue", badge: "", tip: ""}
      }
    }
  }
  let warning = if attention.is_empty() {
    ui.empty_state("No downgrades, source changes or new issues")
  } else {
    ui.lines(attention)
  }
  let panel = ui.panel(
    "Needs a look",
    warning,
    meta: "downgrades, source changes and new issues",
    flush: attention.is_empty(),
  )
  let rows = [render_change(item) for item in changes].join("")
  let all = ui.panel(
    "Every change",
    f"<ul class=\"change-list\">{rows}</ul>",
    meta: plural(changes.len(), "repository", "repositories") + ", by name",
    flush: true,
  )
  Ok([header, panel, all].join("\n"))
}
