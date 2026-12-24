##! Exact dashboard helper output and escaping.
use dependency_ui as ui

test exact_markup [error] {
  let seg: ui.Segment = ui.Segment("R<&", 2, .MarkWarn)
  let bar: ui.Bar = ui.Bar(
    label: ui.html("<b>label</b>"),
    parts: [seg],
    note: ui.html("<em>note</em>"),
    tip: "a\"&",
    tail: ui.html("<b>x</b>"),
    href: "/?a=1&b=2",
    value: "v<",
  )
  let tile: ui.Tile = ui.Tile(value: "4<", label: "A&", note: "n\"", href: "/?q=<", tone: .ToneBad)
  let col: ui.Column = ui.Column(label: "A<", numeric: true, wrap: true, mono: true)
  let line: ui.Line = ui.Line(
    primary: ui.html("<b>x</b>"),
    detail: ui.html("<i>d</i>"),
    badge: ui.html("<span>B</span>"),
    tip: "t\"&",
  )
  let nav: ui.NavGroup = ui.NavGroup("G<&", [{page: "pkg", label: "N<&", count: 3}], true)
  let cell: ui.Cell = ui.Cell(label: "item<&", value: 5, href: "/?a=1&b=2", tip: "tip\"", classes: "good<&")
  let block: ui.Block = ui.Block(label: "Group<&", tip: "tip\"", children: [cell])
  assert ui.escape("<>&\"'é").markup == "&lt;&gt;&amp;&quot;&#x27;é"
  assert ui.badge("<&", .ToneWarn, dot: true, running: true).markup == "<span class=\"ui-badge ui-badge-warn\"><span class=\"ui-badge-dot dot-running\" aria-hidden=\"true\"></span>&lt;&amp;</span>"
  assert ui.state("<&", .ToneBad, running: true).markup == "<span class=\"state state-bad\"><span class=\"ui-badge-dot dot-running\" aria-hidden=\"true\"></span>&lt;&amp;</span>"
  assert ui.note(ui.html("<b>x</b>")).markup == "<span class=\"cell-note\"><b>x</b></span>"
  assert ui.page_header("a<&", ui.html("<em>hi</em>")).markup == "<header class=\"ui-page-header\"><h1>a&lt;&amp;</h1></header><p class=\"page-sub\"><em>hi</em></p>"
  assert ui.status_strip([tile]).markup == "<div class=\"status-strip\" style=\"--cells:1\"><a class=\"tile tile-bad\" href=\"/?q=&lt;\"><span class=\"tile-label\">A&amp;</span><span class=\"tile-value\">4&lt;</span><span class=\"tile-note\">n&quot;</span></a></div>"
  assert ui.panel("<a>", ui.html("<b>x</b>"), meta: ui.html("<i>m</i>"), panel_id: "a\"", flush: true).markup == "<section class=\"ui-panel\" id=\"a&quot;\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>&lt;a&gt;</h2></div><div class=\"ui-panel-meta\"><i>m</i></div></div><div class=\"ui-panel-body ui-panel-flush\"><b>x</b></div></section>"
  assert ui.collapsed_panel("A", ui.escape("B"), panel_id: "a&").markup == "<details class=\"ui-panel collapsed-panel\" id=\"a&amp;\"><summary><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>A</h2></div></div></summary><div class=\"ui-panel-body\">B</div></details>"
  assert ui.group_section("A<", ui.html("<b>x</b>"), count: 0, note: "&", group_id: "a\"").markup == "<section class=\"group\" data-group id=\"a&quot;\"><header class=\"group-head\"><h2>A&lt;</h2><span class=\"group-count\">0</span><span class=\"group-note\">&amp;</span></header><b>x</b></section>"
  assert ui.breadcrumbs([{label: "A<", href: "/?x=&"}], "B>").markup == "<nav class=\"ui-breadcrumbs\" aria-label=\"Breadcrumb\"><ol><li><a href=\"/?x=&amp;\">A&lt;</a><span class=\"ui-breadcrumb-separator\" aria-hidden=\"true\">/</span></li><li><span aria-current=\"page\">B&gt;</span></li></ol></nav>"
  assert ui.card_grid([ui.html("<a>")], wide: true).markup == "<div class=\"ui-dashboard-grid ui-dashboard-grid-fill card-grid card-grid-wide\"><a></div>"
  assert ui.card(ui.html("<b>x</b>"), ui.escape("body"), meta: ui.html("<i>m</i>"), card_id: "&", href: "\"").markup == "<section class=\"ui-panel card\" data-item id=\"&amp;\" data-row data-href=\"&quot;\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h3><b>x</b></h3></div><div class=\"ui-panel-meta\"><i>m</i></div></div><div class=\"ui-panel-body\">body</div></section>"
  assert ui.legend([{label: "A<&", mark: .MarkCargo}], "C&").markup == "<div class=\"legend\"><ul class=\"ui-breakdown-legend\"><li><span class=\"ui-breakdown-key mark-cargo\"></span>A&lt;&amp;</li></ul><span class=\"legend-note\">C&amp;</span></div>"
  assert ui.segments([seg], 3).markup == "<div class=\"track\"><div class=\"fill fill-thin\" style=\"width:66.7%\" role=\"img\" aria-label=\"R&lt;&amp; 2\"><span class=\"seg mark-warn\" style=\"flex-grow:2\" data-tip=\"R&lt;&amp;: 2\"></span></div></div>"
  assert ui.bar_list([bar], 3, "a<&").markup == "<ul class=\"bar-list\" aria-label=\"a&lt;&amp;\"><li data-item data-tip=\"a&quot;&amp;\"><a class=\"bar-row bar-link\" href=\"/?a=1&amp;b=2\"><div class=\"bar-label\"><span><b>label</b></span><span class=\"bar-note\"><em>note</em></span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.667)\" role=\"img\" aria-label=\"R&lt;&amp; 2\"><span class=\"seg mark-warn\" style=\"flex-grow:2\" data-tip=\"R&lt;&amp;: 2\"></span></div><span class=\"bar-value\">v&lt;</span></div><div class=\"bar-tail\"><b>x</b></div></a></li></ul>"
  assert ui.bar_list([bar], null, "a<&").markup == "<ul class=\"bar-list\" aria-label=\"a&lt;&amp;\"><li data-item data-tip=\"a&quot;&amp;\"><a class=\"bar-row bar-link\" href=\"/?a=1&amp;b=2\"><div class=\"bar-label\"><span><b>label</b></span><span class=\"bar-note\"><em>note</em></span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"R&lt;&amp; 2\"><span class=\"seg mark-warn\" style=\"flex-grow:2\" data-tip=\"R&lt;&amp;: 2\"></span></div><span class=\"bar-value\">v&lt;</span></div><div class=\"bar-tail\"><b>x</b></div></a></li></ul>"
  assert ui.lines([line]).markup == "<ul class=\"lines\"><li data-item data-tip=\"t&quot;&amp;\"><span><b>x</b></span><span>B</span><span class=\"line-detail\"><i>d</i></span></li></ul>"
  assert ui.chip_links([ui.html("<a>x</a>")]).markup == "<div class=\"ui-filter-chips\"><a>x</a></div>"
  assert ui.chip_link("<&", "?a=&", 2, tip: "\"").markup == "<a class=\"ui-filter-chip chip\" data-item href=\"?a=&amp;\" data-tip=\"&quot;\">&lt;&amp;<span class=\"chip-count\">2</span></a>"
  assert ui.scope(ui.html("<table></table>"), search: "a\"", limit: 2, total: 3).markup == "<div class=\"scope\" data-table-scope data-limit=\"2\"><div class=\"ui-table-toolbar\"><div></div><label class=\"ui-search\"><span class=\"ui-sr-only\">Filter</span><svg class=\"ui-icon\" width=\"13\" height=\"13\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" aria-hidden=\"true\"><path d=\"M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Z\"/><path d=\"m15.2 15.2 4.3 4.3\"/></svg><input type=\"search\" data-table-search placeholder=\"a&quot;\"></label></div><table></table><div class=\"ui-empty-state\" data-empty hidden><p class=\"ui-empty-detail\">Nothing matches this view.</p></div><button type=\"button\" class=\"list-more\" data-more hidden></button></div>"
  assert ui.static_table([col], [[ui.html("<b>x</b>")]], "A&")?.markup == "<div class=\"ui-data-table-scroll\" role=\"region\" aria-label=\"A&amp;\" tabindex=\"0\"><table class=\"ui-data-table\"><thead><tr><th scope=\"col\" class=\"numeric wrap mono\">A&lt;</th></tr></thead><tbody><tr data-item><td class=\"numeric wrap mono\"><b>x</b></td></tr></tbody></table></div>"
  assert ui.empty_state("<&", ui.html("<b>detail</b>")).markup == "<div class=\"ui-empty-state\"><div class=\"ui-empty-body\"><div class=\"ui-empty-text\"><p class=\"ui-empty-title\">&lt;&amp;</p><p class=\"ui-empty-detail\"><b>detail</b></p></div></div></div>"
  assert ui.notice(ui.html("<b>x</b>"), .ToneWarn).markup == "<div class=\"ui-notice ui-notice-warn\"><div><b>x</b></div></div>"
  assert ui.copy_button("a\"&").markup == "<button type=\"button\" class=\"ui-btn ui-btn-small copy\" data-copy=\"a&quot;&amp;\">copy</button>"
  assert ui.shell("A<&", "id\"", "pkg", "../", [nav], ui.html("<main/>"), stylesheets: ["x&y"]) == "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>A&lt;&amp; · dependencies</title>\n<link rel=\"stylesheet\" href=\"../assets/ui-dashboard/styles.css\">\n<link rel=\"stylesheet\" href=\"../assets/ui-dashboard/layout.css\">\n<link rel=\"stylesheet\" href=\"../assets/ui-dashboard/data.css\">\n<link rel=\"stylesheet\" href=\"../assets/app.css\">\n<link rel=\"stylesheet\" href=\"x&amp;y\">\n</head>\n<body data-page=\"id&quot;\" data-prefix=\"../\">\n<div class=\"ui-shell\">\n<aside class=\"ui-side\"><div class=\"ui-side-top\"><a class=\"ui-side-brand\" href=\"../index.html\">Dependencies</a></div><div class=\"ui-side-body\"><nav class=\"ui-side-nav\" aria-labelledby=\"ui-side-group-0\"><span class=\"ui-side-group\" id=\"ui-side-group-0\">G&lt;&amp;</span><a href=\"../pkg.html\" aria-current=\"page\">N&lt;&amp;<span class=\"nav-count\">3</span></a></nav></div></aside>\n<main class=\"ui-main\" id=\"main\" tabindex=\"-1\"><div class=\"page ui-page-section\"><div class=\"page-search\"><label class=\"ui-search\"><span class=\"ui-sr-only\">Search packages</span><svg class=\"ui-icon\" width=\"13\" height=\"13\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" aria-hidden=\"true\"><path d=\"M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Z\"/><path d=\"m15.2 15.2 4.3 4.3\"/></svg><input id=\"search\" type=\"search\" placeholder=\"Search packages  /\" autocomplete=\"off\"></label><div id=\"search-results\"></div></div><main/></div></main>\n</div>\n<script src=\"../assets/search.js\"></script>\n<script src=\"../assets/app.js\"></script>\n</body>\n</html>\n"
  assert ui.treemap([block], 300, 200, "a<&")?.markup == "<svg class=\"treemap\" viewBox=\"0 0 300 200\" role=\"img\" aria-label=\"a&lt;&amp;\"><defs><pattern id=\"tm-hatch\" width=\"6\" height=\"6\" patternUnits=\"userSpaceOnUse\" patternTransform=\"rotate(45)\"><rect class=\"tm-hatch-bg\" width=\"6\" height=\"6\"/><line class=\"tm-hatch-line\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"6\"/></pattern></defs><g data-tip=\"tip&quot;\"><rect class=\"tm-block tm-block-0\" x=\"0.0\" y=\"0.0\" width=\"300.0\" height=\"200.0\"/><text class=\"tm-heading-0\" x=\"4.0\" y=\"12.0\">Group&lt;&amp;</text><a href=\"/?a=1&amp;b=2\" data-tip=\"tip&quot;\"><rect class=\"tm-cell good&lt;&amp;\" x=\"1.0\" y=\"17.0\" width=\"298.0\" height=\"182.0\"/><text x=\"4.0\" y=\"29.0\">item&lt;&amp;</text></a></g></svg>"
  assert ui.dump_js({x: "</script>&é\u{2028}\u{2029}", a: [1, 2]})? == "{\"a\":[1,2],\"x\":\"\\u003c/script\\u003e\\u0026é\\u2028\\u2029\"}"
  assert ui.dump_js([0.00001, 0.000001, 1e20, -0.0])? == "[1e-05,1e-06,1e+20,-0.0]"
}

