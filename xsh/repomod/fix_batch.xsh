##! Process selected fixers and publish a bounded fleet batch.
use casefold
use fix_publication as publication
use fix_push
use fix_repository as fixrepo
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use handoff_model as model
use rule
use selection

## One repository's report split into output streams, with its failure status.
export type Rendered = {stdout: Str, stderr: Str, failed: Bool}

type Job = {repository: rule.Repo, branch: Str, sha: Str}

enum PublicationState {
    Pushed,
    AutoMergeFailed,
    Held,
    PrFailed,
    Failed,
    Other,
}

pure publication_state(value: Str) -> PublicationState {
  match value {
    "pushed" => .Pushed
    "pr-automerge-failed" => .AutoMergeFailed
    "held" => .Held
    "pr-failed" => .PrFailed
    "failed" => .Failed
    else => .Other
  }
}

pure key(item: fixrepo.Outcome) -> Str { casefold.fold(item.repository) }

pure short(value: Str) -> Str { if value.count_chars() > 12 { value[..12] } else { value } }

pure lines(values: List[Str]) -> Str {
  if values.is_empty() { "" } else { ["    " + line for line in values].join("\n") + "\n" }
}

## Render one repository's results; an explicitly requested skipped repository fails.
export pure render_outcome(
  outcome: fixrepo.Outcome,
  canonical: Str?,
  explicit_selection: Bool,
  color: Bool = false,
) -> Rendered {
  var failed = false
  let output: List[Str] = collect {
    for retired in outcome.retired_branches { yield f"deleted stale fix branch {retired.branch}: {retired.reason}" }
    if let branch = outcome.branch { yield f"branch {branch}" }
    for commit in outcome.commits { yield f"committed {commit.rule} {short(commit.head)}" }
  }
  let errors: List[Str] = collect {
    for failure in outcome.failures {
      yield f"failed {failure.rule}: {failure.message}"
      failed = true
    }

    if let reason = outcome.skipped {
      yield f"skipped: {reason}"
      failed = failed or explicit_selection
    }

    if let recovery = outcome.recovery_ref {
      let directory = fix_push.shell_quote(canonical ?? "")
      let ref = fix_push.shell_quote(recovery)
      yield @[
        f"recover with git -C {directory} merge --ff-only {ref}",
        f"after verifying recovery, remove the ref with git -C {directory} update-ref -d {ref}",
      ]
      failed = true
    }

    if let recovery = outcome.recovery_worktree {
      let directory = fix_push.shell_quote(recovery)
      yield f"preserved recovery worktree {directory}; inspect with git -C {directory} status and git -C {directory} log --oneline"
      failed = true
    }

    if let error = outcome.cleanup_error {
      yield error
      failed = true
    }
  }
  let name = if color { "\u{1b}[36m" + outcome.repository + "\u{1b}[0m" } else { outcome.repository }
  let header = name + "\n"
  let stdout = if output.is_empty() { "" } else { header + lines(output) }
  let stderr = if errors.is_empty() { "" } else { (if output.is_empty() { header } else { "" }) + lines(errors) }
  Rendered(stdout:, stderr:, failed:)
}

## Render one publication outcome and its contribution to the batch status.
export pure render_publication(row: publication.ResultRow) -> Rendered {
  let prefix = row.repository + ": "
  let message = row.message ?? ""
  let state = publication_state(row.state)
  if state == .Pushed { return Rendered(stdout: prefix + "pushed; PR " + message + "\n", stderr: "", failed: false) }
  if state == .AutoMergeFailed {
    return Rendered(stdout: "", stderr: prefix + "pushed; PR " + message + "\n", failed: true)
  }

  if state == .Held { return Rendered(stdout: "", stderr: prefix + message + "\n", failed: true) }
  if state == .PrFailed {
    return Rendered(stdout: "", stderr: prefix + "pushed; PR failed: " + message + "\n", failed: true)
  }

  let suffix = if row.message == null { "" } else { ": " + message }
  Rendered(stdout: prefix + row.state + suffix + "\n", stderr: "", failed: state == .Failed)
}

