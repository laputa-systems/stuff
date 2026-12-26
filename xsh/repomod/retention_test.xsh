##! Retention rule fixture tests.

use retention

proc fixture(base: Path) -> Result[Path] {
  let fleet = base / "fleet"
  let root = base / "checkout"
  (fleet / "policy").mkdir()
  (root / ".github/workflows").mkdir()
  (fleet / "catalog.toml").write_atomic(
    "version = 1\n[workspace]\nroot = \"~/repos\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\", \"rust\"]\n",
  )
  (fleet / "policy/retention.toml").write_atomic(
    "version = 1\n[mutation-lane]\nrepositories = [\"acme/tool\"]\n[coverage-target]\nrepositories = [\"acme/tool\"]\n[strict-profile.\"acme/tool\"]\nsettings = [\"rust.unsafe_code=forbid\"]\n",
  )
  (fleet / "policy/actions.toml").write_atomic(
    "[actions.\"actions/checkout\"]\nchannel = \"v4\"\nversion = \"v4.0.0\"\nsha = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n[actions.\"taiki-e/install-action\"]\nchannel = \"v2\"\nversion = \"v2.0.0\"\nsha = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n",
  )
  (root / "Makefile").write_atomic("mutants-diff:\n\ttrue\ncoverage:\n\ttrue\n")
  (root / "Cargo.toml").write_atomic("[lints.rust]\nunsafe_code = \"forbid\"\n")
  (root / ".github/workflows/ci.yml").write_atomic(
    "on: pull_request\njobs:\n  mutants:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n        with:\n          fetch-depth: 0\n      - uses: taiki-e/install-action@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n        with:\n          tool: cargo-mutants@27.1.0\n      - run: make mutants-diff BASE=\"origin/$BASE_REF\"\n",
  )
  Ok(root)
}

test guarantees_and_removed_targets [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    for id in ["mutation-lane", "coverage-target", "make-coverage-target", "strict-profile"] {
      assert retention.check(id, root, "acme/tool", ["rust"])?.is_empty()
      assert retention.check(id, root, "unlisted/repo", [])?.is_empty()
    }

    (root / "Makefile").write_atomic(".PHONY: mutants-diff coverage\ncoverage:\n\ttrue\n")
    let rows = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
    assert [row.message for row in rows] == ["missing mutants-diff target"]
    (root / "Makefile").write_atomic("ifeq ($(HOST_OS),Darwin)\ncoverage:\n\ttrue\nendif\n")
    let coverage = retention.check("coverage-target", root, "acme/tool", [])?
    assert [row.message for row in coverage] == ["cannot determine coverage target"]
  }?
}

test invalid_policy_is_operational [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  (base / "fleet/policy/retention.toml").write_atomic("version = 1\n[unknown]\nrepositories = []\n")
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    let rows = retention.check("mutation-lane", root, "acme/tool", [])?
    assert rows.len() == 1
    assert rows[0].kind == "operational"
    assert "unknown or missing retention guarantee" in rows[0].message
  }?
}

test strict_workspace_members_and_exclusions [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  (root / "Cargo.toml").write_atomic(
    "[workspace]\nmembers = [\"member\"]\nexclude = [\"excluded\"]\n[workspace.lints.rust]\nunsafe_code = \"forbid\"\n",
  )
  (root / "member").mkdir()
  (root / "excluded").mkdir()
  let member = root / "member/Cargo.toml"
  member.write_atomic("[package]\nname = \"member\"\nversion = \"0.1.0\"\n[lints]\nworkspace = true\n")
  (root / "excluded/Cargo.toml").write_atomic("[package]\nname = \"excluded\"\nversion = \"0.1.0\"\n")
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("strict-profile", root, "acme/tool", ["rust"])?.is_empty()
    member.write_atomic("[package]\nname = \"member\"\nversion = \"0.1.0\"\n[lints.rust]\nunsafe_code = \"allow\"\n")
    let rows = retention.check("strict-profile", root, "acme/tool", ["rust"])?
    assert rows.len() == 1
    assert rows[0].file == "member/Cargo.toml"
    assert rows[0].message == "missing strict setting rust.unsafe_code=forbid"
  }?
}

