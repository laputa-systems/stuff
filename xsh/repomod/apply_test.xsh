##! The native fix-plan apply step: path scope, unsafe paths, Git change parsing and the refusal
##! outcomes that commit nothing.

use apply
use fnmatch
use handoff
use handoff_model as model
use rule

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc git(directory: Path, arguments: List[Str]) {
  let result = run.capture --text --timeout=60s git -c user.name=test -c "user.email=test@example.invalid" -C \
    $directory @arguments
  fail f"git {arguments.join(" ")}: {result.stderr.trim()}" unless result.status.ok
  Ok()
}

proc checkout(ctx: Ctx, name: Str) -> Result[Path, Error] {
  let directory = ctx.temp_root / name
  directory.mkdir()
  git(directory, ["init", "-q"])
  (directory / "README.md").write("# Tool\n")
  git(directory, ["add", "README.md"])
  git(directory, ["commit", "-q", "-m", "init"])
  Ok(directory)
}

test allowed_paths_follow_fnmatch {
  assert rule.allowed(".github/workflows/ci.yml", [".github/workflows/*.yml"])
  assert rule.allowed("Cargo.toml", ["**/Cargo.toml"])
  assert rule.allowed("crates/a/Cargo.toml", ["**/Cargo.toml"])
  assert rule.allowed("a/b", ["a/*"])
  assert rule.allowed("x1.txt", ["x[0-9].txt"])
  assert ! rule.allowed("xa.txt", ["x[0-9].txt"])
  assert rule.allowed("xa.txt", ["x[!0-9].txt"])
  assert ! rule.allowed("README.md", ["*.toml"])
  assert ! rule.allowed("a.toml", [])
}

test glob_patterns_escape_regex_characters {
  assert fnmatch.glob_regex("a.b") == "(?s)^(?:a\\.b)$"
  assert ! rule.allowed("axb", ["a.b"])
  assert rule.allowed("a+b", ["a+b"])
}

test unsafe_and_out_of_scope_plan_paths_are_refused [fs, process, error] { |ctx|
  let directory = checkout(ctx, "paths")?
  assert apply.checked_path(directory, "../escape", ["*"]) is Err(_)
  assert apply.checked_path(directory, "/etc/passwd", ["*"]) is Err(_)
  assert apply.checked_path(directory, "a/./b", ["*"]) is Err(_)
  assert apply.checked_path(directory, "a//b", ["*"]) is Err(_)
  assert apply.checked_path(directory, "README.md", ["*.toml"]) is Err(_)
  assert apply.checked_path(directory, "Cargo.toml", ["*.toml"]) is Ok(_)
}

test plan_paths_through_symlinks_are_refused [fs, process, error] { |ctx|
  let directory = checkout(ctx, "links")?
  let link = directory / "linked.md"
  let result = run.capture --text --timeout=60s ln -s README.md $link
  assert result.status.ok
  assert apply.checked_path(directory, "linked.md", ["*.md"]) is Err(_)
}

test changed_paths_cover_modified_untracked_and_renamed_files [fs, process, error] { |ctx|
  let directory = checkout(ctx, "changes")?
  (directory / "README.md").write("# Changed\n")
  (directory / "new").mkdir()
  (directory / "new" / "file.txt").write("x\n")
  assert apply.changed_paths(directory)? == ["new/file.txt", "README.md"]
  git(directory, ["add", "-A"])
  git(directory, ["mv", "new/file.txt", "moved.txt"])
  assert apply.changed_paths(directory)? == ["moved.txt", "README.md"]
}

test manual_findings_are_reported_without_a_commit [fs, net, process, env, time, error, io] { |ctx|
  let directory = checkout(ctx, "manual")?
  let outcome = apply.apply(
    directory,
    rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: []),
    "repo-template",
  )?
  assert outcome.commit == null
  assert outcome.message == "policy violations need manual review: repository: add project metadata or an understandable build entry point"
  assert apply.changed_paths(directory)?.is_empty()
}

test an_unreadable_policy_fails_the_rule [fs, net, process, env, time, error, io] { |ctx|
  let directory = checkout(ctx, "unreadable")?
  let policy = ctx.temp_root / "fleet/policy"
  policy.mkdir()
  (policy / "generated-artifacts.toml").write("version = \n")
  env ({REPOMOD_CATALOG: f"{ctx.temp_root}/fleet/catalog.toml"}) {
    let outcome = apply.apply(
      directory,
      rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: []),
      "generated-artifacts",
    )?
    assert outcome.commit == null
    let message = outcome.message ?? ""
    assert message.starts_with(
      "rule could not check everything: fleet/policy/generated-artifacts.toml: ",
    ), message
  }?
}

