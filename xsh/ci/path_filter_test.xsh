use path_filter as changes

const REPO = "o/r"
const WORKFLOW = ".github/workflows/ci.yml"
const OTHER_WORKFLOW = ".github/workflows/lint.yml"
const BEFORE = "1111111111111111111111111111111111111111"

type Capture = {status: Status, stdout: Str, stderr: Str}

## A push that a fake run lookup answers for, and what the run lookup returned for the tip it replaced.
type Refusal = {label: Str, before: Str, rows: List[changes.RunRow], tip: Str}

## A merge commit of a branch into main, checked out, with the commit it replaced.
type Checkout = {root: Path, merge: Str, base: Str, head: Str}

proc real_table() -> Result[changes.Table] {
  changes.parse_table(fp"{fs.cwd()?}/.github/ci-changed-paths.txt".read_text()?)
}

# The groups the real table gives a change of exactly these paths, as lines.
proc lines(paths: List[Str]) -> Result[List[Str]] {
  Ok(changes.report(real_table()?, paths))
}

proc expect_build(paths: List[Str], build: Bool, fleet: Bool? = null) {
  let got = lines(paths)?
  assert got == [f"build={build}", f"fleet={fleet ?? build}"], f"{paths.join(" ")}: {got.join(" ")}"
}

test test_records_that_ci_does_not_read_run_nothing {
  for paths in [
    ["docs/roadmap.md"],
    ["work/tickets/STUF-287.json"],
    ["work/decisions/stuf-285-authority.json"],
    ["docs/evidence/fleet-audit.md"],
    ["docs/evidence/engine-baseline-20261217.md"],
    ["docs/north-star.md", "docs/stack.md", "docs/evidence/fleet-audit.md"],
    [],
  ] {
    expect_build(paths, false)
  }
}

test test_inputs_and_unnamed_paths_run_everything {
  for paths in [
    ["crates/stuff/src/cli.rs"],
    ["work/receipts/acceptance.json"],
    ["work/tickets/ticket.json", "fleet/xsh-runtime.toml"],
    ["work/decisions/choice.json", ".github/workflows/ci.yml"],
    ["docs/stack.md "],
    ["TODO.md"],
    ["crates/stuff-worker/pnpm-lock.yaml"],
    ["crates/mycrates/README.md"],
    ["Cargo.lock"],
    ["Cargo.toml"],
    ["rust-toolchain.toml"],
    ["Makefile"],
    ["pyproject.toml"],
    ["uv.lock"],
    ["buildlib.toml"],
    ["xsht-config.ini"],
    ["xsh/ci/path_filter.xsh"],
    ["fleet/policy/platforms.toml"],
    ["fleet/xsh-runtime.toml"],
    ["deploy/ecosystem-smoke.sh"],
    ["deploy/musl-linux.Dockerfile"],
    ["docker/musl/Dockerfile"],
    ["scripts/devtools.xsh"],
    ["tests/fixtures/oci/layout/index.json"],
    ["mirror/manifest.toml"],
    ["docs/evidence/data.json"],
    ["docs/evidence/new-check.xsh"],
    ["docs/roadmap.json"],
    ["brand-new-file.xyz"],
    ["tests/fixtures/sp ace/a b.txt"],
  ] {
    expect_build(paths, true)
  }
}

test test_fleet_tooling_skips_the_registry_builds {
  for paths in [
    ["xsh/repomod/cli.xsh"],
    ["xsh/fleet/decisions.xsh"],
    ["fleet/catalog.toml"],
    ["fleet/policy/decision-sources.toml"],
    ["AGENTS.md"],
    ["README.md"],
    ["docs/new-page.md"],
    [".agents/skills/fleet-green/SKILL.md", "docs/roadmap.md", "work/tickets/STUF-301.json"],
    ["fleet/policy/ci-paths.toml", "xsh/repomod/ci_paths.xsh", "xsh/repomod/fleet_policy_test.xsh"],
  ] {
    expect_build(paths, false, fleet: true)
  }

  expect_build(["xsh/repomod/cli.xsh", "crates/stuff/src/cli.rs"], true)
}

test test_policy_that_a_registry_build_names_runs_everything {
  let found = run.capture --text git grep -hoE "fleet/policy/[a-z0-9_./-]+" -- crates deploy docker scripts ":!*.md"
  assert found.status.ok, found.stderr
  let names = [name for name in found.stdout.lines() if name != ""]
  assert "fleet/policy/platforms.toml" in names
  let table = real_table()?
  # scripts/dynamic_musl_cli.xsh assembles this path from parts.
  for name in [@names, "fleet/policy/release-policy.toml"] {
    assert "build" in changes.groups_of(table, name), name
  }
}

test test_modules_that_a_registry_job_loads_run_everything {
  let table = real_table()?
  var pending = [p"scripts/devtools_cli.xsh", p"scripts/dynamic_musl_cli.xsh", p"scripts/worker_readiness_cli.xsh"]
  var seen = []
  while ! pending.is_empty() {
    let at = pending[0]
    pending = pending[1..]
    for line in at.lines()? {
      let words = line.fields()
      continue when words.len() < 2 or words[0] != "use"
      let name = words[1].replace(".", with: "/")
      for candidate in [f"scripts/{name}.xsh", f"xsh/{name}.xsh", f"xsh/repomod/{name}.xsh"] {
        continue when candidate in seen or ! (fp"{candidate}".is_file() ?? false)
        seen += [candidate]
        pending += [fp"{candidate}"]
      }
    }
  }

  assert "xsh/repomod/elf_reader.xsh" in seen
  for name in seen {
    assert "build" in changes.groups_of(table, name), name
  }
}