pure metadata_failure(name: Str, remote: intent.Object?) -> fixrepo.Outcome {
  var message = "repository is archived or remote default branch is unavailable"
  if let value = remote {
    if let Ok(problem) = intent.field(value, "error").require(Str) {
      message = problem
    } else if intent.field(value, "sha") == null {
      message = "GitHub did not report the default branch commit"
    }
  }

  {...fixrepo.empty(name), failures: [fixrepo.Failure(rule: "metadata", message:)]}
}

pure job(repository: rule.Repo, remotes: intent.Object) -> Job? {
  guard let remote = remotes.get(repository.name) else { return null }
  guard let value = remote.require(intent.Object) else { return null }
  guard let branch = intent.field(value, "default_branch").require(Str) else { return null }
  guard let sha = intent.field(value, "sha").require(Str) else { return null }
  return null unless intent.field(value, "error") == null and intent.field(value, "archived") is false
  Job(repository:, branch:, sha:)
}

proc execute(
  data: intent.Object,
  item: Job,
  selected: List[Str],
  connection: github.Client,
  released: model.Handoff?,
) -> fixrepo.Outcome {
  let active = [id for id in selected if id not in item.repository.ignored]
  let attempt = fixrepo.fix_repository(data, item.repository, active, item.branch, item.sha, connection, released)
  if let Ok(outcome) = attempt { return outcome }
  if let Err(problem) = attempt {
    return {
      ...fixrepo.empty(item.repository.name),
      failures: [fixrepo.Failure(rule: "repository", message: problem.message)],
    }
  }

  fixrepo.empty(item.repository.name)
}

## Process eligible repositories, report results, and publish settled branches.
export proc run_batch(
  data: intent.Object,
  repositories: List[rule.Repo],
  selected: List[Str],
  remotes: intent.Object,
  workers: Int,
  auto_merge: Bool,
  cap: Int,
  connection: github.Client,
  explicit_selection: Bool,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  fail "--workers must be at least one" when workers < 1
  fail "the pull request cap must be between 1 and 8" unless cap >= 1 and cap <= 8
  let inventory = views.inventory(data)?
  let filters = selection.Filters(repos: [], owners: [], tags: [], rules: [], include_private: true)
  let names = selection.repositories(inventory, filters)?
  var jobs: List[Job] = []
  var outcomes: List[fixrepo.Outcome] = []
  for repository in repositories {
    if let item = job(repository, remotes) {
      jobs += [item]
    } else {
      let raw = intent.field(remotes, repository.name)
      let remote = if let Ok(value) = raw.require(intent.Object) { value } else { null }
      outcomes += [metadata_failure(repository.name, remote)]
    }
  }

  let limit = if workers < 16 { workers } else { 16 }
  let completed = jobs
    |> par-map(jobs: limit) { |item| execute(data, item, selected, connection, released) }
    |> collect()
  outcomes += completed
  let color = unix.isatty(fd: 1) and (e"TERM" ?? "") != "dumb" and (e"NO_COLOR" ?? "\0unset") == "\0unset" and (e"CLICOLOR" ?? "") != "0"
  var failed = false
  let branches: List[publication.Branch] = collect {
    for outcome in (outcomes |> sort-by(key) |> collect()) {
      var canonical = null
      if outcome.recovery_ref != null { canonical = f"{checkout.location(data, outcome.repository)?}" }
      let rendered = render_outcome(outcome, canonical, explicit_selection, color:)
      if rendered.stdout != "" { io.write_stdout(rendered.stdout) }
      if rendered.stderr != "" { io.write_stderr(rendered.stderr) }
      failed = failed or rendered.failed
      let matching = [item for item in jobs if item.repository.name == outcome.repository]
      if ! matching.is_empty() {
        if let candidate = publication.candidate(outcome, matching[0].branch) { yield candidate }
      }
    }
  }
  let published = publication.publish(data, names, branches, cap, connection, auto_merge)?
  for row in published {
    let rendered = render_publication(row)
    if rendered.stdout != "" { io.write_stdout(rendered.stdout) }
    if rendered.stderr != "" { io.write_stderr(rendered.stderr) }
    failed = failed or rendered.failed
  }

  Ok(if failed { 1 } else { 0 })
}
