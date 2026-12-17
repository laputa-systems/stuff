##! Source-span and apk argument parsing.

use alpine_manifest
use alpine_repository
use registry_policy

test shell_tokens_preserve_spans_and_quotes {
  let source = "apk add --virtual 'build deps' make=1 && apk add -Xrepo bash=2"
  let tokens = alpine_repository.shell_tokens(source)
  assert tokens[3].text == "build deps"
  assert source[tokens[3].start..tokens[3].end] == "'build deps'"
  assert tokens[5].separator
  let commands = alpine_repository.apk_commands(source)
  assert commands.len() == 2
  assert commands[0].packages[0].text == "make=1"
  assert commands[1].repositories == ["repo"]
  assert commands[1].packages[0].text == "bash=2"
}

test only_command_boundaries_and_repository_options {
  let commands = alpine_repository.apk_commands("echo apk add x=1; apk add --repository=one -X two --arch x86_64 x=1")
  assert commands.len() == 1
  assert commands[0].repositories == ["one", "two"]
  assert commands[0].packages[0].text == "x=1"
}

test logical_lines_map_source_spans {
  let source = "# heading\nFROM alpine\nRUN apk add \\\n  make=1\n"
  let lines = alpine_repository.logical_lines(source)
  assert lines.len() == 2
  assert lines[1].line == 3
  let tokens = alpine_repository.shell_tokens(lines[1].text)
  let span = alpine_repository.source_span(lines[1], tokens[2].start, tokens[2].end) ?? []
  assert span.len() == 2
  assert source[span[0]..span[1]] == "add"
  assert alpine_repository.source_span(lines[1], 0, lines[1].text.count_chars()) == null
}

test argument_defaults_expand_once_in_order {
  let lines = alpine_repository.logical_lines(r"""
    ARG BASE=https://example/
    ARG MIRROR=${BASE}v3.24
    """)
  let values = alpine_repository.arg_values(lines)
  assert values.get("MIRROR")? == "https://example/v3.24"
  assert alpine_repository.expand(r"$MIRROR/main/${UNKNOWN}", values) == r"https://example/v3.24/main/${UNKNOWN}"
}

test shipped_manifest_and_invalid_inputs [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let parsed = alpine_manifest.parse_manifest((root / "mirror" / "alpine.toml").read_text()?)?
  assert parsed.branch == "v3.24"
  assert ! alpine_manifest.served(parsed).is_empty()
  assert alpine_manifest.parse_manifest("schema_version = 1\nbranch = 'bad'\nkey = 'bad'\n") is Err(_)
  let duplicate = """
    schema_version = 1
    branch = 'v3.24'
    key = 'keys/stuff-078fd572.rsa.pub'
    [[package]]
    arch = 'x86_64'
    name = 'make'
    version = '1'
    repository = 'main'
    url = 'https://x'
    sha256 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

    """
  assert alpine_manifest.parse_manifest(duplicate + duplicate[duplicate.find("[[package]]") ?? 0..]) is Err(_)
}

test stage_headers_and_branch_classification {
  let header = alpine_repository.from_instruction("FROM --platform=linux/amd64 alpine:3.22 AS Build", {})
  assert header != null
  assert header.image == "alpine:3.22"
  assert header.alias == "Build"
  assert alpine_repository.other_branch(header.image, "v3.24")
  assert ! alpine_repository.other_branch("mirror/alpine:3.24.1", "v3.24")
  assert ! alpine_repository.other_branch("alpine:edge", "v3.24")
}

pure fixture() -> alpine_repository.Repository {
  alpine_repository.Repository(
    base: "https://mirror.example/current/alpine/",
    branch: "v3.24",
    key_name: "stuff-078fd572.rsa.pub",
    key_sha256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    served: {},
  )
}