test test_the_workflows_the_table_and_the_pinned_tools_run_everything {
  for paths in [
    [".github/workflows/ci.yml"],
    [".github/workflows/lint.yml"],
    [".github/workflows/release.yml"],
    [".github/workflows/scripts/setup-npm.xsh"],
    [".github/tools.lock.json"],
    [".github/ci-changed-paths.txt"],
  ] {
    expect_build(paths, true)
  }
}

test test_prose_with_one_source_file_runs_everything {
  expect_build(["TODO.md", "docs/roadmap.md", "crates/stuff/src/lib.rs"], true)
}

test test_every_document_a_job_or_check_reads_is_not_skipped {
  # Repomod tests, deploy checks, the benchmark writer and the registry tests name these.
  let table = real_table()?
  for path in [
    "AGENTS.md",
    "README.md",
    "docs/charter.md",
    "docs/development.md",
    "docs/fleet.md",
    "docs/fleet-design.md",
    "docs/native-host.md",
    "docs/oci-benchmarks.md",
    "docs/policy-development.md",
    "docs/PUBLISHING.md",
    "crates/mycrates/README.md",
  ] {
    assert "fleet" in changes.groups_of(table, path), path
  }
}

test test_a_pattern_matches_runs_of_characters_across_directories {
  assert changes.glob_matches("TODO.md", "TODO.md")
  assert ! changes.glob_matches("TODO.md", "docs/TODO.md")
  assert changes.glob_matches("docs/rfc/*.md", "docs/rfc/a.md")
  assert changes.glob_matches("docs/rfc/*.md", "docs/rfc/sub/a.md")
  assert ! changes.glob_matches("docs/rfc/*.md", "docs/rfc/a.mdx")
  assert ! changes.glob_matches("docs/rfc/*.md", "docs/rfcs/a.md")
  assert ! changes.glob_matches("docs/rfc/*.md", "docs/rfc/.md.x")
  assert changes.glob_matches("*", "")
  assert changes.glob_matches("*", "any/path")
  assert changes.glob_matches("a*b*c", "abc")
  assert changes.glob_matches("a*b*c", "aXbYc")
  assert changes.glob_matches("a*b*c", "abbc")
  assert ! changes.glob_matches("a*b*c", "ab")
  assert ! changes.glob_matches("a*b*c", "acb")
  assert ! changes.glob_matches("ab*ba", "aba")
  assert changes.glob_matches("ab*ba", "abba")
  assert changes.glob_matches(".github/**", ".github/workflows/ci.yml")
  assert ! changes.glob_matches(".github/**", "xgithub/a")
  assert changes.glob_matches("*/Cargo.toml", "crates/a/Cargo.toml")
  assert changes.glob_matches("a.b", "a.b")
  assert ! changes.glob_matches("a.b", "aXb")
}

const TWO = """
  @groups app site
  app/* app   # a comment
  site/* site
  notes/keep.md app,site
  notes/* -
  """

pure two(paths: List[Str]) -> Result[List[Str]] {
  Ok(changes.report(changes.parse_table(TWO)?, paths))
}

test test_groups_apply_by_list_and_the_first_match_wins {
  assert two(["app/a"])? == ["app=true", "site=false"]
  assert two(["site/a"])? == ["app=false", "site=true"]
  assert two(["notes/other.md"])? == ["app=false", "site=false"]
  assert two(["notes/keep.md"])? == ["app=true", "site=true"]
  assert two(["app/a", "site/b"])? == ["app=true", "site=true"]
  assert two(["other"])? == ["app=true", "site=true"]
  assert two([])? == ["app=false", "site=false"]
}

test test_a_malformed_table_is_rejected_with_its_line {
  assert changes.parse_table("") is Err(_)
  assert changes.parse_table("# only a comment\n") is Err(_)
  assert changes.parse_table("x/* a\n") is Err(_)
  assert changes.parse_table("@groups a\nx/* b\n") is Err(_)
  assert changes.parse_table("@groups a\nx/* a extra\n") is Err(_)
  assert changes.parse_table("@groups a\nx/*\n") is Err(_)
  assert changes.parse_table("@groups\nx/* a\n") is Err(_)
  assert changes.parse_table("@groups a\n@groups b\n") is Err(_)
  assert changes.parse_table("@groups a\nx/?.md a\n") is Err(_)
  assert changes.parse_table("@groups a\nx/[ab].md a\n") is Err(_)
  assert changes.parse_table("@groups a\nx/* a,b\n") is Err(_)
  assert changes.parse_table("@groups a b\nx/* a,b\ny/* *\nz/* -\n") is Ok(_)
}

