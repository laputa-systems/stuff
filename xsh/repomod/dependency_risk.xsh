##! Render source risk and duplicate dependency versions.
use casefold
use dependency_alignment as alignment
use dependency_graph as graph
use dependency_links as links
use dependency_model as model
use dependency_security as security
use dependency_ui as ui
use dependency_versions as versions
use fleet.intent

type Object = Map[Str, Any]

type Duplicate = {component: Str, versions: List[Str]}

type DuplicateGroup = {repository: Str, found: List[Duplicate]}

type DuplicateOrder = {count: Int, name: Str}

type Lock = {repository: Str, path: Str, message: Str}

type LockOrder = {name: Str, path: Str}

type InstanceOrder = {purl: Str, version: Str}

type Category = {id: Str, title: Str, note: Str}

const categories = [
  Category(id: "git_sources", title: "Git sources", note: "A git ref can move or disappear; a registry is stable."),
  Category(id: "unpinned_actions", title: "Unpinned Actions", note: "A moving tag can change what CI runs."),
  Category(id: "floating_images", title: "Floating image tags", note: "A tag can point at a new image."),
  Category(id: "missing_locks", title: "Missing locks", note: "Dependencies can resolve differently over time."),
  Category(
    id: "unpinned_artifacts",
    title: "Unpinned artifacts",
    note: "A download can change without a version or checksum.",
  ),
  Category(id: "vendored", title: "Vendored code", note: "A vendored tree has no manifest to track its versions."),
]

pure field(value: Object, name: Str) -> Any { intent.field(value, name) }

pure table(value: Any) -> Object { value.require(Object) ?? {} }

pure string(value: Any) -> Str { value.require(Str) ?? "" }

pure group_order(row: DuplicateGroup) -> DuplicateOrder {
  DuplicateOrder(0 - row.found.len(), casefold.fold(row.repository))
}

pure lock_order(row: Lock) -> LockOrder { LockOrder(name: casefold.fold(row.repository), path: row.path) }

pure instance_order(row: model.Instance) -> InstanceOrder {
  InstanceOrder(purl: casefold.fold(row.purl), version: row.version ?? "")
}

pure number_compare(left: Str, right: Str) -> Int {
  let a = rx"^0+".replace(left, with: "")
  let b = rx"^0+".replace(right, with: "")
  if a.byte_len() != b.byte_len() { return if a.byte_len() < b.byte_len() { -1 } else { 1 } }
  if a == b { 0 } else if a < b { -1 } else { 1 }
}

pure numeric_prefix(version: Str) -> List[Str] {
  let result: List[Str] = collect {
    for piece in version.split(".") {
      let capture = rx"^[0-9]+".find(piece)
      break when capture.is_empty()
      yield capture[0].text
    }
  }
  result
}

pure version_compare(ecosystem: Str, left: Str, right: Str) -> Int {
  if ecosystem == "pypi" {
    let a = versions.valid(left)
    let b = versions.valid(right)
    return versions.order(left, right) ?? 0 when a and b
    return if a { -1 } else { 1 } when a != b
    return if left == right { 0 } else if left < right { -1 } else { 1 }
  }

  let a = numeric_prefix(left)
  let b = numeric_prefix(right)
  if a.is_empty() or b.is_empty() {
    guard a.is_empty() == b.is_empty() else { return if a.is_empty() { 1 } else { -1 } }
    return if left == right { 0 } else if left < right { -1 } else { 1 }
  }

  let size = if a.len() < b.len() { a.len() } else { b.len() }
  for index in range(size) {
    let result = number_compare(a[index], b[index])
    return result when result != 0
  }

  if a.len() == b.len() { 0 } else if a.len() < b.len() { -1 } else { 1 }
}

pure sorted_versions(ecosystem: Str, values: Set[Str]) -> List[Str] {
  var result = []
  for value in values {
    var index = 0
    while index < result.len() and version_compare(ecosystem, result[index], value) <= 0 { index += 1 }
    result = [@result[..index], value, @result[index..]]
  }

  result
}

