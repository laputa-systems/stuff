##! Wrangler service dependency extraction.
use dependency_cloudflare as cloudflare
use dependency_model as model

test matches {
  for path in ["wrangler.toml", "wrangler.json", "wrangler.jsonc", "cloudflare/wrangler.test.jsonc"] {
    assert cloudflare.matches(path), path
  }

  for path in ["wrangler.yaml", "wrangler.test.json", "other.jsonc"] { assert ! cloudflare.matches(path), path }
}

test toml_binding_types {
  let source = """
    name = "worker"
    [[d1_databases]]
    binding = "DB"
    database_name = "main"
    database_id = "abc"
    [[kv_namespaces]]
    binding = "CACHE"
    id = "xyz"
    [[r2_buckets]]
    binding = "BUCKET"
    bucket_name = "assets"
    [durable_objects]
    [[durable_objects.bindings]]
    name = "ROOM"
    class_name = "Room"
    [[services]]
    binding = "API"
    service = "api-worker"
    [[queues.producers]]
    binding = "JOBS"
    queue = "jobs"
    [[queues.consumers]]
    queue = "jobs"
    """
  let result = cloudflare.extract([model.input_content("wrangler.toml", source)])?
  assert result.issues.is_empty() and result.projects.len() == 1 and result.edges.len() == 7
  assert result.projects[0].id == ".:repo"
  assert [edge.scope for edge in result.edges] == [
    "service",
    "service",
    "service",
    "service",
    "service",
    "service",
    "service",
  ]
  assert [edge.constraint ?? "" for edge in result.edges] == [
    "abc",
    "xyz",
    "assets",
    "api-worker",
    "Room",
    "jobs",
    "jobs",
  ]
  assert result.edges[4].evidence[0].locator == "durable_objects.bindings[0].name"
  assert result.edges[6].evidence[0].locator == "queues.consumers[0].queue"
}

test jsonc_and_errors {
  let text = "{\n // comment\n \"durable_objects\": {\"bindings\": [{\"name\": \"INSTALLATION\", \"class_name\": \"Installation\"},],},\n}\n"
  let result = cloudflare.extract([model.input_content("cloudflare/wrangler.test.jsonc", text)])?
  assert result.issues.is_empty() and result.edges.len() == 1
  assert result.instances[0].purl == "pkg:service/cloudflare-durable-object/INSTALLATION"
  assert result.edges[0].constraint == "Installation" and result.edges[0].evidence[0].locator == "durable_objects.bindings[0].name"
  let bad = cloudflare.extract([model.input_content("wrangler.jsonc", "{")])?
  assert bad.issues.len() == 1 and bad.issues[0].kind == "parse_error"
  let unterminated = cloudflare.extract([model.input_content("wrangler.jsonc", "{ /* incomplete")])?
  assert unterminated.issues[0].message == "invalid JSONC: unterminated block comment at offset 2"
}

test environments_duplicates_and_missing_values {
  let text = """
    {"d1_databases":[{"binding":"DB","database_name":"fallback"},{"binding":"DB","database_id":"new"},null,{"binding":7}],
     "env":{"preview":{"services":[{"binding":"API","environment":"stage"}]},"bad":4},
     "queues":{"consumers":[{}, {"queue":"jobs"}]}}
    """
  let result = cloudflare.extract(
    [model.input_content("config/wrangler.json", text), model.input_content("other/wrangler.json", "[]")],
  )?
  assert result.issues.is_empty() and result.projects.len() == 1 and result.projects[0].id == "config:repo"
  assert result.edges.len() == 4 and result.instances.len() == 3
  assert result.edges[0].constraint == "fallback" and result.edges[1].constraint == "new"
  assert result.edges[2].evidence[0].locator == "queues.consumers[1].queue"
  assert result.edges[3].constraint == "stage" and result.edges[3].evidence[0].locator == "services[0].binding"
}

test environment_order_is_input_order {
  let source = "{\"env\":{\"z\":{\"services\":[{\"binding\":\"Z\"}]},\"a\":{\"services\":[{\"binding\":\"A\"}]}}}"
  let result = cloudflare.extract([model.input_content("wrangler.json", source)])?
  assert [item.purl for item in result.instances] == [
    "pkg:service/cloudflare-service/Z",
    "pkg:service/cloudflare-service/A",
  ]
}

test toml_environment_order_is_input_order {
  let source = "[env.z]\n[[env.z.services]]\nbinding = 'Z'\n[env.a]\n[[env.a.services]]\nbinding = 'A'\n"
  let result = cloudflare.extract([model.input_content("wrangler.toml", source)])?
  assert [item.purl for item in result.instances] == [
    "pkg:service/cloudflare-service/Z",
    "pkg:service/cloudflare-service/A",
  ]
}

test duplicate_keys_and_nonfinite_json_are_parse_errors {
  let result = cloudflare.extract(
    [
      model.input_content("wrangler.json", "{\"env\":{},\"env\":{}}"),
      model.input_content("nested/wrangler.jsonc", "{\"unused\":NaN}"),
    ],
  )?
  assert result.issues.len() == 2 and result.projects.is_empty()
  assert result.issues[0].kind == "parse_error" and result.issues[0].path == "wrangler.json"
  assert result.issues[1].kind == "parse_error" and result.issues[1].path == "nested/wrangler.jsonc"
}
