##! Workflow dependency extraction.

use dependency_actions as actions
use dependency_model as model

pure get(text: Str, vendored = false) -> Result[model.AdapterResult, Error] {
  actions.extract([model.input_content(".github/workflows/ci.yml", text, vendored:)])
}

test matches_direct_workflows_only {
  assert actions.matches(".github/workflows/ci.yml")
  assert actions.matches(".github/workflows/ci.yaml")
  assert ! actions.matches(".github/workflows/nested/ci.yml")
  assert ! actions.matches(".github/actions/action.yml")
  assert ! actions.matches(".github/workflows/ci.txt")
}

test root_action_keeps_local_identity_and_other_steps [error] {
  let result = get("""
    jobs:
      test:
        steps:
          - uses: ./
          - uses: actions/checkout@v4
    """)?
  assert result.issues.is_empty() and result.instances.len() == 2
  assert result.instances[0].component == "pkg:local/." and result.instances[0].first_party
  assert result.instances[1].component == "pkg:github/actions/checkout"
  assert result.edges[0].scope == "ci" and result.edges[0].source_kind == "path"
}

test uses_pins_comments_local_docker_and_case [error] {
  let source = """
    jobs:
      test:
        steps:
          - uses: actions/checkout@0123456789012345678901234567890123456789 # v4.1.0
          - uses: Swatinem/rust-cache@v2
          - uses: swatinem/Rust-Cache@v2
          - uses: ./.github/actions/local
          - uses: \$/.github/actions/local
          - uses: docker://alpine:3.18

    """
  let result = get(source)?
  assert result.issues.is_empty()
  assert result.projects.len() == 1
  assert result.instances.len() == 4
  assert result.edges.len() == 6
  assert result.instances[0].component == "pkg:github/actions/checkout"
  assert result.instances[0].commit == "0123456789012345678901234567890123456789"
  assert result.edges[0].constraint == "v4.1.0" and result.edges[0].resolution == "resolved"
  assert result.instances[1].component == "pkg:github/swatinem/rust-cache"
  assert result.instances[2].first_party and result.instances[2].source_kind == "path"
  assert result.components[3].name == "alpine" and result.instances[3].version == "3.18"
  assert result.edges[5].scope == "image"
}

test reusable_workflows_and_dynamic_references [error] {
  let source = """
    jobs:
      call:
        uses: owner/repo/.github/workflows/ci.yml@v1
      dynamic:
        uses: \${{ inputs.repo }}/.github/workflows/ci.yml@v1

    """
  let result = get(source)?
  assert result.instances.len() == 1
  assert result.instances[0].component == "pkg:github/owner/repo#.github/workflows/ci.yml"
  assert result.edges[0].scope == "ci" and result.edges[0].resolution == "declared_only"
  assert result.issues.len() == 1 and result.issues[0].kind == "dynamic_value"
}

test container_service_images_and_vendored [error] {
  let source = "jobs:\n  build:\n    container:\n      image: ghcr.io/owner/image:1.0@sha256:0123456789abcdef\n    services:\n      redis: redis:7\n"
  let result = get(source, true)?
  assert result.instances.len() == 2
  assert result.components[0].name == "owner/image" and result.instances[0].source_kind == "vendored"
  assert result.edges[0].resolution == "resolved" and result.edges[0].scope == "image"
  assert result.edges[1].resolution == "declared_only" and result.components[1].name == "redis"
}

test invalid_yaml_and_non_mapping_are_issues [error] {
  let broken = get("jobs: [")?
  assert broken.issues.len() == 1 and broken.issues[0].kind == "parse_error"
  let scalar = get("42\n")?
  assert scalar.issues.len() == 1 and scalar.issues[0].message == "workflow is not a mapping"
  assert scalar.projects.is_empty()
}

test artifact_checksums_dynamic_urls_and_redaction [error] {
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let source = "jobs:\n  build:\n    steps:\n      - run: |\n          curl -fsSL https://user:secret@example.com/tool.tar.gz -o tool.tar.gz\n          echo \"" + sha + "  tool.tar.gz\" | sha256sum -c -\n          curl -fsSL https://example.com/data.zip -o data.zip\n          curl -fsSL https://example.com/" + r"${VERSION}" + "/dynamic.tar.gz\n"
  let result = get(source)?
  assert result.instances.len() == 2
  assert result.edges[0].resolution == "resolved"
  assert result.edges[1].resolution == "declared_only"
  assert result.instances[0].component == "pkg:artifact/tool.tar.gz?download_url=https%3A%2F%2Fexample.com%2Ftool.tar.gz"
  assert result.issues.len() == 1 and result.issues[0].kind == "dynamic_value"
}