test dockerfile_plan_stage_inheritance_and_branch_safety {
  let policy = fixture()
  let source = "FROM alpine:3.24 AS build\nRUN apk add --no-cache \\\n    make=4.4.1-r4\nFROM build AS test\nRUN apk add bash=5.3.9-r1\n"
  let result = alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", source, policy)
  assert result.findings.len() == 3
  let flags = "--repository=https://mirror.example/current/alpine/v3.24/main --repository=https://mirror.example/current/alpine/v3.24/community"
  let expected = "FROM alpine:3.24 AS build\n" + alpine_repository.key_instruction(policy) + "\nRUN apk add --no-cache " + flags + " \\\n    make=4.4.1-r4\nFROM build AS test\nRUN apk add " + flags + " bash=5.3.9-r1\n"
  assert result.fixed == expected
  assert alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", expected, policy).findings.is_empty()
  let mismatch = "FROM alpine:3.22 AS old\nFROM old\nRUN apk add make=4.4.1-r4\n"
  let blocked = alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", mismatch, policy)
  assert blocked.fixed == mismatch
  assert blocked.findings.len() == 1
  assert ! blocked.findings[0].fixable
}

test versioned_pins_and_variable_expansion {
  let source = """
    ARG VER=4.4.1-r4
    RUN apk add --no-cache \\
     # comment
     make=\$VER file=5.47-r2 && echo ok

    """
  let pins = alpine_repository.pins_in_text(source)
  assert pins.len() == 2
  assert pins[0].line == 2
  assert pins[0].pin == "make=4.4.1-r4"
  assert pins[1].pin == "file=5.47-r2"
  let unresolved = alpine_repository.pins_in_text("apk add foo=$VERSION\n")
  assert unresolved.len() == 1
  assert unresolved[0].pin == null
  assert alpine_repository.pins_in_text("./apk add foo=1\n").is_empty()
}

test tracked_checkout_findings_and_plan [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  let file = root / "Dockerfile"
  file.write(
    "FROM alpine:3.24 AS build\nRUN apk add --no-cache \\\n    make=4.4.1-r4 \\\n    file=5.47-r2\nRUN apk add git\nFROM build AS test\nRUN apk add bash=5.3.9-r1\n",
  )
  run git -C $root add Dockerfile
  let original = fixture()
  let policy = alpine_repository.Repository(
    base: original.base,
    branch: original.branch,
    key_name: original.key_name,
    key_sha256: original.key_sha256,
    served: {"make=4.4.1-r4": ["x86_64", "aarch64"], "bash=5.3.9-r1": ["x86_64", "aarch64"]},
  )
  let findings = alpine_repository.check_with(root, "acme/demo", [], policy)?
  assert findings.len() == 4
  assert findings[0].line == 2 and ! findings[0].fixable
  assert findings[1].line == 2 and findings[1].fixable
  assert findings[2].line == 7 and findings[2].fixable
  assert findings[3].line == 1 and findings[3].fixable
  let changes = alpine_repository.plan_with(root, [], policy)?
  assert changes.len() == 1
  file.write(changes.get("Dockerfile")?)
  let remaining = alpine_repository.check_with(root, "acme/demo", [], policy)?
  assert remaining.len() == 1 and ! remaining[0].fixable
  assert alpine_repository.plan_with(root, [], policy)?.is_empty()
  assert alpine_repository.check_with(root, "acme/demo", ["fork"], policy)?.is_empty()
}

test stale_key_and_separate_stage {
  let policy = fixture()
  let key = alpine_repository.key_instruction(policy)
  let stale = key.replace(
    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    with: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
  )
  let first = "https://mirror.example/current/alpine/v3.24/main"
  let second = "https://mirror.example/current/alpine/v3.24/community"
  let source = "FROM alpine AS one\n" + stale + f"\nRUN apk add --repository={first} --repository={second} make=4.4.1-r4\nFROM alpine AS two\nRUN apk add -X {first} --repository {second} bash=5.3.9-r1\n"
  let result = alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", source, policy)
  assert result.findings.len() == 2
  assert result.findings[0].line == 1 and result.findings[1].line == 4
  assert result.fixed == source.replace(stale, with: key)
    .replace("FROM alpine AS two\n", with: "FROM alpine AS two\n" + key + "\n")
}