test test_the_events_and_refs_a_run_can_be_diffed_from {
  let merged = changes.event_of("pull_request")
  let push = changes.event_of("push")
  let branch = changes.ref_kind("refs/heads/master")
  let tag = changes.ref_kind("refs/tags/v1")
  assert changes.plan(merged, branch, "", true, BEFORE) == .BaseOfMerge
  assert changes.plan(merged, changes.ref_kind("refs/pull/7/merge"), "", true, BEFORE) == .BaseOfMerge
  assert changes.plan(merged, branch, "", false, BEFORE) == changes.RunAll(.NotAMergeCommit)
  assert changes.plan(push, branch, BEFORE, false, BEFORE) == changes.PushedOnto(BEFORE)
  assert changes.plan(push, changes.ref_kind("refs/heads/lane"), BEFORE, true, BEFORE) == changes.PushedOnto(BEFORE)
  assert changes.plan(push, tag, BEFORE, false, BEFORE) == changes.RunAll(.NotABranchUpdate("refs/tags/v1"))
  assert changes.plan(push, changes.ref_kind(""), BEFORE, false, BEFORE) == changes.RunAll(.NotABranchUpdate(""))
  assert changes.plan(push, branch, "", false, BEFORE) == changes.RunAll(.NotOnTheReplacedTip)
  assert changes.plan(push, branch, "2222222222222222222222222222222222222222", false, BEFORE) == changes.RunAll(
    .NotOnTheReplacedTip,
  )
  assert changes.plan(push, branch, BEFORE, false, null) == changes.RunAll(.NoParent)
  for name in ["workflow_dispatch", "schedule", "workflow_call", ""] {
    assert changes.plan(changes.event_of(name), branch, BEFORE, true, BEFORE) == changes.RunAll(.NoBase(name))
  }
}

pure run_row(
  path = WORKFLOW,
  status = "completed",
  conclusion: Str? = "success",
  number = 1,
  attempt = 1,
) -> changes.RunRow {
  {path: path, status: status, conclusion: conclusion, run_number: number, run_attempt: attempt}
}

pure passed(rows: List[changes.RunRow]) -> Bool {
  changes.newest_passed([changes.run_of(row) for row in rows], WORKFLOW)
}

test test_only_the_newest_completed_success_of_this_workflow_counts {
  assert passed([run_row()])
  assert ! passed([])
  assert ! passed([run_row(conclusion: "failure")])
  assert ! passed([run_row(conclusion: "cancelled")])
  assert ! passed([run_row(conclusion: "skipped")])
  assert ! passed([run_row(status: "in_progress", conclusion: null)])
  assert ! passed([run_row(path: OTHER_WORKFLOW)])
  assert ! passed([run_row(number: 2, conclusion: "failure"), run_row(number: 1)])
  assert ! passed([run_row(number: 1), run_row(number: 2, conclusion: "failure")])
  assert passed([run_row(number: 2), run_row(number: 1, conclusion: "failure")])
  assert passed([run_row(number: 3, attempt: 2), run_row(number: 3, attempt: 1, conclusion: "failure")])
  assert ! passed([run_row(number: 3, attempt: 2, conclusion: "failure"), run_row(number: 3, attempt: 1)])
  assert passed([run_row(number: 3, attempt: 1, conclusion: "failure"), run_row(number: 3, attempt: 2)])
  assert passed([run_row(path: OTHER_WORKFLOW, number: 9, conclusion: "failure"), run_row(number: 1)])
}

pure verdicts(entries: List[Str], skipped_ok: Bool) -> Result[List[Str]] {
  Ok(changes.problems([changes.parse_job(entry)? for entry in entries], skipped_ok))
}

test test_a_check_passes_on_success_and_on_a_skip_only_when_the_filter_asked {
  assert verdicts(["changes=success", "build=success", "test=success"], false)? == []
  assert verdicts(["changes=success", "build=skipped", "test=skipped"], true)? == []
  assert verdicts(["changes=success", "fleet-policy=success", "build=skipped"], true)?.is_empty()
  for result in ["skipped", "cancelled", "failure", ""] {
    assert verdicts(["changes=success", f"fleet-policy={result}", "build=skipped"], true)?.len() == 1
  }
  assert verdicts(["changes=skipped", "fleet-policy=success"], true)?.len() == 1
  assert verdicts(["changes=success", "build=skipped"], false)?.len() == 1
  assert verdicts(["build=failure"], true)?.len() == 1
  assert verdicts(["build=cancelled"], true)?.len() == 1
  assert verdicts(["build="], true)?.len() == 1
  assert verdicts(["build=timed_out"], true)?.len() == 1
  assert verdicts(["build=success", "test=failure"], true)?.len() == 1
  assert verdicts(["changes=failure", "build=skipped", "test=skipped"], true)?.len() == 1
  assert verdicts([], true)?.len() == 1
  for entry in ["", "build", "=success"] {
    assert changes.parse_job(entry) is Err(_), entry
  }
}

proc git(root: Path, ...arguments: List[Str]) -> Result[Str] {
  let result = run.capture --text git -C $root -c user.name=test -c "user.email=test@example.invalid" -c \
    commit.gpgsign=false @arguments
  guard result.status.ok else { fail f"git {arguments.join(" ")}: {result.stderr}" }
  result.stdout.trim()
}

