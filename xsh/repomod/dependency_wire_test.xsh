use dependency_model as model
use dependency_wire as wire
use fleet.intent

pure from_document(document: intent.Object) -> Result[model.RepositoryData, Error] {
  let edges = intent.field(document, "edges").require(List[intent.Object])?
  let converted = [
    model.Edge(
      from_id: intent.field(edge, "from").require()?,
      to_id: intent.field(edge, "to").require()?,
      relation: intent.field(edge, "relation").require()?,
      scope: intent.field(edge, "scope").require()?,
      optional: intent.field(edge, "optional").require()?,
      constraint: intent.field(edge, "constraint").require()?,
      resolved_version: intent.field(edge, "resolved_version").require()?,
      condition: intent.field(edge, "condition").require()?,
      source_kind: intent.field(edge, "source_kind").require()?,
      resolution: intent.field(edge, "resolution").require()?,
      evidence: [
        model.Evidence(path: intent.field(item, "path").require()?, locator: intent.field(item, "locator").require()?)
        for item in intent.field(edge, "evidence").require(List[intent.Object])?
      ],
    )
    for edge in edges
  ]
  let inputs = intent.field(document, "inputs").require(List[intent.Object])?
  let projects = intent.field(document, "projects").require(List[intent.Object])?
  let components = intent.field(document, "components").require(List[intent.Object])?
  let instances = intent.field(document, "instances").require(List[intent.Object])?
  let issues = intent.field(document, "issues").require(List[intent.Object])?
  Ok(
    model.RepositoryData(
      repository: intent.field(document, "repository").require()?,
      tags: intent.field(document, "tags").require()?,
      inputs: [
        model.InputFile(path: intent.field(item, "path").require()?, blob: intent.field(item, "blob").require()?)
        for item in inputs
      ],
      inputs_fingerprint: intent.field(document, "inputs_fingerprint").require()?,
      projects: [
        model.Project(
          id: intent.field(item, "id").require()?,
          ecosystem: intent.field(item, "ecosystem").require()?,
          directory: intent.field(item, "directory").require()?,
        )
        for item in projects
      ],
      components: [
        model.Component(
          purl: intent.field(item, "purl").require()?,
          ecosystem: intent.field(item, "ecosystem").require()?,
          name: intent.field(item, "name").require()?,
          display_name: intent.field(item, "display_name").require()?,
        )
        for item in components
      ],
      instances: [
        model.Instance(
          id: intent.field(item, "id").require()?,
          purl: intent.field(item, "purl").require()?,
          component: intent.field(item, "component").require()?,
          version: intent.field(item, "version").require()?,
          source_kind: intent.field(item, "source_kind").require()?,
          context: intent.field(item, "context").require()?,
          registry_url: intent.field(item, "registry_url").require()?,
          repository_url: intent.field(item, "repository_url").require()?,
          vcs_url: intent.field(item, "vcs_url").require()?,
          commit: intent.field(item, "commit").require()?,
          first_party: intent.field(item, "first_party").require()?,
        )
        for item in instances
      ],
      edges: converted,
      issues: [
        model.Issue(
          kind: intent.field(item, "kind").require()?,
          message: intent.field(item, "message").require()?,
          path: intent.field(item, "path").require()?,
          locator: intent.field(item, "locator").require()?,
        )
        for item in issues
      ],
      schema: intent.field(document, "schema").require()?,
    ),
  )
}

test fingerprint_uses_sorted_utf8_inputs [error] {
  let inputs = [model.InputFile(path: "é.toml", blob: "aaa"), model.InputFile(path: "z.lock", blob: "bbb")]
  assert wire.fingerprint(inputs)? == "e57760fab32cfd506a9600470444f6b47bf5eeece73c024f441c0442244242ea"
  assert wire.fingerprint([])? == "ba1ceaa7cb6c6c75c0347c36c13cbfec87496aa60884b76a070340962f8c7ba2"
}

