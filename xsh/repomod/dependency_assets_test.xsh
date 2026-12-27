##! Dashboard assets and replacement use disposable fixture directories.
use dependency_assets as assets
use dependency_explore as explore

proc source(root: Path) {
  let ui = root / "crates/stuff-catalog/assets/ui-dashboard"
  ui.mkdir()
  for name in ["styles.css", "tokens.css", "layout.css", "data.css"] { (ui / name).write_atomic(name) }
  let data = root / "repomod/dependencies/assets"
  (data / "vendor").mkdir()
  for name in ["app.css", "app.js", "lines.js", "weight.js", "stack.js", "atlas.js", "atlas.css"] { (data / name).write_atomic(name) }
  (data / "search.js").write_atomic("INDEX=__DEPS_INDEX__")
  (data / "vendor/v.js").write_atomic("vendor")
  Ok()
}

test fresh_assets_and_replacement [fs, error] { |ctx|
  let root = ctx.temp_root / "source"
  let output = ctx.temp_root / "output/site"
  source(root)
  assets.prepare(output, root)
  assert (output / ".repomod-dashboard").read_text()? == "repomod deps render\n"
  let index: List[explore.SearchEntry] = [{purl: "pkg:x/a", name: "a", ecosystem: "x", label: "</script>"}]
  assets.write_assets(output, root, {"atlas-data.js": "atlas-data", "fleet.js": "fleet"}, index)
  assert (output / "assets/atlas-data.js").read_text()? == "atlas-data"
  assert (output / "assets/fleet.js").read_text()? == "fleet"
  assert (output / "assets/vendor/v.js").read_text()? == "vendor"
  assert "\\u003c/script\\u003e" in (output / "assets/search.js").read_text()?
  let written = assets.write_page(output, p"repos/owner/name/index.html", "hello")?
  assert written.read_text()? == "hello"
  assets.prepare(output, root)
  assert ! (output / "assets").exists()?
}

test refuses_unmarked_and_marker_symlinks [fs, error] { |ctx|
  let root = ctx.temp_root / "source"
  let output = ctx.temp_root / "output"
  source(root)
  output.mkdir()
  (output / "keep").write_atomic("safe")
  assert assets.prepare(output, root) is Err(_)
  assert (output / "keep").read_text()? == "safe"
  let outside = ctx.temp_root / "marker"
  outside.write_atomic("repomod deps render\n")
  (output / ".repomod-dashboard").symlink(to: outside)
  assert assets.prepare(output, root) is Err(_)
  assert (output / "keep").read_text()? == "safe"
  assert outside.read_text()? == "repomod deps render\n"
}

test refuses_redirects_and_escape [fs, error] { |ctx|
  let root = ctx.temp_root / "source"
  let outside = ctx.temp_root / "outside"
  let output = ctx.temp_root / "output"
  source(root)
  outside.mkdir()
  (outside / "keep").write_atomic("safe")
  (ctx.temp_root / "link").symlink(to: outside)
  assert assets.prepare(ctx.temp_root / "link/site", root) is Err(_)
  assert assets.prepare(ctx.temp_root, root) is Err(_)
  assets.prepare(output, root)
  (output / "repos").symlink(to: outside)
  assert assets.write_page(output, p"repos/evil.html", "bad") is Err(_)
  assert assets.write_page(output, p"../outside/keep", "bad") is Err(_)
  assert (outside / "keep").read_text()? == "safe"
  assert ! (outside / "evil.html").exists()?
}

test shell_navigation {
  let counts: assets.Counts = assets.Counts(actions: 3, security: 2, outdated: 1, drift: 0, contested_roles: 4)
  let page = assets.page("Explore", "explore", "", "<main/>", counts)
  assert "assets/atlas.css" in page and "<main/>" in page
  let repo = assets.page("Repo", "repository", "../../", "content", counts)
  assert "../../assets/atlas.css" not in repo and "../../repositories.html" in repo
}

test counts_files_including_marker [fs, error] { |ctx|
  let root = ctx.temp_root / "source"
  let output = ctx.temp_root / "output"
  source(root)
  assets.prepare(output, root)
  let marker = "repomod deps render\n".byte_len()
  assert assets.total_bytes(output)? == marker
  let _ = assets.write_page(output, p"nested/index.html", "hello")?
  assert assets.total_bytes(output)? == marker + 5
  (output / "nested/link").symlink(to: ctx.temp_root / "source")
  assert assets.total_bytes(output) is Err(_)
}

test missing_styles_preserve_existing_dashboard [fs, error] { |ctx|
  let root = ctx.temp_root / "source"
  let output = ctx.temp_root / "output"
  source(root)
  assets.prepare(output, root)
  let _ = assets.write_page(output, p"index.html", "preserve")?
  (root / "crates/stuff-catalog/assets/ui-dashboard/styles.css").remove()
  assert assets.prepare(output, root) is Err(_)
  assert (output / "index.html").read_text()? == "preserve"
  (ctx.temp_root / "linked-output").symlink(to: output)
  assert assets.prepare(ctx.temp_root / "linked-output", root) is Err(_)
}
