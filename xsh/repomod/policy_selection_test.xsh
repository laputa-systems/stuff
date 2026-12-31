##! Rule and repository selection contracts at the native policy boundary.
use fleet.intent
use lint
use rule
use selection

type Inventory = Map[Str, intent.Object]

pure inventory() -> Inventory {
  {
    "acme/Tool": {management: "managed", tags: ["tool", "rust"], recorded_archived: false},
    "beta/tool": {management: "managed", tags: ["tool", "python"], recorded_archived: false},
    "acme/lib": {management: "managed", tags: ["library", "rust"], recorded_archived: false},
    "beta/app": {management: "managed", tags: ["app"], recorded_archived: false},
    "beta/pending": {management: "pending", tags: [], recorded_archived: false},
    "beta/ignored": {management: "ignored", tags: ["tool"], recorded_archived: false},
    "beta/archived": {management: "managed", tags: ["tool"], recorded_archived: true},
  }
}

pure filters(repos: List[Str] = [], tags: List[Str] = [], owners: List[Str] = []) -> selection.Filters {
  {repos, owners, tags, rules: [], include_private: true}
}

test tiered_selection_keeps_frozen_work_out_of_automatic_actions [error] {
  let rows: Inventory = {
    "acme/one": {management: "managed", recorded_archived: false, tags: ["tool"], tier: 1, pause: null},
    "acme/two": {management: "managed", recorded_archived: false, tags: ["tool"], tier: 2, pause: null},
    "acme/three": {management: "managed", recorded_archived: false, tags: ["tool"], tier: 3, pause: null},
    "acme/four": {management: "managed", recorded_archived: false, tags: ["tool"], tier: 4, pause: null},
    "acme/held": {management: "managed", recorded_archived: false, tags: ["tool"], tier: 1, pause: {reason: "hold"}},
  }
  let all = selection.repositories(rows, filters())?
  assert selection.tiered(rows, all, .Synchronization, false)? == ["acme/one", "acme/two"]
  assert selection.tiered(rows, all, .Maintenance, false)? == ["acme/one"]
  assert selection.tiered(rows, ["acme/two"], .Maintenance, true)? == ["acme/two"]
  assert selection.tiered(rows, ["acme/three"], .Maintenance, true) is Err(_)
  assert selection.tiered(rows, ["acme/four"], .Maintenance, true) is Err(_)
  assert selection.tiered(rows, ["acme/held"], .Maintenance, true) is Err(_)
  assert selection.repositories(rows, filters(repos: ["acme/four", "acme/held"]))? == ["acme/four", "acme/held"]
}

test registry_validation_and_rule_annotations {
  let remote = ["topics", "github-protection", "audit-upgrades", "audit-vuln", "conventional-commits"]
  assert lint.validate_rules([]) is Ok(_)
  assert lint.validate_rules(["make-test-target", "make-test-target"]) is Ok(_)
  assert lint.validate_rules(remote) is Ok(_)
  let bad = lint.validate_rules(["zz", "make-test-target", "aa", "zz"])
  assert bad is Err(_)
  if let Err(problem) = bad { assert problem.message == "unknown rules: aa, zz" }
  for id in remote { assert rule.find(id) is Ok(_) }
  let build = rule.find("build-make-targets")?
  assert rule.applies(build, ["build", "rust"])
  assert ! rule.applies(build, ["tool", "rust"])
  let pytest = rule.find("pytest-parallel")?
  assert rule.applies(pytest, ["tool", "python"])
  assert ! rule.applies(pytest, ["tool", "rust"])
}

test selected_rules_execute_once_in_registry_order [fs, net, process, env, time, error, io] { |ctx|
  let selected = ["make-lint-target", "make-test-target", "make-clean-target", "make-test-target"]
  let rows = lint.check("acme/tool", ctx.temp_root, ["tool"], selected, false, [])?
  assert [row.rule for row in rows] == ["make-test-target", "make-clean-target", "make-lint-target"]
  let ignored = lint.check("acme/tool", ctx.temp_root, ["tool"], selected, false, ["make-clean-target"])?
  assert [row.rule for row in ignored] == ["make-test-target", "make-lint-target"]
  assert lint.check("acme/tool", ctx.temp_root, ["tool"], [], false, [])?.is_empty()
  let local = lint.check(
    "acme/tool",
    ctx.temp_root,
    ["tool"],
    ["topics", "github-protection", "conventional-commits", "make-test-target"],
    false,
    [],
  )?
  assert [row.rule for row in local] == ["make-test-target"]
}

