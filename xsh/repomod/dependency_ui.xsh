##! Shared dependency dashboard markup, geometry and safe JavaScript data.

## Visual tone for a status.
export enum Tone { ToneOk, ToneWarn, ToneBad, ToneNeutral }

## Color and ecosystem markers.
export enum Mark {
    MarkAccent,
    MarkGhost,
    MarkOk,
    MarkWarn,
    MarkBad,
    MarkUnknown,
    MarkNpm,
    MarkCargo,
    MarkPypi,
    MarkGo,
    MarkOther,
    MarkSky,
    MarkPurple,
}

## One segment in a breakdown bar.
export type Segment = {label: Str, value: Int, mark: Mark}

## One labelled breakdown bar; embedded markup fields are trusted fragments.
export type Bar = {label: Str, parts: List[Segment], note: Str, tip: Str, tail: Str, href: Str, value: Str}

## One row in a compact list.
export type Line = {primary: Str, detail: Str, badge: Str, tip: Str}

## One status strip tile.
export type Tile = {value: Str, label: Str, note: Str, href: Str, tone: Tone?}

## Table column display options.
export type Column = {label: Str, numeric: Bool, wrap: Bool, mono: Bool}

## A sidebar navigation link.
export type NavLink = {page: Str, label: Str, count: Int?}

## A sidebar navigation group.
export type NavGroup = {label: Str, links: List[NavLink], heading: Bool}

## A layout rectangle.
export type Rect = {x: Float, y: Float, w: Float, h: Float}

## One linked treemap cell.
export type Cell = {label: Str, value: Int, href: Str, tip: Str, classes: Str}

## A treemap group; children are Cell or Block values.
export type Block = {label: Str, tip: Str, children: List[Any]}

const search_icon = r"""<svg class="ui-icon" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" aria-hidden="true"><path d="M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Z"/><path d="m15.2 15.2 4.3 4.3"/></svg>"""
const tier_filter = "<div class=\"tier-filter\" id=\"tier-filter\" role=\"group\" aria-label=\"Filter by tier\" hidden><span>Tier</span><button type=\"button\" data-tier=\"1\" aria-pressed=\"true\">1</button><button type=\"button\" data-tier=\"2\" aria-pressed=\"true\">2</button><button type=\"button\" data-tier=\"3\" aria-pressed=\"false\">3</button><button type=\"button\" data-tier=\"4\" aria-pressed=\"false\">4</button><button type=\"button\" data-tier-reset>Reset to 1 and 2</button><span class=\"note\" id=\"tier-note\" role=\"status\" hidden></span></div>"

pure tone_name(tone: Tone) -> Str {
  match tone {
    ToneOk => "ok"
    ToneWarn => "warn"
    ToneBad => "bad"
    ToneNeutral => "neutral"
  }
}

## The CSS class suffix of a mark.
export pure mark_name(mark: Mark) -> Str {
  match mark {
    MarkAccent => "accent"
    MarkGhost => "ghost"
    MarkOk => "ok"
    MarkWarn => "warn"
    MarkBad => "bad"
    MarkUnknown => "unknown"
    MarkNpm => "npm"
    MarkCargo => "cargo"
    MarkPypi => "pypi"
    MarkGo => "go"
    MarkOther => "other"
    MarkSky => "sky"
    MarkPurple => "purple"
  }
}

## Escape text for HTML text or a quoted attribute.
export pure escape(value: Str) -> Str {
  value.replace("&", with: "&amp;").replace("<", with: "&lt;").replace(">", with: "&gt;").replace("\"", with: "&quot;").replace(
    "'",
    with: "&#x27;",
  )
}

## Render a badge, optionally with a status dot.
export pure badge(label: Str, tone: Tone = .ToneNeutral, dot = false, running = false) -> Str {
  let cls = if running { "ui-badge-dot dot-running" } else { "ui-badge-dot" }
  let icon = if dot { f"<span class=\"{cls}\" aria-hidden=\"true\"></span>" } else { "" }
  f"<span class=\"ui-badge ui-badge-{tone_name(tone)}\">{icon}{escape(label)}</span>"
}

