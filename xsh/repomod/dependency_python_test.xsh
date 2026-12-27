##! Python dependency extraction fixtures.

use dependency_model
use dependency_python

test match_inputs {
  assert dependency_python.matches("uv.lock")
  assert dependency_python.matches("nested/requirements-dev.txt")
  assert dependency_python.matches("pyproject.toml")
  assert ! dependency_python.matches("Pipfile.lock")
}

test requirements_without_a_lock {
  let source = "# deps\n--index-url https://example.invalid\nast_serialize==0.7.0\nwheel==0.36.2 \\\n --hash=sha256:abcd\n"
  let result = dependency_python.extract(
    [dependency_model.input_content("requirements.txt", source)],
    "https://pypi.org/simple",
  )?
  assert result.projects[0].id == ".:pypi"
  assert result.issues.len() == 1
  assert result.issues[0].kind == "missing_lock"
  assert result.edges.len() == 2
  assert result.edges[0].constraint == "==0.7.0"
  assert result.edges[0].evidence[0].locator == "L3"
  assert result.edges[1].evidence[0].locator == "L4"
}

test unlocked_pyproject {
  let text = "[project]\nname = 'app'\ndependencies = ['pytest>=9']\n"
  let result = dependency_python.extract([dependency_model.input_content("pyproject.toml", text)], null)?
  assert result.issues.len() == 1
  assert result.issues[0].kind == "missing_lock"
  assert result.edges[0].resolution == "declared_only"
  assert result.edges[0].constraint == ">=9"
}

test simple_uv_graph {
  let project = "[project]\nname='app'\nversion='0.1.0'\ndependencies=['pytest>=9.0']\n[dependency-groups]\ndev=['ruff==0.17.2']\n"
  let lock = """
    version = 1
    [[package]]
    name = "app"
    version = "0.1.0"
    source = { editable = "." }
    dependencies = [{name = "pytest"}]
    [package.dev-dependencies]
    dev = [{name = "ruff"}]
    [[package]]
    name = "pytest"
    version = "9.2.0"
    source = { registry = "https://pypi.org/simple" }
    dependencies = [{name = "pluggy"}]
    [[package]]
    name = "pluggy"
    version = "1.7.0"
    source = { registry = "https://pypi.org/simple" }
    [[package]]
    name = "ruff"
    version = "0.17.2"
    source = { registry = "https://pypi.org/simple" }
    """
  let inputs = [
    dependency_model.input_content("pyproject.toml", project),
    dependency_model.input_content("uv.lock", lock),
  ]
  let result = dependency_python.extract(inputs, "https://pypi.org/simple")?
  assert result.issues.is_empty(), codec.encode("json", result.issues) ?? "invalid"
  assert result.edges.len() == 3
  assert result.edges[0].to_id == "pkg:pypi/pytest@9.2.0#"
  assert result.edges[0].evidence.len() == 2
  assert result.edges[1].condition == "group == 'dev'"
  assert result.edges[2].from_id == "pkg:pypi/pytest@9.2.0#"
  assert result.edges[2].to_id == "pkg:pypi/pluggy@1.7.0#"
}

test workspace_source_inheritance {
  let root = "[project]\nname='root'\n[tool.uv.workspace]\nmembers=['packages/*']\n[tool.uv.sources]\nshared={ workspace=true }\n"
  let child = "[project]\nname='child'\ndependencies=['shared']\n"
  let shared = "[project]\nname='shared'\nversion='1.0'\n"
  let inputs = [
    dependency_model.input_content("pyproject.toml", root),
    dependency_model.input_content("packages/child/pyproject.toml", child),
    dependency_model.input_content("packages/shared/pyproject.toml", shared),
  ]
  let result = dependency_python.extract(inputs, "https://pypi.org/simple")?
  let edges = [edge for edge in result.edges if edge.from_id == "packages/child:pypi"]
  assert edges.len() == 1
  assert edges[0].to_id == "pkg:local/shared@1.0#"
  assert edges[0].source_kind == "workspace"
  assert edges[0].resolution == "resolved"
}

