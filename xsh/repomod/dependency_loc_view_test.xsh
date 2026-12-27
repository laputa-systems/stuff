##! Line-count snapshot and dashboard fixtures.
use dependency_loc_view as loc
use dependency_ui as ui

test page_python_parity [error] {
  let own: loc.Repository = loc.Repository(
    name: "acme/own",
    commit: "abc",
    state: .Complete,
    languages: [
      {name: "Rust", files: 1, code: 1000100, comment: 0, blank: 0, shebang: 0},
      {name: "XSH", files: 2, code: 25000, comment: 3, blank: 2, shebang: 0},
      {name: "Python", files: 3, code: 1200, comment: 6, blank: 4, shebang: 0},
      {name: "C", files: 4, code: 900, comment: 9, blank: 6, shebang: 0},
      {name: "Zig", files: 5, code: 500, comment: 12, blank: 8, shebang: 0},
      {name: "Go", files: 6, code: 400, comment: 15, blank: 10, shebang: 0},
      {name: "Swift", files: 7, code: 300, comment: 18, blank: 12, shebang: 0},
      {name: "TypeScript", files: 8, code: 200, comment: 21, blank: 14, shebang: 0},
      {name: "C++", files: 9, code: 100, comment: 24, blank: 16, shebang: 0},
      {name: "XML", files: 10, code: 2000, comment: 27, blank: 18, shebang: 0},
      {name: "Markdown", files: 11, code: 120, comment: 30, blank: 20, shebang: 0},
    ],
    error: null,
    history: null,
  )
  let fork: loc.Repository = loc.Repository(
    name: "acme/fork",
    commit: "abc",
    state: .Complete,
    languages: [{name: "Rust", files: 1, code: 900, comment: 0, blank: 0, shebang: 0}],
    error: null,
    history: null,
  )
  let private_repo: loc.Repository = loc.Repository(
    name: "acme/private",
    commit: "abc",
    state: .Complete,
    languages: [{name: "Rust", files: 1, code: 700, comment: 0, blank: 0, shebang: 0}],
    error: null,
    history: null,
  )
  let failed: loc.Repository = loc.Repository(
    name: "acme/fail",
    commit: null,
    state: .Failed,
    languages: [],
    error: "<failure>",
    history: null,
  )
  let data: loc.Data = loc.Data([own, fork, private_repo, failed], "loc 2.0", null, false)
  let page = loc.page(data, ["acme/fork"], ["acme/private"])?
  assert page == "<header class=\"ui-page-header\"><h1>Lines</h1></header><p class=\"page-sub\">1 repositories · counted by loc 2.0 · 1 forks left out · private repositories left out · 1 not counted</p>\n<div class=\"status-strip\" style=\"--cells:4\"><a class=\"tile\" href=\"#languages\"><span class=\"tile-label\">Code</span><span class=\"tile-value\">1,028,700</span><span class=\"tile-note\">lines in 9 programming languages</span></a><a class=\"tile\" href=\"#languages\"><span class=\"tile-label\">Commented</span><span class=\"tile-value\">0%</span><span class=\"tile-note\">108 comment lines beside the code</span></a><a class=\"tile\" href=\"#formats\"><span class=\"tile-label\">Docs</span><span class=\"tile-value\">120</span><span class=\"tile-note\">lines of Markdown and other prose</span></a><a class=\"tile\" href=\"#formats\"><span class=\"tile-label\">Data and config</span><span class=\"tile-value\">2,000</span><span class=\"tile-note\">JSON, YAML, TOML, lockfiles</span></a></div>\n<section class=\"ui-panel\" id=\"trend\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Code over time</h2></div></div><div class=\"ui-panel-body ui-panel-flush\">" + ui.empty_state("No daily history", "Run <span class=\"mono\">fleet/repomod loc snapshot</span> to count the past three months.") + "</div></section>\n<section class=\"ui-panel\" id=\"languages\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>What the fleet is written in</h2></div><div class=\"ui-panel-meta\">code lines, docs and data excluded</div></div><div class=\"ui-panel-body\"><ul class=\"bar-list\" aria-label=\"Code lines by language\"><li class=\"bar-row\" data-item data-tip=\"Rust: 1,000,100 code lines, 0 comment lines, 0 blank\"><div class=\"bar-label\"><span>Rust</span><span class=\"bar-note\">1 repository · 1 file</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"Rust 1000100\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span></div><span class=\"bar-value\">1.0M</span></div></li><li class=\"bar-row\" data-item data-tip=\"XSH: 25,000 code lines, 3 comment lines, 2 blank\"><div class=\"bar-label\"><span>XSH</span><span class=\"bar-note\">1 repository · 2 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.025)\" role=\"img\" aria-label=\"XSH 25000\"><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span></div><span class=\"bar-value\">25k</span></div></li><li class=\"bar-row\" data-item data-tip=\"Python: 1,200 code lines, 6 comment lines, 4 blank\"><div class=\"bar-label\"><span>Python</span><span class=\"bar-note\">1 repository · 3 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"Python 1200\"><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span></div><span class=\"bar-value\">1.2k</span></div></li><li class=\"bar-row\" data-item data-tip=\"C: 900 code lines, 9 comment lines, 6 blank\"><div class=\"bar-label\"><span>C</span><span class=\"bar-note\">1 repository · 4 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"C 900\"><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span></div><span class=\"bar-value\">900</span></div></li><li class=\"bar-row\" data-item data-tip=\"Zig: 500 code lines, 12 comment lines, 8 blank\"><div class=\"bar-label\"><span>Zig</span><span class=\"bar-note\">1 repository · 5 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Zig 500\"><span class=\"seg mark-ghost\" style=\"flex-grow:500\" data-tip=\"Zig: 500\"></span></div><span class=\"bar-value\">500</span></div></li><li class=\"bar-row\" data-item data-tip=\"Go: 400 code lines, 15 comment lines, 10 blank\"><div class=\"bar-label\"><span>Go</span><span class=\"bar-note\">1 repository · 6 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Go 400\"><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span></div><span class=\"bar-value\">400</span></div></li><li class=\"bar-row\" data-item data-tip=\"Swift: 300 code lines, 18 comment lines, 12 blank\"><div class=\"bar-label\"><span>Swift</span><span class=\"bar-note\">1 repository · 7 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Swift 300\"><span class=\"seg mark-ghost\" style=\"flex-grow:300\" data-tip=\"Swift: 300\"></span></div><span class=\"bar-value\">300</span></div></li><li class=\"bar-row\" data-item data-tip=\"TypeScript: 200 code lines, 21 comment lines, 14 blank\"><div class=\"bar-label\"><span>TypeScript</span><span class=\"bar-note\">1 repository · 8 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"TypeScript 200\"><span class=\"seg mark-npm\" style=\"flex-grow:200\" data-tip=\"TypeScript: 200\"></span></div><span class=\"bar-value\">200</span></div></li></ul><p class=\"note\">C++ 100</p></div></section>\n<section class=\"ui-panel\" id=\"repositories\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Repositories by size</h2></div><div class=\"ui-panel-meta\">1 repositories, largest first</div></div><div class=\"ui-panel-body\"><div class=\"legend\"><ul class=\"ui-breakdown-legend\"><li><span class=\"ui-breakdown-key mark-cargo\"></span>Rust</li><li><span class=\"ui-breakdown-key mark-npm\"></span>TypeScript</li><li><span class=\"ui-breakdown-key mark-pypi\"></span>Python</li><li><span class=\"ui-breakdown-key mark-go\"></span>Go</li><li><span class=\"ui-breakdown-key mark-sky\"></span>XSH</li><li><span class=\"ui-breakdown-key mark-purple\"></span>C</li><li><span class=\"ui-breakdown-key mark-ghost\"></span>other languages</li></ul><span class=\"legend-note\">each bar is one repository&#x27;s code; its size is on the right</span></div><ul class=\"bar-list\" aria-label=\"Repositories by code lines\"><li data-item data-tip=\"acme/own: 1,028,700 code lines\"><a class=\"bar-row bar-link\" href=\"repos/acme/own/index.html\"><div class=\"bar-label\"><span>acme/own</span><span class=\"bar-note\">Rust 97% · XSH 2% · Python 0% · 6 more · + 120 docs, 2.0k data</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"Rust 1000100, XSH 25000, Python 1200, C 900, Go 400, TypeScript 200, other languages 900\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span><span class=\"seg mark-npm\" style=\"flex-grow:200\" data-tip=\"TypeScript: 200\"></span><span class=\"seg mark-ghost\" style=\"flex-grow:900\" data-tip=\"other languages: 900\"></span></div><span class=\"bar-value\">1.0M</span></div></a></li></ul></div></section>\n<section class=\"ui-panel\" id=\"formats\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Docs and data</h2></div><div class=\"ui-panel-meta\">counted apart from code: lockfiles, fixtures, manifests and prose</div></div><div class=\"ui-panel-body\"><ul class=\"bar-list\" aria-label=\"Lines by documentation and data format\"><li class=\"bar-row\" data-item data-tip=\"XML: 2,000 lines in 10 files\"><div class=\"bar-label\"><span>XML</span><span class=\"bar-note\">data · 1 repository</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"XML 2000\"><span class=\"seg mark-ghost\" style=\"flex-grow:2000\" data-tip=\"XML: 2000\"></span></div><span class=\"bar-value\">2.0k</span></div></li><li class=\"bar-row\" data-item data-tip=\"Markdown: 120 lines in 11 files\"><div class=\"bar-label\"><span>Markdown</span><span class=\"bar-note\">docs · 1 repository</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.060)\" role=\"img\" aria-label=\"Markdown 120\"><span class=\"seg mark-ghost\" style=\"flex-grow:120\" data-tip=\"Markdown: 120\"></span></div><span class=\"bar-value\">120</span></div></li></ul></div></section>\n<section class=\"group\" data-group id=\"all-languages\"><header class=\"group-head\"><h2>Every language</h2><span class=\"group-count\">11</span><span class=\"group-note\">programming languages, docs and data formats, exact counts for lookup</span></header><div class=\"scope\" data-table-scope><div class=\"ui-table-toolbar\"><div></div><label class=\"ui-search\"><span class=\"ui-sr-only\">Filter</span><svg class=\"ui-icon\" width=\"13\" height=\"13\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.6\" stroke-linecap=\"round\" aria-hidden=\"true\"><path d=\"M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13Z\"/><path d=\"m15.2 15.2 4.3 4.3\"/></svg><input type=\"search\" data-table-search placeholder=\"Filter languages\"></label></div><div class=\"ui-data-table-scroll\" role=\"region\" aria-label=\"Every language in the fleet\" tabindex=\"0\"><table class=\"ui-data-table\"><thead><tr><th scope=\"col\">Language</th><th scope=\"col\" class=\"numeric\">Files</th><th scope=\"col\" class=\"numeric\">Lines</th><th scope=\"col\" class=\"numeric\">Comment</th><th scope=\"col\" class=\"numeric\">Blank</th></tr></thead><tbody><tr data-item><td>Rust</td><td class=\"numeric\">1</td><td class=\"numeric\">1,000,100</td><td class=\"numeric\">0</td><td class=\"numeric\">0</td></tr><tr data-item><td>XSH</td><td class=\"numeric\">2</td><td class=\"numeric\">25,000</td><td class=\"numeric\">3</td><td class=\"numeric\">2</td></tr><tr data-item><td>XML <span class=\"cell-note\">data</span></td><td class=\"numeric\">10</td><td class=\"numeric\">2,000</td><td class=\"numeric\">27</td><td class=\"numeric\">18</td></tr><tr data-item><td>Python</td><td class=\"numeric\">3</td><td class=\"numeric\">1,200</td><td class=\"numeric\">6</td><td class=\"numeric\">4</td></tr><tr data-item><td>C</td><td class=\"numeric\">4</td><td class=\"numeric\">900</td><td class=\"numeric\">9</td><td class=\"numeric\">6</td></tr><tr data-item><td>Zig</td><td class=\"numeric\">5</td><td class=\"numeric\">500</td><td class=\"numeric\">12</td><td class=\"numeric\">8</td></tr><tr data-item><td>Go</td><td class=\"numeric\">6</td><td class=\"numeric\">400</td><td class=\"numeric\">15</td><td class=\"numeric\">10</td></tr><tr data-item><td>Swift</td><td class=\"numeric\">7</td><td class=\"numeric\">300</td><td class=\"numeric\">18</td><td class=\"numeric\">12</td></tr><tr data-item><td>TypeScript</td><td class=\"numeric\">8</td><td class=\"numeric\">200</td><td class=\"numeric\">21</td><td class=\"numeric\">14</td></tr><tr data-item><td>Markdown <span class=\"cell-note\">docs</span></td><td class=\"numeric\">11</td><td class=\"numeric\">120</td><td class=\"numeric\">30</td><td class=\"numeric\">20</td></tr><tr data-item><td>C++</td><td class=\"numeric\">9</td><td class=\"numeric\">100</td><td class=\"numeric\">24</td><td class=\"numeric\">16</td></tr></tbody></table></div><div class=\"ui-empty-state\" data-empty hidden><p class=\"ui-empty-detail\">Nothing matches this view.</p></div></div></section>"
  assert "acme/fork" not in page and "acme/private" not in page and "acme/own" in page
  assert loc.repository_panel(own, "../") == "<section class=\"ui-panel\" id=\"code\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Code</h2></div><div class=\"ui-panel-meta\">1,028,700 code lines</div></div><div class=\"ui-panel-body\"><div class=\"track\"><div class=\"fill fill-thin\" style=\"width:100.0%\" role=\"img\" aria-label=\"Rust 1000100, XSH 25000, Python 1200, C 900, Go 400, TypeScript 200, other languages 900\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span><span class=\"seg mark-npm\" style=\"flex-grow:200\" data-tip=\"TypeScript: 200\"></span><span class=\"seg mark-ghost\" style=\"flex-grow:900\" data-tip=\"other languages: 900\"></span></div></div><ul class=\"bar-list\" aria-label=\"Code lines by language\"><li class=\"bar-row\" data-item data-tip=\"Rust: 1,000,100 code lines\"><div class=\"bar-label\"><span>Rust</span><span class=\"bar-note\">97% · 1 file</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"Rust 1000100\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span></div><span class=\"bar-value\">1.0M</span></div></li><li class=\"bar-row\" data-item data-tip=\"XSH: 25,000 code lines\"><div class=\"bar-label\"><span>XSH</span><span class=\"bar-note\">2% · 2 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.025)\" role=\"img\" aria-label=\"XSH 25000\"><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span></div><span class=\"bar-value\">25k</span></div></li><li class=\"bar-row\" data-item data-tip=\"Python: 1,200 code lines\"><div class=\"bar-label\"><span>Python</span><span class=\"bar-note\">0% · 3 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"Python 1200\"><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span></div><span class=\"bar-value\">1.2k</span></div></li><li class=\"bar-row\" data-item data-tip=\"C: 900 code lines\"><div class=\"bar-label\"><span>C</span><span class=\"bar-note\">0% · 4 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"C 900\"><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span></div><span class=\"bar-value\">900</span></div></li><li class=\"bar-row\" data-item data-tip=\"Zig: 500 code lines\"><div class=\"bar-label\"><span>Zig</span><span class=\"bar-note\">0% · 5 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Zig 500\"><span class=\"seg mark-ghost\" style=\"flex-grow:500\" data-tip=\"Zig: 500\"></span></div><span class=\"bar-value\">500</span></div></li><li class=\"bar-row\" data-item data-tip=\"Go: 400 code lines\"><div class=\"bar-label\"><span>Go</span><span class=\"bar-note\">0% · 6 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Go 400\"><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span></div><span class=\"bar-value\">400</span></div></li></ul><p class=\"note\">Swift 300 · TypeScript 200 · C++ 100 · <a href=\"../lines.html#all-languages\">every language</a></p><p class=\"note\">120 docs lines · 2,000 data and config lines</p></div></section>"
  assert loc.repository_panel(failed) == "<section class=\"ui-panel\" id=\"code\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Code</h2></div></div><div class=\"ui-panel-body\"><p class=\"unknown\">not counted: &lt;failure&gt;</p></div></section>"
}

