##! Conventional Commit checks for batched open pull requests.

use conventional_commits
use fleet.github
use fleet.intent
use rule

test conventional_subjects_are_accepted {
  for title in [
    "fix(parser): handle empty input",
    "feat: add dark mode",
    "chore(repomod): enforce release and dist profiles",
    "docs: clarify the release contract",
    "refactor!: drop the legacy fallback",
    "test(ci): cover the new gate",
  ] {
    assert conventional_commits.subject_problem(title) == null, title
  }
}

test unconventional_subjects_are_rejected {
  for title in [
    "",
    "   ",
    "Vendor htmd and unify the stack",
    "WIP: things",
    "feat(): empty scope",
    "feat( ): blank scope",
    "feature: wrong type name",
    "FIX: shouting type",
    "fix missing colon",
    "fix: ",
    "fix: trailing period.",
  ] {
    assert conventional_commits.subject_problem(title) != null, title
  }
}

test messages_and_scope_follow_python_rules {
  assert conventional_commits.subject_problem("  ") == "PR title is empty; use a Conventional Commit subject like 'fix(scope): what changed'"
  assert conventional_commits.subject_problem("feature: hello") == "PR title type 'feature' is not conventional (use one of feat, fix, perf, refactor, docs, test, build, ci, chore, revert)"
  assert conventional_commits.subject_problem("feat( ): test") == "PR title scope '( )' must be a non-empty name"
  assert conventional_commits.subject_problem("fix: done.") == "PR title description must not end with a period"
  assert conventional_commits.subject_problem("fix: \u{a0}hello") != null
  assert conventional_commits.subject_problem("fix: café") == null
}

test warnings_drafts_and_sorting {
  let pulls = [
    conventional_commits.Pull(number: 9, title: "unfinished", url: "url9", draft: true),
    conventional_commits.Pull(
      number: 5,
      title: "fix: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
      url: "url5",
      draft: false,
    ),
    conventional_commits.Pull(number: 3, title: "messy title", url: "url3", draft: false),
    conventional_commits.Pull(number: 4, title: "fix: tidy", url: "url4", draft: false),
  ]
  let rows = conventional_commits.titles_findings("acme/demo", pulls, null)
  assert rows.len() == 2
  assert rows[0].message == "PR #3 url3: PR title 'messy title' is not a Conventional Commit subject (type[(scope)][!]: description with type in feat, fix, perf, refactor, docs, test, build, ci, chore, revert)"
  assert rows[0].severity == "error" and rows[0].kind == "violation"
  assert rows[1].message == "PR #5 url5: title exceeds 72 characters"
  assert rows[1].severity == "warning" and rows[1].kind == "violation"
}

test error_suppresses_partial_rows {
  let pulls = [conventional_commits.Pull(number: 3, title: "messy title", url: "url", draft: false)]
  let rows = conventional_commits.titles_findings(
    "acme/demo",
    pulls,
    "open pull request coverage is partial (first 20)",
  )
  assert rows.len() == 1 and rows[0].kind == "operational"
  assert rows[0].message == "cannot read open pull requests: open pull request coverage is partial (first 20)"
}

test adapter_uses_batched_rows_and_error [error] {
  let row: intent.Object = {number: 3, title: "messy title", url: "url", draft: false}
  let batch = github.Pulls(rows: {"acme/demo": [row]}, errors: {})
  let found = conventional_commits.from_batch("acme/demo", batch)?
  assert found.len() == 1 and found[0].kind == "violation"
  let partial = github.Pulls(rows: {"acme/demo": [row]}, errors: {"acme/demo": "partial"})
  let failure = conventional_commits.from_batch("acme/demo", partial)?
  assert failure.len() == 1 and failure[0].message == "cannot read open pull requests: partial"
  let absent = conventional_commits.from_batch("acme/missing", batch)?
  assert absent.len() == 1 and absent[0].message == "cannot read open pull requests: missing result"
}

test local_check_does_not_consult_remote [fs, net, process, env, time, error, io] {
  assert rule.check(
    "conventional-commits",
    p"/nonexistent",
    rule.Repo(name: "acme/demo", tags: ["tool"], private: false, ignored: []),
  )?.is_empty()
}

test python_unicode_whitespace_is_respected {
  assert conventional_commits.subject_problem("fix: \u{1c}hello") != null
  assert conventional_commits.subject_problem("\u{1c}fix: tidy\u{1f}") == null
  assert conventional_commits.subject_problem("feat(\u{1c}): text") == "PR title scope '(\\x1c)' must be a non-empty name"
}

test diagnostic_escapes_control_characters {
  let result = conventional_commits.subject_problem("bad\u{85}title")
  assert result != null and "bad\\x85title" in result
  let invisible = conventional_commits.subject_problem("bad\u{200b}title")
  assert invisible != null and "bad\\u200btitle" in invisible
}

test diagnostic_escapes_unicode_format_characters {
  let result = conventional_commits.subject_problem("bad᠎title")
  assert result != null and "bad\\u180etitle" in result
}
