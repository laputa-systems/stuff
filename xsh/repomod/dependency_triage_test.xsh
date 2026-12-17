##! Prioritized dependency action fixtures.
use dependency_insights as insights
use dependency_model as model
use dependency_triage as triage

pure component(name: Str, ecosystem = "cargo") -> model.Component {
  {purl: f"pkg:{ecosystem}/{name}", ecosystem, name, display_name: name}
}

pure vuln(
  name: Str,
  version: Str,
  latest: Str?,
  direct: List[Str] = [],
  locked: List[Str] = [],
  advisories: List[Str] = ["RUSTSEC-1"],
) -> insights.Vulnerable {
  {component: component(name), version, advisories, latest, direct_in: direct, transitive_in: locked}
}

pure old_row(name: Str, repos: List[Str], ecosystem = "cargo") -> insights.Outdated {
  {component: component(name, ecosystem), latest: "9.0.0", uses: [{version: "1.0.0", repositories: repos}]}
}

pure actions(
  vulnerable: List[insights.Vulnerable] = [],
  outdated: List[insights.Outdated] = [],
  forks: Set[Str] = set.empty(),
  unreadable: List[Str] = [],
  missing: List[Str] = [],
) -> List[triage.Action] {
  triage.actions(vulnerable, outdated, forks, unreadable, missing, set.from(["ruff", "ty", "uv"]))
}

test groups_security_and_sorts_advisories {
  let rows = [
    vuln("crypto", "0.57.0", "0.60.0", ["acme/one"], [], ["GO-1"]),
    vuln("crypto", "0.58.0", "0.60.0", ["acme/two"], [], ["GO-1", "GO-2", "GO-3"]),
  ]
  let found = actions(vulnerable: rows)
  assert found.len() == 1 and found[0].kind == .Security
  assert found[0].repositories == ["acme/one", "acme/two"]
  assert found[0].details == ["GO-1", "GO-2", "GO-3"] and found[0].reason == "GO-1, GO-2 +1 more"
  assert found[0].change == "0.57.0, 0.58.0 → 0.60.0" and ! found[0].blocked
  assert found[0].step == "Upgrade the requirement"
}

test security_excludes_forks_but_observes_their_advisories {
  let rows = [
    vuln("zip", "2.6.1", "8.6.0", ["acme/mine"]),
    vuln("zip", "8.6.0", "8.6.0", ["acme/fork"]),
    vuln("only-fork", "1.0.0", "2.0.0", ["acme/fork"]),
  ]
  let found = actions(vulnerable: rows, forks: set.from(["acme/fork"]))
  assert found.len() == 1 and found[0].repositories == ["acme/mine"]
  assert found[0].change == "2.6.1, latest 8.6.0 is also vulnerable" and found[0].blocked
  assert found[0].step == "Replace it or accept the risk"
}

test security_prioritizes_fixable_and_lockfile_steps {
  let found = actions(
    vulnerable: [
      vuln("blocked", "1.0.0", null, ["a", "b"]),
      vuln("fixable", "1.0.0", "2.0.0", [], ["c"]),
      vuln("rsa", "0.10.0-rc.18", "0.9.10", ["d"]),
    ],
  )
  assert [row.subject for row in found] == ["fixable", "blocked", "rsa"]
  assert found[0].step == "Update the lockfile" and found[0].change == "1.0.0 → 2.0.0"
  assert found[2].change == "0.10.0-rc.18, no newer release"
}

test migration_tooling_routine_and_repairs_are_ordered {
  let rows = [
    old_row("rustix", ["laputa/e"]),
    old_row("serde", ["acme/two"]),
    old_row("ruff", ["acme/one"], "pypi"),
    old_row("ty", ["acme/two"], "pypi"),
    old_row("oxlint-tsgolint", ["acme/web"], "npm"),
  ]
  let found = actions(outdated: rows, unreadable: ["gone"], missing: ["nolio"])
  let kinds: List[triage.ActionKind] = [.Unreadable, .Lockfile, .Tooling, .Migrate, .Migrate, .Routine]
  assert [row.kind for row in found] == kinds
  assert found[2].subject == "ruff, ty" and found[2].command == "fleet/repomod fix --rule python-standard"
  assert found[3].subject == "oxlint-tsgolint → remove" and found[3].command == null
  assert found[4].subject == "rustix → laputa-rustix" and found[4].command == "fleet/repomod fix --rule laputa-rustix"
  assert found[5].subject == "1 upgrade" and found[5].command == "fleet/repomod fix --rule audit-upgrades"
}

test tuple_version_comparison_preserves_release_precision {
  let found = actions(vulnerable: [vuln("pkg", "1.0", "1.0.0", ["acme/one"])])
  assert found[0].change == "1.0 → 1.0.0" and ! found[0].blocked
}

test security_groups_registry_variants_and_stays_stable {
  let first = vuln("rustls", "0.23.45", "0.23.46", ["acme/one"])
  let other = insights.Vulnerable(
    component: model.Component(
      purl: "pkg:cargo/rustls?repository_url=mirror",
      ecosystem: "cargo",
      name: "rustls",
      display_name: "rustls",
    ),
    version: "0.23.45",
    advisories: ["RUSTSEC-1"],
    latest: "0.23.46",
    direct_in: ["acme/two"],
    transitive_in: [],
  )
  let found = actions(vulnerable: [first, other])
  assert found.len() == 1 and found[0].repositories == ["acme/one", "acme/two"]
  assert found[0].purl == "pkg:cargo/rustls" and found[0].change == "0.23.45 → 0.23.46"
}

test grouped_migrations_and_routine_repositories {
  let rows = [
    old_row("rustix", ["z/second", "a/first"]),
    old_row("RUSTIX", ["b/third"]),
    old_row("a", ["acme/one"]),
    old_row("b", ["acme/two", "acme/one"]),
  ]
  let found = actions(outdated: rows)
  assert found.len() == 2 and found[0].kind == .Migrate and found[1].kind == .Routine
  assert found[0].change == "1.0.0, 1.0.0" and found[0].repositories == ["a/first", "b/third", "z/second"]
  assert found[1].subject == "2 upgrades" and found[1].repositories == ["acme/one", "acme/two"]
}

test malformed_first_release_component_does_not_offer_upgrade {
  let found = actions(vulnerable: [vuln("broken", "1-alpha", "2.0", ["acme/one"])])
  assert found[0].blocked and found[0].change == "1-alpha, no newer release"
}
