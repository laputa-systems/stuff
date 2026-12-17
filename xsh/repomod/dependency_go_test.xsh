##! Go dependency adapter extraction and coverage.
use dependency_go as go
use dependency_model as model

pure extract(text: Str) -> Result[model.AdapterResult, Error] { go.extract([model.input_content("go.mod", text)]) }

test input_matching_and_ignored_files {
  for name in ["go.mod", "c/go/go.mod", "go.sum", "go.work"] { assert go.matches(name) }
  for name in ["go.mod.bak", "Cargo.toml"] { assert ! go.matches(name) }
  let result = go.extract(
    [
      model.input_content("go.work", "go 1.24\nuse ./module\n"),
      model.input_content("go.sum", "example.com/mod v1 h1:aaa\n"),
    ],
  )?
  assert result.projects.is_empty() and result.instances.is_empty() and result.edges.is_empty() and result.issues.is_empty()
}

test direct_indirect_and_pseudo_versions {
  let source = "module example.com/app\n\ngo 1.24\n\nrequire github.com/foo/bar v1.2.3\n\nrequire (\n\tgithub.com/baz/qux v0.4.5 // indirect\n)\n"
  let result = extract(source)?
  assert result.issues.is_empty() and result.projects.len() == 1 and result.projects[0].id == ".:golang"
  assert result.edges.len() == 2 and result.edges[0].relation == "direct" and result.edges[1].relation == "transitive"
  assert result.edges[0].resolution == "resolved" and result.edges[0].constraint == "v1.2.3" and result.edges[0].resolved_version == "v1.2.3"
  assert result.edges[0].evidence[0].locator == "L5" and result.edges[1].resolved_version == "v0.4.5"
  assert extract(source)? == result
  let pseudo = extract("module example.com/app\nrequire github.com/foo/bar v0.0.0-20220104043353-73e0943537d2\n")?
  assert pseudo.instances[0].purl == "pkg:golang/github.com/foo/bar@v0.0.0-20220104043353-73e0943537d2"
}

test replacements_and_local_paths {
  let source = "module example.com/app\nrequire (\n example.com/old v1.0.0\n example.com/inside v0.1.0\n example.com/outside v0.2.0\n)\nreplace example.com/old => example.com/new v2.0.0\nreplace example.com/inside => ./internal/inside\nreplace example.com/outside => /opt/outside\n"
  let result = extract(source)?
  assert result.issues.is_empty() and result.instances.len() == 3
  assert result.instances[0].purl == "pkg:golang/example.com/new@v2.0.0" and result.edges[0].constraint == "v1.0.0" and result.edges[0].resolved_version == "v2.0.0"
  assert result.instances[1].purl == "pkg:local/example.com/inside" and result.instances[1].source_kind == "path" and result.instances[1].first_party
  assert result.edges[1].resolution == "resolved" and result.edges[1].resolved_version == null
  assert result.instances[2].source_kind == "path" and ! result.instances[2].first_party
}

test tools_and_toolchain {
  let source = "module example.com/app\ngo 1.24\ntoolchain go1.24.3\nrequire (\n example.com/mod v1.0.0\n golang.org/x/tools v0.51.0 // indirect\n)\ntool example.com/mod/cmd/gen\ntool golang.org/x/tools/cmd/goimports\nexclude example.com/mod v1.0.1\n"
  let result = extract(source)?
  assert result.issues.is_empty()
  let tools = [row for row in result.edges if row.scope == "toolchain"]
  assert tools.len() == 3
  assert tools[0].to_id == "pkg:golang/example.com/mod@v1.0.0#"
  assert tools[1].to_id == "pkg:golang/golang.org/x/tools@v0.51.0#"
  assert tools[2].to_id == "pkg:toolchain/go@1.24.3#" and tools[2].constraint == "1.24.3"
}

test malformed_missing_and_dynamic {
  let bad = extract("module example.com/app\nrequire example.com/mod\n")?
  assert bad.issues.len() == 1 and bad.issues[0].kind == "parse_error" and bad.issues[0].message == "malformed require: example.com/mod"
  let missing = extract("go 1.24\n")?
  assert missing.issues.len() == 1 and missing.issues[0].message == "go.mod has no module line"
  let dynamic = extract("module example.com/app\nrequire example.com/mod latest\n")?
  assert dynamic.issues.len() == 1 and dynamic.issues[0].kind == "dynamic_value" and dynamic.issues[0].locator == "L2"
  assert dynamic.edges[0].resolution == "unknown"
}

test exact_replace_priority_and_unresolved_tool {
  let source = "module x\nrequire example.com/a v1.0.0\nreplace example.com/a => example.com/generic v2\nreplace example.com/a v1.0.0 => example.com/exact v3\ntool example.com/unknown/cmd\n"
  let result = extract(source)?
  assert result.instances[0].purl == "pkg:golang/example.com/exact@v3"
  assert result.issues.len() == 1 and result.issues[0].kind == "dynamic_value"
  assert result.edges[1].resolution == "declared_only" and result.edges[1].scope == "toolchain"
}

test malformed_replacements_tools_and_multiple_projects {
  let text = "module example.com/a\nrequire (\n example.com/a v1\n example.com/b v2\n)\nreplace example.com/a => other\nreplace example.com/b missing\nreplace =>\ntool a b\nunknown thing\n"
  let result = go.extract(
    [
      model.input_content("a/go.mod", text),
      model.input_content("b/go.mod", "module example.com/b\nrequire example.com/a v1\n"),
      model.input_content("a/go.mod", "module example.com/a\n"),
    ],
  )?
  assert [p.id for p in result.projects] == ["a:golang", "b:golang"]
  assert [i.kind for i in result.issues] == [
    "dynamic_value",
    "parse_error",
    "parse_error",
    "parse_error",
    "parse_error",
  ]
  assert result.issues[0].message == "replacement for example.com/a has no version or local path"
  assert result.instances[0].version == null and result.edges[0].resolution == "resolved"
  assert result.edges[0].from_id == "a:golang" and result.edges[2].from_id == "b:golang"
}

test longest_tool_match_and_relative_replacement {
  let text = "module example.com/a\nrequire (\n example.com/a v1\n example.com/a/sub v2\n)\nreplace example.com/a/sub => ../local\ntool example.com/a/sub/cmd\n"
  let result = go.extract([model.input_content("nested/go.mod", text)])?
  assert result.instances[1].purl == "pkg:local/example.com/a/sub" and result.instances[1].first_party
  assert result.edges[2].to_id == "pkg:local/example.com/a/sub#" and result.edges[2].resolution == "declared_only"
}
