##! The language inventory: dataset rows from committed trees, snapshots and the summary table.

use fleet.intent
use language_class as class
use language_inventory
use language_policy
use loc

const makefile = "test:\n\tcargo test\n\tcargo clippy\n\nlint:\n\tsh fleet/xsht check xsh/\n"
const workflow = "name: ci\njobs:\n  test:\n    steps:\n      - run: python3 scripts/build.py\n      - run: sh fleet/xsh xsh/ci/check.xsh\n"

type Listed = {path: Str}

type Problem = {path: Str, fault: Str}

type RustFile = {path: Str, disposition: Str}
type RustRow = {files: List[RustFile]}

pure no_policy() -> language_policy.Policy {
  language_policy.Policy(exceptions: [], migrated: [], rust_dispositions: {})
}

test rust_inventory_emits_reviewed_and_unknown_dispositions [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "rust-inventory"
  let repo = root / "repos/demo"
  let fleet = root / "fleet"
  repo.mkdir()
  (fleet / "policy").mkdir()
  (fleet / "loc/v1").mkdir()
  run git -C $repo init -q
  (repo / "src").mkdir()
  (repo / "src/lib.rs").write("pub fn demo() {}\n")
  (repo / "src/other.rs").write("pub fn other() {}\n")
  run git -C $repo add .
  run git -C $repo -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm fixture
  let commit = git_commit(repo)?
  (fleet / "catalog.toml").write(f"[workspace]\nroot = \"{root}/repos\"\npersonal_owner = \"acme\"\n")
  (fleet / "loc/v1/index.json").write(json.encode({schema: 1, loc_version: "1", repositories: {"acme/demo": {commit, state: "complete", loc_fingerprint: ""}}})?)
  (fleet / "policy/language-policy.toml").write("version = 1\n[[rust_disposition]]\nrepository = \"acme/demo\"\npath = \"src/lib.rs\"\ndisposition = \"transitional\"\nreason = \"Parity first\"\n")
  let script = path.absolute(ctx.file.parent().parent() / "fleet/rust_inventory.xsh")?
  let result = cd (root) { env ({REPOMOD_ROOT: f"{root}/repos"}) { run.capture --text ${ctx.xsh_bin} $script }? }?
  assert result.status.ok, result.stderr
  let row = json.decode(result.stdout.trim())?.require(RustRow)?
  assert [item.disposition for item in row.files if item.path == "src/lib.rs"] == ["transitional"]
  assert [item.disposition for item in row.files if item.path == "src/other.rs"] == ["unknown"]
}

proc git_commit(root: Path) [process, error] -> Result[Str, Error] {
  let out = run.text git -C $root rev-parse HEAD
  Ok(out.trim())
}

proc commit_fixture(root: Path) [fs, process, error] {
  run git -C $root init -q
  (root / "scripts").mkdir()
  (root / "src").mkdir()
  (root / "fleet").mkdir()
  (root / ".github/workflows").mkdir()
  (root / "scripts/build.py").write("#!/usr/bin/env python3\nprint(1)\n")
  (root / "scripts/build.py").chmod(0o755)
  (root / "scripts/helper.sh").write("echo ok\n")
  run ln -s helper.sh $root/scripts/alias.sh
  (root / "src/app.ts").write("export const x = 1\n")
  (root / "fleet/launch").write("#!/bin/sh\nset -eu\ndigest=sha256\nexec xsh \"$0.xsh\"\n")
  (root / "Makefile").write(makefile)
  (root / ".github/workflows/ci.yml").write(workflow)
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  Ok()
}

test committed_tree_row_reports_remaining_work [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "demo"
  root.mkdir()
  commit_fixture(root)
  let tree = class.Context(repository: "acme/demo", tags: ["tool"], exceptions: [])
  let commit = git_commit(root)?
  let found = language_inventory.committed(root, tree, commit)?
  let eligible = [row.path for row in found.files if row.role == .Orchestration and class.legacy_language(row.language)]
  assert eligible == ["scripts/build.py", "scripts/helper.sh"]
  assert [row.path for row in found.files if row.role == .Bootstrap] == ["fleet/launch"]
  let row = language_inventory.describe(language_inventory.Repository("acme/demo", ["tool"]), found, [])
  let totals = intent.object_at(row, "totals")?
  assert intent.field(totals, "eligible_files") == 2
  assert intent.field(totals, "executables") == 1
  assert intent.field(totals, "ci_runs") == 1
  assert intent.field(totals, "make_recipes") == 1
  assert intent.field(totals, "interpreters") == ["python"]
  assert intent.field(totals, "legacy_runtimes") == ["python"]
  let files = intent.field(intent.object_at(row, "eligible")?, "files").require(List[Listed])?
  assert [item.path for item in files] == ["scripts/build.py", "scripts/helper.sh"]
}