pure duplicates(data: model.RepositoryData) -> List[Duplicate] {
  var found: Map[Str, Set[Str]] = {}
  for item in data.instances {
    if let version = item.version {
      found = found.set(item.component, (found.get(item.component) ?? set.empty()).add(version))
    }
  }

  let result: List[Duplicate] = collect {
    for component in (found.keys() |> sort |> collect()) {
      let values = found.get(component) ?? set.empty()
      continue when values.len() <= 1
      let ecosystem = component.replace("pkg:", with: "").split("/")[0]
      yield Duplicate(component:, versions: sorted_versions(ecosystem, values))
    }
  }
  result
}

pure duplicate_bar(data: graph.Graph, row: DuplicateGroup) -> ui.Bar {
  let items = collect {
    for duplicate in row.found {
      let component = data.components.get(duplicate.component)
      let name = if let Ok(value) = component { value.display_name } else { duplicate.component }
      let package = links.package_link(duplicate.component, "", name)
      yield ui.html("<li>{} <span class=\"mono\">{}</span></li>", [package, ui.escape(duplicate.versions.join(", "))])
    }
  }

  let name = ui.escape(row.repository)
  let short = ui.escape(security.short_repository(row.repository))
  let label = ui.html("<a href=\"repos/{}/index.html\">{}</a>", [name, short])
  let tail = ui.html(
    "<details class=\"ui-disclosure\"><summary class=\"ui-disclosure-summary\">Packages</summary><div class=\"ui-disclosure-body\"><ul class=\"plain-list\">{}</ul></div></details>",
    [ui.join(items)],
  )
  let parts = [ui.Segment(label: "Packages", value: row.found.len(), mark: .MarkAccent)]
  ui.Bar(label:, parts:, note: ui.blank, tip: "", tail:, href: "", value: "")
}

## Render the fleet-wide duplicate versions disclosure.
export pure duplicate_panel(data: graph.Graph) -> ui.Html {
  var groups: List[DuplicateGroup] = []
  for entry in data.repositories {
    let found = duplicates(entry.value)
    if ! found.is_empty() { groups += [DuplicateGroup(repository: entry.key, found:)] }
  }

  groups = groups |> sort-by(group_order) |> collect()
  var width = 0
  for group in groups { if group.found.len() > width { width = group.found.len() } }
  let body = if groups.is_empty() {
    ui.html("<p class=\"zero\">no repository carries two versions of one package</p>")
  } else {
    ui.scope(
      ui.bar_list([duplicate_bar(data, group) for group in groups], width, "Duplicate versions"),
      limit: 25,
      total: groups.len(),
    )
  }
  ui.collapsed_panel("Duplicate versions", body, meta: ui.escape("Both versions are built"))
}

pure download_url(purl: Str) -> Str? {
  let query = purl.split("?")
  return null when query.len() < 2
  let tail = query[1..].join("?").split("#")[0]
  for pair in tail.split("&") {
    let bits = pair.split("=")
    let name = bits[0].percent_decode(plus_as_space: true) ?? bits[0]
    if name == "download_url" and bits.len() > 1 {
      let value = bits[1..].join("=").percent_decode(plus_as_space: true) ?? ""
      return value when value != ""
    }
  }

  null
}

pure risk_source(item: model.Instance) -> Str {
  if item.source_kind == "git" {
    if let commit = item.commit { return "commit " + alignment.lane_label(commit) }
    if let url = item.vcs_url { return url }
    return "git source"
  }

  return "vendored tree" when item.source_kind == "vendored"
  return download_url(item.purl) ?? "download" when item.source_kind == "url"
  return "tag " + (item.version ?? "latest") when item.source_kind == "image"
  if let version = item.version { return "ref " + version }
  item.source_kind
}

