##! The legacy-scripting rule: new orchestration beyond a migrated surface's baseline.

use language_class as class
use legacy_scripting

const makefile = "test:\n\tcargo test\n\tcargo clippy\n\nlint:\n\tsh fleet/xsht check xsh/\n"
const workflow = "jobs:\n  a:\n    steps:\n      - run: sh fleet/xsh xsh/ci/check.xsh\n      - run: python3 scripts/old.py\n"
const bootstrap = "#!/bin/sh\nset -eu\ndigest=sha256\nexec xsh \"$0.xsh\"\n"

pure tree() -> class.Context { class.Context(repository: "acme/demo", tags: ["tool"], exceptions: []) }

pure texts(pairs: List[List[Str]]) -> Map[Str, Str] {
  var found: Map[Str, Str] = {}
  for pair in pairs { found = found.set(pair[0], pair[1]) }
  found
}

test additions_report_only_scripting_beyond_the_baseline [error] {
  let before = class.inspect(
    tree(),
    ["scripts/old.py", "Makefile", ".github/workflows/ci.yml"],
    texts([["scripts/old.py", "print(1)\n"], ["Makefile", makefile], [".github/workflows/ci.yml", workflow]]),
  )
  let grown = workflow + "      - run: |\n          mkdir -p out\n          cp a out/\n"
  let current = class.inspect(
    tree(),
    [
      "scripts/old.py",
      "scripts/new.py",
      "scripts/up.sh",
      "fleet/launch",
      "src/app.ts",
      "Makefile",
      ".github/workflows/ci.yml",
    ],
    texts(
      [
        ["scripts/old.py", "print(1)\n"],
        ["scripts/new.py", "print(2)\n"],
        ["scripts/up.sh", "echo up\n"],
        ["fleet/launch", bootstrap],
        ["src/app.ts", "export {}\n"],
        ["Makefile", makefile + "extra:\n\tpython3 tools/gen.py\n"],
        [".github/workflows/ci.yml", grown],
      ],
    ),
  )
  let rows = legacy_scripting.additions("acme/demo", current, before, ["*"])
  assert [row.file ?? "" for row in rows] == [
    "scripts/new.py",
    "scripts/up.sh",
    "src/app.ts",
    ".github/workflows/ci.yml",
    "Makefile",
  ]
  assert [row.line ?? 0 for row in rows] == [0, 0, 0, 7, 8]
  assert [row.severity for row in rows] == ["error", "error", "error", "error", "error"]
  assert "new python script" in rows[0].message
  assert "CI run block inlines shell logic" in rows[3].message
  assert "Make recipe extra" in rows[4].message
  assert legacy_scripting.additions("acme/demo", current, before, ["scripts/new.*"]).len() == 1
  assert legacy_scripting.additions("acme/demo", current, current, ["*"]).is_empty()
}

test the_rule_fails_closed_wherever_new_scripting_lands [error] {
  let paths = [
    "xsh/repomod/helper.py",
    "fleet/sync.py",
    "generate.py",
    "tests/run_all.py",
    "crates/x/web/build.mjs",
    "scripts/oracle-sync.py",
    "deploy/run.zsh",
    "docs/tools/make.sh",
    "tools/launch",
    "tools/xsh-launch",
    "tools/applied.ts",
  ]
  let sources = texts(
    [
      ["tools/launch", "#!/bin/sh\nset -eu\nexec \"$python\" \"$@\"\n"],
      ["tools/xsh-launch", "#!/bin/sh\nexec sh \"$root/bootstrap/xsh-run\" \"$root/tools/a.xsh\" \"$@\"\n"],
    ],
  )
  let none = class.Context(repository: "acme/demo", tags: ["tool"], exceptions: [])
  let found = class.inspect(none, paths, sources)
  let rows = legacy_scripting.additions("acme/demo", found, class.inspect(none, [], texts([])), ["*"])
  assert [row.file ?? "" for row in rows] == [
    "xsh/repomod/helper.py",
    "fleet/sync.py",
    "generate.py",
    "tests/run_all.py",
    "crates/x/web/build.mjs",
    "scripts/oracle-sync.py",
    "deploy/run.zsh",
    "docs/tools/make.sh",
    "tools/launch",
    "tools/applied.ts",
  ]
  let declared = [
    class.Exception(repository: "acme/demo", path: "crates/x/web/*", role: .Application, reason: "web app"),
    class.Exception(repository: "acme/demo", path: "tests/*", role: .Oracle, reason: "test oracle"),
    class.Exception(repository: "acme/demo", path: "tools/applied.ts", role: .Orchestration, reason: "not covered"),
  ]
  let policy = class.Context(repository: "acme/demo", tags: ["tool"], exceptions: declared)
  let covered = legacy_scripting.additions(
    "acme/demo",
    class.inspect(policy, paths, sources),
    class.inspect(policy, [], texts([])),
    ["*"],
  )
  let left = [row.file ?? "" for row in covered]
  assert left.len() == 8
  assert ! ("crates/x/web/build.mjs" in left) and ! ("tests/run_all.py" in left) and ! ("tools/xsh-launch" in left)
  assert "tools/applied.ts" in left
}

