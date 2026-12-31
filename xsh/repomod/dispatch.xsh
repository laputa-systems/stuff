##! Dispatch release workflows for the observed default branch and wait for their runs.

use fix
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.remote_status
use fleet.views
use handoff
use handoff_consumers
use handoff_mirror
use release
use selection
use status

const appear_timeout = 180000
const poll_interval = 15000
const escape = "\u{1b}"

## One repository's release as it moves from dispatch to a finished run. `remote_error` is the
## metadata failure, which a hand-off reports before it reads anything else.
export type Release = {
  repository: Str,
  state: Str,
  detail: Str,
  workflow: Str?,
  branch: Str?,
  sha: Str?,
  remote_error: Str?,
  run_id: Int?,
  run_url: Str?,
}

## The fields of a workflow run that decide a release's state.
export type Run = {id: Int, status: Str, conclusion: Str?, html_url: Str, head_sha: Str}

## Whether a release has reached a state no further request can change.
export pure finished(state: Str) -> Bool { ! (state in ["dispatched", "running"]) }

pure tag(target: Release) -> Str {
  f"release-{target.sha ?? ""}"
}

pure moved(target: Release, state: Str, detail: Str) -> Release {
  {...target, state: state, detail: detail}
}

pure observed(target: Release, seen: Run, state: Str, detail: Str) -> Release {
  {...target, state: state, detail: detail, run_id: seen.id, run_url: seen.html_url}
}

## The output line for one release.
export pure label(target: Release) -> Str {
  var line = f"{(target.state + "          ")[..10]} {target.repository}"
  if target.detail != "" {
    line = line + f"  {target.detail}"
  }

  let url = target.run_url ?? ""
  if url != "" {
    line = line + f"  {url}"
  }

  line
}

## Why a commit may not be released, or null when its CI passed.
export pure gate(problem: Str?, observed_sha: Str?, state: Str, sha: Str) -> Str? {
  return f"CI unavailable: {problem}" when problem != null
  return "CI result is not for the default branch tip" when observed_sha != sha
  return f"CI on {sha[..12]} is {state}" when state != "passed"
  null
}

## Whether a release observation is old enough for a selection that names no repository.
export pure stale(found: intent.Object) -> Bool {
  let state = intent.field(found, "state").require(Str) ?? ""
  let commits = intent.field(found, "commits_since").require(Int) ?? 0
  state in ["behind", "diverged"] and commits >= remote_status.release_stale_commits
}

## The release with an existing run of the tip: running when that run is still going or has
## succeeded. A run that did not succeed only leaves its link, and the tip is dispatched again.
export pure attached(target: Release, seen: Run) -> Release {
  guard seen.status == "completed" else {
    return observed(target, seen, "running", f"{tag(target)} {seen.status}")
  }

  if (seen.conclusion ?? "").lower() == "success" {
    return observed(target, seen, "running", f"{tag(target)} run completed")
  }

  {...target, run_id: seen.id, run_url: seen.html_url}
}

## A dispatched release after looking for its run: found, still absent, or absent for too long.
export pure appeared(target: Release, seen: Run?, expired: Bool) -> Release {
  return observed(target, seen, "running", f"{tag(target)} run {seen.id}") when seen != null
  return moved(target, "error", "dispatched but workflow run did not appear") when expired
  target
}

## A running release after reading its run.
export pure polled(target: Release, seen: Run) -> Release {
  let found = {...target, run_url: seen.html_url}
  return moved(found, "running", f"{tag(target)} {seen.status}") when seen.status != "completed"
  let conclusion = (seen.conclusion ?? "unknown").lower()
  return moved(found, "passed", tag(target)) when conclusion == "success"
  moved(found, "failed", f"{tag(target)} {conclusion}")
}

pure run_record(value: Any) -> Run? {
  let document = value.require(intent.Object) ?? {}
  let id = intent.field(document, "id").require(Int) ?? 0
  let status = intent.field(document, "status").require(Str) ?? ""
  let html_url = intent.field(document, "html_url").require(Str) ?? ""
  let head_sha = intent.field(document, "head_sha").require(Str) ?? ""
  return null when id == 0 or status == "" or html_url == "" or head_sha == ""
  let conclusion = if let Ok(found) = intent.field(document, "conclusion").require(Str) { found } else { null }
  Run(id:, status:, conclusion:, html_url:, head_sha:)
}

