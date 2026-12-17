use fleet.intent
use python_release

pure policy() -> intent.Object { {build_backend: "uv_build"} }

test readme_repair_and_dynamic_version { |ctx|
  let root = test.temp_dir(ctx, name: "release")?
  (root / "README.md").write_atomic("# demo\n")
  let file = root / "pyproject.toml"
  let source = "[build-system]\nrequires = [\"uv_build\"]\nbuild-backend = \"uv_build\"\n\n[project]\nname = \"demo\"\nversion = \"1.2.3\"\n"
  file.write_atomic(source)
  let rows = python_release.check(root, "acme/demo", ["library", "pypi"], policy())?
  assert rows.len() == 1 and rows[0].fixable
  assert rows[0].message == "declare the existing README as distribution metadata"
  let updated = python_release.plan(root, "acme/demo", [], policy())?.get("pyproject.toml")?
  assert updated == source + "readme = \"README.md\"\n"
  file.write_atomic(updated)
  assert python_release.check(root, "acme/demo", [], policy())?.is_empty()
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
  file.write_atomic("[build-system]\nbuild-backend = \"uv_build\"\n[project]\nname = \"demo\"\ndynamic = [\"version\"]\nreadme = \"README.md\"\n")
  let dynamic = python_release.check(root, "acme/demo", [], policy())?
  assert dynamic.len() == 1
  assert dynamic[0].message == "version is dynamic; document its authoritative source and bump procedure"
  assert ! dynamic[0].fixable
}

test missing_and_malformed_metadata { |ctx|
  let root = test.temp_dir(ctx, name: "missing")?
  let missing = python_release.check(root, "acme/demo", [], policy())?
  assert missing.len() == 1 and missing[0].message == "PyPI tag requires readable project metadata"
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
  (root / "pyproject.toml").write_atomic("[project\n")
  let malformed = python_release.check(root, "acme/demo", [], policy())?
  assert malformed.len() == 1 and malformed[0].message == missing[0].message
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
}

test missing_fields_and_wrong_backend_are_reported_in_order { |ctx|
  let root = test.temp_dir(ctx, name: "metadata")?
  (root / "README.md").write_atomic("# demo\n")
  (root / "pyproject.toml").write_atomic("[project]\nname = \"\"\nversion = \"\"\n[build-system]\nbuild-backend = \"setuptools.build_meta\"\n")
  let rows = python_release.check(root, "acme/demo", [], policy())?
  assert [row.message for row in rows] == [
    "declare the distribution name in project.name",
    "set project.version or explicitly declare dynamic versioning",
    "canonical PyPI policy uses uv_build; backend migration needs review",
    "declare the existing README as distribution metadata",
  ]
  assert [row.fixable for row in rows] == [false, false, false, true]
}

test insert_before_next_section_and_keep_python_newlines { |ctx|
  let root = test.temp_dir(ctx, name: "line-endings")?
  (root / "README.md").write_atomic("# demo\n")
  let file = root / "pyproject.toml"
  file.write_atomic("[project]\r\nname = \"demo\"\r\nversion = \"1\"\r\n\r\n[build-system]\r\nbuild-backend = \"uv_build\"\r\n")
  let updated = python_release.plan(root, "acme/demo", [], policy())?.get("pyproject.toml")?
  assert updated == "[project]\nname = \"demo\"\nversion = \"1\"\n\nreadme = \"README.md\"\n[build-system]\nbuild-backend = \"uv_build\"\n"
}

test symlinked_manifest_or_readme_is_not_followed { |ctx|
  let root = test.temp_dir(ctx, name: "links")?
  let outside = root / "outside"
  outside.write_atomic("[project]\nname = \"demo\"\nversion = \"1\"\n")
  let manifest = root / "pyproject.toml"
  let link = run.capture --text ln -s $outside $manifest
  assert link.status.ok
  let rows = python_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 1 and rows[0].message == "PyPI tag requires readable project metadata"
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
  manifest.remove()
  manifest.write_atomic("[project]\nname = \"demo\"\nversion = \"1\"\n[build-system]\nbuild-backend = \"uv_build\"\n")
  let readme = root / "README.md"
  let readme_link = run.capture --text ln -s $outside $readme
  assert readme_link.status.ok
  assert python_release.check(root, "acme/demo", [], policy())?.is_empty()
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
}

test explicit_readme_and_backend_policy_are_respected { |ctx|
  let root = test.temp_dir(ctx, name: "configured")?
  (root / "README.md").write_atomic("# demo\n")
  (root / "pyproject.toml").write_atomic("[project]\nname = \"demo\"\nversion = \"1\"\nreadme = \"custom.md\"\n[build-system]\nbuild-backend = \"other.backend\"\n")
  let custom: intent.Object = {build_backend: "other.backend"}
  assert python_release.check(root, "acme/demo", [], custom)?.is_empty()
  assert python_release.plan(root, "acme/demo", [], custom)?.is_empty()
  let errors = python_release.check(root, "acme/demo", [], policy())?
  assert errors.len() == 1 and errors[0].message == "canonical PyPI policy uses uv_build; backend migration needs review"
}

test inline_project_table_is_not_rewritten { |ctx|
  let root = test.temp_dir(ctx, name: "inline")?
  (root / "README.md").write_atomic("# demo\n")
  (root / "pyproject.toml").write_atomic("project = { name = \"demo\", version = \"1\" }\n[build-system]\nbuild-backend = \"uv_build\"\n")
  let rows = python_release.check(root, "acme/demo", [], policy())?
  assert rows.len() == 1 and rows[0].fixable
  assert python_release.plan(root, "acme/demo", [], policy())?.is_empty()
}