test a_replaced_block_or_a_new_composite_action_block_is_new [error] {
  let ci = ".github/workflows/ci.yml"
  let action = ".github/actions/setup/action.yml"
  let before_ci = "jobs:\n  a:\n    steps:\n      - run: python3 old.py\n      - run: cargo test\n"
  let after_ci = "jobs:\n  a:\n    steps:\n      - run: cargo test\n      - run: python3 brand_new.py\n"
  let composite = "runs:\n  using: composite\n  steps:\n    - run: python3 scripts/setup.py\n      shell: sh\n"
  let before = class.inspect(tree(), [ci], texts([[ci, before_ci]]))
  let same = class.inspect(tree(), [ci], texts([[ci, "# reordered\n" + before_ci]]))
  assert legacy_scripting.additions("acme/demo", same, before, ["*"]).is_empty()
  let after = class.inspect(tree(), [ci, action], texts([[ci, after_ci], [action, composite]]))
  let rows = legacy_scripting.additions("acme/demo", after, before, ["*"])
  assert [row.file ?? "" for row in rows] == [action, ci]
  assert [row.line ?? 0 for row in rows] == [4, 5]
  let moved = class.inspect(
    tree(),
    [ci],
    texts([[ci, "jobs:\n  a:\n    steps:\n      - run: python3 old.py\n      - run: python3 old.py\n"]]),
  )
  assert legacy_scripting.additions("acme/demo", moved, before, ["*"]).len() == 1
}

pure ci_block(path: Str, commands: List[Str]) -> class.Inspection {
  let steps = [f"          {line}\n" for line in commands].join("")
  class.inspect(tree(), [path], texts([[path, "jobs:\n  a:\n    steps:\n      - run: |\n" + steps]]))
}

test a_block_that_only_lost_commands_is_not_new [error] {
  let ci = ".github/workflows/ci.yml"
  let before = ci_block(ci, ["python3 fetch.py", "python3 build.py", "python3 test.py"])
  for kept in [["python3 build.py"], ["python3 fetch.py", "python3 test.py"]] {
    assert legacy_scripting.additions("acme/demo", ci_block(ci, kept), before, ["*"]).is_empty()
  }
  for changed in [["python3 test.py", "python3 fetch.py"], ["python3 fetch.py", "python3 new.py"], ["python3 test.py --all"]] {
    assert legacy_scripting.additions("acme/demo", ci_block(ci, changed), before, ["*"]).len() == 1
  }
}

test a_baseline_that_could_not_be_read_is_not_guessed [error] {
  let ci = ".github/workflows/ci.yml"
  let current = class.inspect(tree(), [ci], texts([[ci, "jobs:\n  a:\n    steps:\n      - run: python3 old.py\n"]]))
  let blind = class.inspect(tree(), [ci], texts([]))
  assert [item.path for item in blind.problems] == [ci]
  assert legacy_scripting.additions("acme/demo", current, blind, ["*"]).is_empty()
}

proc repository(root: Path) [fs, process, error] -> Result[Str, Error] {
  run git -C $root init -q
  (root / "scripts").mkdir()
  (root / "scripts/old.py").write("print(1)\n")
  run ln -s old.py $root/scripts/old-link.py
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm baseline
  let out = run.text git -C $root rev-parse HEAD
  Ok(out.trim())
}

