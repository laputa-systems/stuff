use facts
use intent
use views

pure fixture() -> intent.Object {
  {
    workspace: {
      root: "/unused",
      personal_owner: "owner",
    },
    repos: {
      owner: {
        continuous: [
          "tool",
        ],
        build: [
          "build",
        ],
        smolith: [
          "tool",
        ],
        held: [
          "tool",
        ],
        ignored: [
          "tool",
          "IGNORE",
        ],
        other: [
          "tool",
        ],
      },
      org: {
        venus: [
          "system",
        ],
        runtime: [
          "tool",
        ],
        node: [
          "build",
        ],
        ctl: [
          "tool",
        ],
        pending: [],
      },
    },
    policy: {
      "org/venus": {tier: 1},
      "org/runtime": {tier: 1},
      "org/node": {tier: 1},
      "org/ctl": {tier: 1},
      "owner/continuous": {
        standing: "continuous",
      },
      "owner/build": {
        standing: "demand-driven",
      },
      "owner/smolith": {
        standing: "demand-driven",
      },
      "owner/held": {
        standing: "scoped-hold",
        pause: {
          scope: "feature and research work",
        },
      },
      "owner/ignored": {
        management_exclusion: {
          reason: "the ones you cant resolve are out of scope",
        },
      },
    },
    campaigns: {
      "python-jit": {
        repositories: [
          "owner/build",
        ],
        disposition: "paused",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "smolith-http": {
        repositories: [
          "owner/smolith",
        ],
        disposition: "retired",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "laputa-venus": {
        repositories: [
          "org/venus",
        ],
        disposition: "active",
        environment: "dev-dri",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "stats-ns4": {
        repositories: [
          "org/ctl",
        ],
        disposition: "completed",
        outcome: "accepted",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "staffed-work": {
        repositories: [
          "org/runtime",
        ],
        disposition: "active",
        assignment: "Another lane",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "staffed-second": {
        repositories: [
          "org/runtime",
        ],
        disposition: "active",
        assignment: "Second lane",
        reconciliation: {
          sources: [],
        },
      },
      "staffed-third": {
        repositories: [
          "org/ctl",
        ],
        disposition: "active",
        assignment: "Third lane",
        reconciliation: {
          sources: [],
        },
      },
      "staffed-fourth": {
        repositories: [
          "org/ctl",
        ],
        disposition: "active",
        assignment: "Fourth lane",
        reconciliation: {
          sources: [],
        },
      },
      "paused-host": {
        repositories: [
          "org/runtime",
        ],
        disposition: "paused",
        reconciliation: {
          sources: [],
        },
      },
      "paused-benchmarks": {
        repositories: [
          "org/ctl",
        ],
        disposition: "paused",
        reconciliation: {
          sources: [],
        },
      },
      compatibility: {
        repositories: [
          "org/ctl",
        ],
        disposition: "active",
        reconciliation: {
          sources: [],
        },
      },
      completion: {
        repositories: [
          "org/runtime",
        ],
        disposition: "active",
        reconciliation: {
          sources: [],
        },
      },
      integration: {
        repositories: [
          "org/runtime",
        ],
        disposition: "active",
        reconciliation: {
          sources: [],
        },
      },
      "node-icu": {
        repositories: [
          "org/node",
        ],
        disposition: "retired",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "node-crypto": {
        repositories: [
          "org/node",
        ],
        disposition: "active",
        next: "Complete crypto (CTRS-248)",
        evidence: [
          {
            source: "https://example.invalid/pull/62",
          },
        ],
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
      "usr-xsh": {
        repositories: [
          "owner/other",
        ],
        disposition: "active",
        reconciliation: {
          sources: [
            {
              ref: "https://example.invalid/plan",
              revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            },
          ],
        },
      },
    },
  }
}

pure request(data: intent.Object, selected: List[Str], names: List[Str]) -> Result[views.Snapshot, Error] {
  let raw: intent.Object = {freshness: "offline", select: {repos: selected}, views: names}
  views.normalize_snapshot(raw, views.inventory(data)?)
}

pure project(
  data: intent.Object,
  observations: intent.Object,
  selected: List[Str],
  names: List[Str],
) -> Result[intent.Object, Error] {
  let result = views.project(
    data,
    intent.intent_revision(data)?,
    observations,
    request(data, selected, names)?,
    "2026-12-11T00:00:00Z",
  )?
  intent.object_at(result, "results")
}

pure rows(result: intent.Object, name: Str) -> Result[List[intent.Object], Error] {
  intent.field(intent.object_at(result, name)?, "items").require()
}

pure row(items: List[intent.Object], name: Str) -> Result[intent.Object, Error] {
  for item in items { return Ok(item) when intent.field(item, "id") == name }
  fail f"missing {name}"
}

pure ids(items: List[intent.Object]) -> Result[List[Str], Error] {
  Ok([intent.field(item, "id").require(Str)? for item in items])
}

proc collect_offline(
  data: intent.Object,
  selected: List[Str],
  names: List[Str],
  root: Path,
) -> Result[intent.Object, Error] {
  let snapshot = request(data, selected, names)?
  env ({
    XDG_CACHE_HOME: f"{root}/cache",
    REPOMOD_ROOT: f"{root}/repos",
    GITHUB_API_URL: "http://127.0.0.1:1",
    GH_ENTERPRISE_TOKEN: "offline-only",
  }) {
    facts.collect(data, snapshot, root, 0)?
  }?
}

test owner_scopes_offline { |ctx|
  let data = fixture()
  let root = test.temp_dir(ctx, name: "offline")?
  let selected = [
    "owner/continuous",
    "owner/build",
    "owner/smolith",
    "owner/held",
    "owner/ignored",
    "org/venus",
    "org/ctl",
  ]
  let snapshot = request(data, selected, ["repositories", "campaigns", "ready", "blockers", "conflicts", "status"])?
  let before = intent.fingerprint(data)?
  let original_campaigns = intent.object_at(data, "campaigns")?
  let venus_without_host_probe = intent.object_at(original_campaigns, "laputa-venus")?.remove("environment")
  let offline_data = data.set("campaigns", original_campaigns.set("laputa-venus", venus_without_host_probe))
  let observed = collect_offline(offline_data, selected, snapshot.views, root)?
  let sources = intent.object_at(observed, "sources")?
  assert intent.field(intent.object_at(sources, "campaign_reconciliation")?, "complete") is true
  assert intent.field(intent.object_at(sources, "campaign_source_freshness")?, "complete") is false
  assert intent.field(intent.object_at(sources, "open_prs")?, "complete") is false
  let result = project(data, observed.set("environments", {"dev-dri": false}), selected, snapshot.views)?
  let repositories = rows(result, "repositories")?
  assert intent.field(row(repositories, "owner/continuous")?, "readiness") is "continuous_without_task"
  assert intent.field(row(repositories, "owner/build")?, "readiness") is "demand_driven_without_task"
  assert intent.field(intent.object_at(row(repositories, "owner/held")?, "pause")?, "scope") is "feature and research work"
  assert intent.field(row(repositories, "owner/ignored")?, "management") is "ignored"
  assert intent.field(row(repositories, "owner/ignored")?, "pause") == null
  let campaigns = rows(result, "campaigns")?
  assert intent.field(row(campaigns, "python-jit")?, "disposition") is "paused"
  assert intent.field(row(campaigns, "smolith-http")?, "disposition") is "retired"
  let venus = row(campaigns, "laputa-venus")?
  let reasons = intent.field(venus, "reasons").require(List[intent.Object])?
  assert ! [reason for reason in reasons if intent.field(reason, "code") is "environment_required" and intent.field(
    reason,
    "ref",
  ) is "dev-dri"].is_empty()
  assert intent.field(row(campaigns, "stats-ns4")?, "outcome") is "accepted"
  assert "stats-ns4" not in ids(rows(result, "ready")?)?
  assert rows(result, "conflicts")?.is_empty()
  assert intent.fingerprint(data)? == before
}

test management_exclusions_remain_visible_without_observations { |ctx|
  let data = fixture()
  let root = test.temp_dir(ctx, name: "excluded")?
  let directory = root / "dependencies" / "v1"
  directory.mkdir()
  (directory / "index.json").write_atomic("{\"repositories\": {}}")
  let selected = ["owner/ignored", "owner/continuous"]
  let observed = collect_offline(data, selected, ["repositories", "ready", "blockers", "dependencies"], root)?
  let result = project(data, observed, selected, ["repositories", "ready", "blockers", "dependencies"])?
  let excluded = row(rows(result, "repositories")?, "owner/ignored")?
  assert intent.field(excluded, "management") is "ignored"
  assert intent.field(excluded, "readiness") is "ignored"
  assert intent.field(excluded, "archived") == null and intent.field(excluded, "pause") == null
  assert ! intent.field(excluded, "tags").require(List[Str])?.is_empty()
  assert intent.field(intent.object_at(excluded, "management_exclusion")?, "reason") is "the ones you cant resolve are out of scope"
  let sources = intent.object_at(observed, "sources")?
  let errors = intent.object_at(intent.object_at(sources, "github.metadata")?, "errors")?
  assert "owner/continuous" in errors and "owner/ignored" not in errors
  let dependency_errors = intent.object_at(intent.object_at(sources, "dependency_inventory")?, "errors")?
  assert intent.field(dependency_errors, "owner/continuous") is "no inventory entry"
  assert "owner/ignored" not in dependency_errors
  assert rows(result, "ready")?.is_empty()
  assert rows(result, "blockers")?.is_empty()
}

test curated_work_distinguishes_staffed_and_closed_actions [error] {
  let data = fixture()
  let selected = ["org/runtime", "org/node", "org/ctl"]
  let observations: intent.Object = {
    metadata: {"org/runtime": {archived: false}, "org/node": {archived: false}, "org/ctl": {archived: false}},
  }
  let result = project(data, observations, selected, ["brief", "campaigns", "ready"])?
  let brief = intent.object_at(result, "brief")?
  let staffed = intent.field(brief, "staffed").require(List[Str])?
  let ready = ids(rows(result, "ready")?)?
  for name in ["staffed-work", "staffed-second", "staffed-third", "staffed-fourth"] {
    assert name in staffed and name not in ready
  }

  assert "node-icu" not in ready and "node-icu" not in staffed
  assert "node-crypto" in ready
  for name in ["compatibility", "completion", "integration"] { assert name in ready }
  let campaigns = rows(result, "campaigns")?
  assert intent.field(row(campaigns, "paused-host")?, "readiness") is "paused"
  assert intent.field(row(campaigns, "paused-benchmarks")?, "readiness") is "paused"
  assert intent.field(row(campaigns, "node-icu")?, "readiness") is "retired"
  let crypto = row(campaigns, "node-crypto")?
  assert (intent.field(crypto, "next").require(Str)?).ends_with("(CTRS-248)")
  let evidence = intent.field(crypto, "evidence").require(List[intent.Object])?
  assert (intent.field(evidence[0], "source").require(Str)?).ends_with("/pull/62")
}

test reconciliation_coverage_tracks_selected_campaigns { |ctx|
  var data = fixture()
  var campaigns = intent.object_at(data, "campaigns")?
  let jit = intent.object_at(campaigns, "python-jit")?.set("reconciliation", {unresolved: "roadmap not visible"})
  let retired = intent.object_at(campaigns, "smolith-http")?.remove("reconciliation")
  campaigns = campaigns.set("python-jit", jit).set("smolith-http", retired)
  data = data.set("campaigns", campaigns)
  let root = test.temp_dir(ctx, name: "reconciliation")?
  let cases = ["owner/build", "owner/smolith", "owner/continuous"]
  for selected in cases {
    let observed = collect_offline(data, [selected], ["campaigns", "conflicts"], root)?
    let coverage = intent.object_at(intent.object_at(observed, "sources")?, "campaign_reconciliation")?
    let errors = intent.object_at(coverage, "errors")?
    if selected == "owner/build" {
      assert intent.field(errors, "python-jit") is "roadmap not visible"
      assert errors.len() == 1
      assert intent.field(coverage, "complete") is false
    } else if selected == "owner/smolith" {
      assert intent.field(errors, "smolith-http") is "no reviewed campaign sources recorded"
      assert errors.len() == 1
      assert intent.field(coverage, "complete") is false
    } else {
      assert errors.is_empty()
      assert intent.field(coverage, "complete") is true
    }
  }
}

test reconciliation_reports_reviewed_conflict { |ctx|
  var data = fixture()
  var campaigns = intent.object_at(data, "campaigns")?
  var usr = intent.object_at(campaigns, "usr-xsh")?
  let review = intent.object_at(usr, "reconciliation")?.set(
    "conflict",
    {code: "fixture_disagreement", detail: "Two reviewed sources disagree"},
  )
  usr = usr.set("reconciliation", review)
  campaigns = campaigns.set("usr-xsh", usr)
  data = data.set("campaigns", campaigns)
  let root = test.temp_dir(ctx, name: "conflict")?
  let observed = collect_offline(data, ["owner/other"], ["conflicts"], root)?
  let conflicts = intent.field(observed, "conflicts").require(List[intent.Object])?
  assert conflicts.len() == 1 and intent.field(conflicts[0], "campaign") is "usr-xsh"
  assert ! intent.field(conflicts[0], "sources").require(List[intent.Object])?.is_empty()
  assert intent.field(intent.object_at(intent.object_at(observed, "sources")?, "campaign_reconciliation")?, "complete") is true
  let result = project(data, observed, ["owner/other"], ["conflicts"])?
  assert rows(result, "conflicts")?.len() == 1
}

test second_campaign_does_not_change_venus_readiness [error] {
  var data = fixture()
  let venus = intent.object_at(intent.object_at(data, "campaigns")?, "laputa-venus")?
  let alone: intent.Object = {"laputa-venus": venus}
  data = data.set("campaigns", alone)
  let selected = ["org/venus"]
  let observed: intent.Object = {metadata: {"org/venus": {archived: false}}, environments: {"dev-dri": true}}
  let names = ["brief", "campaigns", "ready"]
  let before = project(data, observed, selected, names)?
  let original = row(rows(before, "campaigns")?, "laputa-venus")?
  assert intent.field(original, "readiness") is "ready"
  let independent: intent.Object = {
    repositories: [
      "org/venus",
    ],
    disposition: "active",
    assignment: "Another lane",
    reconciliation: {
      sources: [
        {
          ref: "https://example.invalid/plan",
          revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        },
      ],
    },
  }
  data = data.set("campaigns", alone.set("laputa-independent", independent))
  let after = project(data, observed, selected, names)?
  let campaigns = rows(after, "campaigns")?
  assert intent.fingerprint(row(campaigns, "laputa-venus")?)? == intent.fingerprint(original)?
  assert intent.field(row(campaigns, "laputa-independent")?, "readiness") is "coordinate_assignment"
  assert ids(rows(after, "ready")?)? == ["laputa-venus"]
  assert intent.field(intent.object_at(after, "brief")?, "staffed").require(List[Str])? == ["laputa-independent"]
}

test only_a_start_prerequisite_holds_back_ready_work [error] {
  var data = fixture()
  let campaigns = intent.object_at(data, "campaigns")?
  let venus = intent.object_at(campaigns, "laputa-venus")?
  let other = intent.object_at(campaigns, "usr-xsh")?
  let observed: intent.Object = {metadata: {"org/venus": {archived: false}}, environments: {"dev-dri": true}}
  for point in ["start", "qualified", "adopted", "accepted"] {
    let requires: intent.Object = {[point]: ["usr-xsh"]}
    data = data.set("campaigns", {"laputa-venus": venus.set("requires", requires), "usr-xsh": other})
    let result = project(data, observed, ["org/venus"], ["campaigns", "ready"])?
    let found = row(rows(result, "campaigns")?, "laputa-venus")?
    let waits = intent.field(found, "waits").require(List[intent.Object])?
    assert waits.len() == 1 and intent.field(waits[0], "campaign") is "usr-xsh" and intent.field(waits[0], "before") == point
    let expected: List[Str] = if point == "start" { [] } else { ["laputa-venus"] }
    assert ids(rows(result, "ready")?)? == expected
  }

  let met = other.set("disposition", "completed").set("outcome", "accepted")
  data = data.set("campaigns", {"laputa-venus": venus.set("requires", {start: ["usr-xsh"]}), "usr-xsh": met})
  let result = project(data, observed, ["org/venus"], ["campaigns", "ready"])?
  assert intent.field(row(rows(result, "campaigns")?, "laputa-venus")?, "waits").require(List[Any])?.is_empty()
  assert ids(rows(result, "ready")?)? == ["laputa-venus"]
}

test tier_selection_is_explicit_and_defaults_to_four [error] {
  let data = fixture()
  let policies = intent.object_at(data, "policy")?
  let policy = intent.object_at(policies, "owner/continuous")?.set("tier", 2)
  let updated = data.set("policy", policies.set("owner/continuous", policy))
  let inventory = views.inventory(updated)?
  assert intent.field(inventory.get("owner/continuous")?, "tier") is 2
  assert intent.field(inventory.get("owner/ignored")?, "tier") is 4
  assert intent.field(inventory.get("owner/other")?, "tier") is 4
  let selection: intent.Object = {select: {tiers: [2]}, freshness: "offline"}
  let chosen = views.normalize_snapshot(selection, inventory)?
  assert chosen.repositories == ["owner/continuous"]
  let invalid: intent.Object = {select: {tiers: [5]}}
  assert views.normalize_snapshot(invalid, inventory) is Err(_)
}

test readiness_limits_mixed_campaigns_to_eligible_repositories [error] {
  var data = fixture()
  var policies = intent.object_at(data, "policy")?
  policies = policies.set("org/venus", {tier: 1}).set("org/runtime", {tier: 3}).set("org/ctl", {tier: 2})
  data = data.set("policy", policies)
  let active: intent.Object = {repositories: ["org/venus", "org/runtime"], objective: "Qualify desktop", disposition: "active"}
  let unnamed: intent.Object = {repositories: ["org/ctl"], disposition: "active"}
  let named = unnamed.set("objective", "Serve a named consumer")
  let frozen: intent.Object = {repositories: ["org/runtime"], objective: "Routine work", disposition: "active"}
  data = data.set("campaigns", {mixed: active, unnamed, named, frozen})
  let metadata: intent.Object = {"org/venus": {archived: false}, "org/runtime": {archived: false}, "org/ctl": {archived: false}}
  let result = project(data, {metadata}, ["org/venus", "org/runtime", "org/ctl"], ["campaigns", "ready", "blockers"])?
  let ready = rows(result, "ready")?
  assert ids(ready)? == ["mixed", "named"]
  assert intent.field(row(ready, "mixed")?, "repositories").require(List[Str])? == ["org/venus"]
  let campaigns = rows(result, "campaigns")?
  assert intent.field(row(campaigns, "mixed")?, "repositories").require(List[Str])? == ["org/venus", "org/runtime"]
  assert intent.field(row(campaigns, "frozen")?, "readiness") is "investment_excluded"
  assert intent.field(row(campaigns, "unnamed")?, "readiness") is "investment_excluded"
}

test readiness_keeps_other_participants_holds_and_observation_requirements [error] {
  var data = fixture()
  let policies = intent.object_at(data, "policy")?
  let held: intent.Object = {tier: 2, standing: "scoped-hold", pause: {scope: "research"}}
  data = data.set("policy", policies.set("org/runtime", held))
  let active: intent.Object = {repositories: ["org/venus", "org/runtime"], objective: "Qualify desktop", disposition: "active"}
  data = data.set("campaigns", {mixed: active})
  let observed: intent.Object = {metadata: {"org/venus": {archived: false}, "org/runtime": {archived: false}}}
  let held_result = project(data, observed, ["org/venus"], ["ready", "blockers"])?
  assert rows(held_result, "ready")?.is_empty()
  assert intent.field(row(rows(held_result, "blockers")?, "mixed")?, "readiness") is "scope_review_required"
  let tier_request: intent.Object = {select: {tiers: [1]}, views: ["ready"], freshness: "offline"}
  let tiered = views.normalize_snapshot(tier_request, views.inventory(data)?)?
  let tier_result = views.project(data, "fixture", observed, tiered, "2026-01-01T00:00:00Z")?
  assert rows(intent.object_at(tier_result, "results")?, "ready")?.is_empty()
  data = data.set("policy", policies)
  let missing = project(data, {metadata: {"org/venus": {archived: false}}}, ["org/venus"], ["ready", "blockers"])?
  assert rows(missing, "ready")?.is_empty()
  assert intent.field(row(rows(missing, "blockers")?, "mixed")?, "readiness") is "repository_unverified"
  data = data.set("campaigns", {mixed: active.set("repositories", ["org/venus", "org/pending"])})
  let pending = project(data, observed, ["org/venus"], ["ready", "blockers"])?
  assert rows(pending, "ready")?.is_empty()
  assert intent.field(row(rows(pending, "blockers")?, "mixed")?, "readiness") is "management_excluded"
}
