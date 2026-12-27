##! Artifact lock inventory extraction.
use dependency_artifact_locks as locks
use dependency_model as model
const py = "3333333333333333333333333333333333333333333333333333333333333333"
const node = "4444444444444444444444444444444444444444444444444444444444444444"
const revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const tag = "release-" + revision

test matches {
  for path in [
    ".github/tools.lock.json",
    "docker/owned-tools/bootstrap/python.lock",
    "crabc/docker/image/sources.lock.json",
    "scripts/setup-dev.lock",
  ] { assert locks.matches(path), path }

  for path in ["qualified.lock.json", "Cargo.lock"] { assert ! locks.matches(path), path }
}

test tools_lock_targets_and_revision {
  let source = """
    {"schema":1,"tools":{"cpython":{"repository":"laputa-systems/python-build","tag":"TAG","product":"cpython","version":"3.15.1",
      "assets":{"x86_64-unknown-linux-musl":{"name":"cpython-3.15.1-x86_64-unknown-linux-musl.tar.xz","sha256":"NODE"},
                "aarch64-apple-darwin":{"name":"cpython-3.15.1-aarch64-apple-darwin.tar.xz","sha256":"PY"}}}}}
    """.replace("TAG", with: tag)
      .replace("NODE", with: node)
      .replace("PY", with: py)
  let result = locks.extract([model.input_content(".github/tools.lock.json", source)])?
  assert result.issues.is_empty() and result.instances.len() == 2 and result.edges.len() == 2
  for item in result.instances {
    assert item.repository_url == "https://github.com/laputa-systems/python-build" and item.commit == revision
  }

  assert [item.context for item in result.instances] == [
    "role=tool;product=cpython;target=aarch64-apple-darwin",
    "role=tool;product=cpython;target=x86_64-unknown-linux-musl",
  ]
  assert [edge.condition ?? "" for edge in result.edges] == [
    "target == aarch64-apple-darwin",
    "target == x86_64-unknown-linux-musl",
  ]
  for edge in result.edges { assert edge.scope == "toolchain" and edge.resolution == "resolved" }
  assert "checksum=sha256%3A" + py in result.instances[0].purl
  assert result.edges[0].evidence[0].locator == "tools.cpython.assets.aarch64-apple-darwin"
}

test sources_roles_wheel_reference_and_darwin_tool {
  let source = """
    {"inputs":[
      {"name":"zig", "version":"0.17.1", "url":"https://ziglang.org/download/zig-0.17.1.tar.xz", "sha256":"PY", "role":"source"},
      {"name":"zig-oracle", "version":"0.17.1", "url":"https://ziglang.org/download/zig-x86_64-linux-0.17.1.tar.xz", "sha256":"NODE", "target":"x86_64-unknown-linux-musl", "role":"bootstrap-oracle"},
      {"name":"node", "tool":"node", "version":"26.12.1", "target":"aarch64-apple-darwin", "url":"https://github.com/laputa-systems/node-build/releases/download/TAG/node-26.12.1-aarch64-apple-darwin.tar.xz", "sha256":"NODE", "role":"dev-tool"},
      {"name":"pbs", "url":"https://github.com/astral-sh/python-build-standalone/releases/download/1/cpython.tar.gz", "role":"reference"},
      {"name":"laputa-buildlib", "version":"0.3.2", "url":"https://pypi.17166969.xyz/current/wheels/laputa_buildlib-0.3.2-py3-none-any.whl", "sha256":"PY", "role":"tool"}],
      "darwin_tools":{"ninja":{"url":"https://github.com/laputa-systems/gluon/releases/download/TAG/gluon-aarch64-apple-darwin.tar.xz", "sha256":"PY"}}}
    """.replace("TAG", with: tag)
      .replace("NODE", with: node)
      .replace("PY", with: py)
  let result = locks.extract([model.input_content("sources.lock.json", source)])?
  assert result.issues.is_empty() and result.instances.len() == 6
  assert result.instances[2].context == "role=dev-tool;product=node;target=aarch64-apple-darwin" and result.instances[2].repository_url == "https://github.com/laputa-systems/node-build"
  assert result.edges[2].scope == "dev" and result.edges[3].optional and result.edges[3].resolution == "declared_only"
  assert result.instances[4].component == "pkg:pypi/laputa-buildlib" and result.instances[4].version == "0.3.2"
  assert result.instances[5].context == "role=build-tool;product=ninja;target=aarch64-apple-darwin" and result.instances[5].repository_url == "https://github.com/laputa-systems/gluon"
}

