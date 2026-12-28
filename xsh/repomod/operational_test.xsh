##! Native operational command policy tests.

use deps
use dispatch
use finding
use fix
use fix_push
use fleet.checkout
use fleet.github
use fleet.intent
use lint
use release
use rule
use status
use sync
use tools

test substitutes_in_policy_order [error] {
  let source = """
    version = 1
    [producers."owned/z"]
    label = "First"
    packages.apk = ["^python3-.*$"]
    [producers."owned/a"]
    label = "Second"
    manifests.npm = ["python3-pip"]
    packages.apk = ["python3-pip"]
    """
  let matches = tools.substitute(source, "Python3-Pip")?
  assert [item.producer for item in matches] == ["owned/z", "owned/a"]
  assert [item.matched for item in matches] == ["python3-pip", "python3-pip"]
  let filtered = tools.substitute(source, "python3-pip", kinds: ["manifest:npm"])?
  assert [item.kind for item in filtered] == ["manifest:npm"]
  assert tools.substitute(source, "python3-pip", kinds: ["package:*"])? == matches
  assert tools.substitute(source, "absent")?.is_empty()
}

test status_filters [error] {
  let clean: intent.Object = {dirty: false, ci_state: "passed"}
  let failure: intent.Object = {dirty: true, ci_state: "failed"}
  let exempt: intent.Object = failure.set("ci_exempt", true)
  assert status.matches(failure, true, true)
  assert ! status.matches(clean, true, false)
  assert ! status.matches(exempt, false, true)
}

test sync_archived_checkout_fails_closed {
  let row: intent.Object = {local: "clean"}
  let local = checkout.Local(row:, valid_origin: true, directory: p"/workspace/tool")
  let remote: intent.Object = {archived: true}
  let result = sync.plan("acme/tool", local, remote)
  assert result.failed
  assert result.action == "failed"
}

test repo_integrity_reports_missing_git_metadata [fs, net, process, env, time, error, io] {
  let directory = fs.tempdir()?
  let rows = lint.check("acme/tool", directory.host_path()?, ["tool"], ["repo-integrity"], false, [])?
  assert rows.len() == 1
  assert rows[0].file == ".git"
  assert rows[0].kind == "violation"
}

test fork_workflow_names_only_applies_to_forks [error] {
  let policy = rule.find("fork-workflow-names")?
  assert rule.applies(policy, ["tool", "fork"])
  assert ! rule.applies(policy, ["tool"])
}

test fix_refuses_read_only_rules {
  assert fix.select_fixers(["fork-workflow-names", "mirrored-docs"]) is Err(_)
  assert fix.select_fixers(["repo-integrity"]) is Err(_)
  assert fix.select_fixers([]) is Ok(_)
}

test publication_requires_clean_policy [error] {
  assert "compile-cache" not in fix.select_fixers([])?
  assert "fleet-policy" not in fix.select_fixers([])?
  assert fix.select_fixers(["fleet-policy"])? == ["fleet-policy"]
  assert fix.select_fixers(["compile-cache"])? == ["compile-cache"]
  assert fix.published(fix_push.PolicyStatus("origin/main", [])) is Ok(_)
  assert fix.published(fix_push.PolicyStatus("origin/main", ["xsh/repomod/rule.xsh"])) is Err(_)
}

test dependency_diff_rejects_an_unknown_revision [fs, process, error, io] {
  let directory = fs.tempdir()?
  defer { directory.close() }
  assert deps.run_diff(directory.host_path()?, "missing-dependency-baseline", null, true) is Err(_)
}

test release_requires_workflow_dispatch_and_a_sha_tag {
  assert release.dispatchable(r"workflow_dispatch: release-${GITHUB_SHA}")
  assert ! release.dispatchable("workflow_dispatch: release-v1.0")
  assert ! release.dispatchable(r"push: release-$GITHUB_SHA")
}

test github_token_origins [error] {
  for allowed in ["https://api.github.com", "http://127.0.0.1:8080", "http://[::1]:9/api", "http://localhost/api"] {
    assert github.carries_token(allowed)
  }

  for refused in [
    "http://github.invalid",
    "http://localhost:80@evil.example",
    "http://127.0.0.1.evil.example",
    "http://[::1]evil.example",
    "http://localhost:evil.example",
  ] {
    assert ! github.carries_token(refused)
  }

  let secret = github.authorization(github.Client(base: "http://user:hunter2@127.0.0.1", token: "t"))
  if let Err(problem) = secret {
    assert ! ("hunter2" in problem.message)
  } else {
    assert false
  }
}

test release_handoff_gate {
  let pending = pending_release()
  let source = {...pending, state: "skipped", workflow: null}
  assert dispatch.handoff_blocker(source, "CI on abc is failed") == "hand-off blocked: CI on abc is failed"
  assert dispatch.handoff_blocker(source, null) == null
  assert dispatch.handoff_blocker({...source, sha: null}, null) == "hand-off skipped: default branch HEAD unavailable"
  assert dispatch.handoff_blocker({...pending, state: "failed"}, null) == "hand-off skipped: release failed"
  assert dispatch.handoff_blocker({...pending, state: "skipped"}, null) != null
  for state in ["passed", "exists"] {
    assert dispatch.handoff_blocker({...pending, state: state}, null) == null
  }
}

pure pending_release() -> dispatch.Release {
  dispatch.Release(
    repository: "acme/tool",
    state: "dispatched",
    detail: "release-abc on main",
    workflow: "release.yml",
    branch: "main",
    sha: "abc",
    remote_error: null,
    run_id: null,
    run_url: null,
  )
}

