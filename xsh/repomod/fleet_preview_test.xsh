##! The offline preview is reproducible, keeps private facts out of every file, and filters by the catalog's tiers.
use dependency_preview as preview
use fleet_campaigns_view as campaigns
use fleet_data
use fleet_evidence as evidence
use fleet_markup as markup
use fleet_migration_view as migration
use fleet_portfolio as portfolio
use fleet_preview
use fleet_tiers_view as tiers_view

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

  let audit = site.files.get("licenses.html")?
  let blockers = audit.split("id=\"projects\"")[0]
  assert "pkg:cargo/option-ext@0.2.0" in blockers and "MPL-2.0" in blockers
  assert "packages.html#pkg=pkg%3Acargo%2Foption-ext\"" in blockers
  assert "SHA-256 ecd67cb17a0586f1406b7d494ef93191ed8ebf149db46667a7778052d94e1e6c" in blockers
  assert "vendor/ffmpeg" not in audit and "libkrunfw" not in audit
  assert "Candidate · Apache-2.0" in audit and "Unresolved" in audit

  let convergence = site.files.get("convergence.html")?
  let distribution = convergence.split("id=\"distribution\"")[1].split("</section>")[0]
  assert "Distribution independence" in distribution and "partial · 180759f824" in distribution
  assert "pkg%3Aapk%2Fmusl-dev" in distribution and "pkg%3Adocker%2Falpine" in distribution
  assert "Library lookups" in distribution and "runtime unverified" in distribution
  assert "upstream-rustix" in convergence and "Complement only with rustix. Review " in convergence
  assert "Cargo.toml" in convergence and "pkg:cargo/rustix" in convergence
  assert "baseline" in convergence.lower() and "Nonpreferred provider uses" in convergence
  assert "884c7abdb43581e7187d5a39a68165d4f1318db18e3e9843095b76c9f3b13baf" in convergence
  assert "static PIE" in convergence and "Unknown" in convergence
  assert "Build class" in convergence and "Unmatched" in convergence
  assert "52161166766/job/161294347251" in convergence and "Crabc d783a643" in convergence
  assert "release-5cafd" not in convergence and "xsqlite" not in convergence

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

test tier_totals_leave_out_forks_and_unchecked_advisories [fs, process, env, time, error] { |ctx|
  let data = frozen(ctx.file.parent().parent().parent())?
  let owned = [row for row in data.evidence.languages if ! portfolio.upstream(data.portfolio, row.name)]
  let forks = [row for row in data.evidence.languages if portfolio.upstream(data.portfolio, row.name)]
  assert ! [row for row in forks if row.files_left + row.entries_left > 0].is_empty()
  let rows = tiers_view.totals(data, null)
  var files = 0
  var entries = 0
  for row in rows {
    files += row.files_left
    entries += row.entries_left
    assert row.vulnerable == null and row.behind == null
  }

  for row in owned {
    files -= row.files_left
    entries -= row.entries_left
  }

  assert files == 0 and entries == 0
  assert [row for row in tiers_view.totals(data, []) if row.vulnerable != 0].is_empty()
}

pure replacement(
  releases = 0,
  adopters: List[Str] = [],
  incumbents: List[Str] = [],
  exempt = 0,
  detectable = true,
) -> evidence.Replacement {
  evidence.Replacement(
    producer: "acme/tool",
    label: "Upstream",
    releases: [evidence.Release(tool: "tool", version: "1", tag: "v1") for _ in range(releases)],
    adopters:,
    canaries: [],
    incumbents: [evidence.Incumbent(consumer:, names: ["upstream"]) for consumer in incumbents],
    exempt: [evidence.Exemption(consumer: "acme/b", reason: "", reassess: "") for _ in range(exempt)],
    detectable:,
  )
}

test retirement_claims_only_what_the_inventories_can_see [error] {
  assert migration.retirement(replacement()) == .Unapproved
  assert migration.retirement(replacement(releases: 1)) == .Unused
  let both = replacement(releases: 1, adopters: ["acme/a", "acme/b"], incumbents: ["acme/a"])
  assert migration.retirement(both) == .Adopting
  assert migration.moved(both) == 1
  assert migration.retirement(replacement(releases: 1, adopters: ["acme/a"], detectable: false)) == .Undetectable
  assert migration.retirement(replacement(releases: 1, adopters: ["acme/a"], exempt: 1)) == .Excepted
  assert migration.retirement(replacement(releases: 1, adopters: ["acme/a"])) == .Retired
}

test preview_covers_every_campaign_state [fs, process, env, time, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let data = frozen(root)?
  let rows = {item.id: item for item in data.portfolio.campaigns}
  assert set.from([era for item in data.portfolio.campaigns for era in item.eras]) == set.from([1, 2, 3, 4, 5, 6])
  assert rows.get("forge-xsh")?.eras == [2, 5]
  assert ! rows.get("archive-speed")?.ready
  assert [item.code for item in rows.get("archive-speed")?.reasons] == ["investment_excluded"]
  assert portfolio.tiers(rows.get("archive-speed")?, data.portfolio) == [3]
  assert portfolio.blocked(rows.get("self-hosting")?)
  assert [need.campaign for need in rows.get("image-formats")?.requires] == [portfolio.not_shown]
  assert [reason.reference for reason in rows.get("self-hosting")?.reasons if reason.code == "dependency_blocked"] == ["forge-xsh"]
  assert [need.campaign for need in rows.get("self-hosting")?.requires] == ["forge-xsh", "usr-runtime"]
  assert portfolio.unobserved_only(rows.get("registry-mirror")?)
  assert portfolio.awaiting_adoption(rows.get("usr-runtime")?)
  assert rows.get("kernel-study")?.disposition == .Proposed
  assert rows.get("sensor-rewrite")?.pause?.reason == "Waiting for the next macOS release"
  assert rows.get("static-python")?.outcome == .Met
  assert data.portfolio.withheld
}

test prerequisites_rank_by_what_waits_on_them [fs, process, env, time, error] { |ctx|
  let data = frozen(ctx.file.parent().parent().parent())?
  let order = [item.id for item in data.portfolio.campaigns]
  let edges = campaigns.prerequisite_edges(data)
  let held = campaigns.followers(order, edges)
  assert held.get("forge-xsh")? == 1
  assert held.get("usr-runtime")? == 1
  assert held.get("self-hosting")? == 0
  assert edges.len() == 2
  assert [item for item in edges if item.path != "fleet/catalog.toml" or item.locator != "requires"].is_empty()
  assert [item for item in edges if item.provider == "moonbase-probe"].is_empty()
}