test bootstrap_line_lock_and_malformed {
  let source = "release " + tag + "\nwheel https://pypi.17166969.xyz/current/wheels/laputa_buildlib-0.3.2-py3-none-any.whl " + py + "\npython aarch64-apple-darwin https://github.com/laputa-systems/python-build/releases/download/" + tag + "/cpython-3.15.1-aarch64-apple-darwin.tar.xz 7382296 " + node + "\n"
  let result = locks.extract([model.input_content("bootstrap/python.lock", source)])?
  assert [item.context for item in result.instances] == [
    "role=library",
    "role=bootstrap-oracle;product=python;target=aarch64-apple-darwin",
  ]
  assert result.instances[1].repository_url == "https://github.com/laputa-systems/python-build" and result.instances[1].commit == revision
  let bad = locks.extract(
    [
      model.input_content("tools.lock.json", "{not json"),
      model.input_content("a/tools.lock.json", "{\"tools\":{\"cpython\":{\"repository\":\"laputa-systems/python-build\"}}}"),
      model.input_content("scripts/setup-dev.lock", "uv something unexpected\n"),
    ],
  )?
  assert [item.kind for item in bad.issues] == ["parse_error", "parse_error", "unsupported_format"] and bad.edges.is_empty()
  assert [item.path ?? "" for item in bad.issues] == ["tools.lock.json", "a/tools.lock.json", "scripts/setup-dev.lock"]
}

test oci_inputs_and_coverage {
  let source = """
    {"inputs":[{"name":"root", "image":"ghcr.io/acme/root:v1@sha256:abc", "version":"v1", "sha256":"PY", "role":"rootfs", "target":"linux/arm64"},
    {"name":"nohash", "urls":[null,"http://bad", "https://user:secret@example.org/file.tar?token=secret"], "sha256":"invalid", "role":"reference"},
    {"name":"missing"}], "darwin_tools":{"bad":{}}}
    """.replace("PY", with: py)
  let result = locks.extract([model.input_content("sources.lock.json", source, vendored: true)])?
  assert result.instances.len() == 2 and result.edges.len() == 2 and result.issues.len() == 2
  assert result.instances[0].source_kind == "image" and result.instances[0].component == "pkg:docker/ghcr.io/acme/root" and result.instances[0].version == "sha256:abc"
  assert result.edges[0].scope == "image" and result.edges[0].resolution == "resolved" and result.edges[0].condition == "target == linux/arm64"
  assert result.instances[1].source_kind == "vendored" and ! ("secret" in result.instances[1].purl)
  assert result.edges[1].optional and result.edges[1].resolution == "declared_only"
  assert [item.locator ?? "" for item in result.issues] == ["inputs[2]", "darwin_tools.bad"]
}

test malformed_json_issues_have_source_lines {
  let result = locks.extract(
    [model.input_content("nested/tools.lock.json", "{\n \"tools\":\n }\n"), model.input_content("sources.lock.json", "[]")],
  )?
  assert result.issues.len() == 2 and result.edges.is_empty()
  assert result.issues[0].kind == "parse_error" and result.issues[0].path == "nested/tools.lock.json" and result.issues[0].locator == "L3"
  assert result.issues[1].message == "lock document must be an object"
}

test malformed_encoded_release_tag_uses_replacement {
  let source = "{\"inputs\":[{\"name\":\"tool\",\"url\":\"https://github.com/a/b/releases/download/v%FF/tool.tar.gz\"}]}"
  let result = locks.extract([model.input_content("sources.lock.json", source)])?
  assert result.issues.is_empty() and result.instances[0].version == "v�"
  assert result.instances[0].repository_url == "https://github.com/a/b"
}

test strict_json_reports_parse_issues {
  let inputs = [
    model.input_content("tools.lock.json", "{\"tools\":{},\"tools\":{}}"),
    model.input_content("nested/sources.lock.json", "{\"unused\":NaN,\"inputs\":[]}"),
  ]
  let result = locks.extract(inputs)?
  assert result.issues.len() == 2 and result.edges.is_empty()
  assert result.issues[0].kind == "parse_error" and result.issues[0].path == "tools.lock.json"
  assert result.issues[1].kind == "parse_error" and result.issues[1].path == "nested/sources.lock.json"
}

test a_foreign_source_lock_is_reported_without_failing {
  let foreign = locks.extract([model.input_content("sources.lock.json", "{\"schema_version\":1,\"upstream\":{\"repository\":\"https://example.invalid/repo\"}}")])?
  assert [item.kind for item in foreign.issues] == ["unsupported_format"] and model.state(foreign.issues) == "partial"
  assert foreign.instances.is_empty() and foreign.edges.is_empty()
  let own = locks.extract([model.input_content("sources.lock.json", "{\"inputs\":[]}")])?
  assert own.issues.is_empty() and model.state(own.issues) == "complete"
  for invalid in ["{}", "{\"inputs\":false}", "{\"inputs\":null}", "{\"schema_version\":1,\"upstream\":{},\"inputs\":false}", "{\"schema_version\":1}"] {
    let found = locks.extract([model.input_content("sources.lock.json", invalid)])?
    assert [item.kind for item in found.issues] == ["parse_error"] and model.state(found.issues) == "failed", invalid
  }
}