## Render a plain status label with a colored dot.
export pure state(label: Str, tone: Tone, running = false) -> Str {
  let cls = if running { "ui-badge-dot dot-running" } else { "ui-badge-dot" }
  f"<span class=\"state state-{tone_name(tone)}\"><span class=\"{cls}\" aria-hidden=\"true\"></span>{escape(label)}</span>"
}

## Wrap trusted inline markup as a note.
export pure note(content: Str) -> Str { f"<span class=\"cell-note\">{content}</span>" }

## Render a page heading and optional trusted subtitle.
export pure page_header(title: Str, subtitle = "") -> Str {
  let below = if subtitle == "" { "" } else { f"<p class=\"page-sub\">{subtitle}</p>" }
  f"<header class=\"ui-page-header\"><h1>{escape(title)}</h1></header>{below}"
}

## Render linked status tiles.
export pure status_strip(tiles: List[Tile]) -> Str {
  var cells = ""
  for tile in tiles {
    let variant = if let tone = tile.tone { " tile-" + tone_name(tone) } else { "" }
    cells += f"<a class=\"tile{variant}\" href=\"{escape(tile.href)}\"><span class=\"tile-label\">{escape(tile.label)}</span><span class=\"tile-value\">{escape(tile.value)}</span><span class=\"tile-note\">{escape(tile.note)}</span></a>"
  }

  f"<div class=\"status-strip\" style=\"--cells:{tiles.len()}\">{cells}</div>"
}

pure panel_head(title: Str, meta: Str) -> Str {
  let below = if meta == "" { "" } else { f"<div class=\"ui-panel-meta\">{meta}</div>" }
  f"<div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>{escape(title)}</h2></div>{below}</div>"
}

pure body_class(flush: Bool) -> Str { if flush { "ui-panel-body ui-panel-flush" } else { "ui-panel-body" } }

## Wrap trusted body and metadata markup in a panel.
export pure panel(title: Str, body: Str, meta = "", panel_id: Str? = null, flush = false) -> Str {
  let id = if let value = panel_id { f" id=\"{escape(value)}\"" } else { "" }
  f"<section class=\"ui-panel\"{id}>{panel_head(title, meta)}<div class=\"{body_class(flush)}\">{body}</div></section>"
}

## Render a panel initially collapsed.
export pure collapsed_panel(title: Str, body: Str, meta = "", panel_id: Str? = null, flush = false) -> Str {
  let id = if let value = panel_id { f" id=\"{escape(value)}\"" } else { "" }
  f"<details class=\"ui-panel collapsed-panel\"{id}><summary>{panel_head(title, meta)}</summary><div class=\"{body_class(flush)}\">{body}</div></details>"
}

## Render a group around trusted body markup.
export pure group_section(title: Str, body: Str, count: Int? = null, note = "", group_id: Str? = null) -> Str {
  let id = if let value = group_id { f" id=\"{escape(value)}\"" } else { "" }
  let number = if let value = count { f"<span class=\"group-count\">{value}</span>" } else { "" }
  let below = if note == "" { "" } else { f"<span class=\"group-note\">{escape(note)}</span>" }
  f"<section class=\"group\" data-group{id}><header class=\"group-head\"><h2>{escape(title)}</h2>{number}{below}</header>{body}</section>"
}

## A breadcrumb entry.
export type Breadcrumb = {label: Str, href: Str}

## Render a breadcrumb trail.
export pure breadcrumbs(ancestors: List[Breadcrumb], current: Str) -> Str {
  var items = ""
  for item in ancestors {
    items += f"<li><a href=\"{escape(item.href)}\">{escape(item.label)}</a><span class=\"ui-breadcrumb-separator\" aria-hidden=\"true\">/</span></li>"
  }

  f"<nav class=\"ui-breadcrumbs\" aria-label=\"Breadcrumb\"><ol>{items}<li><span aria-current=\"page\">{escape(current)}</span></li></ol></nav>"
}

## Render trusted cards in a grid.
export pure card_grid(cards: List[Str], wide = false) -> Str {
  let variant = if wide { " card-grid-wide" } else { "" }
  f"<div class=\"ui-dashboard-grid ui-dashboard-grid-fill card-grid{variant}\">{cards.join("")}</div>"
}