test shipped_repository_uses_approved_origin [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let base = registry_policy.parse((root / "fleet/registries.toml").read_text()?)?.artifact_alpine
  let policy = alpine_repository.load(base, root / "mirror/alpine.toml")?
  assert policy.base == base
  assert policy.branch == "v3.24"
  assert policy.key_sha256.count_chars() == 64
}

test scripts_are_manual_and_workflows_with_urls_pass [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  (root / "scripts").mkdir()
  (root / ".github/workflows").mkdir()
  (root / "scripts/build.sh").write("apk add --no-cache make=4.4.1-r4\n")
  let base = "https://mirror.example/current/alpine/v3.24"
  (root / ".github/workflows/ci.yml").write(
    f"      - run: apk add --repository={base}/main --repository={base}/community bash=5.3.9-r1\n",
  )
  run git -C $root add .
  let original = fixture()
  let policy = alpine_repository.Repository(
    base: original.base,
    branch: original.branch,
    key_name: original.key_name,
    key_sha256: original.key_sha256,
    served: {"make=4.4.1-r4": ["x86_64", "aarch64"], "bash=5.3.9-r1": ["x86_64", "aarch64"]},
  )
  let findings = alpine_repository.check_with(root, "acme/demo", [], policy)?
  assert findings.len() == 1
  assert findings[0].file == "scripts/build.sh" and findings[0].line == 1 and ! findings[0].fixable
  assert alpine_repository.plan_with(root, [], policy)?.is_empty()
}

test installed_key_and_arg_repositories_are_compliant {
  let policy = fixture()
  let source = "ARG MIRROR=https://mirror.example/current/alpine/v3.24\nFROM alpine\n" + alpine_repository.key_instruction(
    policy,
  ) + "\nRUN apk add " + r"--repository=$MIRROR/main --repository=${MIRROR}/community" + " make=4.4.1-r4\n"
  let result = alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", source, policy)
  assert result.findings.is_empty()
  assert result.fixed == source
}

test tracked_files_only_and_no_symlink_following [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  let target = root / "outside.txt"
  target.write("FROM alpine\nRUN apk add foo=1\n")
  (root / "Dockerfile").symlink(to: target)
  (root / "untracked.sh").write("apk add foo=1\n")
  run git -C $root add Dockerfile
  assert alpine_repository.check_with(root, "acme/demo", [], fixture())?.is_empty()
  assert alpine_repository.plan_with(root, [], fixture())?.is_empty()
}

test offsets_preserve_unicode_and_crlf {
  let policy = fixture()
  let source = "# é\r\nFROM alpine\r\nRUN apk add écho=1\r\n"
  let result = alpine_repository.analyze_dockerfile("acme/demo", "Dockerfile", source, policy)
  assert result.findings.len() == 2
  let flags = "--repository=https://mirror.example/current/alpine/v3.24/main --repository=https://mirror.example/current/alpine/v3.24/community"
  let expected = "# é\r\nFROM alpine\n" + alpine_repository.key_instruction(policy) + "\r\nRUN apk add " + flags + " écho=1\r\n"
  assert result.fixed == expected
}

test checkout_normalizes_universal_newlines [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  (root / "Dockerfile").write("FROM alpine\r\nRUN apk add foo=1\r\n")
  run git -C $root add Dockerfile
  let plan = alpine_repository.plan_with(root, [], fixture())?
  assert ! ("\r" in plan.get("Dockerfile")?)
}

test redirects_are_distinct_only_when_unquoted_and_requested {
  let line = "echo 'x>y'>>file"
  assert [token.text for token in alpine_repository.shell_tokens(line)] == ["echo", "x>y>>file"]
  let tokens = alpine_repository.shell_tokens(line, split_redirects: true)
  assert [token.text for token in tokens] == ["echo", "x>y", ">>", "file"]
  assert tokens[2].start == 10 and tokens[2].end == 12 and ! tokens[2].separator
}
