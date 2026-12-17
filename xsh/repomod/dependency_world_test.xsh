##! Dependency ownership and mirror classification fixtures.
use dependency_enrichment as enrich
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_world as world

pure edge(target: Str) -> model.Edge {
  {
    from_id: ".:cargo",
    to_id: target,
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  }
}

pure fixture_instance(ecosystem: Str, name: Str, version: Str, source = "registry") -> model.Instance {
  let component = f"pkg:{ecosystem}/{name}"
  model.instance(component + "@" + version + "#", component + "@" + version, component, version, source)
}

pure fixture_component(item: model.Instance, ecosystem: Str, name: Str) -> model.Component {
  {purl: item.component, ecosystem, name, display_name: name}
}

pure repository(
  name: Str,
  instances: List[model.Instance],
  components: List[model.Component],
  edges: List[model.Edge],
) -> model.RepositoryData {
  {
    repository: name,
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components,
    instances,
    edges,
    issues: [],
    schema: 1,
  }
}

pure find(value: world.World, name: Str) -> world.Package? {
  for item in value.packages { return item when item.component.name == name }
  null
}

test forge_and_other_owners {
  assert world.source_owner("https://github.com/Serde-RS/serde") == "github.com/serde-rs"
  assert world.source_owner("git+https://github.com/babel/babel.git") == "github.com/babel"
  assert world.source_owner("git@github.com:dtolnay/syn.git") == "github.com/dtolnay"
  assert world.source_owner("github:joshuarli/kache") == "github.com/joshuarli"
  assert world.source_owner("evanw/esbuild") == "github.com/evanw"
  assert world.source_owner("https://www.gitlab.com/group/project/-/tree/main") == "gitlab.com/group"
  assert world.source_owner("https://ghcr.io/laputa-systems/image") == "github.com/laputa-systems"
  assert world.source_owner("https://www.sqlite.org/index.html") == "sqlite.org"
  assert world.source_owner("https://github.com/") == null
  assert world.source_owner("not a url") == null
  assert world.source_owner("https://[::1]/project") == "::1"
  assert world.source_owner("https://[broken/project") == null
  assert world.display_owner("github.com/acme") == "acme"
  assert world.display_owner(null) == "unknown"
}

test pep440_rendered_version_spelling {
  assert world.version_key("pypi", "v01.002RC_03.post-dev+LINUX_004") == "1.2rc3.post0.dev0+linux.4"
  assert world.version_key("pypi", "1.0-01") == "1.0.post1"
  assert world.version_key("pypi", "0!1.0") == "1.0"
  assert world.version_key("pypi", "1.0.0") != world.version_key("pypi", "1.0")
  assert world.version_key("pypi", "invalid!") == "invalid!"
  assert world.version_key("cargo", "v01") == "v01"
}