test workflow_step_refusals [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let file = root / ".github/workflows/ci.yml"
  let original = file.read_text()?
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    for bad in [
      original.replace("fetch-depth: 0", with: "fetch-depth: 1"),
      original.replace("tool: cargo-mutants@27.1.0", with: "tool: cargo-mutants@latest"),
      original.replace("      - run: make mutants-diff", with: "      - if: false\n        run: make mutants-diff"),
      original.replace("on: pull_request", with: "on: push"),
      original.replace("on: pull_request", with: "on:\n  pull_request:\n    paths: [src/**]"),
      original.replace(
        "        with:\n          fetch-depth",
        with: "        if: false\n        with:\n          fetch-depth",
      ),
      original.replace(
        "      - run: make mutants-diff",
        with: "      - continue-on-error: true\n        run: make mutants-diff",
      ),
      original.replace("    runs-on:", with: "    if: github.event_name == 'push'\n    runs-on:"),
    ] {
      file.write_atomic(bad)
      let rows = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
      assert rows.len() == 1
      assert rows[0].message.starts_with("missing supported pull_request mutants-diff job")
    }
  }?
}

test python_mutation_pin_and_lock [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let policy = base / "fleet/policy/actions.toml"
  let text = policy.read_text()?
  policy.write_atomic(
    text + "[actions.\"astral-sh/setup-uv\"]\nchannel = \"v6\"\nversion = \"v6.0.0\"\nsha = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n",
  )
  (root / "pyproject.toml").write_atomic("[dependency-groups]\ndev = [\"mutmut==3.8.1\"]\n")
  (root / "uv.lock").write_atomic("[[package]]\nname = \"mutmut\"\nversion = \"3.8.1\"\n")
  let workflow = root / ".github/workflows/ci.yml"
  let original = workflow.read_text()?
  let python = original.replace("taiki-e/install-action", with: "astral-sh/setup-uv")
    .replace("tool: cargo-mutants@27.1.0", with: "version: 0.13.7")
  workflow.write_atomic(python)
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("mutation-lane", root, "acme/tool", ["python"])?.is_empty()
    for bad in [
      python.replace("version: 0.13.7", with: "version: latest"),
      python.replace("fetch-depth: 0", with: "fetch-depth: 1"),
      python.replace("make mutants-diff", with: "make test"),
      python.replace("    runs-on:", with: "    if: github.event_name == 'push'\n    runs-on:"),
    ] {
      workflow.write_atomic(bad)
      let findings = retention.check("mutation-lane", root, "acme/tool", ["python"])?
      assert findings.len() == 1
      assert findings[0].message.starts_with("missing supported pull_request mutants-diff job")
    }

    workflow.write_atomic(python)
    (root / "pyproject.toml").write_atomic("[dependency-groups]\ndev = [\"mutmut>=3.8.1\"]\n")
    let drift = retention.check("mutation-lane", root, "acme/tool", ["python"])?
    assert drift.len() == 1
    assert drift[0].message.starts_with("missing exact mutmut development pin")
    (root / "pyproject.toml").write_atomic("[dependency-groups]\ndev = [\"mutmut==3.8.1\"]\n")
    (root / "uv.lock").unlink()
    let rows = retention.check("mutation-lane", root, "acme/tool", ["python"])?
    assert rows.len() == 1
    assert rows[0].message.starts_with("missing exact mutmut development pin")
  }?
}