proc write(root: Path, name: Str, content: Str) {
  let target = root / name
  target.parent().mkdir()
  target.write(content)
  Ok(())
}

test load_snapshot_and_refuse_aliases [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  assert loc.load(root / "missing")?.missing
  write(root, "index.json", "{\"loc_version\":\"loc 2.0\"}")
  let good = "{\"repository\":\"acme/own\",\"commit\":\"abc\",\"state\":\"complete\",\"loc\":{\"languages\":[{\"name\":\"XSH\",\"file_count\":1,\"lines\":{\"total\":100,\"code\":90,\"comment\":5,\"blank\":5,\"shebang\":1}},{\"name\":\"bad\",\"file_count\":1,\"lines\":{}}]}}"
  write(root, "repos/acme/own.json", good)
  write(root, "repos/acme/mismatch.json", good)
  write(root, "repos/acme/bad.json", "{")
  write(root, "repos/acme/failed.json", "{\"repository\":\"acme/failed\",\"state\":\"failed\",\"error\":\"<error>\"}")
  (root / "repos/acme/link.json").symlink(to: p"own.json")
  (root / "repos/alias").symlink(to: p"acme")
  let data = loc.load(root)?
  assert ! data.missing and data.version == "loc 2.0" and data.repositories.len() == 2
  assert data.repositories[0].name == "acme/failed" and data.repositories[1].name == "acme/own"
  assert data.repositories[1].languages.len() == 1 and data.repositories[1].languages[0].code == 90
  assert "&lt;error&gt;" in loc.repository_panel(data.repositories[0])
  let body = loc.page(data, [], [])?
  assert "acme/own" in body and "1 not counted" in body and "acme/failed" not in body
  write(root, "index.json", "invalid")
  assert loc.load(root)?.missing
  (root / "index.json").write(bytes.from_ints([255])?)
  assert loc.load(root)?.missing
}