## Render a card with trusted title, body and metadata fragments.
export pure card(title: Str, body: Str, meta = "", card_id: Str? = null, href: Str? = null) -> Str {
  let id = if let value = card_id { f" id=\"{escape(value)}\"" } else { "" }
  let target = if let value = href { f" data-row data-href=\"{escape(value)}\"" } else { "" }
  let below = if meta == "" { "" } else { f"<div class=\"ui-panel-meta\">{meta}</div>" }
  f"<section class=\"ui-panel card\" data-item{id}{target}><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h3>{title}</h3></div>{below}</div><div class=\"ui-panel-body\">{body}</div></section>"
}

## One legend label and color.
export type LegendItem = {label: Str, mark: Mark}

## Render a color legend.
export pure legend(items: List[LegendItem], caption = "") -> Str {
  var output = ""
  for item in items {
    output += f"<li><span class=\"ui-breakdown-key mark-{mark_name(item.mark)}\"></span>{escape(item.label)}</li>"
  }

  let text = if caption == "" { "" } else { f"<span class=\"legend-note\">{escape(caption)}</span>" }
  f"<div class=\"legend\"><ul class=\"ui-breakdown-legend\">{output}</ul>{text}</div>"
}

pure fill(parts: List[Segment], width: Str, variant: Str) -> Str {
  var spans = ""
  let summaries: List[Str] = collect {
    for item in parts {
      continue when item.value <= 0
      yield f"{item.label} {item.value}"
      spans += f"<span class=\"seg mark-{mark_name(item.mark)}\" style=\"flex-grow:{item.value}\" data-tip=\"{escape(item.label)}: {item.value}\"></span>"
    }
  }
  f"<div class=\"fill fill-{variant}\" style=\"width:{width}\" role=\"img\" aria-label=\"{escape(summaries.join(", "))}\">{spans}</div>"
}

pure total(parts: List[Segment]) -> Int {
  var count = 0
  for item in parts { count += item.value }
  count
}

pure percent(value: Int, scale: Int) -> Float {
  guard scale > 0 else { return 0.0 }
  let width = value.float() / scale.float() * 100.0
  if width > 100.0 { 100.0 } else { width }
}

## Render a segmented track against a shared scale.
export pure segments(parts: List[Segment], scale: Int) -> Str {
  let width = percent(total(parts), scale).format_number("f", precision: 1) ?? "0.0"
  f"<div class=\"track\">{fill(parts, width + "%", "thin")}</div>"
}

pure bar_row(bar: Bar, scale: Int?) -> Str {
  let count = total(bar.parts)
  let width = if let maximum = scale { percent(count, maximum) } else if count != 0 { 100.0 } else { 0.0 }
  let note_markup = if bar.note == "" { "" } else { f"<span class=\"bar-note\">{bar.note}</span>" }
  let hint = if bar.tip == "" { "" } else { f" data-tip=\"{escape(bar.tip)}\"" }
  let tail = if bar.tail == "" { "" } else { f"<div class=\"bar-tail\">{bar.tail}</div>" }
  let fraction = (width / 100.0).format_number("f", precision: 3) ?? "0.000"
  let value = if bar.value == "" { f"{count}" } else { escape(bar.value) }
  let content = f"<div class=\"bar-label\"><span>{bar.label}</span>{note_markup}</div><div class=\"bar-cell\">{fill(bar.parts, f"calc((100% - 3em) * {fraction})", "bar")}<span class=\"bar-value\">{value}</span></div>{tail}"
  if bar.href != "" {
    return f"<li data-item{hint}><a class=\"bar-row bar-link\" href=\"{escape(bar.href)}\">{content}</a></li>"
  }

  f"<li class=\"bar-row\" data-item{hint}>{content}</li>"
}

## Render a list of breakdown bars.
export pure bar_list(bars: List[Bar], scale: Int?, label: Str) -> Str {
  let rows = [bar_row(item, scale) for item in bars].join("")
  f"<ul class=\"bar-list\" aria-label=\"{escape(label)}\">{rows}</ul>"
}

