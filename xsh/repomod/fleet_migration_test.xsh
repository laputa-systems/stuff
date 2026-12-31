##! Migration uses the measured eligible sources and pins every link to its observation.
use fleet.intent
use fleet_evidence as evidence
use fleet_migration_view as migration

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
  let html = migration.drill(row)
  assert "github.com/acme/demo/blob/abc123/a%20%23.sh#L1" in html
  assert "github.com/acme/demo/blob/abc123/Makefile#L9" in html
  assert "echo &lt;value&gt;" in html
  assert "unobserved in dependency snapshot" in html
  assert "matches dependency snapshot" in migration.drill({...row, comparison_commit: "abc123"})
  assert "different from dependency snapshot; freshness unobserved" in migration.drill({...row, comparison_commit: "def456"})
}