test templates_fill_only_with_markup [error] {
  let link = ui.html("<a href=\"{}\">{}</a>", [ui.escape("?a=\"&"), ui.join([ui.escape("<x>"), ui.escape("{}")], ", ")])
  assert link.markup == "<a href=\"?a=&quot;&amp;\">&lt;x&gt;, {}</a>"
  assert try { ui.html("{}{}", [ui.blank]) } is Err(_)
  assert try { ui.html("text", [ui.blank]) } is Err(_)
}

test treemap_geometry_and_refusals [error] {
  let values = [40.0, 25.0, 10.0, 10.0, 8.0, 4.0, 2.0, 1.0]
  let rects = ui.squarify(values, {x: 0.0, y: 0.0, w: 300.0, h: 200.0})?
  assert rects.len() == values.len()
  for i in range(rects.len()) {
    let a = rects[i]
    assert a.x >= -0.000001 and a.y >= -0.000001 and a.x + a.w <= 300.000001 and a.y + a.h <= 200.000001
    assert (a.w * a.h - values[i] * 600.0).abs() < 0.000001
    for j in range(i + 1, rects.len()) {
      let b = rects[j]
      let right = if a.x + a.w < b.x + b.w { a.x + a.w } else { b.x + b.w }
      let left = if a.x > b.x { a.x } else { b.x }
      let bottom = if a.y + a.h < b.y + b.h { a.y + a.h } else { b.y + b.h }
      let top = if a.y > b.y { a.y } else { b.y }
      assert right - left <= 0.000001 or bottom - top <= 0.000001
    }
  }

  assert ui.squarify([0.0], {x: 0.0, y: 0.0, w: 5.0, h: 5.0}) is Err(_)
  let empty = ui.squarify([1.0], {x: 3.0, y: 4.0, w: 0.0, h: 5.0})?
  assert empty == [{x: 3.0, y: 4.0, w: 0.0, h: 0.0}]
  assert ui.static_table([{label: "x", numeric: false, wrap: false, mono: false}], [[]], "table") is Err(_)
}

