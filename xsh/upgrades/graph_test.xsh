##! Upgrade graph behavior over captured inventory and disposable checkouts.

use baseline
use graph
use inventory
use manifest
use plan
use values

const revision = "dddddddddddddddddddddddddddddddddddddddd"

pure edge(provider: Str, consumer: Str, conditions: List[Str] = []) -> graph.Edge {
  {
    provider,
    consumer,
    kind: "build",
    status: "observed",
    product: null,
    path: "Makefile",
    locator: "",
    resolved: null,
    revision: null,
    digests: [],
    conditions,
    reason: null,
  }
}

pure input(nodes: List[Str], edges: List[graph.Edge]) -> graph.Graph {
  {
    repositories: {name: name for name in nodes},
    boundary: set.empty(),
    edges,
    coverage: {},
    unresolved: [],
    fingerprints: {inventory: "inventory", policy: "policy"},
    diagnostics: [],
    upstream: [],
    substitutions: [],
  }
}

pure green(nodes: List[Str]) -> Result[values.Object] {
  let rows: List[values.Object] = [
    {
      repository: name,
      default_sha: revision,
      ci_sha: revision,
      ci_state: "passed",
      ci_error: null,
      ci_exempt: false,
      workflows: [{name: "ci", state: "passed", url: null}],
      open_prs: [],
      upstream: null,
    }
    for name in nodes
  ]
  baseline.from_status(rows)
}

proc json_file(file: Path, data: Any) {
  file.parent().mkdir()
  file.write_atomic(codec.encode("json", data)?)
  Ok()
}

proc fixture(base: Path, names: List[Str]) {
  (base / "policy").mkdir()
  (base / "policy/owned-tools.toml").write_atomic("owners = [\"acme\"]\n")
  let catalog = "version = 1\n[workspace]\nroot = \"/nonexistent\"\npersonal_owner = \"acme\"\n[repos.acme]\n" + [f"{name} = [\"tool\"]" for name in names].join(
    "\n",
  ) + "\n"
  (base / "catalog.toml").write_atomic(catalog)
  (base / "upgrades.toml").write_atomic("version = 1\n")
  let entries: values.Object = {
    [f"acme/{name}"]: {
      state: "complete",
      commit: "cccccccccccccccccccccccccccccccccccccccc",
      inputs_fingerprint: f"fingerprint-{name}",
    }
    for name in names
  }
  json_file(base / "inventory/index.json", {schema: 1, repositories: entries})
  for name in names {
    json_file(
      base / f"inventory/repos/acme/{name}.json",
      {components: [], inputs: [], instances: [], edges: [], issues: []},
    )
  }

  Ok()
}

proc load(base: Path) -> Result[graph.Graph] {
  let file = base / "upgrades.toml"
  inventory.load(base / "catalog.toml", base / "inventory", file, manifest.load(file)?)
}

test diamond_plan_orders_and_prerequisites [error] {
  let nodes = ["acme/base", "acme/left", "acme/right", "acme/top", "acme/leaf"]
  let edges = [
    edge(nodes[0], nodes[1]),
    edge(nodes[0], nodes[2]),
    edge(nodes[1], nodes[3]),
    edge(nodes[2], nodes[3]),
    edge(nodes[3], nodes[4]),
  ]
  let policy = manifest.decode("upgrades.toml", "version = 1")?
  let target = plan.parse_target(f"acme/base={revision}")
  let result = plan.build(input(nodes, edges), policy, green(nodes)?, [target?], null)?
  let actions = values.rows(result, "actions")?
  let waves = {[values.text(row, "node") ?? ""]: values.field(row, "wave").require(Int)? for row in actions}
  assert waves == {["acme/base"]: 0, ["acme/left"]: 1, ["acme/right"]: 1, ["acme/top"]: 2, ["acme/leaf"]: 3}
  let by_id = {[values.text(row, "id") ?? ""]: row for row in actions}
  assert values.field(by_id.get("upgrade:acme/base")?, "status") is "eligible"
  for id in ["rebuild:acme/left", "rebuild:acme/right", "rebuild:acme/top", "propagate:acme/leaf"] {
    assert values.field(by_id.get(id)?, "status") is "waiting"
  }

  assert values.field(by_id.get("rebuild:acme/top")?, "prerequisites").require(List[Str])? == [
    "rebuild:acme/left",
    "rebuild:acme/right",
  ]
  assert values.field(by_id.get("propagate:acme/leaf")?, "prerequisites").require(List[Str])? == ["rebuild:acme/top"]
  let reversed = plan.build(
    input([nodes[4], nodes[3], nodes[2], nodes[1], nodes[0]], edges),
    policy,
    green(nodes)?,
    [target?],
    null,
  )?
  assert codec.encode("json", result)? == codec.encode("json", reversed)?
}