test ignored_known_codes_and_scoped_families {
  let accepted = [
    "topics",
    "github-protection",
    "mdtool:E001",
    "audit-upgrades:npm:left-pad",
    "audit-banned:transitive:tokio",
    "audit-banned:direct:tokio",
    "registry-sources:git:serde",
    "registry-sources:path:vendor/dep",
    "rust-project:lockfile:crates/app",
    "registry-sources:vendored:fixtures/app",
    "laputa-rustix:manifest:crates/epsh/Cargo.toml",
  ]
  assert lint.validate_ignored("acme/tool", []) is Ok(_)
  assert lint.validate_ignored("acme/tool", accepted) is Ok(_)
  for code in [
    "mdtool:nope",
    "mdtool:E01",
    "audit-upgrades:swift:x",
    "audit-banned:transitive:",
    "audit-banned:direct:a b",
    "registry-sources:git:",
    "registry-sources:path:",
    "rust-project:lockfile:",
    "registry-sources:vendored:/absolute",
    "registry-sources:vendored:../escape",
    "registry-sources:vendored:fixtures/../escape",
    "laputa-rustix:manifest:/Cargo.toml",
    "laputa-rustix:manifest:../Cargo.toml",
    "laputa-rustix:manifest:crates/../Cargo.toml",
    "laputa-rustix:manifest:crates/./Cargo.toml",
    "laputa-rustix:manifest:crates/epsh/other.toml",
    "laputa-rustix:manifest:crates:Cargo.toml",
    "laputa-rustix:manifest:crates//Cargo.toml",
    "not-a-rule",
  ] {
    let result = lint.validate_ignored("acme/tool", [code])
    assert result is Err(_), code
    if let Err(problem) = result { assert problem.message == f"unknown ignored rule codes for acme/tool: {code}" }
  }

  let bad = lint.validate_ignored("acme/first", ["zz", "topics", "aa", "mdtool:E001", "zz"])
  assert bad is Err(_)
  if let Err(problem) = bad { assert problem.message == "unknown ignored rule codes for acme/first: aa, zz" }
  let valid: intent.Object = {tags: ["tool"], overrides: {ignore: ["topics"]}}
  let invalid: intent.Object = {tags: ["tool"], overrides: {ignore: ["bad-one"]}}
  assert lint.target("acme/clean", valid, false) is Ok(_)
  let result = lint.target("acme/first", invalid, false)
  assert result is Err(_)
  if let Err(problem) = result { assert problem.message == "unknown ignored rule codes for acme/first: bad-one" }
}

test rustix_manifest_ignore_is_exact [fs, net, process, env, time, error, io] { |ctx|
  let root = ctx.temp_root
  (root / "crates/epsh").mkdir()
  (root / "crates/other").mkdir()
  for name in ["Cargo.toml", "crates/epsh/Cargo.toml", "crates/other/Cargo.toml"] {
    (root / name).write("[dependencies]\nrustix = \"1\"\n")
  }
  let ignored = ["laputa-rustix:manifest:crates/epsh/Cargo.toml"]
  let before = lint.check("acme/tool", root, ["tool", "rust"], ["laputa-rustix"], false, [])?
  assert before.len() == 3
  let after = lint.check("acme/tool", root, ["tool", "rust"], ["laputa-rustix"], false, ignored)?
  assert [row.file ?? "" for row in after] == ["Cargo.toml", "crates/other/Cargo.toml"]
  (root / "crates/epsh/Cargo.toml").write("[dependencies\n")
  let malformed = lint.check("acme/tool", root, ["tool", "rust"], ["laputa-rustix"], false, ignored)?
  assert [row.kind for row in malformed] == ["violation", "operational", "violation"]
  (root / "crates/epsh/Cargo.toml").write("[dependencies]\nrustix = 1\n")
  let invalid = lint.check("acme/tool", root, ["tool", "rust"], ["laputa-rustix"], false, ignored)?
  assert [row.kind for row in invalid] == ["violation", "operational", "violation"]
}

test repository_selection_names_tags_and_order {
  let data = inventory()
  assert selection.repositories(data, filters())? == ["acme/lib", "acme/Tool", "beta/app", "beta/tool"]
  assert selection.repositories(data, filters(repos: ["ACME/tool"]))? == ["acme/Tool"]
  assert selection.repositories(data, filters(repos: ["LiB"]))? == ["acme/lib"]
  assert selection.repositories(data, filters(repos: ["beta/app", "lib"]))? == ["beta/app", "acme/lib"]
  assert selection.repositories(data, filters(repos: ["lib", "lib"]))? == ["acme/lib", "acme/lib"]
  assert selection.repositories(data, filters(tags: ["python", "library"]))? == ["acme/lib", "beta/tool"]
  assert selection.repositories(data, filters(repos: ["beta/tool"], tags: ["python"]))? == ["beta/tool"]
  assert selection.repositories(data, filters(repos: ["beta/app"], tags: ["rust"]))?.is_empty()
  assert selection.repositories(data, filters(owners: ["ACME"], tags: ["rust"]))? == ["acme/lib", "acme/Tool"]
}

test repository_selection_refuses_ambiguous_unknown_and_invalid_filters {
  let data = inventory()
  let ambiguous = selection.repositories(data, filters(repos: ["TOOL"]))
  assert ambiguous is Err(_)
  if let Err(problem) = ambiguous { assert problem.message == "ambiguous repository 'TOOL': acme/Tool, beta/tool" }
  let absent = selection.repositories(data, filters(repos: ["acme"]))
  assert absent is Err(_)
  if let Err(problem) = absent { assert problem.message == "repository is not catalogued: acme" }
  for tag in ["Rust", "rus", "IGNORE"] {
    let bad = selection.repositories(data, filters(tags: [tag]))
    assert bad is Err(_)
    if let Err(problem) = bad { assert problem.message == f"unknown tags: {tag}" }
  }

  let repeated = selection.repositories(data, filters(tags: ["rust", "rust"]))
  assert repeated is Err(_)
  if let Err(problem) = repeated { assert problem.message == "duplicate tags are not allowed" }
}
