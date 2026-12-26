##! The offline preview is reproducible, keeps private facts out of every file, and filters by the catalog's tiers.
use dependency_preview as preview
use fleet_campaigns_view as campaigns
use fleet_data
use fleet_markup as markup
use fleet_portfolio as portfolio
use fleet_preview

const absent = ["moonbase", "withheld", "1017771", "999999"]

type Site = {files: Map[Str, Str], digests: Map[Str, Str]}

proc render(root: Path, output: Path, xsh: Path) -> Result[Site, Error] {
  let result = run.capture --text --timeout=300s ${xsh} ${root / "xsh/repomod/preview.xsh"} --out $output
  fail result.stderr unless result.status.ok
  var files: Map[Str, Str] = {}
  var digests: Map[Str, Str] = {}
  for entry in fs.walk(output, gitignore: false, hidden: true)? |> collect() {
    continue unless entry.kind == "file"
    let name = f"{entry.path.relative_to(output)}"
    digests = digests.set(name, hash.sha256(entry.path)?.hex())
    if entry.name.ends_with(".html") or entry.name.ends_with(".js") { files = files.set(name, entry.path.read_text()?) }
  }

  Ok(Site(files:, digests:))
}

proc frozen(root: Path) -> Result[fleet_data.Fleet, Error] {
  let fixture = root / "tests/fixtures/dashboard"
  let data = preview.load(fixture, set.empty())?
  fleet_preview.load(fixture, data.graph.repositories)
}

test preview_is_reproducible_private_and_self_contained [fs, process, env, time, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let site = render(root, ctx.temp_root / "first", ctx.xsh_bin)?
  assert site.digests == render(root, ctx.temp_root / "second", ctx.xsh_bin)?.digests

  for {key: name, value: content} in site.files {
    let lowered = content.lower()
    for word in absent { assert ! (word in lowered), f"{name} contains {word}" }
  }

  for {key: name, value: content} in site.files {
    continue unless name.ends_with(".html")
    assert rx"""<(?:script|link|img|iframe)[^>]*(?:src|href)="(?:https?:)?//""".find(content).is_empty(), name
    let base = name.split("/")
    for hit in rx"""<a [^>]*href="[^"]+["]""".find(content) {
      let target = rx"""href="([^"]+)["]""".captures(hit.text)[1]
      continue when target.starts_with("https://")
      let pieces = target.split("#")
      var parts = base[..base.len() - 1]
      for part in pieces[0].split("?")[0].split("/") {
        if part == ".." { parts = parts[..parts.len() - 1] } else { parts += [part] when part != "" }
      }
      let file = if pieces[0] == "" { name } else { parts.join("/") }
      assert file in site.files, f"{name} links to missing {target}"
      continue when pieces.len() == 1 or pieces[1] == "" or "=" in pieces[1]
      assert f"id=\"{pieces[1]}\"" in site.files.get(file)?, f"{name} links to missing anchor {target}"
    }
  }
}

test tier_attributes_and_totals_match_the_catalog [fs, process, env, time, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let data = frozen(root)?
  let tiers = [entry.value.tier for entry in data.portfolio.repositories]
  assert set.from(tiers) == set.from([1, 2, 3, 4])
  assert fleet_data.tier(data, "laputa-systems/xsh") == 1
  assert fleet_data.tier(data, "joshuarli/oldtool") == 4
  assert fleet_data.tier(data, "nobody/unknown") == 4
  assert markup.tier_attribute([]) == ""
  assert markup.tier_attribute([1, 3]) == " data-tiers=\"1 3\""
}

test preview_covers_every_campaign_state [fs, process, env, time, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let data = frozen(root)?
  let rows = {item.id: item for item in data.portfolio.campaigns}
  assert set.from([era for item in data.portfolio.campaigns for era in item.eras]) == set.from([1, 2, 3, 4, 5, 6])
  assert rows.get("forge-xsh")?.eras == [2, 5]
  assert rows.get("archive-speed")?.ready and portfolio.tiers(rows.get("archive-speed")?, data.portfolio) == [3]
  assert portfolio.blocked(rows.get("self-hosting")?)
  assert rows.get("image-formats")?.requires == [portfolio.not_shown]
  assert portfolio.unobserved_only(rows.get("registry-mirror")?)
  assert portfolio.awaiting_adoption(rows.get("usr-runtime")?)
  assert rows.get("kernel-study")?.disposition == .Proposed
  assert rows.get("sensor-rewrite")?.pause?.reason == "Waiting for the next macOS release"
  assert rows.get("static-python")?.outcome == "accepted"
  assert data.portfolio.withheld
}

test prerequisites_rank_by_what_waits_on_them [fs, process, env, time, error] { |ctx|
  let data = frozen(ctx.file.parent().parent().parent())?
  let order = [item.id for item in data.docs.sequence]
  let held = campaigns.followers(order, campaigns.prerequisite_edges(data))
  assert held.get("FND1")? == 4
  assert held.get("SH2")? == 0
}