pure locked_capture(provider: Str, name: Str) -> values.Object {
  let component = f"pkg:artifact/{name}"
  let checksum1 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let checksum2 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let targets = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl"]
  let checksums = [checksum1, checksum2]
  let instances: List[values.Object] = [
    {
      id: f"{component}#{targets[index]}",
      component,
      purl: f"{component}?checksum=sha256%3A{checksums[index]}",
      context: f"role=tool;product={name};target={targets[index]}",
      version: "1.0",
      commit: "1111111111111111111111111111111111111111",
      repository_url: f"https://github.com/{provider}",
      vcs_url: null,
      first_party: false,
      source_kind: "url",
    }
    for index in range(targets.len())
  ]
  let deps: List[values.Object] = [
    {
      to: f"{component}#{target}",
      scope: "build",
      condition: f"target == {target}",
      evidence: [{path: ".github/tools.lock.json", locator: f"tools.{name}.assets.{target}"}],
    }
    for target in targets
  ]
  {
    components: [{purl: component, name, ecosystem: "artifact"}],
    instances,
    edges: deps,
    inputs: [{path: ".github/tools.lock.json", blob: "1111111111111111111111111111111111111111"}],
    issues: [],
  }
}

test lock_provider_edges_and_platform_evidence [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["python-build", "app"])
  json_file(base / "inventory/repos/acme/app.json", locked_capture("acme/python-build", "python-build"))
  let data = load(base)?
  assert data.edges.len() == 1
  let found = data.edges[0]
  assert found.provider == "acme/python-build"
  assert found.consumer == "acme/app"
  assert found.kind == "build" and found.status == "observed"
  assert found.product == "python-build"
  assert found.revision == "1111111111111111111111111111111111111111"
  assert found.digests.len() == 2
  assert found.conditions == ["target == aarch64-apple-darwin", "target == x86_64-unknown-linux-musl"]
  assert found.path == ".github/tools.lock.json" and found.locator == "tools.python-build"
}

test bootstrap_cycles_are_staged_and_unexplained_cycles_block [error] {
  let nodes = ["acme/buildlib", "acme/python-build", "acme/app", "acme/other", "acme/solo"]
  let edges = [edge(nodes[0], nodes[1]), edge(nodes[1], nodes[0]), edge(nodes[0], nodes[2]), edge(nodes[3], nodes[4])]
  let data = input(nodes, edges)
  let target = plan.parse_target(f"acme/python-build={revision}")?
  let other = plan.parse_target(f"acme/other={revision}")?
  let empty = manifest.decode("upgrades.toml", "version = 1")?
  let blocked = values.rows(plan.build(data, empty, green(nodes)?, [target, other], null)?, "actions")?
  let found = {[values.text(row, "id") ?? ""]: row for row in blocked}
  assert values.field(found.get("upgrade:acme/python-build")?, "status") is "blocked"
  assert values.field(found.get("propagate:acme/app")?, "status") is "blocked"
  assert values.field(found.get("upgrade:acme/other")?, "status") is "eligible"
  let policy = manifest.decode(
    "upgrades.toml",
    "version = 1\n[[bootstrap]]\nname = \"python\"\nnodes = [\"acme/buildlib\", \"acme/python-build\"]\nseed = \"approved python-build\"\nqualification = \"rebuild buildlib\"\n",
  )?
  let staged = values.rows(plan.build(data, policy, green(nodes)?, [target], null)?, "actions")?
  let actions = {[values.text(row, "id") ?? ""]: row for row in staged}
  assert values.field(actions.get("bootstrap:acme/python-build")?, "status") is "eligible"
  assert values.field(actions.get("bootstrap:acme/buildlib")?, "prerequisites").require(List[Str])?.is_empty()
  assert values.field(actions.get("propagate:acme/app")?, "prerequisites").require(List[Str])? == [
    "bootstrap:acme/buildlib",
  ]
}