## Render compact rows whose primary, detail and badge fields are trusted markup.
export pure lines(items: List[Line]) -> Str {
  var rendered = ""
  for item in items {
    let hint = if item.tip == "" { "" } else { f" data-tip=\"{escape(item.tip)}\"" }
    rendered += f"<li data-item{hint}><span>{item.primary}</span>{item.badge}<span class=\"line-detail\">{item.detail}</span></li>"
  }

  f"<ul class=\"lines\">{rendered}</ul>"
}

## Wrap trusted filter chip markup.
export pure chip_links(chips: List[Str]) -> Str { f"<div class=\"ui-filter-chips\">{chips.join("")}</div>" }

## Render a filter link.
export pure chip_link(label: Str, href: Str, count: Int, tip = "") -> Str {
  let number = if count != 0 { f"<span class=\"chip-count\">{count}</span>" } else { "" }
  let hint = if tip == "" { "" } else { f" data-tip=\"{escape(tip)}\"" }
  f"<a class=\"ui-filter-chip chip\" data-item href=\"{escape(href)}\"{hint}>{escape(label)}{number}</a>"
}

pure toolbar(search: Str?) -> Str {
  guard let text = search else { return "" }
  f"<div class=\"ui-table-toolbar\"><div></div><label class=\"ui-search\"><span class=\"ui-sr-only\">Filter</span>{search_icon}<input type=\"search\" data-table-search placeholder=\"{escape(text)}\"></label></div>"
}

## Render a searchable or limited scope around trusted content.
export pure scope(content: Str, search: Str? = null, limit: Int? = null, total = 0) -> Str {
  let limited = if let maximum = limit { total > maximum } else { false }
  let attributes = if limited { f" data-limit=\"{limit ?? 0}\"" } else { "" }
  let more = if limited { "<button type=\"button\" class=\"list-more\" data-more hidden></button>" } else { "" }
  f"<div class=\"scope\" data-table-scope{attributes}>{toolbar(search)}{content}<div class=\"ui-empty-state\" data-empty hidden><p class=\"ui-empty-detail\">Nothing matches this view.</p></div>{more}</div>"
}

pure cell_class(column: Column) -> Str {
  let names: List[Str] = collect {
    yield "numeric" when column.numeric
    yield "wrap" when column.wrap
    yield "mono" when column.mono
  }
  if names.is_empty() { "" } else { f" class=\"{names.join(" ")}\"" }
}

## Render a static table; each cell is trusted markup.
export pure static_table(columns: List[Column], rows: List[List[Str]], label: Str) -> Result[Str, Error] {
  var head = ""
  for col in columns { head += f"<th scope=\"col\"{cell_class(col)}>{escape(col.label)}</th>" }
  var body = ""
  for row in rows {
    fail "table row does not match column count" when row.len() != columns.len()
    body += "<tr data-item>"
    for index in range(columns.len()) { body += f"<td{cell_class(columns[index])}>{row[index]}</td>" }
    body += "</tr>"
  }

  Ok(
    f"<div class=\"ui-data-table-scroll\" role=\"region\" aria-label=\"{escape(label)}\" tabindex=\"0\"><table class=\"ui-data-table\"><thead><tr>{head}</tr></thead><tbody>{body}</tbody></table></div>",
  )
}

## Render an empty state with a trusted optional detail fragment.
export pure empty_state(title: Str, detail = "") -> Str {
  let below = if detail == "" { "" } else { f"<p class=\"ui-empty-detail\">{detail}</p>" }
  f"<div class=\"ui-empty-state\"><div class=\"ui-empty-body\"><div class=\"ui-empty-text\"><p class=\"ui-empty-title\">{escape(title)}</p>{below}</div></div></div>"
}

## Render trusted notice markup with an optional tone.
export pure notice(content: Str, tone: Tone? = null) -> Str {
  let variant = if let value = tone {
    if value == .ToneNeutral { "" } else { " ui-notice-" + tone_name(value) }
  } else {
    ""
  }
  f"<div class=\"ui-notice{variant}\"><div>{content}</div></div>"
}