test exclusion_and_version_escaping [error] {
  let own: loc.Repository = loc.Repository(
    name: "acme/own",
    commit: null,
    state: .Complete,
    languages: [{name: "<script>", files: 1, code: 100, comment: 1, blank: 0, shebang: 0}],
    error: null,
    history: null,
  )
  let secret: loc.Repository = loc.Repository(
    name: "acme/private",
    commit: null,
    state: .Complete,
    languages: [{name: "SECRET-LANGUAGE", files: 1, code: 99999, comment: 0, blank: 0, shebang: 0}],
    error: null,
    history: null,
  )
  let data: loc.Data = loc.Data([own, secret], "<img src=x onerror=alert(1)>", null, false)
  let page = loc.page(data, [], ["acme/private"])?
  assert "acme/private" not in page and "SECRET-LANGUAGE" not in page and "99,999" not in page
  assert "&lt;script&gt;" in page and "<script>" not in page
  assert "&lt;img src=x onerror=alert(1)&gt;" in page and "<img" not in page
  let empty = loc.page(data, ["acme/own"], ["acme/private"])?
  assert "Nothing to count" in empty and "acme/private" not in empty
  let missing: loc.Data = loc.Data([], "unknown", null, true)
  assert "No line counts" in loc.page(missing, [], [])?
}

