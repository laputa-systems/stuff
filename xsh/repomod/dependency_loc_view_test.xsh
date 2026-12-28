##! Line-count snapshot and dashboard fixtures.
use dependency_loc_view as loc

const empty_profiles: loc.Closures = loc.Closures(revision: "", desktop: {}, server: {})

test page_keeps_current_counts_without_daily_history [error] {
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
  let page = loc.page(data, ["acme/fork"], ["acme/private"], empty_profiles)?
  assert "data-repo=\"acme/own\"" in page and "data-docs=\"120\" data-config=\"2000\"" in page
  assert "1,028,700" in page and "No daily history" in page
  assert "acme/private" not in page and "acme/fork" in page.split("line-forks")[1]
  assert "acme/fork" not in page.split("line-forks")[0]
  assert loc.repository_panel(own) == "<section class=\"ui-panel\" id=\"code\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Code</h2></div><div class=\"ui-panel-meta\">1,028,700 code lines</div></div><div class=\"ui-panel-body\"><div class=\"track\"><div class=\"fill fill-thin\" style=\"width:100.0%\" role=\"img\" aria-label=\"Rust 1000100, XSH 25000, Python 1200, C 900, Go 400, TypeScript 200, other languages 900\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span><span class=\"seg mark-npm\" style=\"flex-grow:200\" data-tip=\"TypeScript: 200\"></span><span class=\"seg mark-ghost\" style=\"flex-grow:900\" data-tip=\"other languages: 900\"></span></div></div><ul class=\"bar-list\" aria-label=\"Code lines by language\"><li class=\"bar-row\" data-item data-tip=\"Rust: 1,000,100 code lines\"><div class=\"bar-label\"><span>Rust</span><span class=\"bar-note\">97% · 1 file</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 1.000)\" role=\"img\" aria-label=\"Rust 1000100\"><span class=\"seg mark-cargo\" style=\"flex-grow:1000100\" data-tip=\"Rust: 1000100\"></span></div><span class=\"bar-value\">1.0M</span></div></li><li class=\"bar-row\" data-item data-tip=\"XSH: 25,000 code lines\"><div class=\"bar-label\"><span>XSH</span><span class=\"bar-note\">2% · 2 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.025)\" role=\"img\" aria-label=\"XSH 25000\"><span class=\"seg mark-sky\" style=\"flex-grow:25000\" data-tip=\"XSH: 25000\"></span></div><span class=\"bar-value\">25k</span></div></li><li class=\"bar-row\" data-item data-tip=\"Python: 1,200 code lines\"><div class=\"bar-label\"><span>Python</span><span class=\"bar-note\">0% · 3 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"Python 1200\"><span class=\"seg mark-pypi\" style=\"flex-grow:1200\" data-tip=\"Python: 1200\"></span></div><span class=\"bar-value\">1.2k</span></div></li><li class=\"bar-row\" data-item data-tip=\"C: 900 code lines\"><div class=\"bar-label\"><span>C</span><span class=\"bar-note\">0% · 4 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.001)\" role=\"img\" aria-label=\"C 900\"><span class=\"seg mark-purple\" style=\"flex-grow:900\" data-tip=\"C: 900\"></span></div><span class=\"bar-value\">900</span></div></li><li class=\"bar-row\" data-item data-tip=\"Zig: 500 code lines\"><div class=\"bar-label\"><span>Zig</span><span class=\"bar-note\">0% · 5 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Zig 500\"><span class=\"seg mark-ghost\" style=\"flex-grow:500\" data-tip=\"Zig: 500\"></span></div><span class=\"bar-value\">500</span></div></li><li class=\"bar-row\" data-item data-tip=\"Go: 400 code lines\"><div class=\"bar-label\"><span>Go</span><span class=\"bar-note\">0% · 6 files</span></div><div class=\"bar-cell\"><div class=\"fill fill-bar\" style=\"width:calc((100% - 3em) * 0.000)\" role=\"img\" aria-label=\"Go 400\"><span class=\"seg mark-go\" style=\"flex-grow:400\" data-tip=\"Go: 400\"></span></div><span class=\"bar-value\">400</span></div></li></ul><p class=\"note\">Swift 300 · TypeScript 200 · C++ 100</p><p class=\"note\">120 docs lines · 2,000 data and config lines</p></div></section>"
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
  let body = loc.page(data, [], [], empty_profiles)?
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
  let page = loc.page(data, [], ["acme/private"], empty_profiles)?
  assert "acme/private" not in page and "SECRET-LANGUAGE" not in page and "99,999" not in page
  assert "&lt;script&gt;" in page and "<script>" not in page
  assert "&lt;img src=x onerror=alert(1)&gt;" in page and "<img" not in page
  let empty = loc.page(data, ["acme/own"], ["acme/private"], empty_profiles)?
  assert "line-forks" in empty and "acme/private" not in empty
  assert "Nothing to count" in loc.page(data, [], ["acme/own", "acme/private"], empty_profiles)?
  let missing: loc.Data = loc.Data([], "unknown", null, true)
  assert "No line counts" in loc.page(missing, [], [], empty_profiles)?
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

test repository_baseline_stays_on_the_detail_page [error] {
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
  let page = loc.page(loc.Data(rows, "loc 2.0", null, false), ["acme/fork"], ["acme/private"], empty_profiles)?
  assert "Change since" not in page and "Every language" not in page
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

test closure_membership_is_independent_of_tier [fs, error] {
  let names = ["laputa-systems/xsh", "laputa-systems/tinyland", "laputa-systems/crabtables", "joshuarli/big-pile-of-zig"]
  let data = loc.Data([since(name, 1, 2) for name in names], "loc", null, false)
  let profiles = codec.read("json", p"fleet/laputa-closures.json")?.require(loc.Closures)?
  let page = loc.page(data, ["laputa-systems/crabtables"], [], profiles)?
  assert "data-repo=\"laputa-systems/xsh\" data-profile=\"both\"" in page
  assert "data-repo=\"laputa-systems/tinyland\" data-profile=\"desktop\"" in page
  assert "data-repo=\"laputa-systems/crabtables\" data-profile=\"server\"" in page
  assert "data-repo=\"joshuarli/big-pile-of-zig\" data-profile=\"fleet\"" in page
}