proc commit_files(root: Path, files: Map[Str]) {
  for {key: name, value: text} in files {
    let target = fp"{root}/{name}"
    target.parent().mkdir()
    target.write(text)
  }

  let _ = git(root, "add", "-A")?
  let _ = git(root, "commit", "-q", "-m", "change")?
}

proc base_repository(ctx: TestContext) -> Result[Path] {
  let root = test.temp_dir(ctx, name: "ci-changes-repo")?
  let _ = git(root, "init", "-q", "-b", "master")?
  commit_files(
    root,
    {
      "src/lib.rs": "fn main() {}\n",
      "TODO.md": "tickets\n",
      "docs/roadmap.md": "plan\n",
      "docs/evidence/old.md": "old\n",
      "docs/fleet.md": "fleet\n",
      "fleet/catalog.toml": "version = 1\n[repos.a]\nname = 'a'\n[campaigns.old]\npriority = 1\n",
      ".github/ci-changed-paths.txt": "table\n",
    },
  )
  root
}

test test_only_campaign_catalog_changes_skip_native_suites { |ctx|
  let root = base_repository(ctx)?
  let campaign = "version = 1\n[repos.a]\nname = 'a'\n[campaigns.new]\npriority = 2\n"
  let catalog = merge(root, "campaign", {
    "fleet/catalog.toml": campaign,
    "docs/stack.md": "stack\n",
    "docs/north-star.md": "mission\n",
    "docs/roadmap.md": "strategy\n",
  })?
  let _ = expect_ci(ctx, "campaign", catalog, false, "pull_request")?
  let mixed = merge(root, "mixed", {"fleet/catalog.toml": campaign.replace("name = 'a'", with: "name = 'b'")})?
  let _ = expect_ci(ctx, "repository changes", mixed, false, "pull_request", fleet: true)?
  let malformed = merge(root, "malformed", {"fleet/catalog.toml": "bad = ["})?
  let _ = expect_ci(ctx, "invalid catalog", malformed, true, "pull_request")?
  let with_pin = merge(root, "pin", {"fleet/catalog.toml": campaign, "fleet/xsh-runtime.toml": "pin\n"})?
  let _ = expect_ci(ctx, "campaign with pin", with_pin, true, "pull_request")?
}

# Merges a branch that applies the files, as GitHub merges a pull request head into its base.
proc merge(root: Path, name: Str, files: Map[Str]) -> Result[Checkout] {
  let _ = git(root, "switch", "-q", "master")?
  let base = git(root, "rev-parse", "HEAD")?
  let _ = git(root, "switch", "-q", "-c", name)?
  commit_files(root, files)
  let head = git(root, "rev-parse", "HEAD")?
  let _ = git(root, "switch", "-q", "master")?
  let _ = git(root, "merge", "-q", "--no-ff", "-m", f"merge {name}", name)?
  {root: root, merge: git(root, "rev-parse", "HEAD")?, base: base, head: head}
}

## Runs the ci mode in the checkout against a fake gh that serves $FAKE_RUNS for the
## tip $FAKE_SHA and an empty list for any other commit, or fails when $FAKE_FAIL is set.
proc ci(
  ctx: TestContext,
  at: Checkout,
  event: Str,
  before = "",
  ref = "refs/heads/master",
  rows: List[changes.RunRow] = [],
  tip = "",
  fail_lookup = false,
  unlisted = 0,
  event_base = "",
) -> Result[Capture] {
  let fake = test.temp_dir(ctx, name: "ci-changes-gh")?
  let page: changes.RunPage = changes.RunPage(rows.len() + unlisted, rows)
  fp"{fake}/runs.json".write(json.encode(page)?)
  fp"{fake}/gh".write(
    r"""#!/bin/sh
dir=$(dirname "$0")
[ -z "$FAKE_FAIL" ] || { echo "fixture API failure" >&2; exit 69; }
case "$*" in
  "api --method GET repos/o/r/actions/runs?head_sha=$FAKE_SHA&event=push&per_page=100") cat "$dir/runs.json" ;;
  "api --method GET repos/o/r/actions/runs?head_sha="*"&event=push&per_page=100") echo '{"total_count":0,"workflow_runs":[]}' ;;
  *) echo "unexpected gh request: $*" >&2; exit 70 ;;
esac
""",
    mode: 0o755,
  )
  let path = e"PATH"?
  let script = fp"{fs.cwd()?}/xsh/ci/path_filter.xsh"
  let table = fp"{fs.cwd()?}/.github/ci-changed-paths.txt"
  cd (at.root) {
    env ({
      PATH: f"{fake}:{path}",
      GITHUB_EVENT_NAME: event,
      GITHUB_REF: ref,
      CHANGES_BEFORE: before,
      CHANGES_BASE: if event_base == "" { at.base } else { event_base },
      FAKE_SHA: tip,
      FAKE_FAIL: if fail_lookup { "yes" } else { "" },
    }) {
      let result = run.capture --text $ctx.xsh_bin $script -- ci $table $REPO $WORKFLOW
      {status: result.status, stdout: result.stdout, stderr: result.stderr}
    }?
  }?
}