test native_builds_are_found_where_a_command_runs_them [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "demo"
  root.mkdir()
  commit_fixture(root)
  assert language_inventory.native_builds(root, git_commit(root)?)?.is_empty()
  (root / "scripts/native.sh").write("#!/bin/sh\n# cargo dev native old.xsh\ncargo dev native tool.xsh\n")
  (root / "README.md").write("Run cargo dev native tool.xsh to try it.\n")
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm native
  assert language_inventory.native_builds(root, git_commit(root)?)? == [language_inventory.NativeBuild("scripts/native.sh", 3)]
}

test unjudged_files_are_listed_in_the_row [error] {
  let ctx = class.Context(repository: "acme/demo", tags: ["tool"], exceptions: [])
  let found = class.inspect(ctx, [".github/workflows/ci.yml", "Makefile"], {})
  let row = language_inventory.describe(language_inventory.Repository("acme/demo", ["tool"]), found, [])
  let problems = intent.field(row, "problems").require(List[Problem])?
  assert [item.path for item in problems] == [".github/workflows/ci.yml", "Makefile"]
  assert [item.fault for item in problems] == ["unread", "unread"]
}

test snapshot_writes_a_fixed_point_and_keeps_filtered_rows [fs, process, env, error] { |ctx|
  if e"REPOMOD_AST_GREP" is Err(_) and process.which("ast-grep") is Err(_) {
    return test.skip("requires the pinned ast-grep")
  }

  let fleet = ctx.temp_root / "fleet"
  let root = fleet / "demo"
  root.mkdir()
  commit_fixture(root)
  let data: intent.Object = {workspace: {root: f"{fleet}", personal_owner: "acme"}}
  let repositories = [language_inventory.Repository("acme/demo", ["tool"])]
  let output = ctx.temp_root / "languages"
  let catalog = ctx.file.parent().parent().parent() / "fleet" / "catalog.toml"
  env ({REPOMOD_ROOT: f"{fleet}", REPOMOD_CATALOG: f"{catalog}"}) {
    let first = language_inventory.snapshot(data, repositories, no_policy(), output, false, 1)?
    assert first.repositories[0].state == .Complete, first.repositories[0].error ?? "missing error"
    assert first.written.len() == 2
    let rows = language_inventory.read(output, ["acme/demo", "acme/missing"])?
    assert rows[0].state == .Complete
    assert rows[1].state == .Unavailable
    assert (rows[0].totals ?? language_inventory.Totals(
      eligible_files: 0,
      executables: 0,
      ci_runs: 0,
      make_recipes: 0,
      by_language: {},
      interpreters: [],
      legacy_runtimes: [],
    )).eligible_files == 2
    let second = language_inventory.snapshot(data, repositories, no_policy(), output, false, 1)?
    assert second.written.is_empty()
    let missing = [language_inventory.Repository("acme/absent", [])]
    let kept = language_inventory.snapshot(data, missing, no_policy(), output, true, 1)?
    assert kept.deleted.is_empty()
    assert kept.repositories[0].state == .Unavailable
    assert (output / "repos/acme/demo.json").is_file()?
    let pruned = language_inventory.snapshot(data, missing, no_policy(), output, false, 1)?
    assert pruned.deleted.len() == 1
  }?
}

test summary_orders_by_remaining_work_and_totals_the_fleet [error] {
  let busy = language_inventory.Totals(
    eligible_files: 5,
    executables: 4,
    ci_runs: 2,
    make_recipes: 1,
    by_language: {python: 2, shell: 3},
    interpreters: ["bash", "python"],
    legacy_runtimes: ["python"],
  )
  let quiet = language_inventory.Totals(
    eligible_files: 0,
    executables: 0,
    ci_runs: 0,
    make_recipes: 0,
    by_language: {},
    interpreters: [],
    legacy_runtimes: [],
  )
  let rows: List[language_inventory.Row] = [
    {repository: "acme/quiet", state: .Complete, totals: quiet},
    {repository: "acme/busy", state: .Complete, totals: busy},
    {repository: "acme/broken", state: .Failed, totals: null},
  ]
  let lines = language_inventory.summary(rows, false)
  assert lines[1].starts_with("acme/busy")
  assert lines[1].ends_with("bash, python")
  assert [line for line in lines if "acme/quiet" in line].is_empty()
  assert "3 repositories (complete 2, incomplete 0, failed 1, unavailable 0)" in lines
  assert "eligible files: python 2, typescript 0, javascript 0, shell 3; executables among them 4" in lines
  assert "eligible CI run blocks 2; eligible Make recipes 1" in lines
  assert [line for line in language_inventory.summary(rows, true) if "acme/quiet" in line].len() == 1
}
