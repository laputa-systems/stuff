use dependency_model as model
use dependency_toolchains as toolchains

pure component(result: model.AdapterResult, name: Str) -> model.Instance? {
  for item in result.instances { return item when item.component == "pkg:toolchain/" + name }
  null
}

test parses_supported_toolchain_sources [error] {
  let inputs = [
    model.input_content("rust-toolchain.toml", "[toolchain]\nchannel = \"nightly-2026-09-15\"\n"),
    model.input_content(".node-version", "v22.14.0\n"),
    model.input_content(".python-version", "3.15.1\n3.14.0\n"),
    model.input_content(".tool-versions", "nodejs 22.14.0\npython 3.15.1\n"),
    model.input_content("package.json", "{\"packageManager\": \"pnpm@10.0.0+sha512.abc\"}"),
  ]
  let result = toolchains.extract(inputs)?
  assert component(result, "rust")?.version == "nightly-2026-09-15"
  assert component(result, "node")?.version == "v22.14.0"
  assert component(result, "nodejs")?.version == "22.14.0"
  assert [item.version ?? "" for item in result.instances if item.component == "pkg:toolchain/python"] == [
    "3.15.1",
    "3.14.0",
  ]
  assert component(result, "pnpm")?.version == "10.0.0"
  let pnpm = [edge for edge in result.edges if edge.to_id == "pkg:toolchain/pnpm@10.0.0#"]
  assert pnpm.len() == 1 and pnpm[0].resolution == "resolved" and pnpm[0].scope == "toolchain"
  assert pnpm[0].constraint == "pnpm@10.0.0+sha512.abc"
  assert pnpm[0].evidence[0].locator == "packageManager"
}

test floating_versions_comments_and_first_draft [error] {
  let result = toolchains.extract(
    [
      model.input_content("one/.nvmrc", "# ignored\nlts/* # comment\n", vendored: true),
      model.input_content("two/.node-version", "lts/*\n"),
      model.input_content(".tool-versions", "python system\nnodejs latest\n"),
      model.input_content(".python-version", "# comment\n3.14\n3.15\n"),
    ],
  )?
  guard let node = component(result, "node") else { fail "missing node toolchain" }
  assert node.source_kind == "vendored"
  assert [edge.source_kind for edge in result.edges if edge.to_id == node.id] == ["vendored", "url"]
  assert [edge.resolution for edge in result.edges if edge.to_id == node.id] == ["declared_only", "declared_only"]
  assert [edge.evidence[0].locator for edge in result.edges if edge.to_id == node.id] == ["L1", "L1"]
  assert [edge.evidence[0].locator for edge in result.edges if edge.to_id == "pkg:toolchain/python@3.14#"] == ["L2"]
  assert [edge.resolution for edge in result.edges if edge.to_id == "pkg:toolchain/nodejs@latest#"] == ["declared_only"]
}

test malformed_manifests_and_unversioned_package_manager [error] {
  let result = toolchains.extract(
    [
      model.input_content("package.json", "{"),
      model.input_content("rust-toolchain.toml", "[toolchain"),
      model.input_content("other/package.json", "{\"packageManager\":\"pnpm\"}"),
    ],
  )?
  assert [issue.kind for issue in result.issues] == ["parse_error", "parse_error", "dynamic_value"]
  assert result.issues[2].message == "packageManager 'pnpm' has no version"
  assert result.projects.is_empty() and result.edges.is_empty()
}

test matches_only_supported_basenames [error] {
  assert toolchains.matches("vendor/project/rust-toolchain.toml")
  assert toolchains.matches(".nvmrc") and toolchains.matches("package.json")
  assert ! toolchains.matches("pyproject.toml") and ! toolchains.matches("rust-toolchain")
}