proc answer(connection: github.Client, route: Str) -> Result[github.Response, Error] {
  let answers = github.exchange(connection, [github.Call(path: route, query: null)])?
  Ok(answers[0])
}

proc tag_exists(connection: github.Client, target: Release) -> Result[Bool, Error] {
  let found = answer(connection, f"repos/{target.repository}/releases/tags/{tag(target)}")?
  return Ok(true) when found.status >= 200 and found.status < 300
  return Ok(false) when found.status == 404
  fail found.error ?? "GitHub did not answer the release tag read"
}

pure workflow_route(target: Release) -> Str {
  f"repos/{target.repository}/actions/workflows/{remote_status.quote(target.workflow ?? "")}"
}

# The newest manual run of the tip, or null when GitHub lists none.
proc find_run(connection: github.Client, target: Release) -> Result[Run?, Error] {
  let branch = remote_status.quote(target.branch ?? "")
  let query = f"per_page=15&branch={branch}&event=workflow_dispatch"
  let listed = answer(connection, f"{workflow_route(target)}/runs?{query}")?
  if listed.error != null {
    fail listed.error
  }

  let invalid = f"GitHub returned invalid {target.workflow ?? ""} runs for {target.repository}"
  let document = listed.value.require(intent.Object) ?? {}
  guard let rows = intent.field(document, "workflow_runs").require(List[Any]) else { fail invalid }
  var found: Run? = null
  for row in rows {
    let seen = run_record(row)
    fail invalid when seen == null
    if found == null and seen.head_sha == target.sha {
      found = seen
    }
  }

  Ok(found)
}

# A refused or unanswered dispatch is not retried: GitHub may already have accepted it.
proc dispatch_workflow(connection: github.Client, target: Release) -> Result[Str?, Error] {
  let route = f"{workflow_route(target)}/dispatches"
  let body: intent.Object = {ref: target.branch ?? ""}
  let reply = github.send(connection, "POST", route, body)?
  return Ok(null) when reply.problem == null
  return Ok(f"GitHub POST {route}: request failed") when reply.status == 0
  Ok(reply.problem.replace("GitHub HTTP ", with: f"GitHub POST {route}: HTTP "))
}

proc ci_gate(connection: github.Client, target: Release, fork: Bool, remote: intent.Object) -> Result[Str?, Error] {
  var remotes: intent.Object = {}
  remotes = remotes.set(target.repository, remote)
  var forks: Set[Str] = set.empty()
  if fork {
    forks = forks.add(target.repository)
  }

  let now = time.now() * 1000000
  let results = remote_status.live_ci(connection, [target.repository], forks, remotes, true, now)?
  let ci = results.get(target.repository)?
  Ok(gate(ci.error, ci.sha, ci.state, target.sha ?? ""))
}

# Take one repository as far as a dispatched, running or finished release.
## Consumer restrictions and publication choices for a producer release.
export type Propagation = {consumers: List[Str], workers: Int, mirror: Bool, auto_merge: Bool}

## A producer without a release workflow still needs current passing checks.
export pure handoff_blocker(target: Release, ci: Str?) -> Str? {
  if target.remote_error != null or (target.sha ?? "") == "" {
    return "hand-off skipped: default branch HEAD unavailable"
  }

  return null when target.state in ["passed", "exists"]
  if target.state == "skipped" and target.workflow == null {
    if let problem = ci { return f"hand-off blocked: {problem}" }
    return null
  }

  f"hand-off skipped: release {target.state}"
}

