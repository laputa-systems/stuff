##! Workflow checkout diagnostics against disposable repositories.

use workflow_checkout

proc write(root: Path, steps: Str, extra = "") {
  let dir = root / ".github" / "workflows"
  dir.mkdir()
  (dir / "ci.yml").write_atomic(
    "on: push\njobs:\n  gate:\n    runs-on: ubuntu-latest\n" + extra + "    steps:\n" + steps,
  )
}

test reports_repository_script_forms [fs, error] { |ctx|
  let commands = [
    "./ci/gate",
    "scripts/check.py --strict",
    "sh .github/workflows/scripts/require-green-ci.sh",
    "bash -euo pipefail scripts/gate.sh",
    "bash -o pipefail scripts/gate.sh",
    "python3 tools/gate.py",
    "source ./env.sh",
    ". scripts/env.sh",
    "VAR=1 ./gate.sh",
    "set -e; ./gate.sh",
    "if ./gate.sh; then echo ok; fi",
    "bash \"$GITHUB_WORKSPACE/scripts/gate.sh\"",
    r"${GITHUB_WORKSPACE}/scripts/gate.sh",
    r"${{ github.workspace }}/scripts/gate.sh",
    "cd /tmp && $GITHUB_WORKSPACE/scripts/gate.sh",
  ]
  for command in commands {
    write(ctx.temp_root, f"      - name: Gate\n        run: {command}\n")
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    assert rows.len() == 1, f"{command}: {rows.len()}"
    assert rows[0].line == 6 and rows[0].kind == "violation"
  }
}

test clean_commands_are_not_reported [fs, error] { |ctx|
  let commands = [
    "echo ./gate.sh",
    "gh api repos/owner/repo --jq .default_branch",
    "sh -c './gate.sh'",
    "bash -ec ./gate.sh",
    "python3 -m pip install tools/gate.py",
    "python3 -c 'print(1)'",
    "/usr/local/bin/entrypoint.sh",
    "sh /opt/tool/run.sh",
    "source ~/.cargo/env",
    ". /etc/os-release",
    "../outside.sh",
    "./$TOOL",
    "cd /tmp && ./configure",
    "cat > note.txt <<'EOF'\n          ./gate.sh\n          EOF",
  ]
  for command in commands {
    write(ctx.temp_root, f"      - run: |\n          {command}\n")
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    assert rows.is_empty(), f"{command}: {rows.len()}"
  }
}