test xsh_mutation_lane [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let policy = base / "fleet/policy/actions.toml"
  let text = policy.read_text()?
  policy.write_atomic(
    text + "[actions.\"laputa-systems/buildlib\"]\nchannel = \"v1\"\nversion = \"v1.2.3\"\nsha = \"cccccccccccccccccccccccccccccccccccccccc\"\n",
  )
  let workflow = root / ".github/workflows/ci.yml"
  let original = workflow.read_text()?
  let xsh = original.replace("taiki-e/install-action", with: "laputa-systems/buildlib/setup")
    .replace("tool: cargo-mutants@27.1.0", with: "tools: xsh")
    .replace("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", with: "cccccccccccccccccccccccccccccccccccccccc")
  workflow.write_atomic(xsh)
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("mutation-lane", root, "acme/tool", [])?.is_empty()
    let tagged = xsh.replace("@cccccccccccccccccccccccccccccccccccccccc", with: "@v1.2.3")
    workflow.write_atomic(tagged)
    assert retention.check("mutation-lane", root, "acme/tool", [])?.len() == 1
    let lock = root / ".github/workflows/actions.lock"
    let covered = "version: v0.0.3\nworkflows:\n  .github/workflows/ci.yml:\n    - laputa-systems/buildlib@v1.2.3\ndependencies:\n  laputa-systems/buildlib@v1.2.3:\n    commit: sha1-cccccccccccccccccccccccccccccccccccccccc\n"
    lock.write_atomic(covered)
    assert retention.check("mutation-lane", root, "acme/tool", [])?.is_empty()
    workflow.write_atomic(tagged.replace("buildlib/setup", with: "buildlib/kache-save"))
    assert retention.check("mutation-lane", root, "acme/tool", [])?.len() == 1
    workflow.write_atomic(tagged)
    lock.write_atomic(covered.replace("buildlib@", with: "buildlib/setup@"))
    assert retention.check("mutation-lane", root, "acme/tool", [])?.len() == 1
    lock.unlink()
    # The bootstrap form needs no tool step: SHARD=xsh declares the lane.
    let bare = xsh.replace("      - uses: laputa-systems/buildlib/setup@cccccccccccccccccccccccccccccccccccccccc\n        with:\n          tools: xsh\n", with: "")
      .replace("      - run: make mutants-diff", with: "      - env:\n          SHARD: xsh\n        run: make mutants-diff")
    workflow.write_atomic(bare)
    assert retention.check("mutation-lane", root, "acme/tool", [])?.is_empty()
    workflow.write_atomic(xsh.replace("fetch-depth: 0", with: "fetch-depth: 1"))
    let rows = retention.check("mutation-lane", root, "acme/tool", [])?
    assert rows.len() == 1
    assert rows[0].message.starts_with("missing supported pull_request mutants-diff job")
  }?
}

test lockfile_action_approval [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let workflow = root / ".github/workflows/ci.yml"
  let source = workflow.read_text()?
  workflow.write_atomic(
    source.replace("@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", with: "@v4.0.0")
      .replace("@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", with: "@v2.0.0"),
  )
  let lock = root / ".github/workflows/actions.lock"
  lock.write_atomic(
    "version: v0.0.3\nworkflows:\n  .github/workflows/ci.yml:\n    - actions/checkout@v4.0.0\n    - taiki-e/install-action@v2.0.0\ndependencies:\n  actions/checkout@v4.0.0:\n    commit: sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n  taiki-e/install-action@v2.0.0:\n    commit: sha1-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n",
  )
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("mutation-lane", root, "acme/tool", ["rust"])?.is_empty()
    lock.write_atomic(
      lock.read_text()?.replace(
        "sha1-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        with: "sha1-cccccccccccccccccccccccccccccccccccccccc",
      ),
    )
    let rows = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
    assert rows.len() == 1
    assert rows[0].message.starts_with("missing supported pull_request mutants-diff job")
    lock.unlink()
    let missing = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
    assert missing.len() == 1
    assert missing[0].message.starts_with("missing supported pull_request mutants-diff job")
  }?
}

test make_conditionals_and_policy_registration [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    (root / "Makefile").write_atomic(
      "ifeq ($(HOST_OS),Darwin)\nTARGET ?= aarch64-apple-darwin\nelse ifeq ($(HOST_ARCH),aarch64)\nTARGET ?= aarch64-linux\nelse\nTARGET ?= x86-linux\nendif\ncoverage:\n\ttrue\n",
    )
    assert retention.check("coverage-target", root, "acme/tool", [])?.is_empty()
    (root / "Makefile").write_atomic("coverage:\nifeq ($(HOST_OS),Darwin)\n\ttrue\nendif\n")
    let rows = retention.check("coverage-target", root, "acme/tool", [])?
    assert rows[0].message == "cannot determine coverage target"
    (root / "Makefile").write_atomic("coverage:=not-a-target\n")
    let assignment = retention.check("coverage-target", root, "acme/tool", [])?
    assert assignment[0].message == "missing coverage target"
    (base / "fleet/policy/retention.toml").write_atomic(
      "version = 1\n[mutation-lane]\nrepositories = [\"missing/repo\"]\n[coverage-target]\nrepositories = []\n[strict-profile]\n",
    )
    let bad = retention.check("mutation-lane", root, "acme/tool", [])?
    assert bad[0].kind == "operational"
    assert "outside the catalog" in bad[0].message
  }?
}