test recorded_v1_documents_round_trip_byte_for_byte [fs, error] {
  for file in [
    p"fleet/dependencies/v1/repos/joshuarli/iac.json",
    p"fleet/dependencies/v1/repos/joshuarli/mactop.json",
    p"fleet/dependencies/v1/repos/laputa-systems/zzz.json",
  ] {
    let source = file.read_text()?
    let document = codec.decode("json", source)?.require(intent.Object)?
    let data = from_document(document)?
    assert wire.serialize(wire.repository_dict(data))? == source, file.display()
    assert wire.fingerprint(data.inputs)? == data.inputs_fingerprint, file.display()
  }

  let path = p"fleet/dependencies/v1/index.json"
  let source = path.read_text()?
  let document = codec.decode("json", source)?.require(intent.Object)?
  let raw = intent.field(document, "repositories").require(Map[Str, intent.Object])?
  let entries: Map[Str, model.IndexEntry] = {
    item.key: model.IndexEntry(
      commit: intent.field(item.value, "commit").require()?,
      inputs_fingerprint: intent.field(item.value, "inputs_fingerprint").require()?,
      state: intent.field(item.value, "state").require()?,
    )
    for item in raw
  }
  assert wire.serialize(wire.index_dict(entries, wire.PARSER_VERSION))? == source
}

test first_duplicate_wins_and_dangling_edges_fail [error] {
  let project = model.Project(id: ".:npm", ecosystem: "npm", directory: ".")
  let duplicate = model.Project(id: ".:npm", ecosystem: "generic", directory: "different")
  let item = model.instance("instance", "pkg:npm/pkg", "pkg:npm/pkg", "1", "registry")
  let edge = model.Edge(
    from_id: ".:npm",
    to_id: "instance",
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  )
  let inputs = [model.InputFile(path: "z", blob: "b"), model.InputFile(path: "a", blob: "c")]
  let result = wire.repository_data(
    "acme/tool",
    ["tool", "pypi"],
    inputs,
    [],
    [project, duplicate],
    [],
    [item, item],
    [edge, edge],
  )?
  assert result.tags == ["pypi", "tool"]
  assert [input.path for input in result.inputs] == ["a", "z"]
  assert result.projects.len() == 1 and result.instances.len() == 1 and result.edges.len() == 1
  assert result.projects[0].ecosystem == "npm" and result.projects[0].directory == "."
  let missing = model.Edge(
    from_id: "missing",
    to_id: "instance",
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  )
  let failed = wire.repository_data("acme/tool", [], [], [], [project], [], [item], [missing])
  assert failed is Err(_)
  let wrong_target = model.Edge(
    from_id: ".:npm",
    to_id: "missing",
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  )
  let failed_target = wire.repository_data("acme/tool", [], [], [], [project], [], [item], [wrong_target])
  assert failed_target is Err(_)
}

test serialization_rejects_values_outside_v1_schema [error] {
  let document: intent.Object = {value: 0.00001}
  let result = wire.serialize(document)
  assert result is Err(_)
}

test serialization_removes_private_url_data [error] {
  let secret = "https://alice:secret@example.test/pkg?token=hidden#private"
  let item = model.instance("instance", "pkg:npm/pkg", "pkg:npm/pkg", "1", "registry", registry_url: secret)
  let problem = model.issue("parse_error", "invalid " + secret, locator: secret)
  let edge = model.Edge(
    from_id: ".:npm",
    to_id: "instance",
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: secret,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [model.Evidence(path: "lock", locator: secret)],
  )
  let data = wire.repository_data(
    "acme/tool",
    [],
    [],
    [problem],
    [model.Project(id: ".:npm", ecosystem: "npm", directory: ".")],
    [],
    [item],
    [edge],
  )?
  let output = wire.serialize(wire.repository_dict(data))?
  assert "https://example.test/pkg" in output
  for private in ["alice", "secret", "hidden", "private"] { assert private not in output }
}

test equal_edge_sort_keys_preserve_evidence_order [error] {
  let node = model.instance("instance", "pkg:npm/pkg", "pkg:npm/pkg", "1", "registry")
  let project = model.Project(id: ".:npm", ecosystem: "npm", directory: ".")
  let first = model.Edge(
    from_id: ".:npm",
    to_id: "instance",
    relation: "direct",
    scope: "runtime",
    optional: true,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [model.Evidence(path: "z", locator: "first")],
  )
  let second = model.Edge(
    from_id: ".:npm",
    to_id: "instance",
    relation: "direct",
    scope: "runtime",
    optional: false,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [model.Evidence(path: "a", locator: "second")],
  )
  assert wire.edge_key(first) == wire.edge_key(second)
  let data = wire.repository_data("acme/tool", [], [], [], [project], [], [node], [first, second])?
  assert data.edges.len() == 2
  assert data.edges[0].evidence[0].locator == "first" and data.edges[1].evidence[0].locator == "second"
}
