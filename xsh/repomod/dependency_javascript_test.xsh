##! JavaScript dependency lock extraction.

use dependency_javascript
use dependency_model

const registry = "https://registry.npmjs.org/"

test match_lock_names {
  assert dependency_javascript.matches("web/pnpm-lock.yaml")
  assert dependency_javascript.matches("package-lock.json")
  assert dependency_javascript.matches("bun.lockb")
  assert ! dependency_javascript.matches("package.json")
}

test npm_direct_and_transitive {
  let source = """
    {"lockfileVersion":3,"packages":{"":{"dependencies":{"a":"^1"}},"node_modules/a":{"version":"1.0.0","dependencies":{"b":"^2"}},"node_modules/b":{"version":"2.0.0"}}}
    """
  let result = dependency_javascript.extract([dependency_model.input_content("package-lock.json", source)], registry)?
  assert result.issues.is_empty()
  assert result.projects[0].id == ".:npm"
  assert result.instances.len() == 2
  assert result.edges.len() == 2
  assert result.edges[0].from_id == ".:npm"
  assert result.edges[0].to_id == "pkg:npm/a@1.0.0#"
  assert result.edges[1].from_id == "pkg:npm/a@1.0.0#"
  assert result.edges[1].to_id == "pkg:npm/b@2.0.0#"
}

test pnpm_multiple_documents_and_peer_context {
  let source = """
    lockfileVersion: '9.0'
    importers:
      .:
        packageManagerDependencies:
          pnpm: {specifier: 10.0.0, version: 10.0.0}
    packages:
      pnpm@10.0.0: {}
    snapshots:
      pnpm@10.0.0: {}
    ---
    lockfileVersion: '9.0'
    importers:
      .:
        devDependencies:
          vitest: {specifier: ^5.0.5, version: 5.0.5(vite@8.3.5)}
    packages:
      vitest@5.0.5: {}
      vite@8.3.5: {}
    snapshots:
      vitest@5.0.5(vite@8.3.5):
        dependencies:
          vite: 8.3.5
      vite@8.3.5: {}
    """
  let result = dependency_javascript.extract([dependency_model.input_content("pnpm-lock.yaml", source)], registry)?
  assert result.issues.is_empty(), codec.encode("json", result.issues) ?? "invalid"
  assert result.projects.len() == 1
  assert result.edges.len() == 3
  assert result.edges[0].scope == "toolchain"
  assert result.edges[1].to_id == "pkg:npm/vitest@5.0.5#(vite@8.3.5)"
  assert result.edges[2].from_id == result.edges[1].to_id
}

test unsupported_and_broken_locks {
  let inputs = [
    dependency_model.input_content("yarn.lock", ""),
    dependency_model.input_content("package-lock.json", "{"),
    dependency_model.input_content("pnpm-lock.yaml", "lockfileVersion: '6.0'"),
  ]
  let result = dependency_javascript.extract(inputs, registry)?
  assert result.issues.len() == 3
  assert result.issues[0].kind == "unsupported_format"
  assert result.issues[1].kind == "parse_error"
  assert result.issues[2].kind == "unsupported_format"
}

test pnpm_alias_workspace_and_unresolved {
  let source = """
    lockfileVersion: '9.0'
    importers:
      .:
        dependencies:
          foo: {specifier: 'npm:bar@^1.0.0', version: bar@1.2.3}
          local: {specifier: 'link:packages/local', version: 'link:packages/local'}
          outside: {specifier: 'link:../outside', version: 'link:../outside'}
          missing: {specifier: '^1', version: '1.2.0'}
    packages:
      bar@1.2.3: {}
    snapshots:
      bar@1.2.3: {}
    """
  let result = dependency_javascript.extract([dependency_model.input_content("pnpm-lock.yaml", source)], registry)?
  assert result.issues.len() == 1
  assert result.issues[0].message == "pnpm dependency missing does not resolve: '1.2.0'"
  assert [entry for entry in result.instances if entry.purl == "pkg:npm/bar@1.2.3"].len() == 1
  assert [entry for entry in result.instances if entry.purl == "pkg:local/local" and entry.first_party].len() == 1
  assert [entry for entry in result.instances if entry.purl == "pkg:local/outside" and entry.source_kind == "path"].len() == 1
}