test strict_python_settings [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  (base / "fleet/policy/retention.toml").write_atomic(
    "version = 1\n[mutation-lane]\nrepositories = []\n[coverage-target]\nrepositories = []\n[strict-profile.\"acme/tool\"]\nsettings = [\"ty.missing-type-argument=error\", \"ty.unsound-return-statement=error\", \"ty.unused-ignore-comment=error\", \"ruff.ANN401=selected\"]\n",
  )
  let pyproject = root / "pyproject.toml"
  pyproject.write_atomic(
    "[tool.ty.rules]\nmissing-type-argument = \"error\"\nunsound-return-statement = \"error\"\nunused-ignore-comment = \"error\"\n[tool.ruff.lint]\nselect = [\"ANN401\"]\n",
  )
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("strict-profile", root, "acme/tool", ["python"])?.is_empty()
    pyproject.write_atomic(
      pyproject.read_text()?.replace("select = [\"ANN401\"]", with: "select = [\"ANN401\"]\nignore = [\"ANN401\"]"),
    )
    let rows = retention.check("strict-profile", root, "acme/tool", ["python"])?
    assert rows.len() == 1
    assert rows[0].message == "missing strict setting ruff.ANN401=selected"
  }?
}

test conditional_pull_request_job [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let workflow = root / ".github/workflows/ci.yml"
  let source = workflow.read_text()?.replace(
    "    runs-on:",
    with: "    if: github.event_name == 'pull_request'\n    runs-on:",
  )
  workflow.write_atomic(source)
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("mutation-lane", root, "acme/tool", ["rust"])?.is_empty()
    workflow.write_atomic(source.replace("'pull_request'", with: "'push'"))
    let rows = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
    assert rows.len() == 1
    assert rows[0].message.starts_with("missing supported pull_request mutants-diff job")
  }?
}

test pull_request_branch_filter [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let _ = run.text git -C $root init -q
  let _ = run.text git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let workflow = root / ".github/workflows/ci.yml"
  let original = workflow.read_text()?
  workflow.write_atomic(original.replace("on: pull_request", with: "on:\n  pull_request:\n    branches: [main]"))
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    assert retention.check("mutation-lane", root, "acme/tool", ["rust"])?.is_empty()
    workflow.write_atomic(workflow.read_text()?.replace("branches: [main]", with: "branches: [other]"))
    let rows = retention.check("mutation-lane", root, "acme/tool", ["rust"])?
    assert rows.len() == 1
    assert rows[0].message.starts_with("missing supported pull_request mutants-diff job")
  }?
}

test rust_settings_and_workspace_forms [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let policy = base / "fleet/policy/retention.toml"
  let cargo = root / "Cargo.toml"
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    policy.write_atomic(
      "version = 1\n[mutation-lane]\nrepositories = []\n[coverage-target]\nrepositories = []\n[strict-profile.\"acme/tool\"]\nsettings = [\"rust.unsafe_code=forbid\"]\n",
    )
    cargo.write_atomic("[workspace]\nmembers = [\"member\"]\n[workspace.lints.rust]\nunsafe_code = \"forbid\"\n")
    (root / "member").mkdir()
    let member = root / "member/Cargo.toml"
    let package = "[package]\nname = \"member\"\nversion = \"0.1.0\"\n"
    for good in ["[lints]\nworkspace = true\n", "[lints.rust]\nunsafe_code = { level = \"forbid\", priority = -1 }\n"] {
      member.write_atomic(package + good)
      assert retention.check("strict-profile", root, "acme/tool", ["rust"])?.is_empty()
    }

    for bad in [
      "[lints.rust]\nunsafe_code = \"allow\"\n",
      "[lints]\nworkspace = true\n[lints.rust]\nunsafe_code = \"allow\"\n",
      "",
    ] {
      member.write_atomic(package + bad)
      let findings = retention.check("strict-profile", root, "acme/tool", ["rust"])?
      assert findings.len() == 1
      assert findings[0].file == "member/Cargo.toml"
    }
  }?
}

test strict_typing_follows_rust_scope_and_adopted_settings [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    let id = "strict-typing-profile"
    (root / "Cargo.toml").write_atomic("[lints.rust]\nunsafe_code='warn'\n")
    assert retention.check(id, root, "acme/tool", ["fork"])?.is_empty()
    assert retention.check(id, root, "other/tool", ["rust"])?.is_empty()
    let findings = retention.check(id, root, "acme/tool", ["fork", "fork-diverged"])?
    assert findings[0].message == "missing strict setting rust.unsafe_code=forbid"
    let policy = base / "fleet/policy/retention.toml"
    policy.write_atomic(policy.read_text()?.replace("rust.unsafe_code=forbid", with: "ty.missing-type-argument=error"))
    let rows = retention.check(id, root, "acme/tool", ["rust"])?
    assert [item.message for item in rows] == ["missing strict setting ty.missing-type-argument=error"]
    (root / "Cargo.toml").remove()
    assert retention.check(id, root, "acme/tool", ["rust"])?.is_empty()
  }?
}