pure workflow_run(status: Str, conclusion: Str? = null) -> dispatch.Run {
  dispatch.Run(id: 7, status:, conclusion:, html_url: "https://github.invalid/runs/7", head_sha: "abc")
}

test release_waits_for_its_run_and_gives_up {
  let pending = pending_release()
  assert dispatch.appeared(pending, null, false) == pending
  let lost = dispatch.appeared(pending, null, true)
  assert [lost.state, lost.detail] == ["error", "dispatched but workflow run did not appear"]
  let found = dispatch.appeared(pending, workflow_run("queued"), true)
  assert [found.state, found.detail] == ["running", "release-abc run 7"]
  assert found.run_id == 7
}

test release_attaches_only_to_a_usable_run {
  let pending = pending_release()
  for conclusion in ["failure", "cancelled"] {
    let spent = dispatch.attached(pending, workflow_run("completed", conclusion))
    assert [spent.state, spent.detail] == [pending.state, pending.detail]
    assert spent.run_url == "https://github.invalid/runs/7"
  }

  let going = dispatch.attached(pending, workflow_run("in_progress"))
  assert [going.state, going.detail] == ["running", "release-abc in_progress"]
  let done = dispatch.attached(pending, workflow_run("completed", "Success"))
  assert [done.state, done.detail] == ["running", "release-abc run completed"]
}

test release_dispatches_only_after_a_successful_run_lookup [fs, net, process, env, time, error, io] { |ctx|
  let source = (ctx.file.parent() / "merge_fake.xsh").read_text()?
  for item in [["unreadable", "{bad: true}", "error"], ["empty", "{workflow_runs: []}", "dispatched"]] {
    let script = ctx.temp_root / f"{item[0]}.xsh"
    script.write(source.replace("var value: Any = []", with: f"var value: Any = {item[1]}"))
    let port_file = ctx.temp_root / f"{item[0]}.port"
    let log = ctx.temp_root / f"{item[0]}.log"
    let server = spawn run ${ctx.xsh_bin} $script $port_file $log ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    for _ in range(500) {
      break when port_file.exists()
      time.sleep(20ms)
    }

    let connection = github.Client(base: f"http://127.0.0.1:{port_file.read_text()?.trim()}", token: "fake")
    let result = dispatch.dispatch_tip(connection, {...pending_release(), state: "skipped", detail: ""})?
    assert result.state == item[2], result.detail
    assert "POST " in log.read_text()? == (item[2] == "dispatched")
  }
}

test release_finishes_from_its_run {
  let running = {...pending_release(), state: "running", detail: "release-abc queued", run_id: 7}
  let same = dispatch.polled(running, workflow_run("queued"))
  assert [same.state, same.detail] == ["running", "release-abc queued"]
  assert ! dispatch.finished(same.state)
  let passed = dispatch.polled(running, workflow_run("completed", "success"))
  assert [passed.state, passed.detail] == ["passed", "release-abc"]
  let failed = dispatch.polled(running, workflow_run("completed", "Timed_Out"))
  assert [failed.state, failed.detail] == ["failed", "release-abc timed_out"]
  let unknown = dispatch.polled(running, workflow_run("completed"))
  assert unknown.detail == "release-abc unknown"
  assert dispatch.finished(passed.state) and dispatch.finished(failed.state)
  assert dispatch.label(passed) == "passed     acme/tool  release-abc  https://github.invalid/runs/7"
}

test release_requires_passed_ci_on_the_tip {
  let tip = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert dispatch.gate(null, tip, "passed", tip) == null
  for state in ["failed", "pending", "none"] {
    assert dispatch.gate(null, tip, state, tip) == f"CI on aaaaaaaaaaaa is {state}"
  }

  assert dispatch.gate(null, "b", "passed", tip) == "CI result is not for the default branch tip"
  assert dispatch.gate("API down", tip, "passed", tip) == "CI unavailable: API down"
}

test release_selects_only_old_releases {
  for row in [["behind", "10", "yes"], ["diverged", "64", "yes"], ["behind", "9", "no"], ["up-to-date", "0", "no"]] {
    let found: intent.Object = {state: row[0], commits_since: row[1] as Int}
    assert dispatch.stale(found) == (row[2] == "yes")
  }

  let unreleased: intent.Object = {state: "no-releases", commits_since: null}
  assert ! dispatch.stale(unreleased)
}

test lint_short_locations_and_sorted_legend {
  var row = finding.finding("acme/tool", "mdtool", "README.md", "missing title")
  row.line = 3
  assert lint.render([row], [], false) == ["acme/tool", "    README.md 3:1 mdtool missing title"]
  row.code = "M002"
  row.column = 4
  var other = row
  other.code = "M001"
  other.message = "bad link"
  assert lint.render([row, other, row], ["ignored acme/tool"], false) == [
    "acme/tool",
    "    README.md 3:4 M002",
    "    README.md 3:4 M001",
    "    README.md 3:4 M002",
    "M001: bad link",
    "M002: missing title",
    "ignored acme/tool",
  ]
}

test scoped_ignored_rules {
  assert lint.validate_ignored(
    "acme/tool",
    [
      "topics",
      "github-protection",
      "mdtool:M200",
      "audit-upgrades:npm:@acme/web",
      "audit-banned:direct:foo",
      "registry-sources:git:a/b",
      "rust-project:lockfile:app/Cargo.lock",
    ],
  ) is Ok(_)
  for invalid in ["unknown", "mdtool:M1", "audit-banned:foo", "audit-upgrades:foo:bar", "rust-project:lockfile:/bad"] {
    assert lint.validate_ignored("acme/tool", [invalid]) is Err(_)
  }
}