test validation_reports_a_cycle_that_its_bootstrap_entry_no_longer_names [error] {
  let nodes = ["acme/buildlib", "acme/python-build", "acme/image"]
  let pair = [edge(nodes[0], nodes[1]), edge(nodes[1], nodes[0])]
  let policy = manifest.decode(
    "upgrades.toml",
    "version = 1\n[[bootstrap]]\nname = \"python\"\nnodes = [\"acme/buildlib\", \"acme/python-build\"]\nseed = \"approved python-build\"\nqualification = \"rebuild buildlib\"\n",
  )?
  assert plan.cycle_diagnostics(input(nodes, pair), policy)?.is_empty()
  let grown = plan.cycle_diagnostics(input(nodes, [@pair, edge(nodes[1], nodes[2]), edge(nodes[2], nodes[0])]), policy)?
  assert [item.where for item in grown] == ["graph", "bootstrap python"]
  assert "acme/buildlib, acme/image, acme/python-build" in grown[0].message
}

test invalid_manifest_shapes_are_rejected [error] {
  let unknown = manifest.decode("upgrades.toml", "version = 1\n[repos.\"acme/app\"]\ncritcal = true\n")
  if let Err(problem) = unknown {
    assert "unknown field" in problem.message
  } else {
    fail "unknown policy field was accepted"
  }

  let invalid = manifest.decode("upgrades.toml", "version = 2")
  if let Err(problem) = invalid {
    assert "unsupported schema version 2" in problem.message
  } else {
    fail "unsupported version was accepted"
  }

  let rewrite = manifest.decode(
    "upgrades.toml",
    "version = 1\n[repos.\"acme/app\".tracking]\nstrategy = \"rebase\"\nupstream = \"up/app\"\nreason = \"patch stack\"\nhistory = \"rewrite\"\n",
  )
  if let Err(problem) = rewrite {
    assert "recovery_ref" in problem.message
  } else {
    fail "rewrite without recovery ref was accepted"
  }
}

test duplicate_component_products_and_paths_are_rejected [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["app"])
  let file = base / "upgrades.toml"
  file.write_atomic(
    "version = 1\n[components.\"acme/app\".a]\nsummary = \"a\"\npaths = [\"src/\"]\nproducts = [\"x\"]\nimages = [\"acme/image\"]\n[components.\"acme/app\".b]\nsummary = \"b\"\npaths = [\"src/b/\"]\nproducts = [\"x\"]\nimages = [\"acme/image\"]\n",
  )
  let result = load(base)?
  let messages = [graph.diagnostic(item) for item in result.diagnostics]
  assert ! [message for message in messages if "product 'x' is also claimed" in message].is_empty()
  assert ! [message for message in messages if "image 'acme/image' is also claimed" in message].is_empty()
  assert ! [message for message in messages if "component paths must not overlap" in message].is_empty()
}

test component_paths_redirect_consumers_without_self_cycles [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["stuff", "python-build"])
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[components.\"acme/stuff\".image]\nsummary = \"owned tools image\"\npaths = [\"docker/owned-tools/\"]\nproducts = [\"owned-tools\"]\n",
  )
  let observed = locked_capture("acme/python-build", "cpython")
  let rows = values.rows(observed, "edges")?
  let rewritten: List[values.Object] = [
    row.set("evidence", [{path: "docker/owned-tools/tools.lock.json", locator: "tools.cpython"}])
    for row in rows
  ]
  let own = locked_capture("acme/stuff", "stuff")
  let self_edges: List[values.Object] = [
    row.set("evidence", [{path: "ci/tools.lock.json", locator: "tools.stuff"}])
    for row in values.rows(own, "edges")?
  ]
  let combined = observed.set("edges", rewritten + self_edges)
    .set("components", values.rows(observed, "components")? + values.rows(own, "components")?)
    .set("instances", values.rows(observed, "instances")? + values.rows(own, "instances")?)
  json_file(base / "inventory/repos/acme/stuff.json", combined)
  let data = load(base)?
  assert data.edges.len() == 1
  assert data.edges[0].provider == "acme/python-build"
  assert data.edges[0].consumer == "acme/stuff#image"
  assert graph.components(data.repositories.keys(), graph.ordering(data.edges, null))? == [
    ["acme/python-build"],
    ["acme/stuff"],
    ["acme/stuff#image"],
  ]
}