test hardened_coverage_requires_registration_and_cargo [fs, process, env, error] { |ctx|
  let base = ctx.temp_root
  let root = fixture(base)?
  let id = "make-coverage-target"
  let name = "acme/tool"
  env ({REPOMOD_CATALOG: f"{base}/fleet/catalog.toml"}) {
    (root / "Makefile").write_atomic(".PHONY: coverage\ntest:\n\ttrue\n")
    assert retention.check(id, root, name, ["fork"])?.is_empty()
    let rows = retention.check(id, root, name, ["fork", "fork-diverged"])?
    assert rows.len() == 1 and rows[0].rule == id and rows[0].message == "missing coverage target"
    assert retention.check(id, root, name, ["tool"])?.len() == 1
    (root / "TODO-DESLOP.md").write_atomic("## Tickets\n")
    assert retention.check(id, root, "unlisted/repo", ["rust"])?.is_empty()
    (root / "Makefile").write_atomic("include rules.mk\ncoverage:\n")
    assert retention.check(id, root, name, ["rust"])?[0].kind == "operational"
    (root / "Cargo.toml").remove()
    assert retention.check(id, root, name, ["rust"])?.is_empty()
  }?
}

test mutation_exact_pin_is_optional_and_preserves_existing_check [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = fixture(base)?
  let policy = base / "fleet/policy"
  let good = retention.mutation(root, "acme/tool", ["rust"], policy, id: "mutants-diff-lane", pin: "27.1.0")?
  assert good.is_empty()
  let wrong = retention.mutation(root, "acme/tool", ["rust"], policy, id: "mutants-diff-lane", pin: "27.2.0")?
  assert wrong.len() == 1 and wrong[0].rule == "mutants-diff-lane" and "pinned at 27.2.0" in wrong[0].message
  assert retention.mutation(root, "acme/tool", ["rust"], policy)?.is_empty()
}

test buildlib_native_mutation [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let base = temp.host_path()?
  let root = fixture(base)?
  let policy = base / "fleet/policy"
  let makefile = root / "Makefile"
  makefile.write_atomic("mutate-xsh:\n\ttrue\ncoverage:\n\ttrue\n")
  let workflow = root / ".github/workflows/ci.yml"
  let native = r"""on: pull_request
jobs:
  mutation-xsh:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        with:
          fetch-depth: 0
      - env:
          BASE: ${{ github.event.pull_request.base.sha }}
        run: make mutate-xsh BASE="$BASE"
"""
  workflow.write_atomic(native)
  assert retention.mutation(root, "laputa-systems/buildlib", ["library", "xsh"], policy)?.is_empty()
  for bad in [
    native.replace("fetch-depth: 0", with: "fetch-depth: 1"),
    native.replace("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", with: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
    native.replace("github.event.pull_request.base.sha", with: "github.sha"),
    native.replace("BASE: ", with: "OTHER: "),
    native.replace("make mutate-xsh BASE=\"$BASE\"", with: "make mutate-xsh"),
    native.replace("make mutate-xsh BASE=\"$BASE\"", with: "make test BASE=\"$BASE\""),
    native.replace("make mutate-xsh BASE=\"$BASE\"", with: "make mutate-xsh BASE=\"$BASE\" || true"),
    native.replace("      - env:", with: "      - continue-on-error: true\n        env:"),
    native.replace("    runs-on:", with: "    continue-on-error: true\n    runs-on:"),
    native.replace("    if: github.event_name == 'pull_request'", with: "    if: false"),
    native.replace("on: pull_request", with: "on: push"),
  ] {
    workflow.write_atomic(bad)
    assert ! retention.mutation(root, "laputa-systems/buildlib", ["library", "xsh"], policy)?.is_empty()
  }
  workflow.write_atomic(native)
  assert ! retention.mutation(root, "acme/tool", ["xsh"], policy)?.is_empty()
  assert ! retention.mutation(root, "laputa-systems/buildlib", ["python", "xsh"], policy)?.is_empty()
  makefile.write_atomic(".PHONY: mutate-xsh\ncoverage:\n\ttrue\n")
  assert ! retention.mutation(root, "laputa-systems/buildlib", ["library", "xsh"], policy)?.is_empty()
}
