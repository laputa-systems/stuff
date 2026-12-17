##! Dependency why CLI behavior on isolated inventory snapshots.

use deps_why
use fleet.intent

type Object = Map[Str, Any]

pure instance(ecosystem: Str, name: Str, version: Str) -> Object {
  let component_id = f"pkg:{ecosystem}/{name}"
  {
    id: f"{component_id}@{version}#",
    purl: f"{component_id}@{version}",
    component: component_id,
    version: version,
    source_kind: "registry",
    first_party: false,
    context: "",
    registry_url: null,
    vcs_url: null,
    repository_url: null,
    commit: null,
  }
}

pure component(ecosystem: Str, name: Str) -> Object {
  {purl: f"pkg:{ecosystem}/{name}", ecosystem: ecosystem, name: name, display_name: name}
}

pure edge(source: Str, destination: Str) -> Object {
  {
    from: source,
    to: destination,
    scope: "runtime",
    relation: "direct",
    optional: false,
    resolved_version: null,
    source_kind: "registry",
    constraint: null,
    condition: null,
    resolution: "resolved",
    evidence: [],
  }
}

pure package(name: Str, version = "1.0.0") -> Str { f"pkg:cargo/{name}@{version}#" }

proc save(root: Path, name: Str, components: List[Object], instances: List[Object], edges: List[Object]) {
  let file = root / "fleet/dependencies/v1/repos" / f"{name}.json"
  file.parent().mkdir()
  let doc: Object = {
    schema: 1,
    repository: name,
    tags: ["tool"],
    inputs: [],
    inputs_fingerprint: "fingerprint",
    issues: [],
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: components,
    instances: instances,
    edges: edges,
  }
  file.write(codec.encode("json", doc)?)
  Ok()
}

