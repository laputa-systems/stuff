##! Swift dependency extraction behavior.
use dependency_model as model
use dependency_swift as swift

const sha = "6a52f3251125d74daf04fcbd5e6f08a75d074382"
const foo = "https://github.com/foo/foo.git"

test matches_inputs {
  assert swift.matches("Package.swift") and swift.matches("a/Package.resolved")
  assert ! swift.matches("Package.swift.bak") and ! swift.matches("x/Package.resolved.bak")
}

test lockfile_versions_and_local_pin {
  let v1 = r"""{"version":1,"object":{"pins":[{"package":"legacy","repositoryURL":"https://github.com/a/legacy","state":{"version":"0.9.0","revision":"abc"}}]}}"""
  let v2 = r"""{"version":2,"pins":[{"identity":"local","location":"packages/local","state":{"version":"0.1.0"}}]}"""
  let v3 = r"""{"version":3,"pins":[{"identity":"foo","location":"https://github.com/foo/foo.git","state":{"version":"1.0.0","revision":"rev"}}]}"""
  let result = swift.extract(
    [
      model.input_content("Package.resolved", v1),
      model.input_content("nested/Package.resolved", v2),
      model.input_content("tools/Package.resolved", v3),
    ],
  )?
  assert result.issues.is_empty()
  assert [project.id for project in result.projects] == [".:swift", "nested:swift", "tools:swift"]
  assert result.edges.len() == 3 and result.edges[0].evidence[0].locator == "object.pins[0]"
  assert result.edges[1].evidence[0].locator == "pins[0]" and result.edges[1].relation == "transitive"
  assert result.instances[1].source_kind == "path" and result.instances[1].first_party
  assert result.instances[2].purl == "pkg:swift/foo@1.0.0?vcs_url=https%3A%2F%2Fgithub.com%2Ffoo%2Ffoo.git"
  assert result.instances[2].commit == "rev"
}

test literals_dynamic_and_scanning {
  let source = "// .package(url: \"https://example.com/ignored.git\")\n/* .package(path: \"ignored\") */\nlet text = \".package(path: \\\"ignored\\\")\"\nlet dependencies = [\n.package(url: \"https://github.com/foo/foo.git\", exact: \"1.2.3\"),\n.package(url: \"https://github.com/foo/up.git\", .upToNextMajor(from: \"3.0.0\"), traits: [.default]),\n.package(url: \"https://github.com/foo/sha.git\", revision: \"" + sha + "\"),\n.package(path: \"libs/local\"),\n.package(url: variable, from: \"1.0\")\n]"
  let result = swift.extract([model.input_content("Package.swift", source)])?
  assert result.projects.len() == 1 and result.projects[0].id == ".:swift"
  assert result.edges.len() == 4 and result.issues.len() == 1
  assert result.issues[0].kind == "dynamic_value" and result.issues[0].locator == "L9"
  assert result.edges[0].constraint == "1.2.3" and result.edges[0].evidence[0].locator == "L5"
  assert result.edges[1].constraint == "3.0.0"
  assert result.edges[2].resolution == "resolved" and result.instances[2].commit == sha
  assert result.instances[3].source_kind == "path" and result.instances[3].first_party
}

test direct_match_transitive_and_redaction {
  let manifest = ".package(url: \"https://token:secret@github.com/foo/foo.git\", exact: \"1.2.3\")"
  let lock = r"""{"version":2,"pins":[{"identity":"foo","location":"https://github.com/foo/foo.git","state":{"version":"1.2.3","revision":"abc"}},{"identity":"bar","location":"https://github.com/foo/bar.git","state":{"version":"4.5.6"}}]}"""
  let result = swift.extract(
    [model.input_content("Package.swift", manifest), model.input_content("Package.resolved", lock)],
  )?
  assert result.issues.is_empty()
  assert result.edges.len() == 2
  assert result.edges[0].relation == "direct" and result.edges[0].resolved_version == "1.2.3"
  assert result.edges[1].relation == "transitive"
  assert result.instances[0].vcs_url == foo
  assert "secret" not in result.instances[0].purl
}

test invalid_locks_and_vendored {
  let result = swift.extract(
    [
      model.input_content("a/Package.resolved", "{"),
      model.input_content("b/Package.resolved", r"""{"version":4,"pins":[]}"""),
      model.input_content("c/Package.resolved", r"""{"version":2}"""),
      model.input_content(
        "vendor/Package.swift",
        ".package(url: \"https://github.com/foo/foo.git\", from: \"1.0.0\")",
        vendored: true,
      ),
    ],
  )?
  assert [issue.kind for issue in result.issues] == ["parse_error", "unsupported_format", "parse_error"]
  assert result.issues[0].path == "a/Package.resolved" and result.issues[0].message.starts_with("invalid JSON: ")
  assert result.issues[1].message == "unsupported Package.resolved version 4"
  assert result.issues[2].message == "Package.resolved has no pins"
  assert result.edges.len() == 1 and result.edges[0].source_kind == "vendored"
  assert result.instances[0].source_kind == "vendored"
}