test a_fix_that_makes_another_rule_unreadable_is_rejected [fs, net, process, env, time, error, io] { |ctx|
  let root = checkout(ctx, "blinded")?
  let repo = rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: [])
  let original = "FROM alpine:3.24\nRUN apk add make=4.4.1-r4\n"
  (root / "Dockerfile").write(original)
  (root / ".github/workflows").mkdir()
  (root / ".github/workflows/ci.yml").write(
    "on: push\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: make test\n",
  )
  git(root, ["add", "."])
  git(root, ["commit", "-qm", "image"])
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let checker = r"""
    #!/bin/sh
    if grep -q -- --repository= Dockerfile; then
      echo 'cannot read workflow' >&2
      exit 2
    fi
    printf '[]'
    """
  (bin / "workflow-lint").write(checker, mode: 0o755)
  env ({
    PATH: f"{bin}:{e"PATH"?}",
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let outcome = apply.apply(root, repo, "alpine-apk-repository")?
    assert outcome.commit == null
    let message = outcome.message ?? ""
    assert "fixer introduced policy errors: gha-syntax: .github/workflows: " in message and "cannot read workflow" in message, message
    assert (root / "Dockerfile").read_text()? == original
    assert apply.changed_paths(root)?.is_empty()
  }?
}

test an_unknown_rule_is_an_error [fs, net, process, env, time, error, io] { |ctx|
  let directory = checkout(ctx, "unknown")?
  assert apply.apply(directory, rule.Repo(name: "acme/tool", tags: [], private: false, ignored: []), "no-such-rule") is Err(_)
}

test runner_fix_requires_validation_and_commits_once [fs, net, process, env, time, error, io] { |ctx|
  let root = checkout(ctx, "runner")?
  let repo = rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: [])
  let relative = ".github/workflows/ci.yml"
  let file = root / relative
  file.parent().mkdir()
  let original = "on: push\njobs:\n  build:\n    runs-on: ubuntu-22.04\n    steps:\n      - run: make test\n"
  file.write(original)
  git(root, ["add", relative])
  git(root, ["commit", "-qm", "workflow"])
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let checker = bin / "workflow-lint"
  let verify = r"""
    #!/bin/sh
    test "$*" = "--profile=correctness --format=json -- .github/workflows/ci.yml" || exit 2
    test -f .github/workflows/ci.yml || exit 3
    printf '%s\n' '[{"filepath":".github/workflows/ci.yml","id":"invalid","message":"check failed","line":4,"column":1,"severity":"error","fixable":false}]'
    exit 1
    """
  checker.write(verify)
  let mode = run.capture --text chmod +x $checker
  assert mode.status.ok
  let path = f"{bin}:{e"PATH"?}"
  env ({
    PATH: path,
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let refused = apply.apply(root, repo, "gha-ubuntu")?
    assert refused.commit == null
    assert refused.message == ".github/workflows/ci.yml:4: workflow-lint invalid: check failed", refused.message ?? ""
    assert file.read_text()? == original
    assert apply.changed_paths(root)?.is_empty()
    checker.write("#!/bin/sh\nprintf '[]'\n")
    let result = apply.apply(root, repo, "gha-ubuntu")?
    assert result.commit != null, result.message ?? ""
    assert file.read_text()? == original.replace("ubuntu-22.04", with: "ubuntu-26.04")
    assert apply.changed_paths(root)?.is_empty()
    assert apply.apply(root, repo, "gha-ubuntu")?.commit == null
  }
}

test release_repairs_commit_only_the_declared_file_once [fs, net, process, env, time, error, io] { |ctx|
  for item in [
    [
      "python-release",
      "pypi",
      "pyproject.toml",
      "[build-system]\nrequires = ['uv_build']\nbuild-backend = 'uv_build'\n[project]\nname = 'demo'\nversion = '1.0.0'\n",
    ],
    [
      "cargo-release",
      "crates-io",
      "Cargo.toml",
      "[package]\nname = 'demo'\nversion = '1.0.0'\nlicense = 'MIT'\n",
    ],
    [
      "npm-release",
      "npm",
      "package-lock.json",
      "{\"name\":\"demo\",\"version\":\"0.9.0\",\"lockfileVersion\":3,\"packages\":{\"\":{\"name\":\"demo\",\"version\":\"0.9.0\"}}}\n",
    ],
    [
      "npm-release",
      "npm",
      "package-lock.json",
      "{\"name\":\"demo\",\"version\":\"0.9.0\",\"lockfileVersion\":1}\n",
    ],
  ] {
    let legacy = item[2] == "package-lock.json" and "packages" not in item[3]
    let root = checkout(ctx, if legacy { "legacy-npm" } else { item[0] })?
    let repo = rule.Repo(name: "acme/demo", tags: ["library", item[1]], private: false, ignored: [])
    (root / item[2]).write(item[3])
    if item[1] == "crates-io" {
      (root / "tools").mkdir()
      (root / "tools/bump_minor_release.sh").write(
        "cargo owner\ncargo search\ncargo publish --dry-run\ngit commit\ngit tag\n",
      )
    }

    if item[1] == "npm" { (root / "package.json").write("{\"name\":\"demo\",\"version\":\"1.0.0\"}\n") }
    git(root, ["add", "."])
    git(root, ["commit", "-qm", "package"])
    env ({
      GIT_AUTHOR_NAME: "test",
      GIT_COMMITTER_NAME: "test",
      GIT_AUTHOR_EMAIL: "test@example.invalid",
      GIT_COMMITTER_EMAIL: "test@example.invalid",
    }) {
      if legacy {
        let refused = apply.apply(root, repo, item[0])?
        assert refused.commit == null
        assert refused.message == "package-lock.json predates lockfileVersion 2"
        assert apply.changed_paths(root)?.is_empty()
      }

      let selected = if legacy { {...repo, ignored: ["registry-sources"]} } else { repo }
      let result = apply.apply(root, selected, item[0])?
      assert result.commit != null, item[0] + (result.message ?? "")
      let diff = run.capture --text git -C $root diff --name-only "HEAD^" HEAD
      assert diff.stdout == item[2] + "\n"
      assert apply.changed_paths(root)?.is_empty()
      assert rule.check(item[0], root, repo)?.is_empty()
      assert apply.apply(root, selected, item[0])?.commit == null
    }
  }
}