proc propagate_release(
  data: intent.Object,
  target: Release,
  fork: Bool,
  remote: intent.Object,
  options: Propagation,
  connection: github.Client,
) -> Result[Bool, Error] {
  let ci = if target.state == "skipped" and target.workflow == null and target.remote_error == null and target.sha != null {
    ci_gate(connection, target, fork, remote)?
  } else {
    null
  }
  if let reason = handoff_blocker(target, ci) {
    io.write_stderr(f"{target.repository}: {reason}\n")
    return Ok(true)
  }

  guard let revision = target.sha else { fail "missing producer revision" }
  let prepared = handoff_consumers.prepare(
    data,
    target.repository,
    revision,
    options.consumers,
    options.workers,
    connection,
  )?
  guard let resolved = prepared.resolved else { return Ok(prepared.failed) }
  let mirror_failed = handoff_mirror.serve_crates(resolved, options.mirror)?
  let result = fix.repair(
    data,
    prepared.repositories,
    [handoff.id],
    options.workers,
    false,
    options.auto_merge,
    true,
    8,
    connection,
    resolved,
  )?
  Ok(prepared.failed or mirror_failed or result != 0)
}

## Attach to the tip's existing run or dispatch one. A failed lookup dispatches nothing, because a
## run may already be going.
export proc dispatch_tip(connection: github.Client, target: Release) [net, time, error] -> Result[Release, Error] {
  guard let seen = find_run(connection, target) else { |failure|
    return Ok(moved(target, "error", failure.message))
  }
  let current = if seen != null { attached(target, seen) } else { target }
  return Ok(current) when current.state == "running"
  let refused = dispatch_workflow(connection, current)?
  return Ok(moved(current, "error", refused)) when refused != null
  Ok(moved(current, "dispatched", f"{tag(current)} on {current.branch ?? ""}"))
}

proc start(
  data: intent.Object,
  connection: github.Client,
  name: Str,
  fork: Bool,
  remote: intent.Object,
) -> Result[Release, Error] {
  let branch = if let Ok(found) = intent.field(remote, "default_branch").require(Str) { found } else { null }
  let sha = if let Ok(found) = intent.field(remote, "sha").require(Str) { found } else { null }
  let problem = if let Ok(found) = intent.field(remote, "error").require(Str) { found } else { null }
  let initial = Release(
    repository: name,
    state: "skipped",
    detail: "no dispatchable release workflow",
    workflow: null,
    branch:,
    sha:,
    remote_error: problem,
    run_id: null,
    run_url: null,
  )
  let located = checkout.location(data, name)
  guard let directory = located else { return Ok(initial) }
  let workflow = release.workflow(directory)
  return Ok(initial) when workflow == null
  let target = {...initial, workflow: workflow}
  let reason = problem ?? ""
  if reason != "" or (branch ?? "") == "" or (sha ?? "") == "" {
    let detail = if reason == "" { "default branch HEAD unavailable" } else { reason }
    return Ok(moved(target, "error", detail))
  }

  let blocked = ci_gate(connection, target, fork, remote)?
  return Ok(moved(target, "blocked", blocked)) when blocked != null

  let exists = tag_exists(connection, target)
  if let Err(failure) = exists {
    return Ok(moved(target, "error", failure.message))
  }

  return Ok(moved(target, "exists", tag(target))) when exists

  dispatch_tip(connection, target)
}

# One request's worth of progress for an unfinished release.
proc advance(connection: github.Client, target: Release, deadline: Int) -> Result[Release, Error] {
  if target.state == "dispatched" {
    let found = find_run(connection, target)
    if let Err(failure) = found {
      return Ok(moved(target, "error", failure.message))
    }

    return Ok(appeared(target, found?, time.now() >= deadline))
  }

  return Ok(target) unless target.state == "running"
  return Ok(moved(target, "error", "missing workflow run id")) when target.run_id == null
  let read = answer(connection, f"repos/{target.repository}/actions/runs/{target.run_id}")?
  return Ok(moved(target, "error", read.error)) when read.error != null

  let seen = run_record(read.value)
  let invalid = f"GitHub returned an invalid workflow run for {target.repository}"
  return Ok(moved(target, "error", invalid)) when seen == null
  Ok(polled(target, seen))
}

