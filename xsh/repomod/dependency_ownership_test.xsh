##! Ownership precedence, aggregation and command classification.

use command_scan as scan
use dependency_command_policy as command_policy
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_ownership as ownership
use ownedpolicy

type Pair = {component: model.Component, instance: model.Instance}

pure package(
  ecosystem: Str,
  name: Str,
  kind: Str,
  context: Str,
  registry: Str?,
  vcs: Str?,
  first = false,
) -> Result[Pair, Error] {
  let component = model.purl(ecosystem, name)?
  let id = component + "#" + context
  Ok({
    component: {
      purl: component,
      ecosystem,
      name,
      display_name: name,
    },
    instance: model.instance(
      id,
      component,
      component,
      null,
      kind,
      context:,
      registry_url: registry,
      vcs_url: vcs,
      first_party: first,
    ),
  })
}

pure repository(name: Str, rows: List[Pair]) -> model.RepositoryData {
  {
    repository: name,
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [],
    components: [row.component for row in rows],
    instances: [row.instance for row in rows],
    edges: [],
    issues: [],
    schema: 1,
  }
}

test package_and_command_classification [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let source = (root / "fleet/policy/owned-substitutes.toml").read_text()?
  let owned = command_policy.owned_commands(ownedpolicy.load(root / "fleet/policy/owned-tools.toml")?)
  let baseline = scan.load_policy(root / "fleet/policy/command-baseline.toml")?.baseline
  let first = repository(
    "acme/one",
    [
      package("cargo", "serde", "registry", "", null, null)?,
      package("cargo", "criterion", "registry", "", null, null)?,
      package("npm", "lodash", "registry", "", "https://npm.17166969.xyz/current/", null)?,
      package("cargo", "first", "registry", "", null, null, first: true)?,
      package("github", "joshuarli/action", "git", "", null, "https://github.com/joshuarli/action")?,
      package("local", "local", "path", "", null, null)?,
      package("command", "git", "path", "shell", null, null)?,
      package("command", "jq", "path", "shell", null, null)?,
      package("command", "rm", "path", "makefile", null, null)?,
      package("command", "curl", "path", "shell", null, null)?,
    ],
  )
  let second = repository(
    "acme/two",
    [
      package("cargo", "serde", "registry", "", null, null)?,
      package("npm", "lodash", "registry", "", "https://registry.npmjs.org/", null)?,
      package("apk", "git", "registry", "", null, null)?,
      package("command", "curl", "path", "workflow", null, null)?,
      package("command", "curl", "path", "shell", null, null)?,
    ],
  )
  let inventory = load.Inventory(path: p".", repositories: {"acme/one": first, "acme/two": second}, entries: {})
  let built = graph.build_graph(inventory, {}, set.empty())?
  let found = ownership.ownership(built, source, owned, baseline)?
  assert found.totals == {owned: 2, mirrored: 1, substitutable: 2, upstream: 1}
  assert found.excluded.get("local")?.components == 1
  assert found.excluded.get("command")? == {components: 4, instances: 6}
  assert found.commands.totals == {owned: 1, substitutable: 1, baseline: 1, external: 1}
  assert found.commands.instances == {owned: 1, substitutable: 1, baseline: 1, external: 3}
  assert found.commands.names.get("curl")?.repositories.get("acme/two")? == {instances: 2, kinds: ["shell", "workflow"]}
  assert found.commands.names.get("git")?.producer == "laputa-systems/git-build"
  assert found.commands.names.get("jq")?.producer == "laputa-systems/jaq"
  assert found.commands.external_top == [{name: "curl", repositories: 2}]
  assert found.upstream_top == [{ecosystem: "cargo", name: "serde", repositories: 2}]
  let lines = ownership.ownership_text(found)
  assert "commands (unique command names / instances)" in lines
  assert "  curl (2 repositories)" in lines
  let selected = ownership.ownership(built, source, owned, baseline, repositories: ["ACME/TWO"])?
  assert "acme/one" not in selected.repositories
  assert selected.commands.names.get("curl")?.repository_count == 1
}

test substitute_kind_filter_is_applied_before_matching [error] {
  let source = "version = 1\n[producers.\"acme/tool\"]\nlabel = \"example\"\n[producers.\"acme/tool\".packages]\napk = [\"thing\"]\n[producers.\"acme/tool\".manifests]\ncargo = [\"thing\"]\n"
  let item = package("cargo", "thing", "registry", "", null, null)?
  let inventory = load.Inventory(path: p".", repositories: {"acme/a": repository("acme/a", [item])}, entries: {})
  let built = graph.build_graph(inventory, {}, set.empty())?
  let found = ownership.ownership(built, source, {}, set.empty())?
  assert found.totals.substitutable == 1
  assert found.substitutable[0].producer == "acme/tool"
}

test mirrored_host_must_be_a_domain_boundary [error] {
  let rows = [
    package("cargo", "good", "registry", "", "https://foo.17166969.xyz/path", null)?,
    package("cargo", "bad", "registry", "", "https://evil17166969.xyz/path", null)?,
    package("cargo", "owned", "registry", "", "https://foo.17166969.xyz/path", "https://github.com/laputa-systems/x")?,
  ]
  let inventory = load.Inventory(path: p".", repositories: {"acme/a": repository("acme/a", rows)}, entries: {})
  let found = ownership.ownership(
    graph.build_graph(inventory, {}, set.empty())?,
    "version = 1\n[producers]\n",
    {},
    set.empty(),
  )?
  assert found.totals == {owned: 1, mirrored: 1, substitutable: 0, upstream: 1}
}

test empty_report_text_and_counts [error] {
  let inventory = load.Inventory(path: p".", repositories: {}, entries: {})
  let found = ownership.ownership(
    graph.build_graph(inventory, {}, set.empty())?,
    "version = 1\n[producers]\n",
    {},
    set.empty(),
  )?
  assert ownership.ownership_text(found) == [
    "ownership (unique package names per ecosystem)",
    "",
    "ecosystem      owned  mirrored  substitutable upstream",
    "total              0         0              0        0",
    "",
    "commands (unique command names / instances)",
    "class            names  instances",
    "owned                0          0",
    "substitutable        0          0",
    "baseline             0          0",
    "external             0          0",
    "",
    "substitutable (0):",
  ]
}