pure rust(code: Int) -> List[loc.Language] {
  [
    {name: "Rust", files: 1, code, comment: 0, blank: 0, shebang: 0},
    {name: "JSON", files: 1, code: 50000, comment: 0, blank: 0, shebang: 0},
  ]
}

pure counted(code: Int) -> Map[Str, Int] { {Rust: code, JSON: 50000} }

pure since(name: Str, before: Int?, after: Int, date = "2026-09-01") -> loc.Repository {
  let steps: List[loc.Step] = if before == null { [] } else { [{date, code: counted(before)}] }
  loc.Repository(name:, commit: null, state: .Complete, languages: rust(after), error: null, history: loc.History(since: date, steps:))
}

test change_panel_separates_growth_from_new_repositories [error] {
  let unknown = {
    ...since("acme/unknown", 1, 9),
    history: loc.History("2026-09-01", [loc.Step("2026-09-01", null)]),
  }
  let rows = [
    since("acme/grown", 1000, 1500),
    since("acme/cut", 9000, 2000),
    since("acme/new", null, 300),
    since("acme/same", 70, 70),
    since("acme/stale", 1, 88888, date: "2026-08-01"),
    since("acme/fork", 1, 77777),
    since("acme/private", 1, 66666),
    unknown,
  ]
  let page = loc.page(loc.Data(rows, "loc 2.0", null, false), ["acme/fork"], ["acme/private"])?
  let panel = page.split("id=\"change\"")[1].split("</section>")[0]
  assert "-6,500 code lines in 3 repositories that existed on 2026-09-01" in panel
  assert "+300 in 1 repository whose default branch began later" in panel
  assert "2 repositories without a count for that date" in panel
  let order = [row.name for row in loc.code_changes(rows[..4], "2026-09-01")]
  assert order == ["acme/cut", "acme/grown", "acme/new", "acme/same"]
  assert "acme/same" not in panel and "acme/stale" not in panel and "acme/fork" not in panel and "acme/private" not in panel
  assert "+500 code lines since 2026-09-01, from 1,000" in loc.repository_panel(rows[0])
  assert "default branch began after 2026-09-01" in loc.repository_panel(rows[2])
  assert "not counted for 2026-09-01" in loc.repository_panel(unknown)
}