test local_actions_and_later_checkout [fs, error] { |ctx|
  write(
    ctx.temp_root,
    "      - run: echo gate\n      - name: Local gate\n        uses: './gate'\n      - uses: actions/checkout@pin\n",
  )
  let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
  assert rows.len() == 1 and rows[0].line == 7
  assert "a later checkout candidate is present" in rows[0].message
  write(ctx.temp_root, "      - uses: actions/checkout@pin\n      - uses: ./gate\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
}

test uncertain_workspace_is_not_reported [fs, error] { |ctx|
  for extra in ["        working-directory: /opt/tool\n", "        shell: python\n", "        shell: pwsh\n"] {
    write(ctx.temp_root, "      - run: ./gate.sh\n" + extra)
    assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
  }

  write(ctx.temp_root, "      - uses: actions/download-artifact@pin\n      - run: ./gate.sh\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
}

test release_fixtures_match_before_and_after [fs, error] { |ctx|
  let repo = ctx.file.parent().parent().parent()
  let fixtures = repo / "tests" / "repomod" / "fixtures" / "workflow_checkout"
  let dir = ctx.temp_root / ".github" / "workflows"
  dir.mkdir()
  let target = dir / "release.yml"
  for name in ["shck-release-before.yml", "chromium-build-release-linux-before.yml"] {
    target.write_atomic((fixtures / name).read_text()?)
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    let expected = if name.starts_with("shck") { 44 } else { 40 }
    assert rows.len() == 1 and rows[0].line == expected, f"{name}: {rows.len()}"
  }

  for name in ["shck-release-after.yml", "chromium-build-release-linux-after.yml"] {
    target.write_atomic((fixtures / name).read_text()?)
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    assert rows.is_empty(), f"{name}: {rows.len()}"
  }
}

test earlier_provisioned_scripts_are_not_reported [fs, error] { |ctx|
  let earlier = [
    "      - run: printf 'exit 0\\n' > gate.sh\n",
    "      - run: curl -fsSL -o tools/gate.sh https://example.test/gate.sh\n",
    "      - uses: actions/download-artifact@pin\n",
    "      - uses: actions/cache/restore@pin\n",
    "      - run: gh release download v1 --pattern '*.tar.xz'\n",
    "      - run: tar -xf bundle.tar\n",
    "      - run: git clone --depth=1 source .\n",
    "      - uses: actions/checkout@pin\n",
    "      - uses: laputa-systems/checkout@pin\n",
  ]
  for item in earlier {
    write(ctx.temp_root, item + "      - run: sh tools/gate.sh && ./gate.sh\n")
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    assert rows.is_empty(), f"{item}: {rows.len()}"
  }
}

test generated_action_and_uncertain_manifests [fs, error] { |ctx|
  let generated = "      - run: |\n          mkdir -p .github/actions/gate\n          printf '%s\\n' '{runs: {using: composite, steps: []}}' > .github/actions/gate/action.yml\n"
  let action = "      - uses: ./.github/actions/gate\n"
  write(ctx.temp_root, generated + action)
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
  for earlier in [
    "      - run: echo 'using .github/actions/gate/ later'\n",
    "      - run: printf '%s' 'test' > .github/actions/gate/readme.txt\n",
    "      - run: printf '%s' 'test' > .github/actions/gate/child/action.yml\n",
    "      - if: \${{ false }}\n        run: printf '%s' 'test' > .github/actions/gate/action.yml\n",
  ] {
    write(ctx.temp_root, earlier + action)
    let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
    assert rows.len() == 1, earlier
  }
}

test job_default_and_workspace_directory [fs, error] { |ctx|
  write(
    ctx.temp_root,
    "      - run: ./gate.sh\n",
    extra: "    defaults:\n      run:\n        working-directory: build\n",
  )
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
  write(ctx.temp_root, "      - run: ./gate.sh\n        working-directory: \${{ github.workspace }}\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.len() == 1
}

test continuation_lines_preserve_command_context [fs, error] { |ctx|
  write(ctx.temp_root, "      - run: |\n          bash \\\n            scripts/gate.sh\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.len() == 1
  write(ctx.temp_root, "      - run: |\n          cd /tmp && \\\n            ./gate.sh\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
}

test jobs_are_isolated_and_reusable_jobs_are_ignored [fs, error] { |ctx|
  let dir = ctx.temp_root / ".github" / "workflows"
  dir.mkdir()
  let source = "on: push\njobs:\n  build:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@pin\n      - run: ./gate.sh\n  publish:\n    runs-on: ubuntu-latest\n    steps:\n      - run: ./gate.sh\n  call:\n    uses: ./.github/workflows/release.yml\n    with:\n      run: ./gate.sh\n"
  (dir / "ci.yml").write_atomic(source)
  let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
  assert rows.len() == 1 and rows[0].line == 11
}

test reports_operational_symlink_and_scans_all_fork_names [fs, process, error] { |ctx|
  let dir = ctx.temp_root / ".github" / "workflows"
  dir.mkdir()
  let link = dir / "ci.yml"
  let missing = ctx.temp_root / "missing"
  let made = run.capture --text ln -s $missing $link
  assert made.status.ok
  (dir / "upstream.yml").write_atomic("on: push\njobs:\n  gate:\n    steps:\n      - run: ./gate.sh\n")
  let rows = workflow_checkout.check(ctx.temp_root, "owner/repo")?
  assert rows.len() == 2 and rows[0].kind == "operational" and rows[1].file == ".github/workflows/upstream.yml"
}

test reports_finding_without_mutation_and_stable_manual_guidance [fs, error] { |ctx|
  let steps = "      - run: ./gate.sh\n      - uses: actions/checkout@pin\n"
  write(ctx.temp_root, steps)
  let file = ctx.temp_root / ".github" / "workflows" / "ci.yml"
  let before = file.read_text()?
  let first = workflow_checkout.check(ctx.temp_root, "owner/repo")?[0]
  assert ! first.fixable and "a later checkout candidate is present" in first.message
  assert file.read_text()? == before
  write(ctx.temp_root, "      - run: echo unrelated\n" + steps)
  let second = workflow_checkout.check(ctx.temp_root, "owner/repo")?[0]
  assert second.line == 7 and first.line == 6 and first.message == second.message
}

test empty_interpreter_argument_is_not_a_script [fs, error] { |ctx|
  write(ctx.temp_root, "      - run: sh '' ./gate.sh\n")
  assert workflow_checkout.check(ctx.temp_root, "owner/repo")?.is_empty()
}