## Render a button that copies a value.
export pure copy_button(value: Str) -> Str {
  f"<button type=\"button\" class=\"ui-btn ui-btn-small copy\" data-copy=\"{escape(value)}\">copy</button>"
}

pure nav_link(link: NavLink, prefix: Str, active: Str) -> Str {
  let current = if link.page == active { " aria-current=\"page\"" } else { "" }
  let count = if let value = link.count {
    if value > 0 { f"<span class=\"nav-count\">{value}</span>" } else { "" }
  } else {
    ""
  }
  f"<a href=\"{prefix}{link.page}.html\"{current}>{escape(link.label)}{count}</a>"
}

pure nav_group(section: NavGroup, index: Int, prefix: Str, active: Str) -> Str {
  let links = [nav_link(link, prefix, active) for link in section.links].join("")
  if ! section.heading { return f"<nav class=\"ui-side-nav\" aria-label=\"{escape(section.label)}\">{links}</nav>" }
  let id = f"ui-side-group-{index}"
  f"<nav class=\"ui-side-nav\" aria-labelledby=\"{id}\"><span class=\"ui-side-group\" id=\"{id}\">{escape(section.label)}</span>{links}</nav>"
}

## Render the dashboard page shell around trusted body markup.
export pure shell(
  title: Str,
  page_id: Str,
  active: Str,
  prefix: Str,
  navigation: List[NavGroup],
  body: Str,
  search = true,
  tiers = false,
  stylesheets: List[Str] = [],
) -> Str {
  var groups = ""
  for index in range(navigation.len()) { groups += nav_group(navigation[index], index, prefix, active) }
  var sheets = ""
  for href in stylesheets { sheets += f"<link rel=\"stylesheet\" href=\"{escape(href)}\">\n" }
  let script = if search { f"<script src=\"{prefix}assets/search.js\"></script>\n" } else { "" }
  let search_markup = if search {
    f"<div class=\"page-search\"><label class=\"ui-search\"><span class=\"ui-sr-only\">Search the fleet</span>{search_icon}<input id=\"search\" type=\"search\" placeholder=\"Search the fleet  /\" autocomplete=\"off\"></label><div id=\"search-results\"></div></div>"
  } else {
    ""
  }
  let filter = if tiers { tier_filter } else { "" }
  "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
    + f"<title>{escape(title)} · Laputa fleet</title>\n<link rel=\"stylesheet\" href=\"{prefix}assets/ui-dashboard/styles.css\">\n<link rel=\"stylesheet\" href=\"{prefix}assets/ui-dashboard/layout.css\">\n<link rel=\"stylesheet\" href=\"{prefix}assets/ui-dashboard/data.css\">\n<link rel=\"stylesheet\" href=\"{prefix}assets/app.css\">\n{sheets}</head>\n<body data-page=\"{escape(page_id)}\" data-prefix=\"{prefix}\">\n<div class=\"ui-shell\">\n<aside class=\"ui-side\"><div class=\"ui-side-top\"><a class=\"ui-side-brand\" href=\"{prefix}index.html\">Laputa fleet</a></div><div class=\"ui-side-body\">{groups}</div></aside>\n<main class=\"ui-main\" id=\"main\" tabindex=\"-1\"><div class=\"page ui-page-section\">{search_markup}{filter}{body}</div></main>\n</div>\n<script src=\"{prefix}assets/fleet.js\"></script>\n{script}<script src=\"{prefix}assets/app.js\"></script>\n</body>\n</html>\n"
}

