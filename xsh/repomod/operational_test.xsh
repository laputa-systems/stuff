##! Native operational command policy tests.

use deps
use fix
use fleet.checkout
use fleet.github
use fleet.intent
use lint
use release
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
    packages.apk = ["python3-pip"]
    """
  let matches = tools.substitute(source, "Python3-Pip")?
  assert [item.producer for item in matches] == ["owned/z", "owned/a"]
  assert [item.matched for item in matches] == ["python3-pip", "python3-pip"]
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

test repo_integrity_reports_missing_git_metadata [fs, error] {
  let directory = fs.tempdir()?
  let rows = lint.check("acme/tool", directory.host_path()?, ["tool"], ["repo-integrity"])?
  assert rows.len() == 1
  assert rows[0].file == ".git"
  assert rows[0].kind == "violation"
}

test fix_refuses_read_only_rules {
  assert fix.select_fixers(["repo-integrity"]) is Err(_)
  assert fix.select_fixers([]) is Err(_)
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
