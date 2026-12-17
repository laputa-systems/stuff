##! Qualification evidence and resume gates for upgrade actions.

use evidence
use graph
use manifest
use plan
use values

const revision = "dddddddddddddddddddddddddddddddddddddddd"
const moved = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
const other_revision = "8888888888888888888888888888888888888888"
const candidate = "9999999999999999999999999999999999999999999999999999999999999999"
const published = "7777777777777777777777777777777777777777777777777777777777777777"
const old = "babababababababababababababababababababababababababababababababa"
const action_id = "upgrade:acme/base"

pure frozen_plan() -> values.Object {
  let actions: List[values.Object] = [
    {
      id: action_id,
      revision,
      canaries: [
        "acme/canary",
      ],
      status: "ready",
      prerequisites: [],
      blockers: [],
      because: [
        {
          provider: "acme/base",
          digests: [
            old,
          ],
        },
      ],
      milestones: [
        "researched",
        "source-prepared",
        "candidate-built",
        "producer-validated",
        "canaries-passed",
        "landed",
        "published-verified",
        "pins-promoted",
      ],
    },
    {
      id: "propagate:acme/app",
      prerequisites: [
        action_id,
      ],
      blockers: [],
      status: "ready",
      milestones: [
        "validated",
      ],
    },
    {
      id: "propagate:acme/canary",
      prerequisites: [
        action_id,
      ],
      blockers: [],
      status: "ready",
      milestones: [
        "validated",
      ],
    },
  ]
  {id: "plan-1", fingerprints: {inventory: "inventory-1", policy: "policy-1"}, actions}
}

pure baseline(sha: Str) -> values.Object {
  {repositories: {"acme/base": {default_sha: sha}, "acme/app": {default_sha: sha}, "acme/canary": {default_sha: sha}}}
}

pure records() -> List[values.Object] {
  let assessment: values.Object = {
    current: "release-1111111111111111111111111111111111111111",
    proposed: revision,
    sources: [
      "https://example.invalid/changelog",
      "https://example.invalid/advisory",
    ],
    changes: [
      {
        summary: "new default allocator",
        disposition: "migrated",
      },
      {
        summary: "drops old target",
        disposition: "not-applicable",
        reason: "target unsupported here",
      },
    ],
  }
  let selection: values.Object = {
    method: "install-receipt",
    path: "/work/candidate/bin/base",
    artifact_sha256: candidate,
  }
  [
    {
      action: action_id,
      milestone: "researched",
      result: "passed",
      assessment,
    },
    {
      action: action_id,
      milestone: "source-prepared",
      result: "passed",
      command: "git range-diff",
    },
    {
      action: action_id,
      milestone: "candidate-built",
      result: "passed",
      command: "make release",
      producer: {
        repository: "acme/base",
        revision,
      },
      artifacts: [
        {
          target: "linux-x64",
          sha256: candidate,
        },
        {
          target: "macos-arm64",
          sha256: candidate,
        },
      ],
    },
    {
      action: action_id,
      milestone: "producer-validated",
      result: "passed",
      command: "make test",
      producer: {
        revision,
      },
    },
    {
      action: action_id,
      milestone: "canaries-passed",
      result: "passed",
      command: "make test",
      consumer: {
        repository: "acme/canary",
        revision,
      },
      selection,
    },
    {
      action: action_id,
      milestone: "landed",
      result: "passed",
      command: "gh run watch",
      url: "https://example.invalid/run/1",
    },
    {
      action: action_id,
      milestone: "published-verified",
      result: "passed",
      command: "gh release download",
      url: "https://example.invalid/release",
      artifacts: [
        {
          target: "linux-x64",
          sha256: candidate,
        },
        {
          target: "macos-arm64",
          sha256: candidate,
        },
      ],
    },
  ]
}