test shasum_later_line_and_prior_checksum_does_not_pin [error] {
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let source = "jobs:\n  build:\n    steps:\n      - run: |\n          echo \"" + sha + "  old.zip\" | sha256sum -c -\n          curl -fSL -o old.zip https://example.com/old.zip\n          curl -fSL -o /tmp/new.zip https://example.com/new.zip\n          echo \"" + sha + "  /tmp/new.zip\" | shasum -a 256 -c -\n"
  let result = get(source)?
  assert result.instances.len() == 2
  assert result.edges[0].resolution == "declared_only"
  assert result.edges[1].resolution == "resolved"
}

test merge_aliases_comments_and_nonstring_job_keys [error] {
  let source = "defaults: &step\n  uses: acme/build@v1 # anchored\njobs:\n  123:\n    steps:\n      - uses: ignored/tool@v1\n  test:\n    steps:\n      - <<: *step\n      - uses: owner/repo@v2 # explicit\n      - uses: !!str ignored/repo@v3\n"
  let result = get(source)?
  assert result.issues.is_empty()
  assert result.instances.len() == 2
  assert result.edges[0].constraint == "v1"
  assert result.edges[1].constraint == "explicit"
}

test duplicate_yaml_key_rejected [error] {
  let result = get("jobs:\n  test:\n    steps:\n      - uses: acme/one@v1\n        uses: acme/two@v1\n")?
  assert result.issues.len() == 1 and result.issues[0].kind == "parse_error"
  assert result.instances.is_empty()
}

test comments_following_uses_are_preserved [error] {
  let first = get("jobs:\n  a:\n    steps:\n      - uses: x/y@v1 # pin\n        # explanation\n        with: {}\n")?
  assert first.edges[0].constraint == "pin\n        # explanation"
  let second = get("jobs:\n  a:\n    steps:\n      - uses: x/y@v1\n        # next line\n        with: {}\n")?
  assert second.edges[0].constraint == "next line"
}

test dynamic_artifact_issue_redacts_credentials_query_and_fragment [error] {
  let source = """
    jobs:
      build:
        steps:
          - run: curl https://user:secret@example.com/\${VERSION}/tool.tar.gz?token=supersecret#fragment

    """
  let result = get(source)?
  assert result.issues.len() == 1
  let message = result.issues[0].message
  assert "https://example.com/" in message
  assert "user" not in message and "secret" not in message and "token" not in message and "fragment" not in message
}

test invalid_workflow_url_issue_redacts_credentials [error] {
  let source = "jobs:\n  a:\n    uses: https://user:secret@example.com/a?token=hidden\n"
  let result = get(source)?
  assert result.issues.len() == 1
  assert "https://example.com/a" in result.issues[0].message
  assert "user" not in result.issues[0].message and "secret" not in result.issues[0].message and "token" not in result.issues[0].message
}

test tagged_mapping_keys_do_not_match_string_keys [error] {
  let result = get("!!str jobs:\n  test:\n    steps:\n      - uses: x/y@v1\n")?
  assert result.issues.is_empty() and result.edges.is_empty()
}

test deduplicates_instances_across_files_but_preserves_edge_sources [error] {
  let source = "jobs:\n  build:\n    steps:\n      - uses: owner/repo@v1\n"
  let inputs = [
    model.input_content(".github/workflows/first.yml", source, vendored: true),
    model.input_content(".github/workflows/second.yml", source),
  ]
  let result = actions.extract(inputs)?
  assert result.instances.len() == 1 and result.components.len() == 1
  assert result.instances[0].source_kind == "vendored"
  assert result.edges.len() == 2
  assert result.edges[0].source_kind == "vendored" and result.edges[1].source_kind == "git"
  assert result.edges[0].evidence[0].path == ".github/workflows/first.yml"
  assert result.edges[1].evidence[0].path == ".github/workflows/second.yml"
}

test yaml_key_identity_matches_boolean_numbers_and_dates [error] {
  let duplicate = get("true: x\n1: y\n")?
  assert duplicate.issues.len() == 1 and duplicate.issues[0].kind == "parse_error"
  let distinct = get("2024-01-01: x\n\"2024-01-01\": y\n")?
  assert distinct.issues.is_empty()
}