test inventory_fingerprint_changes_with_recorded_locks [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["base", "app", "extra"])
  let index = base / "inventory/index.json"
  let document = codec.read("json", index)?.require(values.Object)?
  let entries = values.table(document, "repositories")?
  let app = values.table(entries, "acme/app")?
  let first = locked_capture("acme/base", "base")
  json_file(base / "inventory/repos/acme/app.json", first)
  let first_fingerprint = values.fingerprint(values.field(first, "inputs"))?
  json_file(
    index,
    document.set("repositories", entries.set("acme/app", app.set("inputs_fingerprint", first_fingerprint))),
  )
  let before = load(base)?
  let second = locked_capture("acme/extra", "extra")
  let changed = first.set(
    "inputs",
    [{path: ".github/tools.lock.json", blob: "2222222222222222222222222222222222222222"}],
  )
    .set("components", values.rows(first, "components")? + values.rows(second, "components")?)
    .set("instances", values.rows(first, "instances")? + values.rows(second, "instances")?)
    .set("edges", values.rows(first, "edges")? + values.rows(second, "edges")?)
  json_file(base / "inventory/repos/acme/app.json", changed)
  let second_fingerprint = values.fingerprint(values.field(changed, "inputs"))?
  json_file(
    index,
    document.set("repositories", entries.set("acme/app", app.set("inputs_fingerprint", second_fingerprint))),
  )
  let after = load(base)?
  assert before.edges.len() == 1 and after.edges.len() == 2
  assert before.fingerprints.get("inventory")? != after.fingerprints.get("inventory")?
}

pure package_capture(ecosystem: Str, name: Str, first_party: Bool, relation = "direct") -> values.Object {
  let component = f"pkg:{ecosystem}/{name}"
  let source = if first_party { "workspace" } else { "registry" }
  let instance: values.Object = {
    id: component,
    component,
    purl: component,
    context: "",
    version: "1.0",
    commit: null,
    repository_url: null,
    vcs_url: null,
    first_party,
    source_kind: source,
  }
  let deps: List[values.Object] = if first_party {
    []
  } else {
    [{to: component, scope: "runtime", relation, condition: null, evidence: [{path: "Cargo.toml", locator: name}]}]
  }
  {components: [{purl: component, name, ecosystem}], instances: [instance], edges: deps, inputs: [], issues: []}
}

test substitutions_are_not_consumption [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["rg", "app"])
  (base / "policy/owned-substitutes.toml").write_atomic("[producers.\"acme/rg\".packages]\napk = [\"ripgrep\"]\n")
  json_file(base / "inventory/repos/acme/app.json", package_capture("apk", "ripgrep", false))
  let data = load(base)?
  assert data.edges.is_empty()
  assert data.substitutions.len() == 1
  assert values.text(data.substitutions[0], "consumer") == "acme/app"
  assert values.text(data.substitutions[0], "producer") == "acme/rg"
  let explained = plan.explain(data, "acme/rg", "acme/app")
  assert values.field(explained, "related") is false
  assert values.field(explained, "substitution_only").require(List[Str])? == ["ripgrep"]
}

test registry_incumbents_match_direct_dependencies_of_their_own_ecosystem [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["bench", "cmake", "app"])
  (base / "policy/owned-substitutes.toml").write_atomic(
    "[producers.\"acme/bench\".manifests]\ncargo = [\"criterion\"]\npypi = [\"pytest-xdist\"]\n[producers.\"acme/cmake\".packages]\napk = [\"cmake\"]\n",
  )
  let cases = [
    {ecosystem: "cargo", name: "criterion", relation: "direct", producers: ["acme/bench"]},
    {ecosystem: "pypi", name: "pytest_xdist", relation: "direct", producers: ["acme/bench"]},
    {ecosystem: "cargo", name: "criterion", relation: "transitive", producers: []},
    {ecosystem: "npm", name: "criterion", relation: "direct", producers: []},
    {ecosystem: "cargo", name: "cmake", relation: "direct", producers: []},
  ]
  for item in cases {
    json_file(base / "inventory/repos/acme/app.json", package_capture(item.ecosystem, item.name, false, relation: item.relation))
    let data = load(base)?
    let found = [values.text(row, "producer") ?? "" for row in data.substitutions]
    assert data.edges.is_empty()
    assert found == item.producers, f"{item.ecosystem} {item.name} {item.relation}"
  }
}

