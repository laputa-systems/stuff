##! Dependency diff CLI behavior on disposable Git inventories.

use deps_diff
use fleet.intent

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc git(root: Path, args: List[Str]) -> Result[Str] {
  let result = run.capture --text --timeout=30s git -c user.name=test -c "user.email=test@example.invalid" -C $root \
    @args
  fail f"git failed: {result.stderr}" unless result.status.ok
  Ok(result.stdout.trim())
}

proc commit(root: Path) -> Result[Str] {
  let _ = git(root, ["add", "-A"])?
  let _ = git(root, ["commit", "-qm", "fixture"])?
  git(root, ["rev-parse", "HEAD"])
}

pure item(ecosystem: Str, name: Str, version: Str, source = "registry", url: Str? = null) -> intent.Object {
  let component = f"pkg:{ecosystem}/{name}"
  let purl = f"{component}@{version}"
  {id: f"{purl}#", purl, component, version, source_kind: source, vcs_url: url, context: "", first_party: false}
}

proc inventory(root: Path, instances: List[intent.Object], issues: List[intent.Object] = [], edges: List[intent.Object] = [], tags: List[Str] = []) {
  let path = root / "fleet/dependencies/v1"
  (path / "repos/acme").mkdir()
  let index: intent.Object = {
    schema: 1,
    repositories: {
      "acme/tool": {
        inputs_fingerprint: "fingerprint",
        state: "complete",
        commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      },
    },
  }
  let components: List[intent.Object] = [
    {
      purl: intent.field(row, "component"),
      ecosystem: intent.field(row, "component").require(Str)?.split("/")[0][4..],
      display_name: intent.field(row, "component").require(Str)?.split("/")[1],
      name: intent.field(row, "component").require(Str)?.split("/")[1],
    }
    for row in instances
  ]
  let data: intent.Object = {
    repository: "acme/tool",
    inputs_fingerprint: "fingerprint",
    tags,
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    edges,
    inputs: [],
    components,
    instances,
    issues,
  }
  (path / "index.json").write(codec.encode("json", index)?)
  (path / "repos/acme/tool.json").write(codec.encode("json", data)?)
  Ok(())
}

proc invoke(ctx: Ctx, root: Path, args: List[Str]) -> Result[Str] {
  let entry = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=30s ${ctx.xsh_bin} $entry deps diff --root $root @args
  fail f"diff failed: {result.stderr}" unless result.status.ok
  Ok(result.stdout)
}

proc changes(output: Str) -> Result[List[intent.Object]] {
  let data = codec.decode("json", output)?.require(intent.Object)?
  intent.field(data, "repositories").require()
}

proc rows(row: intent.Object, field: Str) -> Result[List[intent.Object]] {
  intent.field(row, field).require()
}

test consumer_uses_pinned_policy_and_both_event_commits [fs, process, error] { |ctx|
  let prior = ctx.temp_root / "previous"
  let root = ctx.temp_root / "candidate"
  prior.mkdir()
  let _ = git(prior, ["init", "-q"])?
  (prior / "old.py").write("print(1)\n")
  let base = commit(prior)?
  let _ = git(prior, ["clone", "-q", ".", f"{root}"])?
  let cli = ctx.file.parent() / "convergence_check.xsh"
  let vars = [f"FLEET_POLICY_BASE_TREE={prior}", "GITHUB_REPOSITORY=laputa-systems/xsh"]
  let wrong = run.capture --text env @vars GITHUB_SHA=wrong ${ctx.xsh_bin} $cli $base --root $root
  assert ! wrong.status.ok and "differs from the event" in wrong.stderr, wrong.stderr
  let ok = run.capture --text env @vars GITHUB_SHA=$base ${ctx.xsh_bin} $cli $base --root $root
  assert ok.status.ok, ok.stderr
  (root / "TODO.md").write("- **Blocked by:** owner: select a release\n")
  let blocked = commit(root)?
  let owner = run.capture --text env @vars GITHUB_SHA=$blocked ${ctx.xsh_bin} $cli $base --root $root
  assert ! owner.status.ok and "owner-gate" in owner.stderr, owner.stderr
  (root / "TODO.md").remove()
  let _ = commit(root)?
  (root / "new.py").write("print(2)\n")
  let fake = root / "fleet/policy/convergence.toml"
  fake.parent().mkdir()
  fake.write("version = 1\nratchets = []\n")
  let head = commit(root)?
  let mismatch = run.capture --text env @vars GITHUB_SHA=$head ${ctx.xsh_bin} $cli $head --root $root
  assert ! mismatch.status.ok and "differs from the base" in mismatch.stderr, mismatch.stderr
  let added = run.capture --text env @vars GITHUB_SHA=$head ${ctx.xsh_bin} $cli $base --root $root
  assert ! added.status.ok and "legacy-scripting new.py" in added.stderr, added.stderr
  (root / "new.py").remove()
  let ci = root / ".github/workflows/legacy.yml"
  ci.parent().mkdir()
  ci.write("jobs:\n  test:\n    steps:\n      - run: python3 old.py\n")
  let ci_head = commit(root)?
  let ci_added = run.capture --text env @vars GITHUB_SHA=$ci_head ${ctx.xsh_bin} $cli $base --root $root
  assert !ci_added.status.ok and "legacy-scripting .github/workflows/legacy.yml" in ci_added.stderr, ci_added.stderr
  ci.remove()
  (root / "Makefile").write("test:\n\tpython3 old.py\n")
  let make_head = commit(root)?
  let make_added = run.capture --text env @vars GITHUB_SHA=$make_head ${ctx.xsh_bin} $cli $base --root $root
  assert !make_added.status.ok and "legacy-scripting Makefile" in make_added.stderr, make_added.stderr
  (root / "Makefile").remove()
  (root / "Cargo.toml").write("[workspace]\n")
  let workflow = root / ".github/workflows/build.yml"
  workflow.parent().mkdir()
  workflow.write("on: pull_request\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: cargo build\n")
  let uncached = commit(root)?
  let cache = run.capture --text env @vars GITHUB_SHA=$uncached ${ctx.xsh_bin} $cli $base --root $root
  assert ! cache.status.ok and "compile-cache .github/workflows/build.yml" in cache.stderr, cache.stderr
}