test classifies_world_and_mirrors [error] {
  let serde = fixture_instance("cargo", "serde", "1.0.0")
  let mine = fixture_instance("cargo", "laputa-async", "0.1.0")
  let member = fixture_instance("cargo", "tool-core", "0.1.0", "workspace")
  let mystery = fixture_instance("cargo", "mystery", "1.0.0")
  let scoped = fixture_instance("npm", "@laputa-systems/ui-dashboard", "1.0.0")
  let action = fixture_instance("github", "actions/checkout", "v4", "git")
  let tool = repository(
    "joshuarli/tool",
    [serde, mine, member, mystery, scoped, action],
    [
      fixture_component(serde, "cargo", "serde"),
      fixture_component(mine, "cargo", "laputa-async"),
      fixture_component(member, "cargo", "tool-core"),
      fixture_component(mystery, "cargo", "mystery"),
      fixture_component(scoped, "npm", "@laputa-systems/ui-dashboard"),
      fixture_component(action, "github", "actions/checkout"),
    ],
    [edge(serde.id)],
  )
  let lib = repository("laputa-systems/lib", [serde], [fixture_component(serde, "cargo", "serde")], [])
  let inventory = load.Inventory(
    path: p".",
    repositories: {"joshuarli/tool": tool, "laputa-systems/lib": lib},
    entries: {},
  )
  let built = graph.build_graph(inventory, {"joshuarli/tool": [], "laputa-systems/lib": []}, set.empty())?
  let cargo = enrich.MirrorCatalog("registry", 1.0, {serde: ["1.0.0"], laputa_async: ["0.0.9"], "tool-core": ["0.1.0"]})
  let value = world.build(
    built,
    ["laputa-systems/lib", "joshuarli/tool", "joshuarli/tool"],
    {
      "pkg:cargo/serde": ["https://serde.rs", "https://github.com/serde-rs/serde"],
      "pkg:cargo/laputa-async": ["https://github.com/laputa-systems/async"],
    },
    {cargo},
  )?
  assert value.owners == set.from(["github.com/joshuarli", "github.com/laputa-systems"])
  assert value.repositories == ["joshuarli/tool", "laputa-systems/lib"]
  guard let s = find(value, "serde") else { fail "missing serde" }
  assert s.origin == .ThirdParty and s.owner == "github.com/serde-rs" and s.direct
  assert s.repositories == ["joshuarli/tool", "laputa-systems/lib"] and s.mirror == .Mirrored
  guard let m = find(value, "laputa-async") else { fail "missing mine" }
  assert m.origin == .Yours and ! m.direct and m.mirror == .Partial and m.unmirrored_versions == ["0.1.0"]
  guard let local = find(value, "tool-core") else { fail "missing member" }
  assert local.origin == .Yours and local.in_repo and local.mirror == .NotServed
  guard let unknown = find(value, "mystery") else { fail "missing mystery" }
  assert unknown.origin == .Unknown and unknown.mirror == .Missing
  guard let npm = find(value, "@laputa-systems/ui-dashboard") else { fail "missing npm" }
  assert npm.origin == .Yours and npm.mirror == .Unchecked
  guard let gha = find(value, "actions/checkout") else { fail "missing action" }
  assert gha.owner == "github.com/actions" and gha.mirror == .NotServed
  assert value.packages[0].component.name == "serde"
}

test pypi_mirror_version_normalization [error] {
  let instance = fixture_instance("pypi", "Demo_Pkg", "1.0-1")
  let data = repository("acme/app", [instance], [fixture_component(instance, "pypi", "Demo_Pkg")], [])
  let inventory = load.Inventory(path: p".", repositories: {"acme/app": data}, entries: {})
  let built = graph.build_graph(inventory, {}, set.empty())?
  let catalog = enrich.MirrorCatalog("u", 0.0, {"demo-pkg": ["1.0.post1"]})
  let value = world.build(built, ["acme/app"], {}, {pypi: catalog})?
  assert value.packages[0].mirror == .Mirrored
}

test source_precedence_and_first_party_publication [error] {
  let project = model.instance(
    "id",
    "pkg:cargo/thing@1?download_url=https%3A%2F%2Fgithub.com%2Fdownload-owner%2Ftar",
    "pkg:cargo/thing",
    "1",
    "registry",
    vcs_url: "https://github.com/Acme/Thing",
  )
  let co = fixture_component(project, "cargo", "thing")
  let data = repository("acme/app", [project], [co], [edge("id")])
  let inventory = load.Inventory(path: p".", repositories: {"acme/app": data}, entries: {})
  let built = graph.build_graph(inventory, {"acme/thing": []}, set.empty())?
  let view = world.build(
    built,
    ["acme/app"],
    {"pkg:cargo/thing": ["https://elsewhere.example", "https://github.com/someone/else"]},
    {},
  )?
  assert view.packages[0].owner == "github.com/acme"
  assert view.packages[0].origin == .Yours and ! view.packages[0].in_repo
  assert view.packages[0].direct
  let download = model.instance(
    "dl",
    "pkg:artifact/foo?download_url=https%3A%2F%2Fgithub.com%2FFoo%2Fbar",
    "pkg:artifact/foo",
    "1",
    "artifact",
  )
  let art = repository("other/app", [download], [fixture_component(download, "artifact", "foo")], [])
  let second = load.Inventory(path: p".", repositories: {"other/app": art}, entries: {})
  let g = graph.build_graph(second, {}, set.empty())?
  let result = world.build(g, ["other/app"], {}, {})?
  assert result.packages[0].owner == "github.com/foo" and result.packages[0].origin == .ThirdParty
  assert result.packages[0].mirror == .NotServed
  assert world.build(g, ["missing/repository"], {}, {}) is Err(_)
}
