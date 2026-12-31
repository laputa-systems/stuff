##! Migration uses the measured eligible sources and pins every link to its observation.
use dependency_preview as preview
use fleet.intent
use fleet_evidence as evidence
use fleet_migration_view as migration
use fleet_preview

test eligible_sources_include_lines_and_escape_commands [error] {
  let raw = codec.decode("json", """
  {"commit":"abc123","files":{},"shapes":{"ci_runs":{},"make_recipes":{}},
   "totals":{"eligible_files":1,"ci_runs":1,"make_recipes":0,"legacy_runtimes":[]},
   "eligible":{"files":[{"path":"a #.sh","language":"shell","lines":12}],
     "entries":[{"path":"Makefile","line":9,"kind":"ci-run","name":"run","command":"echo <value>"}]}}
  """)?.require(intent.Object)?
  let row = evidence.language("acme/demo", raw)?
  assert row.eligible_files_by_language.get("shell")? == 1
  assert row.eligible_lines_by_language.get("shell")? == 12
  assert row.eligible_ci_runs == 1 and row.eligible_make_recipes == 0
  let html = migration.drill(row, 3)
  assert "data-item data-tiers=\"3\"" in html
  assert "github.com/acme/demo/blob/abc123/a%20%23.sh#L1" in html
  assert "github.com/acme/demo/blob/abc123/Makefile#L9" in html
  assert "echo &lt;value&gt;" in html
  assert "unobserved in dependency snapshot" in html
  assert "matches dependency snapshot" in migration.drill({...row, comparison_commit: "abc123"}, 3)
  assert "different from dependency snapshot; freshness unobserved" in migration.drill({...row, comparison_commit: "def456"}, 3)
}

test default_head_never_uses_missing_or_failed_metadata [error] {
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let remote: intent.Object = {sha: sha, observed_at: "2026-12-31T12:00:00Z", age_seconds: 120, error: null}
  let head = evidence.default_head(remote)
  assert head != null and head.sha == sha and head.age_seconds == 120
  assert evidence.default_head(remote.set("sha", null)) == null
  assert evidence.default_head(remote.set("sha", "abc")) == null
  assert evidence.default_head(remote.set("error", "unavailable")) == null
  assert evidence.default_head(remote.set("observed_at", null)) == null
  assert evidence.default_head(remote.set("age_seconds", -1)) == null
  let raw = codec.decode("json", """
  {"commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","files":{},"shapes":{"ci_runs":{},"make_recipes":{}},
   "totals":{"eligible_files":0,"ci_runs":0,"make_recipes":0,"legacy_runtimes":[]},
   "eligible":{"files":[],"entries":[]}}
  """)?.require(intent.Object)?
  let row = evidence.language("acme/demo", raw)?
  let current = migration.drill({...row, default_head: head}, 3)
  assert "current at default-branch observation 2026-12-31T12:00:00Z" in current
  assert "cached; age 120s" in current
  let recent = evidence.default_head(remote.set("age_seconds", 0))
  assert "fresh or recently cached; age 0s" in migration.drill({...row, default_head: recent}, 3)
  let changed = evidence.default_head(remote.set("sha", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
  assert "stale at default-branch observation" in migration.drill({...row, default_head: changed}, 3)
}

test dashboard_uses_the_remote_observation [fs, process, env, time, error] { |ctx|
  let fixture = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let dependencies = preview.load(fixture, set.empty())?
  let data = fleet_preview.load(fixture, dependencies.graph.repositories)?
  let row = [item for item in data.evidence.languages if item.name == "laputa-systems/xsh"][0]
  assert row.default_head != null
  assert row.default_head.sha == "cccccccccccccccccccccccccccccccccccccccc"
  assert "stale at default-branch observation 2026-11-12T08:55:00.000Z" in migration.drill(row, 3)
  assert "cached; age 300s" in migration.drill(row, 3)
}

test stale_and_unobserved_zero_inventory_remains_visible_on_page [fs, process, env, time, error] { |ctx|
  let fixture = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let dependencies = preview.load(fixture, set.empty())?
  let data = fleet_preview.load(fixture, dependencies.graph.repositories)?
  let raw = codec.decode("json", """
  {"commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","files":{},"shapes":{"ci_runs":{},"make_recipes":{}},
   "totals":{"eligible_files":0,"ci_runs":0,"make_recipes":0,"legacy_runtimes":[]},
   "eligible":{"files":[],"entries":[]}}
  """)?.require(intent.Object)?
  let base = evidence.language("acme/zero", raw)?
  let head = evidence.DefaultHead(sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", observed_at: "2026-12-31T12:00:00Z", age_seconds: 0)
  let rows = [
    {...base, name: "acme/stale-zero", default_head: head},
    {...base, name: "acme/unobserved-zero"},
    {...base, name: "acme/current-zero", default_head: {...head, sha: base.commit}},
  ]
  let html = migration.page({...data, evidence: {...data.evidence, languages: rows}})?
  assert "acme/stale-zero · stale at default-branch observation" in html
  assert "acme/unobserved-zero · unobserved in dependency snapshot" in html
  assert "acme/current-zero · current at default-branch observation" not in html
}