test test_an_untrusted_base_or_empty_diff_runs_everything { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let mismatched = ci(ctx, docs, "pull_request", event_base: BEFORE)?
  assert mismatched.status.ok and mismatched.stdout == "build=true\nfleet=true\n"
  let _ = git(root, "switch", "-q", "-c", "empty")?
  let _ = git(root, "commit", "-q", "--allow-empty", "-m", "empty")?
  let head = git(root, "rev-parse", "HEAD")?
  let _ = git(root, "switch", "-q", "master")?
  let _ = git(root, "merge", "-q", "--no-ff", "-m", "merge empty", "empty")?
  let at = Checkout(root:, merge: git(root, "rev-parse", "HEAD")?, base: docs.merge, head:)
  let found = ci(ctx, at, "pull_request")?
  assert found.status.ok and found.stdout == "build=true\nfleet=true\n"
}

proc expect_ci(
  ctx: TestContext,
  label: Str,
  at: Checkout,
  want: Bool,
  event: Str,
  before = "",
  ref = "refs/heads/master",
  rows: List[changes.RunRow] = [],
  tip = "",
  fail_lookup = false,
  unlisted = 0,
  fleet: Bool? = null,
) -> Result[Capture] {
  let got = ci(ctx, at, event, before:, ref:, rows:, tip:, fail_lookup:, unlisted:)?
  let expected = f"build={want}\nfleet={fleet ?? want}\n"
  assert got.status.ok and got.stdout == expected, f"{label}: want {expected}, got {got.stdout} {got.stderr}"
  got
}

test test_a_pull_request_is_diffed_against_the_base_it_merges_into { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let _ = expect_ci(ctx, "a docs-only pull request", docs, false, "pull_request")?
  let source = merge(root, "source", {"src/lib.rs": "fn main() { 1; }\n"})?
  let _ = expect_ci(ctx, "a source pull request", source, true, "pull_request")?
  let both = merge(root, "both", {"TODO.md": "again\n", "src/other.rs": "x\n"})?
  let _ = expect_ci(ctx, "prose with one source file", both, true, "pull_request")?
  let table = merge(root, "table", {".github/ci-changed-paths.txt": "table 2\n"})?
  let _ = expect_ci(ctx, "an edit of the filter table", table, true, "pull_request")?
  let workflow = merge(root, "workflow", {".github/workflows/ci.yml": "name: Test\n"})?
  let _ = expect_ci(ctx, "a workflow edit", workflow, true, "pull_request")?
  let spec = merge(root, "spec", {"docs/fleet.md": "fleet 2\n"})?
  let _ = expect_ci(ctx, "an edit of a document that checks read", spec, false, "pull_request", fleet: true)?
}

test repoctl_keeps_the_fleet_suite_and_mixed_changes_keep_registry_checks { |ctx|
  let root = base_repository(ctx)?
  let tool = merge(root, "tool", {"xsh/repoctl/queue.xsh": "policy", "xsh/repoctl/queue_test.xsh": "cases"})?
  let _ = expect_ci(ctx, "repoctl PR", tool, false, "pull_request", fleet: true)?
  let _ = expect_ci(ctx, "repoctl push", tool, false, "push",
                    before: tool.base, rows: [run_row(number: 4)], tip: tool.base, fleet: true)?
  let _ = expect_ci(ctx, "repoctl group", tool, true, "merge_group")?
  let mixed = merge(root, "mixed", {"xsh/repoctl/cli.xsh": "entry", "crates/stuff/src/cli.rs": "registry"})?
  let _ = expect_ci(ctx, "repoctl with registry", mixed, true, "push",
                    before: mixed.base, rows: [run_row(number: 5)], tip: mixed.base)?
}

test test_merge_groups_run_every_gate_even_on_a_light_diff { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let _ = expect_ci(ctx, "a light group", docs, true, "merge_group")?
  let code = merge(root, "source", {"src/lib.rs": "fn main() { 1; }\n"})?
  let _ = expect_ci(ctx, "a code group", code, true, "merge_group")?
  let both = merge(root, "both", {"docs/roadmap.md": "more\n", "src/other.rs": "x\n"})?
  let _ = expect_ci(ctx, "a mixed group", both, true, "merge_group")?
}

test test_a_move_out_of_a_covered_path_counts { |ctx|
  let root = base_repository(ctx)?
  let _ = git(root, "switch", "-q", "-c", "move")?
  let _ = git(root, "mv", "src/lib.rs", "docs/evidence/lib.md")?
  let _ = git(root, "commit", "-q", "-m", "move")?
  let _ = git(root, "switch", "-q", "master")?
  let _ = git(root, "merge", "-q", "--no-ff", "-m", "merge move", "move")?
  let at = Checkout(
    root:,
    merge: git(root, "rev-parse", "HEAD")?,
    base: git(root, "rev-parse", "HEAD^1")?,
    head: git(root, "rev-parse", "HEAD^2")?,
  )
  let _ = expect_ci(ctx, "a source file renamed into the docs", at, true, "pull_request")?
}

