##! Dependency inventory wire loading and validation.

use dependency_load as load
use dependency_model as model
use dependency_wire as wire

test wire_roundtrip_and_record_validation [error] {
  let data = model.repository_data("a/b", ["tool"], [{path: "Cargo.toml", blob: "abc"}], "fp")
  let parsed = load.parse_repository(wire.repository_dict(data))?
  assert parsed == data
  let entries: Map[Str, model.IndexEntry] = {"a/b": {commit: null, inputs_fingerprint: "fp", state: "complete"}}
  assert load.parse_index(wire.index_dict(entries, 11))? == entries
  assert load.parse_index({schema: 2, repositories: {}}) is Err(_)
  assert load.parse_index({schema: 1, repositories: {bad: {commit: 4, inputs_fingerprint: "fp", state: "complete"}}}) is Err(_)
  assert load.parse_index({schema: 1, repositories: {bad: {inputs_fingerprint: "fp", state: "invalid"}}}) is Err(_)
  assert load.parse_repository({repository: "a/b", tags: [1], inputs: [], inputs_fingerprint: "fp"}) is Err(_)
  assert load.parse_repository({
    repository: "a/b",
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: "x", ecosystem: "not-real", directory: "."}],
  }) is Err(_)
}

test full_records_and_edge_wire_fields [error] {
  let raw = json.decode(
    "{\"repository\":\"a/b\",\"tags\":[],\"inputs\":[],\"inputs_fingerprint\":\"fp\",\"projects\":[{\"id\":\".:cargo\",\"ecosystem\":\"cargo\",\"directory\":\".\"}],\"components\":[{\"purl\":\"pkg:cargo/x\",\"ecosystem\":\"cargo\",\"name\":\"x\",\"display_name\":\"X\"}],\"instances\":[{\"id\":\"x#\",\"purl\":\"pkg:cargo/x\",\"component\":\"pkg:cargo/x\",\"version\":null,\"source_kind\":\"registry\",\"context\":\"\",\"first_party\":false}],\"edges\":[{\"from\":\".:cargo\",\"to\":\"x#\",\"relation\":\"direct\",\"scope\":\"runtime\",\"optional\":false,\"source_kind\":\"registry\",\"resolution\":\"unknown\",\"evidence\":[{\"path\":\"Cargo.toml\",\"locator\":\"dependencies.x\"}]}],\"issues\":[{\"kind\":\"missing_lock\",\"message\":\"missing\"}]}",
  )?
  let parsed = load.parse_repository(raw)?
  assert parsed.edges[0].from_id == ".:cargo" and parsed.edges[0].to_id == "x#"
  assert parsed.edges[0].evidence[0].locator == "dependencies.x"
  assert parsed.issues[0].path == null and parsed.instances[0].vcs_url == null
}

test loads_disposable_inventory_and_excludes [fs, error] { |ctx|
  let root = ctx.temp_root / "inventory"
  let folder = root / "repos" / "acme"
  folder.mkdir()
  let data = model.repository_data("acme/app", ["tool"], [], "fp")
  let entries: Map[Str, model.IndexEntry] = {"acme/app": {commit: "abc", inputs_fingerprint: "fp", state: "complete"}}
  (root / "index.json").write(wire.serialize(wire.index_dict(entries, 11))?)
  (folder / "app.json").write(wire.serialize(wire.repository_dict(data))?)
  let inventory = load.load_inventory(root)?
  assert inventory.repositories.get("acme/app")? == data
  assert inventory.entries == entries
  let reduced = load.excluding(inventory, set.from(["acme/app"]))
  assert reduced.repositories.is_empty() and reduced.entries.is_empty()
  assert load.load_inventory(ctx.temp_root / "missing") is Err(_)
  (folder / "app.json").write(wire.serialize(wire.repository_dict(model.repository_data("acme/other", [], [], "fp")))?)
  assert load.load_inventory(root) is Err(_)
  let linked = ctx.temp_root / "linked"
  linked.symlink(to: root)
  assert load.load_inventory(linked) is Err(_)
  let invalid: Map[Str, model.IndexEntry] = {"../app": entries.get("acme/app")?}
  (root / "index.json").write(wire.serialize(wire.index_dict(invalid, 11))?)
  assert load.load_inventory(root) is Err(_)
}

test malformed_records_are_rejected_by_name [error] {
  let instance: Map[Any] = {
    id: "x#",
    purl: "pkg:cargo/x@1",
    component: "pkg:cargo/x",
    version: "1",
    source_kind: "registry",
    context: "",
    first_party: false,
  }
  let edge: Map[Any] = {
    from: ".:cargo",
    to: "x#",
    relation: "direct",
    scope: "runtime",
    optional: false,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  }
  let good: Map[Any] = {
    repository: "acme/tool",
    tags: ["tool"],
    inputs: [],
    inputs_fingerprint: "x",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components: [{purl: "pkg:cargo/x", ecosystem: "cargo", name: "x", display_name: "x"}],
    instances: [instance],
    edges: [edge],
    issues: [],
  }
  assert load.parse_repository(good) is Ok(_)
  let mixed_tags: List[Union[Str, Int]] = ["tool", 7]
  for row in [
    {doc: good.set("instances", [instance.set("first_party", "false")]), named: "instances[0].first_party"},
    {doc: good.set("instances", [instance.set("source_kind", "ftp")]), named: "invalid source_kind: ftp"},
    {doc: good.set("edges", [edge.set("optional", "false")]), named: "edges[0].optional"},
    {doc: good.set("edges", [edge.set("scope", "invalid")]), named: "invalid scope: invalid"},
    {doc: good.set("edges", [edge.set("relation", "invalid")]), named: "invalid relation: invalid"},
    {doc: good.set("edges", [edge.set("resolution", "invalid")]), named: "invalid resolution: invalid"},
    {doc: good.set("edges", [edge.set("source_kind", "ftp")]), named: "invalid source_kind: ftp"},
    {doc: good.set("edges", ["invalid"]), named: "edges[0]"},
    {doc: good.set("edges", "invalid"), named: "edges"},
    {doc: good.set("tags", mixed_tags), named: "tags[1]"},
    {doc: good.set("issues", [{kind: "invalid", message: ""}]), named: "invalid kind: invalid"},
    {doc: good.set("projects", [{id: ".:cargo", ecosystem: "unknown", directory: "."}]), named: "invalid ecosystem: unknown"},
  ] {
    match load.parse_repository(row.doc) {
      Ok(_) => fail f"accepted a document with {row.named}"
      Err(problem) => assert row.named in problem.message, problem.message
    }
  }
}