pure source_lines(data: graph.Graph, forks: Set[Str], entries: List[Any]) -> List[ui.Line] {
  var values: List[model.Instance] = []
  for raw in entries {
    guard let id = raw.require(Str) else { continue }
    guard let item = data.instances.get(id) else { continue }
    let owners = data.instance_repositories.get(id) ?? set.empty()
    continue when ! forks.is_empty() and [name for name in owners if name not in forks].is_empty()
    values += [item]
  }

  values = values |> sort-by(instance_order) |> collect()
  let result: List[ui.Line] = collect {
    for item in values {
      let component = data.components.get(item.component)
      let name = if let Ok(value) = component { value.display_name } else { item.component }
      let version = if item.version == null { "" } else { "@" + item.version }
      let repositories = [repository for repository in data.instance_repositories.get(item.id) ?? set.empty() if repository not in forks]
        |> sort-by(casefold.fold)
        |> collect()
      let source = risk_source(item)
      var detail = ui.escape(source)
      if ! repositories.is_empty() { detail = ui.join([detail, security.repository_names(repositories)], " · ") }
      yield ui.Line(primary: links.package_link(item.purl, "", name + version), detail:, badge: ui.blank, tip: source)
    }
  }
  result
}

pure lock_lines(forks: Set[Str], entries: List[Any]) -> List[ui.Line] {
  var locks: List[Lock] = []
  for raw in entries {
    guard let row = raw.require(Object) else { continue }
    guard let name = field(row, "repository").require(Str) else { continue }
    continue when name in forks
    locks += [Lock(repository: name, path: string(field(row, "path")), message: string(field(row, "message")))]
  }

  locks = locks |> sort-by(lock_order) |> collect()
  [ui.Line(
    primary: ui.html(
      "<a href=\"repos/{}/index.html\">{}</a>",
      [ui.escape(row.repository), ui.escape(security.short_repository(row.repository))],
    ),
    detail: ui.escape(if row.path == "" { row.message } else { row.path }),
    badge: ui.blank,
    tip: row.repository,
  ) for row in locks]
}

pure risk_row(title: Str, note: Str, lines: List[ui.Line]) -> ui.Html {
  let rendered = [
    ui.html("<li data-item>{} <span class=\"line-detail\">{}</span></li>", [line.primary, line.detail])
    for line in lines
  ]
  let list = ui.html("<ul class=\"plain-list\">{}</ul>", [ui.join(rendered)])
  let body = if lines.len() > 25 { ui.scope(list, limit: 25, total: lines.len()) } else { list }
  ui.html(
    "<li class=\"change-repo\"><div><h3 class=\"row-title\">{}&nbsp;·&nbsp;{}</h3><div class=\"note\">{}</div></div><div>{}</div></li>",
    [ui.escape(title), ui.escape(f"{lines.len()}"), ui.escape(note), body],
  )
}

## Render the source risk section from analysis output, excluding fork-only findings.
export pure section(data: graph.Graph, forks: Set[Str], report: Object) -> ui.Html {
  let details = table(field(table(field(report, "source_risk")), "details"))
  var count = 0
  let cards: List[ui.Html] = collect {
    for category in categories {
      let entries = field(details, category.id).require(List[Any]) ?? []
      let lines = if category.id == "missing_locks" {
        lock_lines(forks, entries)
      } else {
        source_lines(data, forks, entries)
      }
      continue when lines.is_empty()
      count += lines.len()
      yield risk_row(category.title, category.note, lines)
    }
  }
  if cards.is_empty() { return ui.panel("Source risk", ui.empty_state("No source risk"), flush: true) }
  let noun = if count == 1 { "source" } else { "sources" }
  let body = ui.html("<ul class=\"change-list\">{}</ul>", [ui.join(cards)])
  let meta = ui.escape(f"{count} {noun} that can change without a new commit")
  ui.panel("Source risk", body, meta:, flush: true)
}