test unpublished_registry_names_do_not_create_owned_edges [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["vendor", "app"])
  json_file(base / "inventory/repos/acme/vendor.json", package_capture("cargo", "regex", true))
  json_file(base / "inventory/repos/acme/app.json", package_capture("cargo", "regex", false))
  assert load(base)?.edges.is_empty()
}

test missing_failed_and_ambiguous_inputs_remain_visible [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["one", "two", "app", "absent"])
  (base / "catalog.toml").write_atomic(
    "version = 1\n[workspace]\nroot = \"/nonexistent\"\npersonal_owner = \"acme\"\n[repos.acme]\none = [\"library\", \"crates-io\"]\ntwo = [\"library\", \"crates-io\"]\napp = [\"tool\"]\nabsent = [\"tool\"]\n",
  )
  json_file(base / "inventory/repos/acme/one.json", package_capture("cargo", "shared", true))
  json_file(base / "inventory/repos/acme/two.json", package_capture("cargo", "shared", true))
  let app = package_capture("cargo", "shared", false)
  json_file(base / "inventory/repos/acme/app.json", app.set("issues", [{kind: "parse_error", path: "tools.lock.json"}]))
  let index = base / "inventory/index.json"
  let document = codec.read("json", index)?.require(values.Object)?
  let entries = values.table(document, "repositories")?
  let row = values.table(entries, "acme/app")?
  json_file(
    index,
    document.set("repositories", entries.remove("acme/absent").set("acme/app", row.set("state", "failed"))),
  )
  let data = load(base)?
  assert data.coverage.get("acme/absent")?.state == "missing"
  assert data.coverage.get("acme/absent")?.blocks_ordering
  assert data.coverage.get("acme/app")?.state == "failed"
  assert ! [item for item in data.unresolved if "has several producers: acme/one, acme/two" in item].is_empty()
  assert data.edges.is_empty()
}

test declarations_use_committed_blobs_and_preserve_checkout [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["demo", "llvm"])
  let root = base / "fleet"
  let checkout = root / "demo"
  (checkout / "scripts").mkdir()
  let _ = run.text git -C $checkout init -q --initial-branch=main
  (checkout / "scripts/build.py").write_atomic("LLVM_REPOSITORY = \"acme/llvm\"\n")
  (checkout / "Makefile").write_atomic("all:\n\ttouch EXECUTED\n")
  let _ = run.text git -C $checkout add .
  let _ = run.text git -C $checkout -c user.name=Test -c "user.email=test@example.com" commit -qm base
  let head = (run.text git -C $checkout rev-parse HEAD).trim()
  (checkout / "scripts/build.py").write_atomic("uncommitted edit\n")
  let before = run.text git -C $checkout status --porcelain
  let index = base / "inventory/index.json"
  let document = codec.read("json", index)?.require(values.Object)?
  let entries = values.table(document, "repositories")?
  let demo = values.table(entries, "acme/demo")?
  json_file(index, document.set("repositories", entries.set("acme/demo", demo.set("commit", head))))
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[[edges]]\nprovider = \"acme/llvm\"\nconsumer = \"acme/demo\"\nkind = \"build\"\nreason = \"build downloads LLVM\"\nevidence = { path = \"scripts/build.py\", contains = \"acme/llvm\" }\n",
  )
  env ({REPOMOD_ROOT: f"{root}"}) {
    let result = load(base)?
    assert result.edges.len() == 1
    assert result.edges[0].provider == "acme/llvm"
    assert result.edges[0].consumer == "acme/demo"
    assert result.edges[0].status == "declared"
    assert [item for item in result.diagnostics if item.level == "error"].is_empty()
  }
  assert (run.text git -C $checkout rev-parse HEAD).trim() == head
  assert (run.text git -C $checkout status --porcelain) == before
  assert ! (checkout / "EXECUTED").exists()?
}

