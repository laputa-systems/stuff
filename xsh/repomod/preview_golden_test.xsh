##! Exercise the native dashboard against the committed preview fixture.
use dependency_ui as ui

pure printed(html: Str, pattern: Regex, tagged: Bool) -> List[Str] {
  collect {
    for hit in pattern.find(html) {
      let words = rx"\s+".replace(rx"<[^>]+>".replace(hit.text, with: " "), with: " ").trim()
      let plain = words.replace("&nbsp;", with: " ").replace("&#x27;", with: "'").replace("&quot;", with: "\"").replace("&lt;", with: "<").replace("&gt;", with: ">").replace("&amp;", with: "&")
      yield if tagged { f"{hit.text[1..3]}: {plain}" } else { plain }
    }
  }
}

test preview_matches_golden_and_changes [fs, process, env, time, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let output = ctx.temp_root / "dashboard"
  let script = root / "xsh/repomod/preview.xsh"
  let result = run.capture --text --timeout=300s ${ctx.xsh_bin} $script --out $output
  assert result.status.ok, result.stderr

  let decoded = codec.decode("json", (root / "tests/fixtures/dashboard/golden.json").read_text()?)?
  let golden: Map[Str, Any] = decoded.require()?
  for {key: name, value} in golden {
    let page: Map[Str, Any] = value.require()?
    let title: Str = page["title"].require()?
    let html = (output / name).read_text()?
    assert f"<title>{ui.escape(title)}</title>" in html, name
    let headings: List[Str] = page["headings"].require()?
    assert printed(html, rx"(?s)<(h[1-3])[ >].*?</h[1-3]>", true) == headings, name
    let nav: List[Str] = page["nav"].require()?
    let menu = html.split("<nav")[1..].join("<nav")
    assert printed(menu.split("</aside>")[0], rx"(?s)<a .*?</a>", false) == nav, name
  }

  assert golden.len() == 41
  let entries = fs.walk(output, gitignore: false, hidden: true)? |> collect()
  for entry in entries {
    continue unless entry.name.ends_with(".html")
    let relative = f"{entry.path.relative_to(output)}"
    assert entry.kind == "file" and relative in golden, relative
  }

  let changes = (output / "changes.html").read_text()?
  let summary: Map[Str, Any] = golden["changes.html"].require()?
  let headings: List[Str] = summary["headings"].require()?
  for heading in headings {
    let parts = heading.split(": ")
    assert f"<{parts[0]}>{ui.escape(parts[1])}</{parts[0]}>" in changes
  }

  let text = rx"<[^>]+>".replace(changes, with: "")
  for item in [
    "5 repositories · 5 upgraded · 1 downgraded · 1 added",
    "vite 7.1.4 → 8.3.2",
    "libc 0.2.160 → 0.2.182",
    "rustix 1.0.8 → 1.1.6",
    "regex 1.11.1 → 1.13.0",
    "serde 1.0.210 → 1.0.228",
    "anyhow 1.0.102",
  ] {
    assert item in text, item
  }

  let needs = text.split("Needs a look")[1].split("Every change")[0]
  assert "bitflags 2.14.0 → 2.13.2 · downgrade" in needs
  assert ! ("anyhow" in needs)
  assert "ADDED · 1" in text.upper()

  let ci = (output / "ci.html").read_text()?
  assert "width:72%" in ci and "Too few commits" in ci
  assert "test / linux · 31 min 40 s p90" in ci and "data-row class=\"ci-grid\"" in ci
  let lines = (output / "lines.html").read_text()?
  assert "data-closure=\"desktop\" aria-pressed=\"true\"" in lines
  assert "data-repo=\"laputa-systems/xsh\" data-profile=\"both\"" in lines
  assert "data-table-scope" not in lines and "Change since" not in lines
}