pure assess(
  items: List[values.Object],
  captured: values.Object?,
  fingerprints: Map[Str, Str],
) -> Result[values.Object, Error] {
  evidence.check(frozen_plan(), {schema: 1, plan: "plan-1", records: items}, fingerprints, captured)
}

pure current() -> Map[Str, Str] { {inventory: "inventory-1", policy: "policy-1"} }

pure state(result: values.Object) -> Result[values.Object, Error] {
  let states = values.rows(result, "actions")?
  for row in states { return Ok(row) when values.text(row, "id") == action_id }
  fail "missing upgrade action"
}

pure problems(result: values.Object) -> Result[List[Str], Error] {
  values.field(state(result)?, "problems").require()
}

test publication_unblocks_consumers_and_resumes_promotion {
  let result = assess(records(), baseline(revision), current())?
  assert values.field(result, "ok") is true
  let row = state(result)?
  assert values.text(row, "next") == "pins-promoted"
  assert "published-verified" in values.field(row, "reached").require(List[Str])?
  assert set.from(values.field(result, "eligible").require(List[Str])?) == set.from(
    [action_id, "propagate:acme/app", "propagate:acme/canary"],
  )
  let before = assess(records()[..5], baseline(revision), current())?
  assert values.text(state(before)?, "next") == "landed"
  assert values.field(before, "eligible").require(List[Str])? == [action_id]
}

test failed_canary_blocks_consumers {
  var items = records()[..5]
  items[4] = items[4].set("result", "failed")
  let result = assess(items, baseline(revision), current())?
  let reached = values.field(state(result)?, "reached").require(List[Str])?
  assert reached[-1] == "producer-validated"
  assert ! [problem for problem in problems(result)? if "canaries-passed: recorded result 'failed'" in problem].is_empty()
  assert ! ("propagate:acme/app" in values.field(result, "eligible").require(List[Str])?)
}

test canary_must_identify_the_candidate_bytes {
  let selections: List[values.Object] = [
    {method: "PATH", artifact_sha256: candidate},
    {method: "install-receipt", artifact_sha256: candidate, path: "/usr/bin/base"},
    {method: "install-receipt", artifact_sha256: old},
    {method: "resolved-path", artifact_sha256: candidate},
  ]
  let messages = ["does not prove which bytes ran", "system tool", "previous artifact", "needs executable_sha256"]
  for index, selection in selections {
    var items = records()[..5]
    items[4] = items[4].set("selection", selection)
    let result = assess(items, baseline(revision), current())?
    assert ! [problem for problem in problems(result)? if messages[index] in problem].is_empty(), messages[index]
    assert ! ("propagate:acme/app" in values.field(result, "eligible").require(List[Str])?)
  }
}

test published_bytes_require_canary_requalification {
  var items = records()
  let artifacts = [{target: "linux-x64", sha256: published}, {target: "macos-arm64", sha256: published}]
  items[6] = items[6].set("artifacts", artifacts)
  let failed = assess(items, baseline(revision), current())?
  assert ! [problem for problem in problems(failed)? if "differ from the qualified candidate" in problem].is_empty()
  assert ! ("propagate:acme/app" in values.field(failed, "eligible").require(List[Str])?)
  let record: values.Object = {
    action: action_id,
    milestone: "published-verified",
    result: "passed",
    command: "make test",
    url: "https://example.invalid/run/2",
    consumer: {repository: "acme/canary", revision},
    selection: {method: "install-receipt", path: "/work/candidate/bin/base", artifact_sha256: published},
  }
  let recovered = assess(items + [record], baseline(revision), current())?
  assert values.field(recovered, "ok") is true
  assert "propagate:acme/app" in values.field(recovered, "eligible").require(List[Str])?
}