proc policy_with(root: Path, baseline: Str, repository_name: Str) [fs, error] -> Result[Path, Error] {
  let file = root.parent() / "language-policy.toml"
  file.write_atomic(
    f"version = 1\n[[migrated]]\nrepository = \"{repository_name}\"\npaths = [\"*\"]\nbaseline = \"{baseline}\"\nreason = \"XSH-first.\"\n",
  )
  Ok(file)
}

test check_reads_the_working_tree_against_the_baseline_commit [fs, process, env, error] { |fixture|
  let root = fixture.temp_root / "demo"
  root.mkdir()
  let policy = repository(root)? |> policy_with(root, _, "acme/demo")?
  assert legacy_scripting.check(root, "acme/demo", ["tool"], policy)?.is_empty()
  (root / "scripts/new.py").write("print(2)\n")
  (root / "scripts/launch").write(bootstrap)
  run ln -s new.py $root/scripts/new-link.sh
  let rows = legacy_scripting.check(root, "acme/demo", ["tool"], policy)?
  let prior = fixture.temp_root / "prior"
  prior.mkdir()
  let _ = repository(prior)?
  let regression = legacy_scripting.check(root, "acme/demo", ["tool"], policy, previous: prior)?
  assert regression.len() == 1 and regression[0].severity == "error"
  (prior / "scripts/new.py").write("print(2)\n")
  assert legacy_scripting.check(root, "acme/demo", ["tool"], policy, previous: prior)?.is_empty()
  assert [row.file ?? "" for row in rows] == ["scripts/new.py"]
  assert rows[0].rule == "legacy-scripting" and rows[0].severity == "warning" and rows[0].kind == "violation"
  assert legacy_scripting.check(root, "acme/other", ["tool"], policy)?.is_empty()
  policy.write(policy.read_text()? + "\n[[migrated]]\nrepository = \"acme/demo\"\npaths = [\"scripts/new.py\"]\nbaseline = \"\"\nreason = \"Qualified.\"\n")
  let overlapping = legacy_scripting.check(root, "acme/demo", ["tool"], policy)?
  assert overlapping.len() == 1 and overlapping[0].severity == "error"
  let none = policy_with(root, "", "acme/demo")?
  let unqualified = legacy_scripting.check(root, "acme/demo", ["tool"], none)?
  assert [row.severity for row in unqualified] == ["error", "error"]
  assert [row.file ?? "" for row in unqualified] == [
    "scripts/new.py",
    "scripts/old.py",
  ]
}

test the_index_listing_keeps_modes_and_drops_symlinks_and_submodules [error] {
  let id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let listing = f"100644 {id} 0\tscripts/a.py\0100755 {id} 0\tscripts/b.sh\0120000 {id} 0\ttools/todo/run.sh\0160000 {id} 0\tvendor/mod\0100755 {id} 1\tscripts/b.sh\0"
  let found = legacy_scripting.index_files(listing)?
  assert found.paths == ["scripts/a.py", "scripts/b.sh"]
  assert found.executable == ["scripts/b.sh"]
  assert legacy_scripting.index_files("")?.paths.is_empty()
  assert legacy_scripting.index_files(f"100644 {id} 0\tscripts/a.py\0garbage\0") is Err(_)
  assert legacy_scripting.index_files(f"100600 {id} 0\tscripts/a.py\0") is Err(_)
}

test unreadable_baseline_and_policy_are_operational [fs, process, env, error] { |fixture|
  let root = fixture.temp_root / "demo"
  root.mkdir()
  let _ = repository(root)?
  let missing = policy_with(root, "0123456789012345678901234567890123456789", "acme/demo")?
  let rows = legacy_scripting.check(root, "acme/demo", ["tool"], missing)?
  assert rows.len() == 1 and rows[0].kind == "operational" and rows[0].severity == "warning"
  let absent = legacy_scripting.check(root, "acme/demo", ["tool"], root.parent() / "absent.toml")?
  assert absent.len() == 1 and absent[0].kind == "operational" and absent[0].severity == "error"
}
