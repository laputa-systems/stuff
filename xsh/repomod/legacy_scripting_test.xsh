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
  assert [row.file ?? "" for row in rows] == ["scripts/new.py", "scripts/up.sh", ".github/workflows/ci.yml", "Makefile"]
  assert [row.line ?? 0 for row in rows] == [0, 0, 7, 8]
  assert [row.severity for row in rows] == ["warning", "warning", "warning", "warning"]
  assert "python orchestration script" in rows[0].message
  assert "CI run block inlines shell logic" in rows[2].message
  assert "Make recipe extra" in rows[3].message
  assert legacy_scripting.additions("acme/demo", current, before, ["scripts/new.*"]).len() == 1
  assert legacy_scripting.additions("acme/demo", current, current, ["*"]).is_empty()
}

proc repository(root: Path) [fs, process, error] -> Result[Str, Error] {
  run git -C $root init -q
  (root / "scripts").mkdir()
  (root / "scripts/old.py").write("print(1)\n")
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
  let rows = legacy_scripting.check(root, "acme/demo", ["tool"], policy)?
  assert [row.file ?? "" for row in rows] == ["scripts/new.py"]
  assert rows[0].rule == "legacy-scripting" and rows[0].severity == "warning" and rows[0].kind == "violation"
  assert legacy_scripting.check(root, "acme/other", ["tool"], policy)?.is_empty()
  let none = policy_with(root, "", "acme/demo")?
  assert [row.file ?? "" for row in legacy_scripting.check(root, "acme/demo", ["tool"], none)?] == [
    "scripts/new.py",
    "scripts/old.py",
  ]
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