pure float_json(value: Float) -> Result[Str, Error] {
  guard value == value else { return Ok("NaN") }
  let infinity = "inf" as Float
  return Ok("Infinity") when value == infinity
  return Ok("-Infinity") when value == -infinity
  let rendered = codec.encode("json", value)?
  if "e" in rendered {
    let parts = rendered.split("e")
    let exp = parts[1]
    let sign = if exp.starts_with("-") { "-" } else { "+" }
    let digits = if exp.starts_with("-") or exp.starts_with("+") { exp[1..] } else { exp }
    let padded = if digits.byte_len() < 2 { "0" + digits } else { digits }
    return Ok(parts[0] + "e" + sign + padded)
  }

  let negative = rendered.starts_with("-")
  let unsigned = if negative { rendered[1..] } else { rendered }
  if unsigned.starts_with("0.0000") and unsigned != "0.0000" {
    let fraction = unsigned[2..]
    let trimmed = rx"^0+".replace(fraction, with: "")
    if trimmed != "" {
      let zeros = fraction.count_chars() - trimmed.count_chars()
      let exponent = zeros + 1
      let sign = if negative { "-" } else { "" }
      let mantissa = if trimmed.count_chars() == 1 { trimmed } else { trimmed[..1] + "." + trimmed[1..] }
      let exp = if exponent < 10 { f"0{exponent}" } else { f"{exponent}" }
      return Ok(sign + mantissa + "e-" + exp)
    }
  }

  Ok(rendered)
}

type Leaf = Union[Str, Int]?

pure compact_json(value: Any) -> Result[Str, Error] {
  return codec.encode("json", value) when value.require(Leaf) is Ok(_) or value.require(List[Leaf]) is Ok(_)
  if let Ok(fields) = value.require(Map[Str, Any]) {
    var items: List[Str] = [codec.encode("json", key)? + ":" + compact_json(item)? for {key, value: item} in fields]
    return Ok("{" + items.join(",") + "}")
  }

  if let Ok(values) = value.require(List[Any]) {
    var items: List[Str] = [compact_json(item)? for item in values]
    return Ok("[" + items.join(",") + "]")
  }

  if let Ok(number) = value.require(Float) { return float_json(number) }
  codec.encode("json", value)
}

## Encode compact sorted JSON safely inside a script element.
export pure dump_js(value: Any) -> Result[Str, Error] {
  let text = compact_json(value)?
  Ok(
    text.replace("<", with: "\\u003c")
      .replace(">", with: "\\u003e")
      .replace("&", with: "\\u0026")
      .replace("\u{2028}", with: "\\u2028")
      .replace("\u{2029}", with: "\\u2029"),
  )
}

pure min_float(a: Float, b: Float) -> Float { if a < b { a } else { b } }

pure max_float(a: Float, b: Float) -> Float { if a > b { a } else { b } }

pure worst(row: List[Float], side: Float) -> Float {
  var sum = 0.0
  var smallest = row[0]
  var largest = row[0]
  for value in row {
    sum += value
    smallest = min_float(smallest, value)
    largest = max_float(largest, value)
  }

  max_float(largest * side * side / (sum * sum), sum * sum / (side * side * smallest))
}

## Lay out positive values in input order within a rectangle.
export pure squarify(values: List[Float], box: Rect) -> Result[List[Rect], Error] {
  for value in values { fail "treemap values must be positive" when value <= 0.0 }
  if values.is_empty() or box.w <= 0.0 or box.h <= 0.0 {
    return Ok([{x: box.x, y: box.y, w: 0.0, h: 0.0} for _ in values])
  }

  var sum = 0.0
  for value in values { sum += value }
  let scale = box.w * box.h / sum
  let areas = [value * scale for value in values]
  var x = box.x
  var y = box.y
  var w = box.w
  var h = box.h
  var start = 0
  let result: List[Rect] = collect {
    while start < areas.len() {
      let side = min_float(w, h)
      var end = start + 1
      while end < areas.len() and worst(areas[start..end + 1], side) <= worst(areas[start..end], side) { end += 1 }
      var span = 0.0
      for area in areas[start..end] { span += area }
      if w >= h {
        let width = span / h
        var offset = y
        for area in areas[start..end] {
          let height = area / width
          yield {x, y: offset, w: width, h: height}
          offset += height
        }

        x += width
        w = max_float(0.0, w - width)
      } else {
        let height = span / w
        var offset = x
        for area in areas[start..end] {
          let width = area / height
          yield {x: offset, y, w: width, h: height}
          offset += width
        }

        y += height
        h = max_float(0.0, h - height)
      }

      start = end
    }
  }
  Ok(result)
}

