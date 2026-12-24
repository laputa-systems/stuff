##! Captured upgrade baselines, discovery and planning behavior.

use baseline
use graph
use manifest
use plan
use values

const head = "dddddddddddddddddddddddddddddddddddddddd"
const stale = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
const old = "1111111111111111111111111111111111111111"
const upstream = "ffffffffffffffffffffffffffffffffffffffff"
const other_head = "9999999999999999999999999999999999999999"
const digest_a = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const digest_b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

pure status(name: Str) -> values.Object {
  {
    repository: name,
    default_sha: head,
    ci_sha: head,
    ci_state: "passed",
    ci_error: null,
    ci_exempt: false,
    workflows: [{name: "ci", state: "passed", url: null}],
    open_prs: [],
    upstream: null,
  }
}

pure captured(names: List[Str]) -> Result[values.Object] {
  baseline.from_status([status(name) for name in names])
}

pure edge(
  provider: Str,
  consumer: Str,
  revision: Str? = null,
  product: Str? = null,
  digests: List[Str] = [],
) -> graph.Edge {
  {
    provider,
    consumer,
    kind: "build",
    status: "observed",
    product,
    path: ".github/tools.lock.json",
    locator: "",
    resolved: null,
    revision,
    digests,
    conditions: [],
    reason: null,
  }
}

pure fixture(names: List[Str], edges: List[graph.Edge]) -> graph.Graph {
  let repositories = {name: name for name in names}
  {
    repositories,
    boundary: set.empty(),
    edges,
    coverage: {},
    unresolved: [],
    fingerprints: {},
    diagnostics: [],
    upstream: [],
    substitutions: [],
  }
}

pure actions(report: values.Object) -> Result[Map[Str, values.Object]] {
  let rows = values.field(report, "actions").require(List[values.Object])?
  Ok({[values.text(row, "id") ?? ""]: row for row in rows})
}

test baseline_classifies_captured_results_and_conflicts [error] {
  let rows = [
    status("acme/green"),
    status("acme/red").set("ci_state", "failed").set("workflows", [{name: "ci", state: "failed"}]),
    status("acme/old-red").set("ci_state", "failed")
      .set("ci_sha", stale)
      .set("workflows", [{name: "ci", state: "failed"}]),
    status("acme/stale").set("ci_sha", stale),
    status("acme/pending").set("workflows", [{name: "ci", state: "passed"}, {name: "lint", state: "pending"}]),
    status("acme/none").set("ci_state", "none").set("ci_sha", ""),
    status("acme/cancelled").set("ci_state", "cancelled").set("workflows", []),
    status("acme/broken").set("ci_error", "rate limited"),
    status("acme/exempt").set("ci_exempt", true),
    status("acme/conflicted").set("open_prs", [{number: 7, mergeable: "CONFLICTING"}]),
  ]
  let result = baseline.from_status(rows)?
  let entries = values.table(result, "repositories")?
  let expected: Map[Str, Str] = {
    "acme/green": "green",
    "acme/red": "failing",
    "acme/old-red": "historical-failure",
    "acme/stale": "stale",
    "acme/pending": "pending",
    "acme/none": "missing",
    "acme/cancelled": "missing",
    "acme/broken": "unavailable",
    "acme/exempt": "exempt",
    "acme/conflicted": "green",
  }
  for item in expected {
    let row = values.table(entries, item.key)?
    assert values.text(row, "state") == item.value
    assert baseline.qualified(row, null) == item.key in ["acme/green", "acme/conflicted"]
  }

  assert baseline.qualified(values.table(entries, "acme/exempt")?, "manual release smoke test")
  assert values.field(values.table(entries, "acme/conflicted")?, "conflicts").require(List[Int])? == [7]
}

test offline_status_preserves_unavailable_ci [error] {
  let offline = status("acme/offline").set("ci_error", "offline").set("workflows", null).set("open_prs", null)
  let entries = values.table(baseline.from_status([offline])?, "repositories")?
  let row = values.table(entries, "acme/offline")?
  assert values.text(row, "state") == "unavailable"
  assert ! baseline.qualified(row, null)
  assert values.rows(row, "workflows")?.is_empty()
  assert values.field(row, "conflicts").require(List[Int])?.is_empty()
  assert baseline.from_status([offline.set("workflows", 1)]) is Err(_)
  assert baseline.from_status([offline.set("open_prs", 1)]) is Err(_)
}

test baseline_blocks_only_its_branch_and_records_unaffected_failures [error] {
  let input = fixture(
    ["acme/base", "acme/app", "acme/other", "acme/solo"],
    [edge("acme/base", "acme/app", old), edge("acme/other", "acme/solo", old)],
  )
  let settings = manifest.decode("upgrades.toml", "version = 1")?
  let pending = status("acme/base").set("workflows", [{name: "ci", state: "pending"}])
  let failed = status("acme/unrelated").set("ci_state", "failed").set("workflows", [{name: "ci", state: "failed"}])
  let snapshot = baseline.from_status([pending, status("acme/app"), status("acme/other"), status("acme/solo"), failed])?
  let targets = [plan.parse_target(f"acme/base={head}")?, plan.parse_target(f"acme/other={head}")?]
  let report = plan.build(input, settings, snapshot, targets, null)?
  let rows = actions(report)?
  assert values.text(rows.get("upgrade:acme/base")?, "status") == "blocked"
  let reasons = values.field(rows.get("upgrade:acme/base")?, "blockers").require(List[Str])?
  assert ! [item for item in reasons if item.starts_with("baseline pending")].is_empty()
  assert values.text(rows.get("propagate:acme/app")?, "status") == "blocked"
  assert values.text(rows.get("upgrade:acme/other")?, "status") == "eligible"
  assert values.text(rows.get("propagate:acme/solo")?, "status") == "waiting"
  assert values.field(report, "unaffected_failures").require(List[Str])? == [
    "acme/unrelated: failing on the current tip: ci",
  ]
  let no_baseline = actions(plan.build(input, settings, null, [targets[1]], null)?)?
  for row in no_baseline {
    assert ! [item for item in values.field(row.value, "blockers").require(List[Str])? if "no baseline" in item].is_empty()
  }
}