test stale_declared_evidence_is_reported [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["demo", "llvm"])
  let root = base / "fleet"
  let checkout = root / "demo"
  (checkout / "scripts").mkdir()
  let _ = run.text git -C $checkout init -q --initial-branch=main
  (checkout / "scripts/build.py").write_atomic("REPO = \"upstream\"\n")
  let _ = run.text git -C $checkout add .
  let _ = run.text git -C $checkout -c user.name=Test -c "user.email=test@example.com" commit -qm base
  let head = (run.text git -C $checkout rev-parse HEAD).trim()
  let index = base / "inventory/index.json"
  let document = codec.read("json", index)?.require(values.Object)?
  let entries = values.table(document, "repositories")?
  let demo = values.table(entries, "acme/demo")?
  json_file(index, document.set("repositories", entries.set("acme/demo", demo.set("commit", head))))
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[[edges]]\nprovider = \"acme/llvm\"\nconsumer = \"acme/demo\"\nkind = \"build\"\nreason = \"build downloads LLVM\"\nevidence = { path = \"scripts/build.py\", contains = \"acme/llvm\" }\n",
  )
  env ({REPOMOD_ROOT: f"{root}"}) {
    let result = load(base)?
    assert result.edges.is_empty()
    assert ! [item for item in result.diagnostics if "no longer contains 'acme/llvm'" in item.message].is_empty()
  }?
}

test overrides_require_matching_inventory_blob [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["app", "llvm"])
  json_file(base / "inventory/repos/acme/app.json", locked_capture("acme/llvm", "llvm"))
  let file = base / "upgrades.toml"
  let declaration = "version = 1\n[[overrides]]\nconsumer = \"acme/app\"\npath = \".github/tools.lock.json\"\nprovider = \"acme/llvm\"\ninput_blob = \"1111111111111111111111111111111111111111\"\nreason = \"test\"\n"
  file.write_atomic(declaration)
  assert load(base)?.edges.is_empty()
  file.write_atomic(
    declaration.replace("1111111111111111111111111111111111111111", with: "0000000000000000000000000000000000000000"),
  )
  let attempt = load(base)
  if let Err(problem) = attempt { assert "stale" in problem.message } else { fail "stale override was accepted" }
}

test tracking_cannot_contradict_owned_producer [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["gh"])
  (base / "policy/owned-tools.toml").write_atomic(
    "owners = [\"acme\"]\n[producers.\"acme/gh\"]\nupstream = \"cli/cli\"\n",
  )
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[repos.\"acme/gh\".tracking]\nstrategy = \"merge\"\nupstream = \"someone/else\"\nreason = \"fork\"\n",
  )
  let result = load(base)?
  assert ! [item for item in result.diagnostics if "contradicts fleet/policy/owned-tools.toml upstream cli/cli" in item.message].is_empty()
}

test stale_and_expired_holds_report_diagnostics [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["app", "llvm"])
  json_file(base / "inventory/repos/acme/app.json", locked_capture("acme/llvm", "llvm"))
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[[holds]]\nrepository = \"acme/app\"\ninput = \"rust\"\nreason = \"pin\"\nreassess = \"next release\"\nexpires = 2000-01-01\n",
  )
  let result = load(base)?
  assert ! [item for item in result.diagnostics if "expired on 2000-01-01" in item.message].is_empty()
  assert ! [item for item in result.diagnostics if "stale" in item.message and "rust" in item.message].is_empty()
}

test overlapping_component_paths_are_rejected [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["app"])
  (base / "upgrades.toml").write_atomic(
    "version = 1\n[components.\"acme/app\".a]\nsummary = \"a\"\npaths = [\"src/\"]\n[components.\"acme/app\".b]\nsummary = \"b\"\npaths = [\"src/b/\"]\n",
  )
  let attempt = load(base)
  if let Ok(result) = attempt {
    assert ! [item for item in result.diagnostics if "component paths must not overlap" in item.message].is_empty()
  } else if let Err(problem) = attempt {
    assert "overlap" in problem.message
  }
}

test unknown_manifest_references_are_rejected [fs, process, env, time, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  fixture(base, ["app"])
  (base / "upgrades.toml").write_atomic("version = 1\n[repos.\"acme/ghost\"]\ncritical = true\n")
  let attempt = load(base)
  if let Err(problem) = attempt {
    assert "acme/ghost is not a catalogued repository" in problem.message
  } else if let Ok(result) = attempt {
    assert ! [item for item in result.diagnostics if "acme/ghost is not a catalogued repository" in item.message].is_empty()
  }
}
