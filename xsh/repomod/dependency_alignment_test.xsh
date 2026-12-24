##! Offline upgrade, alignment and role-choice rendering fixtures.
use dependency_alignment as view
use dependency_insights as insights
use dependency_migrations as migrations
use dependency_model as model
use dependency_roles as roles

pure component() -> model.Component {
  model.Component(purl: "pkg:cargo/a%3Cb", ecosystem: "cargo", name: "a<b", display_name: "a<b")
}

pure uses() -> List[insights.VersionUse] {
  [insights.VersionUse("1.0", ["acme/one", "acme/<two>"]), insights.VersionUse("2.0", ["acme/three"])]
}

pure upgrade() -> insights.Outdated { insights.Outdated(component(), "3.0", uses()) }

pure migration() -> migrations.Pair {
  migrations.Pair(
    migration: migrations.Migration(name: "a<b", target: "a-new", reason: "safe & sound", command: "run <this>"),
    row: upgrade(),
  )
}

pure drift() -> insights.Split { insights.Split(component(), "2.0", .Latest, uses()) }

pure role() -> insights.RoleUse {
  let policy = roles.Role(
    name: "tool<role>",
    ecosystem: "cargo",
    preferred: "good",
    options: {good: set.from(["good"]), old: set.from(["old-package"])},
    option_order: ["good", "old"],
    complements: set.empty(),
    exceptions: {},
    bans: [roles.BanRule("old", .Exact)],
  )
  insights.RoleUse(
    role: policy,
    options: {good: ["acme/one"], old: ["acme/<two>"]},
    packages: {"acme/<two>": {old: ["old-package"]}},
  )
}

test empty_states_and_lanes {
  let unchecked = view.upgrades([], [], false, "no registry data")?.markup
  assert "not checked" in unchecked
  let checked = view.upgrades([], [], true, "registry data from 2026-01-01")?.markup
  assert "every checked direct dependency is on its latest release" in checked
  assert "no drift is left" in view.alignment([]).markup
  assert "Nothing to change" in view.choices([]).markup
  assert view.lane_label("v1@sha256:abcdef0123456789") == "v1@abcdef0"
  assert view.lane_label("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") == "aaaaaaa"
  assert view.lane_label("ABCDEF") == "ABCDEF"
}

test populated_upgrades_and_migrations {
  let body = view.upgrades([upgrade()], [migration()], true, "registry data from 2026-01-01")?.markup
  assert "Migrate, don&#x27;t bump" in body and "a-new" in body
  assert "run &lt;this&gt;" in body and "data-copy=\"run &lt;this&gt;\"" in body
  assert "1 direct dependencies · 1 cargo" in body
  assert "1.0, 2.0 → 3.0" in body
  assert "pkg%3Acargo%2Fa%253Cb" in body and "a&lt;b" in body
  assert "<two>" not in body and "acme/&lt;two&gt;" in body
  let only = view.upgrades([], [migration()], true, "ok")?.markup
  assert "migration candidates above supersede release bumps" in only
}

test drift_and_choices_are_escaped_and_prioritized {
  let body = view.alignment([drift()]).markup
  assert "2 repositories off target" in body and "target is the latest release" in body
  assert "<two>" not in body and "&lt;two&gt;" in body
  assert "data-tip" not in body
  let choice = view.choices([role()]).markup
  assert "1 roles need a change · 0 settled" in choice
  assert "role-tool&lt;role&gt;" in choice and "state-bad" in choice
  assert "via old-package" in choice and "move to good" in choice
  assert "acme/&lt;two&gt;" in choice and "<two>" not in choice
}

test migration_overflow_and_role_exceptions {
  let example = upgrade()
  let many = insights.VersionUse("v1", ["org/e", "org/d", "org/c", "org/b", "org/a"])
  let migrated = {...migration(), row: {...example, uses: [many]}}
  let output = view.upgrades([], [migrated], true, "no registry data")?.markup
  assert "5 repositories:" in output and "+1 more" in output
  assert (output.find("repos/org/a/") ?? -1) < (output.find("repos/org/e/") ?? -1)
  let initial = role()
  let exceptions: Map[Str, Str] = {"acme/<two>": "accepted"}
  let exception_policy: roles.Role = {...initial.role, exceptions: exceptions}
  let exception = {...initial, role: exception_policy}
  let settled = view.choices([exception]).markup
  assert "0 roles need a change · 1 settled" in settled and "Nothing to change" in settled
}

test target_fallback_and_choice_without_preference {
  let row = drift()
  let unseen: insights.Split = {...row, target: "v3", basis: .MostCommon}
  let output = view.alignment([unseen]).markup
  assert "target is the most common ref; latest release not confirmed" in output
  assert "v3</span>" in output and "3 repositories off target" in output
  let initial = role()
  let policy: roles.Role = {...initial.role, preferred: null, bans: []}
  let options: Map[Str, List[Str]] = {good: ["acme/one"], old: ["acme/one"]}
  let mixed: insights.RoleUse = {...initial, role: policy, options: options}
  let choice = view.choices([mixed]).markup
  assert "1 mixed" in choice and "pick one option" in choice
}

test repositories_are_casefold_sorted_in_role_options {
  let initial = role()
  let options: Map[Str, List[Str]] = {good: ["acme/one"], old: ["org/Z", "org/a"]}
  let changed: insights.RoleUse = {...initial, options: options}
  let output = view.choices([changed]).markup
  let first = output.find("repos/org/a/index.html") ?? -1
  let second = output.find("repos/org/Z/index.html") ?? -1
  assert first >= 0 and second > first
}