test test_a_pull_request_counts_only_its_own_change_when_the_base_moved_on { |ctx|
  let root = base_repository(ctx)?
  let _ = git(root, "switch", "-q", "-c", "drifted")?
  commit_files(root, {"docs/roadmap.md": "branch\n"})
  let _ = git(root, "switch", "-q", "master")?
  commit_files(root, {"src/lib.rs": "fn main() { 2; }\n"})
  let _ = git(root, "merge", "-q", "--no-ff", "-m", "merge drifted", "drifted")?
  let at = Checkout(
    root:,
    merge: git(root, "rev-parse", "HEAD")?,
    base: git(root, "rev-parse", "HEAD^1")?,
    head: git(root, "rev-parse", "HEAD^2")?,
  )
  let _ = expect_ci(ctx, "a docs branch cut before the base changed source", at, false, "pull_request")?
}

test test_a_push_onto_a_passing_tip_is_diffed_and_everything_else_runs_in_full { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let passing = [run_row(number: 4)]
  let failed = [run_row(number: 4, conclusion: "failure")]
  let _ = expect_ci(
    ctx,
    "a push onto the tip it replaced",
    docs,
    false,
    "push",
    before: docs.base,
    rows: passing,
    tip: docs.base,
  )?
  let _ = expect_ci(
    ctx,
    "a push to another branch",
    docs,
    false,
    "push",
    before: docs.base,
    ref: "refs/heads/lane",
    rows: passing,
    tip: docs.base,
  )?

  let refusals: List[Refusal] = [
    {
      label: "no previous tip",
      before: "",
      rows: passing,
      tip: docs.base,
    },
    {
      label: "a previous tip that is not its parent",
      before: docs.head,
      rows: passing,
      tip: docs.base,
    },
    {
      label: "a force-push",
      before: "0000000000000000000000000000000000000000",
      rows: passing,
      tip: docs.base,
    },
    {
      label: "a tip whose run failed",
      before: docs.base,
      rows: failed,
      tip: docs.base,
    },
    {
      label: "a tip whose run is still going",
      before: docs.base,
      rows: [
        run_row(number: 4, status: "in_progress", conclusion: null),
      ],
      tip: docs.base,
    },
    {
      label: "a tip whose run was cancelled",
      before: docs.base,
      rows: [
        run_row(number: 4, conclusion: "cancelled"),
      ],
      tip: docs.base,
    },
    {
      label: "a tip whose newest run failed after an older one passed",
      before: docs.base,
      rows: [
        run_row(number: 5, conclusion: "failure"),
        run_row(number: 4),
      ],
      tip: docs.base,
    },
    {
      label: "a tip with no run",
      before: docs.base,
      rows: [],
      tip: docs.base,
    },
    {
      label: "a tip whose only passing run is another workflow",
      before: docs.base,
      rows: [
        run_row(path: OTHER_WORKFLOW, number: 4),
      ],
      tip: docs.base,
    },
    {
      label: "a run list for another commit",
      before: docs.base,
      rows: passing,
      tip: docs.head,
    },
  ]
  for case in refusals {
    let _ = expect_ci(ctx, case.label, docs, true, "push", before: case.before, rows: case.rows, tip: case.tip)?
  }

  let _ = expect_ci(
    ctx,
    "a push of a tag",
    docs,
    true,
    "push",
    before: docs.base,
    ref: "refs/tags/release-1",
    rows: passing,
    tip: docs.base,
  )?
  let _ = expect_ci(
    ctx,
    "a push with no ref",
    docs,
    true,
    "push",
    before: docs.base,
    ref: "",
    rows: passing,
    tip: docs.base,
  )?
  let _ = expect_ci(
    ctx,
    "a manual dispatch",
    docs,
    true,
    "workflow_dispatch",
    before: docs.base,
    rows: passing,
    tip: docs.base,
  )?
  let _ = expect_ci(ctx, "a scheduled run", docs, true, "schedule", before: docs.base, rows: passing, tip: docs.base)?
}

test test_a_failed_lookup_runs_everything_and_says_why { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let found = expect_ci(ctx, "a failed run lookup", docs, true, "push", before: docs.base, fail_lookup: true)?
  assert "fixture API failure" in found.stderr, found.stderr
  let passing = [run_row(number: 4)]
  let skipped = expect_ci(ctx, "a passing tip", docs, false, "push", before: docs.base, rows: passing, tip: docs.base)?
  assert skipped.stderr == "", skipped.stderr
}

test test_a_run_list_that_is_not_complete_runs_everything { |ctx|
  let root = base_repository(ctx)?
  let docs = merge(root, "docs", {"docs/roadmap.md": "more\n"})?
  let passing = [run_row(number: 4)]
  let found = expect_ci(
    ctx,
    "a run list that lacks a run",
    docs,
    true,
    "push",
    before: docs.base,
    rows: passing,
    tip: docs.base,
    unlisted: 1,
  )?
  assert "incomplete" in found.stderr, found.stderr
}

test test_a_source_push_runs_everything_with_or_without_a_passing_tip { |ctx|
  let root = base_repository(ctx)?
  let source = merge(root, "source", {"src/lib.rs": "fn main() { 3; }\n"})?
  let passing = [run_row(number: 4)]
  let _ = expect_ci(
    ctx,
    "a source push onto a passing tip",
    source,
    true,
    "push",
    before: source.base,
    rows: passing,
    tip: source.base,
  )?
}