test convergence_check_reports_only_new_unapproved_providers_and_coverage_losses [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let _ = git(root, ["init", "-q"])?
  inventory(root, [])
  let policy = root / "fleet/dependency-roles.toml"
  let roles = "[os]\necosystem='cargo'\npreferred='fleet'\n[os.options]\nfleet=['laputa-rustix']\nother=['rustix']\n"
  policy.write(roles)
  let baseline = commit(root)?
  let cli = ctx.file.parent() / "convergence_check.xsh"
  let cache = root / "fleet/policy/compile-cache.toml"
  cache.parent().mkdir()
  cache.write("version = 1\n[[exempt]]\nrepository='acme/tool'\nreason='manual'\nreassess='later'\n")
  let broader = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $baseline --root $root
  assert ! broader.status.ok and "new or changed compile-cache exception" in broader.stderr, broader.stderr
  cache.write("version = 1\n")
  let instance = item("cargo", "rustix", "1")
  let edge: intent.Object = {
    from: ".:cargo", to: "pkg:cargo/rustix@1#", relation: "direct", scope: "runtime",
    optional: false, source_kind: "registry", resolution: "resolved",
  }
  inventory(root, [instance], edges: [edge])
  let added = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $baseline --root $root
  assert ! added.status.ok and "acme/tool · os · other · runtime" in added.stderr, added.stderr
  policy.write(roles + "[os.exceptions]\n'acme/tool'='bootstrap'\n")
  let exempt = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $baseline --root $root
  assert exempt.status.ok, exempt.stderr
  policy.write(roles)
  inventory(root, [instance], edges: [edge], tags: ["fork"])
  let fork = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $baseline --root $root
  assert fork.status.ok, fork.stderr
  inventory(root, [], [{kind: "missing_lock", path: "Cargo.lock", locator: null, message: "missing"}])
  let lost = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $baseline --root $root
  assert ! lost.status.ok and "lost complete coverage" in lost.stderr, lost.stderr
  let _ = git(root, ["rm", "-f", "fleet/dependencies/v1/repos/acme/tool.json"])?
  let broken = commit(root)?
  inventory(root, [])
  let missing = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli $broken --root $root
  assert ! missing.status.ok and "missing baseline record" in missing.stderr, missing.stderr
}

test added_removed_working_tree_and_deterministic_json [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let _ = git(root, ["init", "-q"])?
  let foo = item("cargo", "foo", "1.0.0")
  let bar = item("cargo", "bar", "2.0.0")
  inventory(root, [foo])
  let first = commit(root)?
  inventory(root, [foo, bar])
  let second = commit(root)?
  inventory(root, [bar])
  let third = commit(root)?
  let args = ["--from", first, "--to", second, "--json"]
  let output = invoke(ctx, root, args)?
  assert invoke(ctx, root, args)? == output
  let added = changes(output)?[0]
  let instances = intent.field(added, "instances").require(intent.Object)?
  assert intent.field(rows(instances, "added")?[0], "purl") == "pkg:cargo/bar@2.0.0"
  assert rows(instances, "removed")?.is_empty()
  let removed = changes(invoke(ctx, root, ["--from", second, "--to", third, "--json"])?)?[0]
  let removed_instances = intent.field(removed, "instances").require(intent.Object)?
  assert intent.field(rows(removed_instances, "removed")?[0], "purl") == "pkg:cargo/foo@1.0.0"
  inventory(root, [item("cargo", "bar", "2.1.0")])
  let tree = changes(invoke(ctx, root, ["--json"])?)?[0]
  assert intent.field(rows(tree, "versions")?[0], "direction") == "upgrade"
  assert "acme/tool" in invoke(ctx, root, [])?
}

