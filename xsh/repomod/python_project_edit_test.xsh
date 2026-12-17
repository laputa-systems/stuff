##! Python pyproject editor behavior.

use python_project_edit

pure approved() -> Map[Str, Str] { {uv: "0.9.9", ruff: "0.15.16", ty: "0.0.90"} }

test unpackaged_skeleton [error] {
  let result = python_project_edit.skeleton("acme/demo", approved())?
  assert result == "[project]\nname = \"demo\"\nversion = \"0.0.0\"\nrequires-python = \">=3.15\"\ndependencies = []\n\n[tool.uv]\npackage = false\n\n[dependency-groups]\ndev = [\n    \"uv==0.9.9\",\n    \"ruff==0.15.16\",\n    \"ty==0.0.90\",\n]\n\n[tool.ruff]\ntarget-version = \"py315\"\n\n[tool.ty.environment]\npython-version = \"3.15\"\n"
  assert python_project_edit.skeleton("acme/.github", approved()) is Err(_)
}

test update_inline_group_preserves_comment_and_unrelated_requirement [error] {
  let source = "[project]\nname = \"demo\"\nrequires-python = \">=3.14,<3.16\"\n\n[dependency-groups]\ndev = [\"pytest[time]>=9\", \"uv==0.9.0\", \"ruff==0.15.0\", \"ty==0.0.80\"] # keep [group]\n\n[tool.ruff]\ntarget-version = \"py314\"\n\n[tool.ty.environment]\npython-version = \"3.14\"\n"
  let result = python_project_edit.update(source, approved(), ">=3.15,<3.16")?
  assert "requires-python = \">=3.15,<3.16\"" in result
  assert "dev = [\"pytest[time]>=9\", \"uv==0.9.9\", \"ruff==0.15.16\", \"ty==0.0.90\"] # keep [group]" in result
  assert "target-version = \"py315\"" in result
  assert "python-version = \"3.15\"" in result
  assert python_project_edit.update(result, approved(), ">=3.15,<3.16")? == result
}

test multiline_retains_comments_and_removes_duplicate_pins [error] {
  let source = "[project]\nname = 'demo'\nrequires-python = '>=3.14' # floor\n[dependency-groups]\ndev = [\n  'pytest>=9',\n  'UV>=1', # first\n  \"uv==2\", # duplicate\n  \"ruff==1\",\n]\n"
  let result = python_project_edit.update(source, approved(), ">=3.15")?
  assert "requires-python = \">=3.15\" # floor\n" in result
  assert "  'pytest>=9',\n  'uv==0.9.9', # first\n  # duplicate\n  \"ruff==0.15.16\",\n    \"ty==0.0.90\",\n]" in result
}

test adds_missing_sections_and_group [error] {
  let result = python_project_edit.update("[project]\nname = 'demo'", approved(), ">=3.15")?
  assert "name = 'demo'\nrequires-python" in result
  assert codec.decode("toml", result) is Ok(_)
  assert "[dependency-groups]\ndev = [\n    \"uv==0.9.9\",\n    \"ruff==0.15.16\",\n    \"ty==0.0.90\",\n]\n" in result
}

test refuses_invalid_and_unsupported_toml {
  assert python_project_edit.update("[project\n", approved(), ">=3.15") is Err(_)
  assert python_project_edit.update("dependency-groups = 'bad'\n", approved(), ">=3.15") is Err(_)
  assert python_project_edit.update("[dependency-groups]\ndev = [1]\n", approved(), ">=3.15") is Err(_)
  assert python_project_edit.update("dependency-groups = { dev = ['x'] }\n", approved(), ">=3.15") is Err(_)
}

test inline_unicode_duplicates_and_extra_versions [error] {
  let versions: Map[Str, Str] = {uv: "1.2", ruff: "2.3", ty: "3.4", mytool: "4.5"}
  let source = "[dependency-groups]\r\ndev = [\"café>=1\", \"MyTool[extra]>=2\", \"UV>=1\", \"uv==2\"] # retain\r\n"
  let result = python_project_edit.update(source, versions, ">=3.15")?
  assert "dev = [\"café>=1\", \"mytool==4.5\", \"uv==1.2\", \"ruff==2.3\", \"ty==3.4\"] # retain\r\n" in result
  assert codec.decode("toml", result) is Ok(_)
}

test existing_section_without_dev_gets_new_array [error] {
  let source = "[project]\nname = 'demo'\n[dependency-groups]\nother = ['something']\n"
  let result = python_project_edit.update(source, approved(), ">=3.15")?
  assert "other = ['something']\n\ndev = [\n" in result
  assert codec.decode("toml", result) is Ok(_)
}

test omitted_tool_versions_fail {
  let incomplete: Map[Str, Str] = {uv: "1.2"}
  assert python_project_edit.update("[project]\n", incomplete, ">=3.15") is Err(_)
  assert python_project_edit.skeleton("acme/demo", incomplete) is Err(_)
}