test moved_heads_wrong_producer_and_stale_inputs_invalidate_evidence {
  let moved_result = assess(records()[..5], baseline(moved), current())?
  assert ! [problem for problem in problems(moved_result)? if "moved from" in problem].is_empty()
  var wrong = records()[..3]
  wrong[2] = wrong[2].set("producer", {repository: "acme/base", revision: other_revision})
  let mismatch = assess(wrong, null, current())?
  assert ! [problem for problem in problems(mismatch)? if "the plan targets" in problem].is_empty()
  let changed = assess(records(), null, {inventory: "inventory-1", policy: "changed"})?
  assert values.field(changed, "stale_inputs").require(List[Str])? == [
    "policy inputs changed since the plan; replan and requalify the affected actions",
  ]
  assert values.field(changed, "ok") is false
  assert values.field(changed, "eligible").require(List[Str])?.is_empty()
}

test foundational_assessment_requires_sources_and_deferred_blocker {
  var items = records()[..1]
  let assessment: values.Object = {
    current: "a",
    proposed: revision,
    sources: [],
    changes: [{summary: "x", disposition: "deferred"}],
  }
  items[0] = items[0].set("assessment", assessment)
  let issues = problems(assess(items, baseline(revision), current())?)?
  assert ! [problem for problem in issues if "needs its sources" in problem].is_empty()
  assert ! [problem for problem in issues if "deferred needs a blocker" in problem].is_empty()
}

pure edge(consumer: Str, kind: Str) -> graph.Edge {
  {
    provider: "acme/base",
    consumer,
    kind,
    status: "observed",
    product: null,
    path: "tools.lock.json",
    locator: "",
    resolved: null,
    revision: null,
    digests: [old],
    conditions: [],
    reason: null,
  }
}

test planner_output_resumes_on_publication {
  let repos: Map[Str, Str] = {"acme/base": "acme/base", "acme/app": "acme/app", "acme/canary": "acme/canary"}
  let boundary: Set[Str] = set.from([])
  let graph_value = graph.Graph(
    repositories: repos,
    boundary:,
    edges: [edge("acme/app", "build"), edge("acme/canary", "build"), edge("acme/canary", "canary")],
    coverage: {},
    unresolved: [],
    fingerprints: current(),
    diagnostics: [],
    upstream: [],
    substitutions: [],
  )
  let policy = manifest.decode(
    "upgrades.toml",
    "version = 1\n[repos.\"acme/base\"]\ncritical = true\n[[repos.\"acme/base\".canaries]]\nconsumer = \"acme/canary\"\nreason = \"representative consumer\"\n",
  )?
  let green: values.Object = {state: "green", detail: "passed", default_sha: revision, conflicts: []}
  let captured: values.Object = {schema: 1, repositories: {"acme/base": green, "acme/app": green, "acme/canary": green}}
  let target = plan.Target(node: "acme/base", revision:, source: "explicit", reason: "test")
  let planned = plan.build(graph_value, policy, captured, [target], null)?
  let plan_id = values.field(planned, "id")
  let result = evidence.check(planned, {schema: 1, plan: plan_id, records: records()}, current(), captured)?
  assert values.field(result, "ok") is true
  assert values.text(state(result)?, "next") == "pins-promoted"
  assert set.from(values.field(result, "eligible").require(List[Str])?) == set.from(
    [action_id, "propagate:acme/app", "propagate:acme/canary"],
  )
}

test stale_inventory_and_skipped_milestones_block_resume {
  let changed = assess(records(), null, {inventory: "inventory-2", policy: "policy-1"})?
  assert values.field(changed, "stale_inputs").require(List[Str])? == [
    "inventory inputs changed since the plan; replan and requalify the affected actions",
  ]
  assert values.field(changed, "eligible").require(List[Str])?.is_empty()
  let entries = records()
  let skipped = assess(entries[..4] + [entries[6]], baseline(revision), current())?
  assert ! [problem for problem in problems(skipped)? if "skip the earlier milestone canaries-passed" in problem].is_empty()
  assert ! ("propagate:acme/app" in values.field(skipped, "eligible").require(List[Str])?)
}