proc setup(root: Path) {
  let inventory = root / "fleet/dependencies/v1"
  inventory.mkdir()
  let entry = {commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", inputs_fingerprint: "fingerprint", state: "complete"}
  (inventory / "index.json").write(
    codec.encode("json", {schema: 1, parser_version: 11, repositories: {"acme/tool": entry, "acme/zebra": entry}})?,
  )
  (root / "catalog.toml").write(
    "version = 3\n[workspace]\nroot = '~/repos'\npersonal_owner = 'acme'\n[repos.acme]\ntool = ['tool']\nzebra = ['tool']\n",
  )
  Ok()
}

pure object(value: Any) -> Object { value.require(Object) ?? {} }

test workspace_shared_project_and_exit_codes [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let serde = package("serde")
  let tokio = package("tokio", "1.40.0")
  let log = package("log", "0.4.0")
  save(
    root,
    "acme/tool",
    [component("cargo", "serde"), component("cargo", "tokio")],
    [instance("cargo", "serde", "1.0.0"), instance("cargo", "tokio", "1.40.0")],
    [edge(".:cargo", serde), edge(serde, tokio)],
  )
  save(
    root,
    "acme/zebra",
    [component("cargo", "serde"), component("cargo", "log")],
    [instance("cargo", "serde", "1.0.0"), instance("cargo", "log", "0.4.0")],
    [edge(".:cargo", serde), edge(".:cargo", log)],
  )
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let output = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why tokio --root $root --catalog $catalog \
    --include-private --json
  assert output.status.exit_code()? == 0, output.stderr
  let doc = codec.decode("json", output.stdout)?.require(Object)?
  assert intent.field(doc, "matched").require(List[Str])? == [tokio]
  let paths = intent.field(doc, "paths").require(List[Object])?
  assert paths.len() == 1
  assert intent.field(paths[0], "repository") == "acme/tool"
  assert intent.field(paths[0], "project") == ".:cargo"
  assert intent.field(paths[0], "nodes").require(List[Str])? == [".:cargo", serde, tokio]
  assert intent.field(paths[0], "labels").require(List[Str])? == [".:cargo", "serde@1.0.0", "tokio@1.40.0"]
  assert intent.field(doc, "truncated") == false
  let text = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why tokio --root $root --catalog $catalog \
    --include-private
  assert text.status.exit_code()? == 0 and "tokio@1.40.0" in text.stdout
  let missing = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why missing --root $root --catalog $catalog \
    --include-private
  assert missing.status.exit_code()? == 1 and "no matching package" in missing.stdout
  let invalid = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why tokio --root $root --catalog $catalog \
    --include-private --max-paths 0
  assert invalid.status.exit_code()? == 2 and "max-paths must be at least one" in invalid.stderr
}

test query_parsing [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let cargo = instance("cargo", "serde", "1.0.0")
  let scoped = instance("npm", "@scope/pkg", "1.2.3")
  save(
    root,
    "acme/tool",
    [component("cargo", "serde"), component("npm", "@scope/pkg")],
    [cargo, scoped],
    [edge(".:cargo", package("serde")), edge(".:cargo", "pkg:npm/@scope/pkg@1.2.3#")],
  )
  save(root, "acme/zebra", [], [], [])
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  for query in ["serde", "cargo:serde@1.0.0", "npm:@scope/pkg@1.2.3", "@scope/pkg"] {
    let output = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why $query --root $root --catalog $catalog \
      --include-private --json
    assert output.status.exit_code()? == 0, output.stderr
    let data = codec.decode("json", output.stdout)?.require(Object)?
    let parsed = object(intent.field(data, "package"))
    assert intent.field(parsed, "text") == query
    if query.starts_with("npm:") or query.starts_with("@") { assert intent.field(parsed, "name") == "@scope/pkg" }
    if query == "cargo:serde@1.0.0" {
      assert intent.field(parsed, "ecosystem") == "cargo" and intent.field(parsed, "version") == "1.0.0"
    }

    if query == "npm:@scope/pkg@1.2.3" {
      assert intent.field(parsed, "ecosystem") == "npm" and intent.field(parsed, "version") == "1.2.3"
    }

    if query == "@scope/pkg" { assert intent.field(parsed, "version") == null }
  }
}

test cycle_and_truncation [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let a = package("a")
  let b = package("b")
  let target = package("target")
  let nodes = [instance("cargo", "a", "1.0.0"), instance("cargo", "b", "1.0.0"), instance("cargo", "target", "1.0.0")]
  let components = [component("cargo", "a"), component("cargo", "b"), component("cargo", "target")]
  save(root, "acme/tool", components, nodes, [edge(".:cargo", a), edge(a, b), edge(b, a), edge(b, target)])
  save(root, "acme/zebra", [], [], [])
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let cycle = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why target --root $root --catalog $catalog \
    --include-private --json
  assert cycle.status.exit_code()? == 0, cycle.stderr
  let data = codec.decode("json", cycle.stdout)?.require(Object)?
  let paths = intent.field(data, "paths").require(List[Object])?
  assert paths.len() == 1 and intent.field(paths[0], "nodes").require(List[Str])? == [".:cargo", a, b, target]
  save(root, "acme/tool", components, nodes, [edge(".:cargo", a), edge(".:cargo", b), edge(a, target), edge(b, target)])
  let truncated = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why target --root $root --catalog $catalog \
    --include-private --max-paths 1 --json
  assert truncated.status.exit_code()? == 0, truncated.stderr
  let limited = codec.decode("json", truncated.stdout)?.require(Object)?
  assert intent.field(limited, "paths").require(List[Object])?.len() == 1
  assert intent.field(limited, "truncated") == true
}

test unicode_package_queries_use_casefold [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let cargo = instance("cargo", "Straße", "1.0.0")
  let npm = instance("npm", "Straße", "1.0.0")
  save(
    root,
    "acme/tool",
    [component("cargo", "Straße"), component("npm", "Straße")],
    [cargo, npm],
    [edge(".:cargo", "pkg:cargo/Straße@1.0.0#"), edge(".:cargo", "pkg:npm/Straße@1.0.0#")],
  )
  save(root, "acme/zebra", [], [], [])
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  for query in ["cargo:STRASSE", "npm:STRASSE"] {
    let output = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why $query --root $root --catalog $catalog \
      --include-private --json
    assert output.status.exit_code()? == 0, output.stdout + output.stderr
  }
}

test source_collisions_keep_python_identity_hashes [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let original = package("shared")
  let external = instance("cargo", "shared", "1.0.0").set("source_kind", "git")
    .set("vcs_url", "https://example.invalid/é")
  save(root, "acme/tool", [component("cargo", "shared")], [external], [edge(".:cargo", original)])
  save(
    root,
    "acme/zebra",
    [component("cargo", "shared")],
    [instance("cargo", "shared", "1.0.0")],
    [edge(".:cargo", original)],
  )
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let output = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why shared --root $root --catalog $catalog \
    --include-private --json
  assert output.status.exit_code()? == 0, output.stderr
  let doc = codec.decode("json", output.stdout)?.require(Object)?
  let matched = intent.field(doc, "matched").require(List[Str])?
  assert original + ":894faafc78d1792226a3c39f288a53a66449353d41c34e51b222a99bab98debc" in matched, output.stdout
}

test malformed_snapshot_is_rejected [fs, process, error] { |ctx|
  let root = ctx.temp_root
  setup(root)
  let bad = instance("cargo", "serde", "1.0.0").set("first_party", "false")
  save(root, "acme/tool", [component("cargo", "serde")], [bad], [edge(".:cargo", package("serde"))])
  save(root, "acme/zebra", [], [], [])
  let cli = ctx.file.parent() / "cli.xsh"
  let catalog = root / "catalog.toml"
  let output = run.capture --text --timeout=30s ${ctx.xsh_bin} $cli deps why serde --root $root --catalog $catalog \
    --include-private
  assert output.status.exit_code()? == 2, output.stdout + output.stderr
  assert "first_party" in output.stderr
}

test snapshot_validation_rejects_malformed_values {
  let good: Object = {
    repository: "acme/tool",
    tags: ["tool"],
    inputs: [],
    inputs_fingerprint: "x",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [component("cargo", "serde")],
    instances: [instance("cargo", "serde", "1.0.0")],
    edges: [edge(".:cargo", package("serde"))],
    issues: [],
  }
  assert deps_why.validate(good) is Ok(_)
  let bad_instance = instance("cargo", "serde", "1.0.0").set("first_party", "false")
  let bad_edge = edge(".:cargo", package("serde")).set("optional", "false")
  let unknown = edge(".:cargo", package("serde")).set("scope", "invalid")
  let mixed_tags: List[Union[Str, Int]] = ["tool", 7]
  let cases = [
    {
      doc: good.set("instances", [bad_instance]),
      message: "dependency inventory field first_party is malformed",
    },
    {
      doc: good.set("edges", [bad_edge]),
      message: "dependency inventory field optional is malformed",
    },
    {
      doc: good.set("edges", [unknown]),
      message: "'invalid' is not a valid Scope",
    },
    {
      doc: good.set("edges", [edge(".:cargo", package("serde")).set("scope", "it's")]),
      message: "\"it's\" is not a valid Scope",
    },
    {
      doc: good.set("edges", ["invalid"]),
      message: "dependency inventory record is not an object",
    },
    {
      doc: good.set("edges", "invalid"),
      message: "dependency inventory record is not a list",
    },
    {
      doc: good.set("tags", mixed_tags),
      message: "dependency inventory repository file is malformed",
    },
    {
      doc: good.set("projects", [{id: ".:cargo", ecosystem: "unknown", directory: "."}]),
      message: "unknown ecosystem: unknown",
    },
  ]
  for item in cases {
    let result = deps_why.validate(item.doc)
    assert result is Err(_)
    if let Err(problem) = result { assert problem.message == item.message }
  }
}
