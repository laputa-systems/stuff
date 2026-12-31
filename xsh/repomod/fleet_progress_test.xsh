##! Orchestration progress preserves current coverage and compares only paired repositories.
use fleet_evidence as evidence
use fleet_history as history
use fleet_progress_view as progress

pure measured(name: Str, files: Map[Str, Int], lines: Map[Str, Int], ci: Int, make: Int) -> evidence.Language {
  evidence.Language(name:, commit: "commit", comparison_commit: null, eligible_entries: [], eligible_files: [], orchestration: {}, roles: {}, runs: {}, recipes: {}, files_left: 0, entries_left: 0, bootstrap: 0, legacy_runtimes: [], native_builds: null, eligible_files_by_language: files, eligible_lines_by_language: lines, eligible_ci_runs: ci, eligible_make_recipes: make)
}

test orchestration_pairs_only_shared_repositories_and_keeps_current_totals [error] {
  let old = [measured("a", {python: 4}, {python: 40}, 3, 2), measured("gone", {python: 90}, {python: 900}, 90, 90)]
  let now = [measured("a", {python: 2}, {python: 20}, 1, 1), measured("new", {python: 7}, {python: 70}, 4, 3)]
  let rows = history.orchestration_progress(old, now, true)
  let python = [row for row in rows if row.metric == "Python eligible files"][0]
  assert python.current == 9 and python.before == 4 and python.after == 2 and python.compared == 1
  let lines = [row for row in rows if row.metric == "Python eligible lines"][0]
  assert lines.current == 90 and lines.before == 40 and lines.after == 20
  let ci = [row for row in rows if row.metric == "CI run blocks"][0]
  assert ci.current == 5 and ci.before == 3 and ci.after == 1
  let make = [row for row in rows if row.metric == "Make recipes"][0]
  assert make.current == 4 and make.before == 2 and make.after == 1
  let html = progress.orchestration(rows, "then", "now")?
  assert "Python eligible lines" in html and "40" in html and "20" in html
}

test missing_or_incompatible_history_is_not_zero [error] {
  let now = [measured("a", {shell: 1}, {shell: 8}, 0, 0)]
  for rows in [history.orchestration_progress([], now, true), history.orchestration_progress(now, now, false)] {
    assert rows[0].before == null and rows[0].after == null and rows[0].compared == 0
    let html = progress.orchestration(rows, "", "today")?
    assert "Not comparable" in html
  }
  assert history.orchestration_progress([], [], true).is_empty()
}