test float_json_spelling [error] {
  assert ui.dump_js(83961636424.58496)? == "83961636424.58496"
  assert ui.dump_js(-6.896690680572044e-13)? == "-6.896690680572044e-13"
  assert ui.dump_js(7.397567324084235e+19)? == "7.397567324084235e+19"
  assert ui.dump_js(-8.371329008876215e-13)? == "-8.371329008876215e-13"
  assert ui.dump_js(-72284.03122748013)? == "-72284.03122748013"
  assert ui.dump_js(-4.7374240434638805e-17)? == "-4.7374240434638805e-17"
  assert ui.dump_js(8.760388316198505e-17)? == "8.760388316198505e-17"
  assert ui.dump_js(-2770398619251.784)? == "-2770398619251.784"
  assert ui.dump_js(2.084682511865074e-09)? == "2.084682511865074e-09"
  assert ui.dump_js(-7.356830184939268e-11)? == "-7.356830184939268e-11"
  assert ui.dump_js(621627339916779.0)? == "621627339916779.0"
  assert ui.dump_js(-0.00023847226911435015)? == "-0.00023847226911435015"
  assert ui.dump_js(-7.837878942410651e+16)? == "-7.837878942410651e+16"
  assert ui.dump_js(7.421672540800082e-14)? == "7.421672540800082e-14"
  assert ui.dump_js(1.8263420920989263e-13)? == "1.8263420920989263e-13"
  assert ui.dump_js(2.7080944494938918e-17)? == "2.7080944494938918e-17"
  assert ui.dump_js(-4.147460931249932e+17)? == "-4.147460931249932e+17"
  assert ui.dump_js(-78.64601659749327)? == "-78.64601659749327"
  assert ui.dump_js(-3413.45315402668)? == "-3413.45315402668"
  assert ui.dump_js(-4.2038236075286715e-06)? == "-4.2038236075286715e-06"
  assert ui.dump_js(-839015649423116.0)? == "-839015649423116.0"
  assert ui.dump_js(297740784546279.8)? == "297740784546279.8"
  assert ui.dump_js(-7729.409962117343)? == "-7729.409962117343"
  assert ui.dump_js(-6412168303279.283)? == "-6412168303279.283"
  assert ui.dump_js(2.8323809861559716e-08)? == "2.8323809861559716e-08"
  assert ui.dump_js(-8.024846424369429e+19)? == "-8.024846424369429e+19"
  assert ui.dump_js(-6.152998691753986e-16)? == "-6.152998691753986e-16"
  assert ui.dump_js(1.0319442739464258e-09)? == "1.0319442739464258e-09"
  assert ui.dump_js(-85116.84008899872)? == "-85116.84008899872"
  assert ui.dump_js(4877639487355950.0)? == "4877639487355950.0"
  assert ui.dump_js(-64.57900240503008)? == "-64.57900240503008"
  assert ui.dump_js(-82544968.49133588)? == "-82544968.49133588"
  assert ui.dump_js(-4.0178934937495423e-16)? == "-4.0178934937495423e-16"
  assert ui.dump_js(-5.807825364991428e-09)? == "-5.807825364991428e-09"
  assert ui.dump_js(-3.5950900078942203e-09)? == "-3.5950900078942203e-09"
  assert ui.dump_js(502506639815.87225)? == "502506639815.87225"
  assert ui.dump_js(-8260869.487107465)? == "-8260869.487107465"
  assert ui.dump_js(47566528491129.086)? == "47566528491129.086"
  assert ui.dump_js(-284925973049.18317)? == "-284925973049.18317"
  assert ui.dump_js(-433171653628.89124)? == "-433171653628.89124"
  assert ui.dump_js(6.663392921627997e+20)? == "6.663392921627997e+20"
  assert ui.dump_js(68682167758.009155)? == "68682167758.009155"
  assert ui.dump_js(4203822941028658.5)? == "4203822941028658.5"
  assert ui.dump_js(5.665340884638553)? == "5.665340884638553"
  assert ui.dump_js(-4.049262000398487e-07)? == "-4.049262000398487e-07"
  assert ui.dump_js(-1.5061543148079802e-11)? == "-1.5061543148079802e-11"
  assert ui.dump_js(7.903730687025074e-12)? == "7.903730687025074e-12"
  assert ui.dump_js(59295809055139.62)? == "59295809055139.62"
  assert ui.dump_js(-0.022172452902852607)? == "-0.022172452902852607"
  assert ui.dump_js(25387.745607304292)? == "25387.745607304292"
  assert ui.dump_js(-7.053160468877398e-08)? == "-7.053160468877398e-08"
  assert ui.dump_js(0.14474559600936684)? == "0.14474559600936684"
  assert ui.dump_js(849.4764780903135)? == "849.4764780903135"
  assert ui.dump_js(52841231239.2754)? == "52841231239.2754"
  assert ui.dump_js(3.972313741400315e-13)? == "3.972313741400315e-13"
  assert ui.dump_js(-1.8856250952579085e-15)? == "-1.8856250952579085e-15"
  assert ui.dump_js(7.101571926105045e-16)? == "7.101571926105045e-16"
  assert ui.dump_js(-5.050951278799273e-13)? == "-5.050951278799273e-13"
  assert ui.dump_js(527.0316204360587)? == "527.0316204360587"
  assert ui.dump_js(-349875766775.8174)? == "-349875766775.8174"
  assert ui.dump_js(-0.07807903121936068)? == "-0.07807903121936068"
  assert ui.dump_js(6417120839.014601)? == "6417120839.014601"
  assert ui.dump_js(8.091097158447965e-12)? == "8.091097158447965e-12"
  assert ui.dump_js(-186036056650.551)? == "-186036056650.551"
  assert ui.dump_js(932.0305689399788)? == "932.0305689399788"
  assert ui.dump_js(7.758452232601872e-05)? == "7.758452232601872e-05"
  assert ui.dump_js(27061516.057065126)? == "27061516.057065126"
  assert ui.dump_js(-5.855581468747463e+19)? == "-5.855581468747463e+19"
  assert ui.dump_js(-5.341322694480517e-15)? == "-5.341322694480517e-15"
  assert ui.dump_js(5.631325098460495e+16)? == "5.631325098460495e+16"
  assert ui.dump_js(-6.244911409969842e+17)? == "-6.244911409969842e+17"
  assert ui.dump_js(-4.961520283844756e-11)? == "-4.961520283844756e-11"
  assert ui.dump_js(-6.64320851217728e-08)? == "-6.64320851217728e-08"
  assert ui.dump_js(7.656231944327899e+16)? == "7.656231944327899e+16"
  assert ui.dump_js(-774.4503864285517)? == "-774.4503864285517"
  assert ui.dump_js(-5.92157332576279e-15)? == "-5.92157332576279e-15"
  assert ui.dump_js(2.4890421001402193e-09)? == "2.4890421001402193e-09"
  assert ui.dump_js(7.479544922013626e-16)? == "7.479544922013626e-16"
  assert ui.dump_js(-121.00971859250933)? == "-121.00971859250933"
  assert ui.dump_js(-5271857.95090557)? == "-5271857.95090557"
  assert ui.dump_js(0.0001)? == "0.0001"
  assert ui.dump_js(1e-05)? == "1e-05"
  assert ui.dump_js(1e-06)? == "1e-06"
  assert ui.dump_js(1000000000000000.0)? == "1000000000000000.0"
  assert ui.dump_js(1e+16)? == "1e+16"
  assert ui.dump_js(1e+20)? == "1e+20"
  assert ui.dump_js(1.0)? == "1.0"
  assert ui.dump_js(-0.0)? == "-0.0"
}