test load_reads_steps_and_refuses_a_malformed_history [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  write(root, "index.json", "{\"loc_version\":\"loc 2.0\",\"history\":{\"since\":\"2026-09-01\",\"through\":\"2026-12-01\"}}")
  let histories: Map[Str, Str] = {
    good: "{\"date\":\"2026-09-01\",\"code\":{\"XSH\":7}},{\"date\":\"2026-09-03\",\"code\":null}",
    odd: "{\"date\":\"2026-09-01\",\"code\":{\"XSH\":\"7\"}}",
    undated: "{\"code\":{\"XSH\":7}}",
  }
  for {key: name, value: steps} in histories {
    write(root, f"repos/acme/{name}.json", f"{{\"repository\":\"acme/{name}\",\"state\":\"complete\",\"history\":{{\"since\":\"2026-09-01\",\"steps\":[{steps}]}}}}")
  }

  let data = loc.load(root)?
  assert data.span == loc.Span(since: "2026-09-01", through: "2026-12-01")
  let rows = {row.name: row for row in data.repositories}
  let history = rows["acme/good"].history.require(loc.History)?
  let seven: Map[Str, Int] = {XSH: 7}
  assert history.steps[0].code == seven and history.steps[1].code == null
  assert loc.recorded_lines(loc.baseline(rows["acme/good"]).require(loc.Baseline)?.code) == 7
  assert rows["acme/odd"].history == null and rows["acme/undated"].history == null
}

