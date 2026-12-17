##! Orange runtime descriptor dependency extraction.
use dependency_model as model
use dependency_orange as orange

test orange_binding_topology {
  assert orange.matches("deploy/orange/orange.jsonc") and ! orange.matches("orange.json")
  let text = """
    {"durable_objects":{"bindings":[{"name":"ROOM","class_name":"Room"}]},
     "r2_buckets":[{"binding":"DATA","bucket_name":"exports"}],
     "services":[{"binding":"API","service":"api"}]}
    """
  let result = orange.extract([model.input_content("deploy/orange/orange.jsonc", text)])?
  assert result.issues.is_empty() and result.projects[0].id == "deploy/orange:repo" and result.edges.len() == 3
  assert [item.purl for item in result.instances] == [
    "pkg:service/orange-r2/DATA",
    "pkg:service/orange-service/API",
    "pkg:service/orange-durable-object/ROOM",
  ]
  assert [edge.evidence[0].locator for edge in result.edges] == [
    "r2_buckets[0].binding",
    "services[0].binding",
    "durable_objects.bindings[0].name",
  ]
  assert result.edges[2].evidence[0].path == "deploy/orange/orange.jsonc" and result.edges[2].resolution == "resolved"
}

test errors_empty_and_duplicate_bindings {
  let source = "{\"services\":[{\"binding\":\"API\",\"service\":\"first\"},{\"binding\":\"API\",\"service\":\"second\"}]}"
  let result = orange.extract(
    [
      model.input_content("orange.jsonc", source),
      model.input_content("other/orange.jsonc", "{}"),
      model.input_content("bad/orange.jsonc", "{"),
    ],
  )?
  assert result.projects.len() == 1 and result.instances.len() == 1 and result.edges.len() == 2
  assert result.edges[0].constraint == "first" and result.edges[1].constraint == "second"
  assert result.issues.len() == 1 and result.issues[0].kind == "parse_error"
}