pure node_value(node: Any) -> Result[Int, Error] {
  if let Ok(cell) = node.require(Cell) { return Ok(cell.value) }
  if let Ok(block) = node.require(Block) {
    var sum = 0
    for child in block.children { sum += node_value(child)? }
    return Ok(sum)
  }

  fail "treemap node must be a Cell or Block"
}

type Positioned = {node: Any, rect: Rect}

type Weighted = {node: Any, value: Int}

pure layout(nodes: List[Any], box: Rect) -> Result[List[Positioned], Error] {
  var ordered: List[Weighted] = []
  for node in nodes {
    let value = node_value(node)?
    continue when value <= 0
    let item: Weighted = Weighted(node:, value:)
    var index = 0
    while index < ordered.len() and ordered[index].value >= value { index += 1 }
    ordered = [@ordered[..index], item, @ordered[index..]]
  }

  let rectangles = squarify([item.value.float() for item in ordered], box)?
  var output: List[Positioned] = [
    {node: ordered[index].node, rect: rectangles[index]}
    for index in range(ordered.len())
  ]
  Ok(output)
}

pure fixed(value: Float) -> Str { value.format_number("f", precision: 1) ?? "0.0" }

pure treemap_node(node: Any, rect: Rect, depth: Int) -> Result[Str, Error] {
  let frame = f"x=\"{fixed(rect.x)}\" y=\"{fixed(rect.y)}\" width=\"{fixed(rect.w)}\" height=\"{fixed(rect.h)}\""
  if let Ok(cell) = node.require(Cell) {
    let text = if rect.w >= cell.label.count_chars().float() * 6.2 + 6.0 and rect.h >= 15.0 {
      f"<text x=\"{fixed(rect.x + 3.0)}\" y=\"{fixed(rect.y + 12.0)}\">{escape(cell.label)}</text>"
    } else {
      ""
    }
    return Ok(
      f"<a href=\"{escape(cell.href)}\" data-tip=\"{escape(cell.tip)}\"><rect class=\"tm-cell {escape(cell.classes)}\" {frame}/>{text}</a>",
    )
  }

  guard let block = node.require(Block) else { fail "treemap node must be a Cell or Block" }
  let heading = if depth == 0 { 16.0 } else { 13.0 }
  let labelled = rect.w >= block.label.count_chars().float() * 6.2 + 8.0 and rect.h >= heading * 3.0
  let top = if labelled { heading } else { 0.0 }
  let inner: Rect = Rect(
    x: rect.x + 1.0,
    y: rect.y + top + 1.0,
    w: max_float(0.0, rect.w - 2.0),
    h: max_float(0.0, rect.h - top - 2.0),
  )
  let title = if labelled {
    f"<text class=\"tm-heading-{depth}\" x=\"{fixed(rect.x + 4.0)}\" y=\"{fixed(rect.y + heading - 4.0)}\">{escape(block.label)}</text>"
  } else {
    ""
  }
  var children = ""
  for child in layout(block.children, inner)? { children += treemap_node(child.node, child.rect, depth + 1)? }
  Ok(f"<g data-tip=\"{escape(block.tip)}\"><rect class=\"tm-block tm-block-{depth}\" {frame}/>{title}{children}</g>")
}

## Render nested treemap blocks, escaping labels, targets and attributes.
export pure treemap(blocks: List[Block], width: Int, height: Int, label: Str) -> Result[Str, Error] {
  let nodes: List[Any] = [item for item in blocks]
  var body = ""
  let box: Rect = Rect(x: 0.0, y: 0.0, w: width.float(), h: height.float())
  for item in layout(nodes, box)? { body += treemap_node(item.node, item.rect, 0)? }
  Ok(
    f"<svg class=\"treemap\" viewBox=\"0 0 {width} {height}\" role=\"img\" aria-label=\"{escape(label)}\"><defs><pattern id=\"tm-hatch\" width=\"6\" height=\"6\" patternUnits=\"userSpaceOnUse\" patternTransform=\"rotate(45)\"><rect class=\"tm-hatch-bg\" width=\"6\" height=\"6\"/><line class=\"tm-hatch-line\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"6\"/></pattern></defs>{body}</svg>",
  )
}