test chart_data_holds_only_visible_tiered_repositories_and_marks_forks [error] {
  let begun: loc.Repository = {
    ...since("acme/begun", null, 5),
    history: loc.History(
      "2026-09-01",
      [
        loc.Step("2026-09-04", counted(5)),
        loc.Step("2026-09-09", counted(6)),
      ],
    ),
  }
  let rows = [
    since("acme/own", 10, 20),
    begun,
    since("acme/late", 3, 4, date: "2026-09-02"),
    {...since("acme/uncounted", 1, 2), history: null},
    since("acme/fork", 77777, 77777),
    since("acme/private", 66666, 66666),
    since("acme/unmanaged", 55555, 55555),
    since("acme/unlisted", 44444, 44444),
  ]
  let data = loc.Data(rows, "loc 2.0", loc.Span(since: "2026-09-01", through: "2026-09-08"), false)
  let tiers: Map[Str, Int] = {
    "acme/own": 1,
    "acme/begun": 2,
    "acme/late": 3,
    "acme/uncounted": 1,
    "acme/fork": 1,
    "acme/private": 1,
    "acme/unmanaged": 4,
  }
  let script = loc.script_data(data, ["acme/fork"], ["acme/private"], tiers)?
  let wire = "{\"languages\":[{\"mark\":\"cargo\",\"name\":\"Rust\"}],\"repositories\":[" + [
    "{\"fork\":false,\"name\":\"acme/own\",\"steps\":[[\"2026-09-01\",[0,10]]],\"tier\":1}",
    "{\"fork\":false,\"name\":\"acme/begun\",\"steps\":[[\"2026-09-04\",[0,5]]],\"tier\":2}",
    "{\"fork\":false,\"name\":\"acme/late\",\"steps\":[[\"2026-09-01\",null],[\"2026-09-02\",[0,3]]],\"tier\":3}",
    "{\"fork\":false,\"name\":\"acme/uncounted\",\"steps\":[[\"2026-09-01\",null]],\"tier\":1}",
    "{\"fork\":true,\"name\":\"acme/fork\",\"steps\":[[\"2026-09-01\",[0,77777]]],\"tier\":1}",
  ].join(",") + "],\"since\":\"2026-09-01\",\"through\":\"2026-09-08\"}"
  assert script == f"window.fleetLines = {wire};\n"
}