test release_proves_the_nearest_product_push_and_exact_attempt { |ctx|
  let root = base_repository(ctx)?
  let fake = test.temp_dir(ctx, name: "release-gh")?
  let script = fp"{fs.cwd()?}/xsh/ci/path_filter.xsh"
  let table = fp"{fs.cwd()?}/.github/ci-changed-paths.txt"
  let product = merge(root, "product", {"src/lib.rs": "changed", "docs/roadmap.md": "mixed"})?
  let commit = product.merge
  let _ = merge(root, "docs", {"docs/roadmap.md": "light"})?
  let end = merge(root, "tickets", {"work/tickets/T.json": "{}"})?
  (fake / "gh").write(r"""#!/bin/sh
case "$*" in
  "api --method GET repos/o/r/actions/runs?head_sha=$ANCHOR&event=push&per_page=100") cat "$FIXTURE/runs" ;;
  "api --method GET repos/o/r/actions/runs/51/attempts/2/jobs?per_page=100") cat "$FIXTURE/jobs" ;;
  *) exit 70 ;;
esac
""", mode: 0o755)
  let release_run = {
    id: 51, path: WORKFLOW, event: "push", head_sha: commit, head_branch: "master", status: "completed",
    conclusion: "success", run_number: 4, run_attempt: 2,
  }
  let jobs = [
    {name, run_id: 51, run_attempt: 2, head_sha: commit, status: "completed", conclusion: "success"}
    for name in ["gate", "changes", "fleet-policy", "python-free (ubuntu-26.04)", "python-free (ubuntu-26.04-arm)",
      "rust (ubuntu-26.04)", "ecosystem-smoke (ubuntu-26.04)", "ecosystem-smoke (ubuntu-26.04-arm)",
      "mypypi-linux-native (ubuntu-26.04)", "mypypi-linux-native (ubuntu-26.04-arm)",
      "dynamic-musl (ubuntu-26.04)", "dynamic-musl (ubuntu-26.04-arm)", "pipeline-independence", "worker-runtime"]
  ]
  let page = json.encode({total_count: 1, workflow_runs: [release_run]})?
  let proof = json.encode({total_count: jobs.len(), jobs})?
  let path = e"PATH"?
  cd (root) {
    env ({PATH: f"{fake}:{path}", ANCHOR: commit, FIXTURE: f"{fake}"}) {
      let head = end.merge
      let args = [f"{script}", "--", "release", f"{table}", REPO, WORKFLOW, "master", head]
      (fake / "runs").write(page)
      (fake / "jobs").write(proof)
      let valid = run.capture --text $ctx.xsh_bin @args
      assert valid.status.ok and commit in valid.stdout, valid.stderr
      let failed_retry = {
        id: 51, path: WORKFLOW, event: "push", head_sha: commit, head_branch: "master", status: "completed",
        conclusion: "failure", run_number: 4, run_attempt: 3,
      }
      (fake / "runs").write(json.encode({total_count: 2, workflow_runs: [failed_retry, release_run]})?)
      let failed = run.capture --text $ctx.xsh_bin @args
      assert ! failed.status.ok and "product push did not pass" in failed.stderr, failed.stderr
      for invalid in [
        page.replace(WORKFLOW, with: OTHER_WORKFLOW), page.replace("master", with: "topic"),
        page.replace("push", with: "workflow_dispatch"), page.replace(commit, with: head),
        page.replace("success", with: "skipped"), page.replace("completed", with: "queued"),
        json.encode({total_count: 2, workflow_runs: [release_run]})?, "{",
      ] {
        (fake / "runs").write(invalid)
        let refused = run.capture --text $ctx.xsh_bin @args
        assert ! refused.status.ok, invalid
      }
      (fake / "runs").write(page)
      for invalid in [
        proof.replace("rust (ubuntu-26.04)", with: "fleet-tests"), proof.replace("success", with: "cancelled"),
        proof.replace("rust (ubuntu-26.04)", with: "rust"), proof.replace("ubuntu-26.04", with: "xcode-27"),
        proof.replace(commit, with: head), proof.replace("\"run_id\":51", with: "\"run_id\":52"),
        proof.replace("\"run_attempt\":2", with: "\"run_attempt\":1"),
        json.encode({total_count: jobs.len(), jobs: jobs[..2]})?,
      ] {
        (fake / "jobs").write(invalid)
        let refused = run.capture --text $ctx.xsh_bin @args
        assert ! refused.status.ok, invalid
      }
      for job in jobs {
        let remaining = [other for other in jobs if other.name != job.name]
        (fake / "jobs").write(json.encode({total_count: remaining.len(), jobs: remaining})?)
        let refused = run.capture --text $ctx.xsh_bin @args
        assert ! refused.status.ok, job.name
      }
      (fake / "jobs").write(proof)
      commit_files(root, {"src/lib.rs": "another product edit"})
      let stale = run.capture --text $ctx.xsh_bin @args
      assert ! stale.status.ok and "checkout" in stale.stderr
      let newer = git(root, "rev-parse", "HEAD")?
      let mixed = run.capture --text $ctx.xsh_bin $script -- release $table $REPO $WORKFLOW master $newer
      assert ! mixed.status.ok and "cannot query" in mixed.stderr, mixed.stderr
      commit_files(root, {"xsh/repomod/new.xsh": "fleet edit"})
      let fleet_commit = git(root, "rev-parse", "HEAD")?
      let fleet_run = {
        id: 51, path: WORKFLOW, event: "push", head_sha: fleet_commit, head_branch: "master", status: "completed",
        conclusion: "success", run_number: 5, run_attempt: 2,
      }
      let fleet_jobs = [
        {name, run_id: 51, run_attempt: 2, head_sha: fleet_commit, status: "completed", conclusion: "success"}
        for name in ["gate", "changes", "fleet-policy", "python-free (ubuntu-26.04)", "python-free (ubuntu-26.04-arm)", "fleet-tests"]
      ]
      (fake / "runs").write(json.encode({total_count: 1, workflow_runs: [fleet_run]})?)
      (fake / "jobs").write(json.encode({total_count: fleet_jobs.len(), jobs: fleet_jobs})?)
      env ({ANCHOR: fleet_commit}) {
        let qualified = run.capture --text $ctx.xsh_bin $script -- release $table $REPO $WORKFLOW master $fleet_commit
        assert qualified.status.ok, qualified.stderr
        (fake / "jobs").write(json.encode({total_count: fleet_jobs.len() - 1, jobs: fleet_jobs[..fleet_jobs.len() - 1]})?)
        let refused = run.capture --text $ctx.xsh_bin $script -- release $table $REPO $WORKFLOW master $fleet_commit
        assert ! refused.status.ok, refused.stdout
      }
    }
  }?
}

