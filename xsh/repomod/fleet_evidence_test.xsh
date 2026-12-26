##! Measured evidence covers visible repositories only and keeps gaps explicit.
use fleet.intent
use fleet_evidence as evidence
use fleet_text as text

const measured = """
{
  "schema": 3,
  "fleet": {"repositories": 2, "runner_minutes": 999},
  "repositories": {
    "acme/open": {
      "sufficient": true,
      "window_days": 7,
      "critical_job": {"name": "ci / test", "p90_seconds": 90},
      "default_branch": {"success_rate": 0.5},
      "runner_minutes": 70
    },
    "acme/quiet": {"sufficient": false, "window_days": 28, "critical_job": null, "default_branch": {}, "runner_minutes": null},
    "acme/secret": {"sufficient": true, "window_days": 7, "critical_job": null, "default_branch": {}, "runner_minutes": 900}
  }
}
"""

proc document(source: Str) -> Result[intent.Object, Error] { codec.decode("json", source)?.require() }

test ci_aggregates_leave_out_hidden_repositories [error] {
  let rows = evidence.pipelines(document(measured)?, set.from(["acme/open", "acme/quiet"]))?
  assert [row.name for row in rows] == ["acme/open", "acme/quiet"]
  assert rows[0].job == "ci / test" and rows[0].job_p90 == 90.0 and rows[0].minutes == 70.0
  assert rows[0].green_p90 == null
  assert rows[1].job == "" and rows[1].job_p90 == null and rows[1].minutes == null
}

test an_unknown_ci_schema_is_refused [error] {
  if let Ok(_) = evidence.pipelines(document("{\"schema\": 2, \"repositories\": {}}")?, set.empty()) {
    fail "accepted schema 2"
  }
}

test fixture_replacements_separate_use_exception_and_approval [fs, process, env, time, error] { |ctx|
  let fixture = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let shown = set.from([
    "joshuarli/ctrs",
    "joshuarli/img",
    "joshuarli/kache",
    "joshuarli/pytest-parallel",
    "laputa-systems/python-build",
    "laputa-systems/ssh-build",
    "laputa-systems/xsh",
  ])
  let found = evidence.load(fixture, fixture / "inventory", shown, text.visibility(shown.to_list(), []))?
  let rows = {row.producer: row for row in found.replacements}
  let python = rows.get("laputa-systems/python-build")?
  assert ([item.consumer for item in python.incumbents] |> sort |> collect()) == ["joshuarli/img", "joshuarli/pytest-parallel", "laputa-systems/xsh"]
  assert python.releases[0].version == "3.15.1"
  assert rows.get("joshuarli/pytest-parallel")?.releases.is_empty()
  assert rows.get("laputa-systems/ssh-build")?.exempt.len() == 1

  let pair = ["laputa-systems/python-build", "laputa-systems/xsh"]
  let fewer = evidence.load(fixture, fixture / "inventory", set.from(pair), text.visibility(pair, []))?
  let left = [row for row in fewer.replacements if row.producer == "laputa-systems/python-build"][0]
  assert [item.consumer for item in left.incumbents] == ["laputa-systems/xsh"]
  assert [row.name for row in fewer.languages if row.name not in ["laputa-systems/python-build", "laputa-systems/xsh"]].is_empty()
}