test changes_sources_issues_and_version_directions [fs, process, error] { |ctx|
  let root = ctx.temp_root / "repo"
  root.mkdir()
  let _ = git(root, ["init", "-q"])?
  let issue1: intent.Object = {kind: "missing_lock", path: "Cargo.lock", locator: null, message: "missing"}
  let issue2: intent.Object = {kind: "dynamic_value", path: "Dockerfile", locator: null, message: "dynamic"}
  inventory(
    root,
    [
      item("cargo", "up", "1.0.0"),
      item("cargo", "down", "2.0.0"),
      item("pypi", "python", "1.0.0a1"),
      item("toolchain", "floating", "nightly-2026-09"),
      item("cargo", "source", "1.0.0"),
    ],
    [issue1],
  )
  let first = commit(root)?
  inventory(
    root,
    [
      item("cargo", "up", "1.1.0"),
      item("cargo", "down", "1.5"),
      item("pypi", "python", "1.0.0"),
      item("toolchain", "floating", "stable"),
      item("cargo", "source", "1.0.0", "git", "https://github.com/acme/foo"),
    ],
    [issue2],
  )
  let second = commit(root)?
  let change = changes(invoke(ctx, root, ["--from", first, "--to", second, "--json"])?)?[0]
  let versions = rows(change, "versions")?
  let directions = {[intent.field(row, "name").require(Str)?]: intent.field(row, "direction") for row in versions}
  assert directions["up"] == "upgrade"
  assert directions["down"] == "downgrade"
  assert directions["python"] == "upgrade"
  assert directions["floating"] == "changed"
  let source = rows(change, "sources")?[0]
  assert intent.field(source, "old") == "registry"
  assert intent.field(source, "new") == "git"
  assert intent.field(source, "new_url") == "https://github.com/acme/foo"
  let issues = intent.field(change, "issues").require(intent.Object)?
  assert intent.field(rows(issues, "new")?[0], "kind") == "dynamic_value"
  assert intent.field(rows(issues, "resolved")?[0], "kind") == "missing_lock"
}

test missing_baseline_subdirectory_and_unknown_revision [fs, process, error] { |ctx|
  let repo = ctx.temp_root / "repo"
  repo.mkdir()
  let _ = git(repo, ["init", "-q"])?
  (repo / "README").write("initial")
  let first = commit(repo)?
  let root = repo / "nested"
  root.mkdir()
  inventory(root, [item("cargo", "foo", "1.0.0")])
  let second = commit(repo)?
  let output = invoke(ctx, root, ["--from", first, "--to", second, "--json"])?
  let data = codec.decode("json", output)?.require(intent.Object)?
  assert intent.field(data, "baseline") == false
  assert changes(output)?.is_empty()
  assert invoke(ctx, root, ["--from", first, "--to", second])? == "no baseline\n"
  inventory(root, [item("cargo", "foo", "1.0.0"), item("cargo", "bar", "2.0.0")])
  let third = commit(repo)?
  let changed = changes(invoke(ctx, root, ["--from", second, "--to", third, "--json"])?)?
  assert changed.len() == 1
  let entry = ctx.file.parent() / "cli.xsh"
  let bad = run.capture --text --timeout=30s ${ctx.xsh_bin} $entry deps diff --root $root --from does-not-exist
  assert ! bad.status.ok
  assert "unknown revision" in bad.stderr
}

test pep440_and_numeric_direction [error] {
  for pair in [
    ["1.0.dev1", "1.0a1"],
    ["1.0a1", "1.0b1"],
    ["1.0b1", "1.0rc1"],
    ["1.0rc1", "1.0"],
    ["1.0", "1.0.post1"],
    ["1.0.post1.dev1", "1.0.post1"],
    ["1.0", "1.0+abc"],
    ["1.0+abc", "1.0+1"],
    ["1.0+1", "1.0+2"],
    ["999999999999999999999999", "1!0"],
  ] {
    assert deps_diff.direction(pair[0], pair[1], "pypi")? == "upgrade", pair.join(" -> ")
    assert deps_diff.direction(pair[1], pair[0], "pypi")? == "downgrade", pair.join(" <- ")
  }

  for pair in [
    ["1.0", "1.0.0"],
    ["v1.0-1", "1.0.post1"],
    ["1.0alpha", "1.0a0"],
    ["1.0+ABC_01", "1+abc.1"],
    ["invalid", "1"],
  ] {
    assert deps_diff.direction(pair[0], pair[1], "pypi")? == "changed", pair.join(" -> ")
  }

  assert deps_diff.direction("v1.0", "1.0.0", "cargo")? == "upgrade"
  assert deps_diff.direction("2.0", "1.5", "cargo")? == "downgrade"
  assert deps_diff.direction("nightly-2026-09", "stable", "toolchain")? == "changed"
}

test numeric_unicode_decimal_matches_python [error] {
  assert deps_diff.direction("²", "1", "cargo") is Err(_)
  assert deps_diff.direction("vV２", "3", "cargo")? == "upgrade"
  assert deps_diff.direction("١.٢", "١.٣", "cargo")? == "upgrade"
}