test marker_variants_remain_distinct {
  let project = "[project]\nname='app'\nversion='0.1.0'\ndependencies=['foo']\n"
  let lock = """
    version=1
    [[package]]
    name='app'
    version='0.1.0'
    source={editable='.'}
    dependencies=[{name='foo'}]
    resolution-markers=["sys_platform == 'darwin'"]
    [[package]]
    name='app'
    version='0.1.0'
    source={editable='.'}
    dependencies=[{name='foo'}]
    resolution-markers=["sys_platform == 'linux'"]
    [[package]]
    name='foo'
    version='1.0.0'
    source={registry='https://pypi.org/simple'}
    resolution-markers=["sys_platform == 'darwin'"]
    [[package]]
    name='foo'
    version='1.0.0'
    source={registry='https://pypi.org/simple'}
    resolution-markers=["sys_platform == 'linux'"]
    """
  let result = dependency_python.extract(
    [dependency_model.input_content("pyproject.toml", project), dependency_model.input_content("uv.lock", lock)],
    "https://pypi.org/simple",
  )?
  assert result.issues.is_empty(), codec.encode("json", result.issues) ?? "invalid"
  assert result.edges.len() == 2
  assert result.edges[0].to_id != result.edges[1].to_id
  assert result.edges[0].condition == "sys_platform == \"darwin\""
  assert result.edges[1].condition == "sys_platform == \"linux\""
}

test dependency_group_inclusion_and_cycle {
  let source = "[project]\nname='tool'\n[dependency-groups]\nbase=['a>=1']\ndev=[{include-group='base'},'b==2']\nloop=[{include-group='loop'}]\n"
  let result = dependency_python.extract([dependency_model.input_content("pyproject.toml", source)], null)?
  assert [edge.constraint ?? "" for edge in result.edges] == [">=1", ">=1", "==2"]
  assert [issue for issue in result.issues if issue.message == "dependency group loop includes itself"].len() == 1
}

test multiple_requirements_files_deduplicate_missing_lock {
  let inputs = [
    dependency_model.input_content("requirements-a.txt", "a\n"),
    dependency_model.input_content("requirements-b.txt", "b\n"),
  ]
  let result = dependency_python.extract(inputs, null)?
  assert [issue for issue in result.issues if issue.kind == "missing_lock"].len() == 1
}

test recursive_group_depth_is_bounded {
  var groups = "[project]\nname='app'\n[dependency-groups]\n"
  for index in range(130) {
    let next = index + 1
    groups = groups + f"g{index} = [{{ include-group = 'g{next}' }}]\n"
  }

  groups = groups + "g130 = ['leaf']\n"
  let result = dependency_python.extract([dependency_model.input_content("pyproject.toml", groups)], null)?
  assert ! [issue for issue in result.issues if "exceeds expansion limit" in issue.message].is_empty()
}

test malformed_lock_and_requirement_are_reported {
  let project = "[project]\nname='app'\nversion='0.1'\n"
  let lock = "version=1\n[[package]]\nname='app'\nversion='0.1'\nsource={editable='.'}\ndependencies=['not-a-table']\n"
  let inputs = [
    dependency_model.input_content("pyproject.toml", project),
    dependency_model.input_content("uv.lock", lock),
    dependency_model.input_content("requirements.txt", "not a requirement @@@\n"),
  ]
  let result = dependency_python.extract(inputs, null)?
  assert [issue for issue in result.issues if issue.path == "uv.lock" and issue.kind == "parse_error"].len() == 1
  assert [issue for issue in result.issues if issue.path == "requirements.txt" and issue.kind == "parse_error"].len() == 1
}

test direct_url_and_vendored_edges {
  let project = "[project]\nname='app'\ndependencies=['demo @ https://user:secret@example.invalid/file.whl?token=secret']\n"
  let result = dependency_python.extract(
    [dependency_model.input_content("pyproject.toml", project, vendored: true)],
    null,
  )?
  let encoded = codec.encode("json", result)?
  assert "secret" not in encoded
  assert result.edges[0].source_kind == "vendored"
  assert result.instances[0].purl == "pkg:pypi/demo?download_url=https%3A%2F%2Fexample.invalid%2Ffile.whl"
}

test versioned_empty_lock_and_malformed_lock {
  let empty = dependency_python.extract([dependency_model.input_content("uv.lock", "version = 1\nrevision = 5\nrequires-python = \">=3.15\"\nresolution-markers = [\n    \"sys_platform == 'darwin'\",\n    \"sys_platform == 'linux'\",\n]\nsupported-markers = [\n    \"sys_platform == 'darwin'\",\n    \"sys_platform == 'linux'\",\n]\n")], null)?
  assert empty.issues.is_empty() and empty.instances.is_empty() and empty.edges.is_empty()
  for invalid in ["", "version = '1'\n", "version = 0\n", "version = 1\npackage = false\n", "version = 1\n[[package]]\nname = 'broken'\n"] {
    let found = dependency_python.extract([dependency_model.input_content("uv.lock", invalid)], null)?
    assert [item.kind for item in found.issues] == ["parse_error"], invalid
  }
}