pure color(state: Str) -> Str {
  if state in ["exists", "passed"] {
    "32"
  } else if state in ["running", "dispatched"] {
    "33"
  } else if state in ["failed", "error", "blocked"] {
    "31"
  } else {
    "90"
  }
}

# Redraw over the previous lines on a terminal; append on anything else.
proc render(targets: List[Release], previous: Int, terminal: Bool, colored: Bool) [io] -> Int {
  var lead = if terminal and previous > 0 { f"{escape}[{previous}A" } else { "" }
  for target in targets {
    let line = if colored { f"{escape}[{color(target.state)}m{label(target)}{escape}[0m" } else { label(target) }
    if terminal {
      print f"{lead}\r{escape}[K{line}"
    } else {
      print $line
    }

    lead = ""
  }

  targets.len()
}

## Dispatch the selected releases, wait for every run, and write their outcomes to `outcomes`
## when it is not empty. Naming no repository or tag selects only releases that have fallen behind.
export proc run_dispatch(
  data: intent.Object,
  filters: selection.Filters,
  outcomes: Str,
  propagation: Propagation?,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let inventory = views.inventory(data)?
  var names = selection.tiered(inventory, selection.repositories(inventory, filters)?, .Maintenance, ! filters.repos.is_empty())?
  if let options = propagation {
    let _ = selection.repositories(
      inventory,
      selection.Filters(repos: options.consumers, owners: [], tags: [], rules: [], include_private: true),
    )?
  }

  let connection = github.client()
  let remotes = github.metadata(names, connection)?
  if filters.repos.is_empty() and filters.tags.is_empty() {
    let now = time.now() * 1000000
    let releases = remote_status.live_releases(connection, names, remotes, false, now)?
    let total = names.len()
    names = [name for name in names if stale(releases.get(name)?)]
    let threshold = remote_status.release_stale_commits
    io.write_stderr(
      f"release: {names.len()} of {total} repositories have a release at least {threshold} commits behind\n",
    )
  }

  var targets: List[Release] = []
  for name in names {
    let fork = "fork" in intent.field(inventory.get(name)?, "tags").require(List[Str])?
    let target = start(data, connection, name, fork, intent.object_at(remotes, name)?)?
    targets = [@targets, target]
  }

  let terminal = unix.isatty(fd: 1) and (e"NO_COLOR" ?? "\0unset") == "\0unset"
  let colored = status.color_enabled()
  var rendered = render(targets, 0, terminal, colored)
  var deadlines: Map[Str, Int] = {}
  for target in targets {
    if target.state == "dispatched" {
      deadlines = deadlines.set(target.repository, time.now() + appear_timeout)
    }
  }

  while ! [target for target in targets if ! finished(target.state)].is_empty() {
    var changed = false
    var next: List[Release] = []
    for target in targets {
      var current = target
      if ! finished(target.state) {
        current = advance(connection, target, deadlines.get(target.repository) ?? 0)?
        changed = changed or current.state != target.state or current.detail != target.detail
      }

      next = [@next, current]
    }

    targets = next
    if changed {
      rendered = render(targets, rendered, terminal, colored)
    }

    if ! [target for target in targets if ! finished(target.state)].is_empty() {
      time.sleep(time.millis(poll_interval))
    }
  }

  let passed = [row for row in targets if row.state in ["exists", "passed"]].len()
  let failed = [row for row in targets if row.state in ["failed", "error", "blocked"]].len()
  let skipped = [row for row in targets if row.state == "skipped"].len()
  print f"summary: ok {passed}; failed {failed}; skipped {skipped}"
  if outcomes != "" {
    fp"{outcomes}".write_atomic(codec.encode("json", targets)?)
  }

  var unsuccessful = failed != 0
  if let options = propagation {
    for target in targets {
      let fork = "fork" in intent.field(inventory.get(target.repository)?, "tags").require(List[Str])?
      let problem = propagate_release(
        data,
        target,
        fork,
        intent.object_at(remotes, target.repository)?,
        options,
        connection,
      )?
      unsuccessful = unsuccessful or problem
    }
  }

  Ok(if unsuccessful { 1 } else { 0 })
}