test local_paths_normalization_and_pin_matching {
  let manifest = ".package(path: \"../shared/lib\"), .package(path: \"../../outside\")"
  let lock = r"""{"version":2,"pins":[{"identity":"lib","location":"../shared/lib","state":{"version":"0.1"}}]}"""
  let result = swift.extract(
    [model.input_content("apps/Package.swift", manifest), model.input_content("apps/Package.resolved", lock)],
  )?
  assert result.edges.len() == 2 and result.issues.is_empty()
  assert result.edges[0].resolved_version == "0.1" and result.edges[0].relation == "direct"
  assert result.components[0].ecosystem == "local" and result.instances[0].first_party
  assert ! result.instances[1].first_party
}

test name_fallback_and_lock_without_manifest {
  let manifest = ".package(name: \"Alias\", url: \"https://github.com/a/source.git\", from: \"1\")"
  let lock = r"""{"version":3,"pins":[{"identity":"alias","location":"https://github.com/b/renamed.git","state":{"version":"2","revision":"deadbeef"}}]}"""
  let other = r"""{"version":2,"pins":[{"identity":"other","location":"https://github.com/a/other.git","state":{}}]}"""
  let result = swift.extract(
    [
      model.input_content("Package.swift", manifest),
      model.input_content("Package.resolved", lock),
      model.input_content("tool/Package.resolved", other),
    ],
  )?
  assert result.projects.len() == 2 and result.projects[1].id == "tool:swift"
  assert result.edges.len() == 2 and result.edges[0].resolved_version == "2"
  assert result.components[0].name == "alias"
  assert result.edges[1].relation == "transitive" and result.components[1].name == "other"
}

test unicode_comments_multiline_and_duplicates {
  let source = "// café\nlet s = \"\"\"\n.package(path: \"fake\")\n\"\"\"\n.package(url: \"https://example.org/é.git\", from: \"1\")\n.package(url: \"https://example.org/é.git\", from: \"2\")\n"
  let result = swift.extract([model.input_content("Package.swift", source)])?
  assert result.issues.is_empty() and result.edges.len() == 2 and result.instances.len() == 1
  assert result.edges[0].evidence[0].locator == "L5" and result.edges[1].evidence[0].locator == "L6"
  assert result.instances[0].purl.starts_with("pkg:swift/%C3%A9?")
  assert swift.extract([model.input_content("Package.swift", source)])? == result
}

test bad_pin_entries_are_reported_without_losing_valid_pins {
  let source = r"""{"version":2,"pins":[false,{"identity":"bad","state":{}},{"location":"https://example.org/good.git","state":{"version":"1"}}]}"""
  let result = swift.extract([model.input_content("Package.resolved", source)])?
  assert [issue.message for issue in result.issues] == ["pin is not an object", "pin has no name or location"]
  assert result.instances.len() == 1 and result.components[0].name == "good"
  assert result.edges[0].evidence[0].locator == "pins[2]"
}

test matching_remote_pin_is_not_duplicated {
  let manifest = ".package(url: \"https://github.com/foo/foo.git\", exact: \"1.2.3\")"
  let lock = r"""{"version":2,"pins":[{"identity":"foo","location":"https://github.com/foo/foo.git","state":{"version":"1.2.3","revision":"abc"}},{"identity":"bar","location":"https://github.com/foo/bar.git","state":{"version":"4.5.6"}}]}"""
  let result = swift.extract(
    [model.input_content("Package.swift", manifest), model.input_content("Package.resolved", lock)],
  )?
  assert result.edges.len() == 2
  assert result.edges[0].relation == "direct" and result.edges[0].resolved_version == "1.2.3"
  assert result.edges[1].relation == "transitive" and result.components[1].name == "bar"
}

test url_secrets_do_not_become_package_names {
  let source = ".package(url: \"https://user:fixture-secret@example.org/foo.git?token=fixture-secret#fixture-secret\", from: \"1\")"
  let result = swift.extract([model.input_content("Package.swift", source)])?
  assert result.components[0].name == "foo"
  assert result.instances[0].vcs_url == "https://example.org/foo.git"
  assert "fixture-secret" not in json.encode(result)?
  let lock = r"""{"version":2,"pins":[{"location":"https://user:fixture-secret@example.org/other.git?token=fixture-secret","state":{}}]}"""
  let from_lock = swift.extract([model.input_content("Package.resolved", lock)])?
  assert from_lock.components[0].name == "other"
  assert "fixture-secret" not in json.encode(from_lock)?
}