test test_the_command_line_is_checked { |ctx|
  let script = fp"{fs.cwd()?}/xsh/ci/path_filter.xsh"
  let table = fp"{fs.cwd()?}/.github/ci-changed-paths.txt"
  for arguments in [[], ["paths"], ["ci", "table", "o/r"], ["aggregate"], ["other"]] {
    let result = run.capture --text $ctx.xsh_bin $script -- @arguments
    assert ! result.status.ok and result.stdout == "", f"{arguments.join(" ")}: {result.stderr}"
  }

  let missing = run.capture --text $ctx.xsh_bin $script -- paths /nonexistent/table.txt TODO.md
  assert ! missing.status.ok and missing.stdout == "", missing.stderr
  let printed = run.capture --text $ctx.xsh_bin $script -- paths $table docs/roadmap.md
  assert printed.status.ok and printed.stdout == "build=false\nfleet=false\n", printed.stderr
  let everything = run.capture --text $ctx.xsh_bin $script -- paths $table TODO.md src/lib.rs
  assert everything.status.ok and everything.stdout == "build=true\nfleet=true\n", everything.stderr
}

test test_aggregate_exits_nonzero_unless_every_job_passed { |ctx|
  let script = fp"{fs.cwd()?}/xsh/ci/path_filter.xsh"
  let cases = [
    {entries: ["changes=success", "build=success", "test=success"], skipped_ok: "false", ok: true},
    {entries: ["changes=success", "build=skipped", "test=skipped"], skipped_ok: "true", ok: true},
    {entries: ["changes=success", "build=skipped"], skipped_ok: "false", ok: false},
    {entries: ["changes=success", "build=failure"], skipped_ok: "true", ok: false},
    {entries: ["changes=failure", "build=skipped"], skipped_ok: "true", ok: false},
    {entries: ["changes=success", "build=cancelled"], skipped_ok: "true", ok: false},
    {entries: ["changes=success", "build="], skipped_ok: "true", ok: false},
    {entries: ["changes=success", "fleet-policy=success", "python-free=skipped"], skipped_ok: "true", ok: true},
    {entries: ["changes=success", "python-free=skipped"], skipped_ok: "false", ok: false},
    {entries: ["changes=success", "python-free=cancelled"], skipped_ok: "false", ok: false},
    {entries: ["changes=success", "python-free="], skipped_ok: "false", ok: false},
    {entries: ["changes=success", "oops"], skipped_ok: "true", ok: false},
  ]
  for case in cases {
    env ({SKIPPED_OK: case.skipped_ok}) {
      let entries = case.entries
      let result = run.capture --text $ctx.xsh_bin $script -- aggregate @entries
      assert result.status.ok == case.ok, f"{case.entries.join(" ")} skipped_ok={case.skipped_ok}: {result.stderr}"
    }
  }
}

test test_campaign_only_catalog_changes_require_identical_other_fields {
  let before = "version = 1\n[repos.a]\nname = 'a'\n[campaigns.old]\npriority = 1\n"
  let campaign = "version = 1\n[repos.a]\nname = 'a'\n[campaigns.new]\npriority = 2\n"
  assert changes.campaign_only(before, campaign)?
  assert ! changes.campaign_only(before, campaign.replace("name = 'a'", with: "name = 'b'"))?
  assert changes.campaign_only(before, "invalid = [") is Err(_)
  assert changes.campaign_only("[campaigns]\nx = 1\nx = 2", campaign) is Err(_)
  assert ! changes.campaign_only(before, "version = 1\n[repos.a]\nname = 'a'\n")?
}