test moving_and_unobserved_targets_are_rejected_or_blocked [error] {
  assert plan.parse_target("acme/base=latest") is Err(_)
  assert plan.parse_target("acme/base") is Err(_)
  let input = fixture(["acme/base", "acme/app"], [edge("acme/base", "acme/app", old)])
  let settings = manifest.decode("upgrades.toml", "version = 1")?
  let snapshot = captured(["acme/base", "acme/app"])?
  let report = plan.build(input, settings, snapshot, [plan.parse_target(f"acme/base={other_head}")?], null)?
  let blockers = values.field(actions(report)?.get("upgrade:acme/base")?, "blockers").require(List[Str])?
  assert ! [item for item in blockers if "is not the observed default-branch head" in item].is_empty()
}

test discovers_producer_ahead_and_fork_behind [error] {
  let input = fixture(["acme/base", "acme/app", "acme/fork"], [edge("acme/base", "acme/app", old)])
  let source = "version = 1\n[repos.\"acme/fork\".tracking]\nstrategy = \"merge\"\nupstream = \"up/fork\"\nreason = \"maintained patches\"\n"
  let settings = manifest.decode("upgrades.toml", source)?
  let track: values.Object = {
    parent: "up/fork",
    parent_branch: "main",
    parent_sha: upstream,
    ahead_by: 3,
    behind_by: 4,
    state: "diverged",
  }
  let snapshot = baseline.from_status(
    [status("acme/base"), status("acme/app"), status("acme/fork").set("upstream", track)],
  )?
  let targets = plan.discover(input, settings, snapshot, "", "")?
  assert [item.node for item in targets] == ["acme/base", "acme/fork"]
  assert [item.source for item in targets] == ["producer-ahead", "upstream-refresh"]
  assert [item.revision for item in targets] == [head, upstream]
}

test discovers_image_digest_repin_for_stale_consumers [error] {
  let image = "oci.example/tools"
  let component = "acme/stuff#image"
  var input = fixture(
    ["acme/stuff", component, "acme/old", "acme/new"],
    [
      edge(component, "acme/old", product: image, digests: [digest_a]),
      edge(component, "acme/new", product: image, digests: [digest_b]),
    ],
  )
  input.repositories = input.repositories.set(component, "acme/stuff")
  let source = "version = 1\n[components.\"acme/stuff\".image]\nsummary = \"tools image\"\npaths = [\"docker/\"]\nimages = [\"oci.example/tools\"]\n"
  let settings = manifest.decode("upgrades.toml", source)?
  let snapshot = captured(["acme/stuff", "acme/old", "acme/new"])?
  let approved = f"sha256:{digest_b}"
  let targets = plan.discover(input, settings, snapshot, image, approved)?
  assert targets.len() == 1 and targets[0].node == component
  assert targets[0].revision == approved and targets[0].source == "image-repin"
  assert targets[0].reason.ends_with("consumers pinning another: 1")
  let reverse = plan.discover(input, settings, snapshot, image, f"sha256:{digest_a}")?
  assert reverse.len() == 1 and reverse[0].source == "image-repin"
}

test holds_and_rollout_order_shape_actions [error] {
  let input = fixture(
    ["acme/base", "acme/api", "acme/web", "acme/frozen"],
    [edge("acme/base", "acme/api", old), edge("acme/base", "acme/web", old), edge("acme/base", "acme/frozen", old)],
  )
  let source = "version = 1\n[[holds]]\nrepository = \"acme/frozen\"\nreason = \"owner freeze\"\nreassess = \"after the launch\"\n[[rollouts]]\nname = \"schema\"\norder = [\"acme/api\", \"acme/web\"]\nreason = \"web reads the new API schema\"\n"
  let settings = manifest.decode("upgrades.toml", source)?
  let snapshot = captured(["acme/base", "acme/api", "acme/web", "acme/frozen"])?
  let report = plan.build(input, settings, snapshot, [plan.parse_target(f"acme/base={head}")?], null)?
  let rows = actions(report)?
  let frozen = rows.get("propagate:acme/frozen")?
  assert values.text(frozen, "status") == "held"
  assert values.field(frozen, "blockers").require(List[Str])? == ["held: owner freeze (reassess: after the launch)"]
  let web = rows.get("propagate:acme/web")?
  let api = rows.get("propagate:acme/api")?
  assert values.field(web, "prerequisites").require(List[Str])? == ["upgrade:acme/base", "propagate:acme/api"]
  assert values.field(api, "prerequisites").require(List[Str])? == ["upgrade:acme/base"]
}