test nested_treemap [error] {
  let pkg: ui.Cell = ui.Cell(label: "pkg", value: 8, href: "/p", tip: "<tip>", classes: "x")
  let zero: ui.Cell = ui.Cell(label: "zero", value: 0, href: "", tip: "", classes: "")
  let other: ui.Cell = ui.Cell(label: "other", value: 3, href: "/o", tip: "note", classes: "n")
  let sub: ui.Block = ui.Block(label: "Sub", tip: "inner", children: [pkg, zero])
  let root: ui.Block = ui.Block(label: "Root", tip: "outer", children: [sub, other])
  assert ui.treemap([root], 120, 90, "all")?.markup == "<svg class=\"treemap\" viewBox=\"0 0 120 90\" role=\"img\" aria-label=\"all\"><defs><pattern id=\"tm-hatch\" width=\"6\" height=\"6\" patternUnits=\"userSpaceOnUse\" patternTransform=\"rotate(45)\"><rect class=\"tm-hatch-bg\" width=\"6\" height=\"6\"/><line class=\"tm-hatch-line\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"6\"/></pattern></defs><g data-tip=\"outer\"><rect class=\"tm-block tm-block-0\" x=\"0.0\" y=\"0.0\" width=\"120.0\" height=\"90.0\"/><text class=\"tm-heading-0\" x=\"4.0\" y=\"12.0\">Root</text><g data-tip=\"inner\"><rect class=\"tm-block tm-block-1\" x=\"1.0\" y=\"17.0\" width=\"85.8\" height=\"72.0\"/><text class=\"tm-heading-1\" x=\"5.0\" y=\"26.0\">Sub</text><a href=\"/p\" data-tip=\"&lt;tip&gt;\"><rect class=\"tm-cell x\" x=\"2.0\" y=\"31.0\" width=\"83.8\" height=\"57.0\"/><text x=\"5.0\" y=\"43.0\">pkg</text></a></g><a href=\"/o\" data-tip=\"note\"><rect class=\"tm-cell n\" x=\"86.8\" y=\"17.0\" width=\"32.2\" height=\"72.0\"/></a></g></svg>"
  let invalid: ui.Block = ui.Block(label: "bad", tip: "", children: [42])
  assert ui.treemap([invalid], 10, 10, "bad") is Err(_)
}

test nonfinite_json [error] {
  assert ui.dump_js("NaN" as Float)? == "NaN"
  assert ui.dump_js("inf" as Float)? == "Infinity"
  assert ui.dump_js("-inf" as Float)? == "-Infinity"
}
