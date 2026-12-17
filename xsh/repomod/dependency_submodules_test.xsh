use dependency_model as model
use dependency_submodules as submodules

test gitlinks_and_declared_submodules [error] {
  let source = "[submodule \"a\"]\n\tpath = sub/a\n\turl = https://github.com/owner/a.git\n\tbranch = main\n[submodule \"b\"]\n\tpath = sub/b\n\turl = https://git.example.com/owner/b.git\n"
  let links = [model.Gitlink(path: "sub/a", object_id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
  let result = submodules.extract([model.input_content(".gitmodules", source, gitlinks: links)])?
  assert result.issues.is_empty() and result.projects.len() == 1 and result.edges.len() == 2
  assert result.instances[0].component == "pkg:github/owner/a"
  assert result.instances[0].commit == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert result.instances[0].vcs_url == "https://github.com/owner/a"
  assert result.edges[0].constraint == "main" and result.edges[0].resolution == "resolved"
  assert result.instances[1].component == "pkg:git/b?vcs_url=https%3A%2F%2Fgit.example.com%2Fowner%2Fb.git"
  assert result.edges[1].resolution == "declared_only" and result.edges[1].evidence[0].locator == "L5"
}

test credentials_are_removed_before_package_identity [error] {
  let text = "[submodule \"a\"]\npath = sub/a\nurl = https://user:secret@git.example.com/owner/a.git?token=private#fragment\n"
  let result = submodules.extract([model.input_content(".gitmodules", text)])?
  assert result.instances.len() == 1
  assert result.instances[0].vcs_url == "https://git.example.com/owner/a.git"
  for private in ["secret", "user", "private", "fragment"] { assert private not in result.instances[0].purl }
}

test missing_fields_and_duplicate_urls_keep_first_instance [error] {
  let text = "[submodule \"empty\"]\npath = missing\n[submodule \"first\"]\npath = a\nurl = git@github.com:owner/name.git\n[submodule \"second\"]\npath = b\nurl = https://github.com/owner/name.git\n"
  let links = [model.Gitlink(path: "a", object_id: "one"), model.Gitlink(path: "b", object_id: "two")]
  let result = submodules.extract([model.input_content(".gitmodules", text, gitlinks: links)])?
  assert result.issues.len() == 1 and result.issues[0].kind == "dynamic_value"
  assert result.issues[0].message == "submodule empty has no path or url"
  assert result.issues[0].locator == "L1"
  assert result.instances.len() == 1 and result.instances[0].commit == "one"
  assert result.edges.len() == 2 and result.edges[1].resolution == "resolved"
}

test root_manifest_only [error] {
  assert submodules.matches(".gitmodules")
  assert ! submodules.matches("vendor/project/.gitmodules")
  let result = submodules.extract([model.input_content(".gitmodules", "# empty\n")])?
  assert result.projects.len() == 1 and result.edges.is_empty()
}

test last_gitlink_wins_and_vendored_sources_remain_isolated [error] {
  let text = "[submodule \"a\"]\npath = sub/a\nurl = ssh://git@GitHub.com/owner/a.git\n"
  let links = [model.Gitlink(path: "sub/a", object_id: "first"), model.Gitlink(path: "sub/a", object_id: "last")]
  let result = submodules.extract([model.input_content(".gitmodules", text, vendored: true, gitlinks: links)])?
  assert result.instances.len() == 1 and result.instances[0].commit == "last"
  assert result.instances[0].source_kind == "vendored" and result.edges[0].source_kind == "vendored"
  assert result.instances[0].vcs_url == "https://github.com/owner/a"
}