test refused_ignored_rule_does_not_need_a_checkout [fs, net, process, env, time, error, io] { |ctx|
  let repo = rule.Repo(name: "acme/demo", tags: [], private: false, ignored: ["tools-lock"])
  let result = apply.apply(ctx.temp_root, repo, "tools-lock")
  assert result is Err(_)
  if let Err(problem) = result { assert problem.message == "rule tools-lock is ignored for acme/demo" }
}

test alpine_plan_commits_only_the_dockerfile_and_is_idempotent [fs, net, process, env, time, error, io] { |ctx|
  let root = checkout(ctx, "alpine")?
  let repo = rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: [])
  let file = root / "Dockerfile"
  file.write("FROM alpine:3.24\nRUN apk add make=4.4.1-r4\n")
  git(root, ["add", "Dockerfile"])
  git(root, ["commit", "-qm", "image"])
  env ({
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let result = apply.apply(root, repo, "alpine-apk-repository")?
    assert result.commit != null, result.message ?? ""
    let diff = run.capture --text git -C $root diff --name-only "HEAD^" HEAD
    assert diff.stdout == "Dockerfile\n"
    let updated = file.read_text()?
    assert "ADD --checksum=sha256:" in updated
    assert "--repository=https://mirror.17166969.xyz/current/alpine/v3.24/main" in updated
    assert apply.changed_paths(root)?.is_empty()
    assert apply.apply(root, repo, "alpine-apk-repository")?.commit == null
  }
}

test apply_settings_detaches_a_shared_run_once { |ctx|
  let root = checkout(ctx, "settings")?
  let directory = root / ".github/workflows"
  directory.mkdir()
  let file = directory / "ci.yml"
  file.write(
    "name: CI\non: push\ndefaults: {run: &build {shell: bash, working-directory: frontend}} # keep\nenv: *build\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: echo hello\n",
  )
  git(root, ["add", ".github/workflows/ci.yml"])
  git(root, ["commit", "-q", "-m", "add workflow"])
  let repo = rule.Repo(name: "acme/tool", tags: ["tool"], private: false, ignored: [])
  env ({
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let changed = apply.apply(root, repo, "gha-settings")?
    assert changed.commit != null, changed.message ?? ""
    let source = file.read_text()?
    assert "# keep" in source and "bash -euo pipefail {0}" in source
    let values = yaml.decode(source)?.require(Map[Str, Any])?
    assert values.get("env")?.require(Map[Str, Any])?.get("shell")? is "bash"
    assert apply.changed_paths(root)?.is_empty()
    let again = apply.apply(root, repo, "gha-settings")?
    assert again.commit == null and again.message == null
  }
}

test handoff_requires_a_resolved_release_and_commits_once { |ctx|
  let root = checkout(ctx, "handoff")?
  let file = root / "tools.lock.json"
  file.write("{\"schema\":1,\"tools\":{\"tool\":{\"tag\":\"old\"}}}\n")
  git(root, ["add", "tools.lock.json"])
  git(root, ["commit", "-q", "-m", "add tool"])
  let repo = rule.Repo(name: "acme/consumer", tags: [], private: false, ignored: [])
  let revision = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let tool: Map[Str, Any] = {
    repository: "acme/project",
    tag: f"release-{revision}",
    product: "tool",
    version: "0.5.1",
    assets: {},
  }
  let producer = model.Producer(
    repository: "acme/project",
    packages: {},
    publishes_to_crates_io: false,
    tools: {tool: tool},
  )
  let target = model.Handoff(
    producer:,
    revision:,
    assets: null,
    crate_versions: [],
    package_versions: {},
    archive_sha256: null,
  )
  assert handoff.id not in rule.ids()
  assert apply.apply(root, repo, handoff.id) is Err(_)
  env ({
    GIT_AUTHOR_NAME: "test",
    GIT_COMMITTER_NAME: "test",
    GIT_AUTHOR_EMAIL: "test@example.invalid",
    GIT_COMMITTER_EMAIL: "test@example.invalid",
  }) {
    let changed = apply.apply(root, repo, handoff.id, target)?
    assert changed.commit != null, changed.message ?? ""
    assert f"release-{revision}" in file.read_text()?
    assert apply.changed_paths(root)?.is_empty()
    let again = apply.apply(root, repo, handoff.id, target)?
    assert again.commit == null and again.message == null
  }
}