test npm_missing_and_private_registry {
  let source = """
    {"lockfileVersion":3,"packages":{"":{"dependencies":{"private":"1","missing":"^1"},"peerDependencies":{"peer":"*"}},"node_modules/private":{"version":"1.0.0","resolved":"https://user:secret@example.com/pkg.tgz?token=secret"}}}
    """
  let result = dependency_javascript.extract([dependency_model.input_content("package-lock.json", source)], registry)?
  assert result.issues.len() == 1
  assert result.issues[0].locator == "packages[''].dependencies.missing"
  let private = [entry for entry in result.instances if entry.repository_url == "https://example.com/"]
  assert private.len() == 1
  assert private[0].component == "pkg:npm/private?repository_url=https%3A%2F%2Fexample.com%2F"
  assert "secret" not in (codec.encode("json", result) ?? "")
  assert [edge for edge in result.edges if edge.scope == "peer" and edge.resolution == "declared_only"].len() == 1
}

test collision_contexts_are_stable_and_do_not_merge_sources {
  let a = "{\"lockfileVersion\":3,\"packages\":{\"\":{},\"node_modules/foo\":{\"version\":\"1.0.0\"}}}"
  let b = "{\"lockfileVersion\":3,\"packages\":{\"\":{},\"node_modules/foo\":{\"version\":\"1.0.0\",\"resolved\":\"file:../foo\"}}}"
  let inputs = [
    dependency_model.input_content("one/package-lock.json", a),
    dependency_model.input_content("two/package-lock.json", b),
  ]
  let result = dependency_javascript.extract(inputs, registry)?
  assert result.instances.len() == 2
  assert result.instances[0].id != result.instances[1].id
  assert dependency_javascript.extract(inputs, registry)? == result
}

test vendored_and_linked_sources {
  let source = "{\"lockfileVersion\":3,\"packages\":{\"\":{\"dependencies\":{\"a\":\"file:packages/a\"}},\"packages/a\":{\"name\":\"a\",\"version\":\"1.0.0\"},\"node_modules/a\":{\"resolved\":\"packages/a\",\"link\":true}}}"
  let result = dependency_javascript.extract([dependency_model.input_content("package-lock.json", source)], registry)?
  assert result.projects.len() == 2
  assert [item for item in result.instances if item.purl == "pkg:local/a@1.0.0" and item.first_party].len() == 1
  let vendored = dependency_javascript.extract(
    [dependency_model.input_content("vendor/package-lock.json", source, vendored: true)],
    registry,
  )?
  assert [item for item in vendored.instances if item.source_kind != "vendored"].is_empty()
}

test preserves_source_order_across_documents {
  let source = """
    lockfileVersion: '9.0'
    importers:
      .:
        dependencies:
          z: 1.0
          a: 1.0
        devDependencies:
          dev: 1.0
    packages:
      z@1.0: {}
      a@1.0: {}
      dev@1.0: {}
      later@1.0: {}
    ---
    lockfileVersion: '9.0'
    importers:
      .:
        dependencies:
          later: 1.0
    """
  let result = dependency_javascript.extract([dependency_model.input_content("pnpm-lock.yaml", source)], registry)?
  assert [edge.to_id for edge in result.edges] == [
    "pkg:npm/z@1.0#",
    "pkg:npm/a@1.0#",
    "pkg:npm/later@1.0#",
    "pkg:npm/dev@1.0#",
  ]
  let npm = "{\"lockfileVersion\":3,\"packages\":{\"\":{\"dependencies\":{\"z\":\"1\",\"a\":\"1\"}},\"node_modules/z\":{\"version\":\"1\"},\"node_modules/a\":{\"version\":\"1\"}}}"
  let npm_result = dependency_javascript.extract([dependency_model.input_content("package-lock.json", npm)], registry)?
  assert [edge.to_id for edge in npm_result.edges] == ["pkg:npm/z@1#", "pkg:npm/a@1#"]
}

test malformed_input_diagnostics_do_not_leak_url_credentials {
  let source = "broken: [https://example-user:example-secret@example.com/pkg?token=example-query#example-fragment\n  bad: : ]"
  let result = dependency_javascript.extract([dependency_model.input_content("pnpm-lock.yaml", source)], registry)?
  let encoded = codec.encode("json", result)?
  assert ! result.issues.is_empty()
  for private in ["example-user", "example-secret", "example-query", "example-fragment"] {
    assert private not in encoded
  }
}

test duplicate_json_keys_are_reported_as_parse_errors {
  let source = "{\"lockfileVersion\":3,\"packages\":{},\"packages\":{}}"
  let result = dependency_javascript.extract([dependency_model.input_content("package-lock.json", source)], registry)?
  assert result.issues.len() == 1
  assert result.issues[0].kind == "parse_error"
  assert result.projects.is_empty()
}

test cyclic_yaml_alias_is_reported {
  let source = "lockfileVersion: '9.0'\nloop: &a [*a]\n"
  let result = dependency_javascript.extract([dependency_model.input_content("pnpm-lock.yaml", source)], registry)?
  assert result.issues.len() == 1
  assert result.issues[0].kind == "parse_error"
}
