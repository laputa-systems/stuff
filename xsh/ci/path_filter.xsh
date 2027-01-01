##! Maps the paths a change touches to the CI job groups that must run.
##!
##!     sh fleet/xsh xsh/ci/path_filter.xsh -- paths TABLE PATH...
##!     sh fleet/xsh xsh/ci/path_filter.xsh -- ci TABLE REPOSITORY WORKFLOW
##!     sh fleet/xsh xsh/ci/path_filter.xsh -- release TABLE REPOSITORY WORKFLOW BRANCH SHA
##!     [SKIPPED_OK=true] sh fleet/xsh xsh/ci/path_filter.xsh -- aggregate JOB=RESULT...
##!
##! TABLE is the one checked-in table (.github/ci-changed-paths.txt). Each mapping mode
##! prints one `GROUP=true` or `GROUP=false` line per group the table declares, ready
##! for $GITHUB_OUTPUT.
##!
##! `ci` diffs a pull request's merge commit against its first parent, the base
##! branch tip it was merged into, which is the change since the merge base. A push is
##! diffed against the tip it replaced ($CHANGES_BEFORE, the event's `before`) when
##! that tip is its first parent, which is how a merged pull request or a single
##! commit lands, and WORKFLOW's push run on that tip passed. A filtered push
##! therefore reports green only on top of a green tip, so it cannot hide a red main.
##! Any other event, a push to a tag, a push of several commits or a force-push, a
##! tip whose run failed, is still running or cannot be looked up, a failed diff and a
##! path no rule names all turn every group on: a filter that cannot tell what
##! changed runs everything. The lookup needs `gh` and GH_TOKEN with actions: read.
##!
##! `aggregate` reduces the `needs.JOB.result` of each job a required check waits for
##! to one verdict. A job passes when it succeeded, or when it was skipped and the
##! caller says the path filter skipped it (SKIPPED_OK=true, set from the filter's own
##! output). Failure, cancellation, a skip the filter did not ask for, an empty result
##! and a list with no jobs all fail the check.

## A workflow run as GitHub lists it.
export type RunRow = {path: Str, status: Str, conclusion: Str?, run_number: Int, run_attempt: Int}

## One page of GitHub's run listing.
export type RunPage = {total_count: Int, workflow_runs: List[RunRow]}

## What a table rule does to the groups.
export enum Effect { EveryGroup, NoGroup, NamedGroups(List[Str]) }

## A path pattern and its effect. A pattern is a glob in which only `*` is special
## and it also crosses `/`.
export type Rule = {pattern: Str, effect: Effect}

## The declared groups and the rules, in file order.
export type Table = {groups: List[Str], rules: List[Rule]}

## A table that cannot be read: each variant names the line that is wrong.
export error TableError =
  NoGroups |
  GroupsAfterRules(line: Int) |
  BadGroups(line: Int) |
  BadRule(line: Int, text: Str) |
  UnsupportedGlob(line: Int, pattern: Str) |
  UndeclaredGroup(line: Int, group: Str)

## The event that started the run, as far as the filter tells them apart.
export enum Event { PullRequestEvent, PushEvent, OtherEvent(Str) }

## Where a pushed ref points.
export enum RefKind { Branch, Elsewhere(Str) }

## Why every group runs.
export enum Reason {
    NotAMergeCommit,
    NotABranchUpdate(Str),
    NotOnTheReplacedTip,
    NoParent,
    NoBase(Str),
    TipNotPassed(Str),
    LookupFailed(Str),
    DiffFailed(Str),
}

## What a run is diffed against: its first parent, a pushed tip once that tip's
## run is known to have passed, or nothing, which runs everything.
export enum Plan { RunAll(Reason), BaseOfMerge, PushedOnto(Str) }

## What the mapping is taken from: the paths that differ from a revision, or
## every group on.
export enum Basis { RunAllGroups(Reason), Since(Str) }

## Whether a run finished with success; nothing else counts.
export enum Outcome { Passed, NotPassed }

## Reads GitHub's status and conclusion of a run.
export pure outcome(status: Str, conclusion: Str?) -> Outcome {
  match [status, conclusion ?? ""] {
    ["completed", "success"] => Passed
    else => NotPassed
  }
}

## A workflow run of the lookup, newest by number and attempt.
export type Run = {path: Str, outcome: Outcome, number: Int, attempt: Int}

## What a job reported to the check that waits for it.
export enum JobResult { Succeeded, Skipped, Unfinished(Str) }

## One job a check waits for.
export type Job = {name: Str, result: JobResult}

## An aggregate entry that is not `JOB=RESULT`.
export error JobError = Malformed(entry: Str)

## The command line.
export enum Action {
    Paths(Str, List[Str]),
    Ci(Str, Str, Str),
    Release(Str, Str, Str, Str, Str),
    Aggregate(List[Str]),
}

## Whether `path` matches `pattern`, where each `*` stands for any run of characters,
## `/` included.
export pure glob_matches(pattern: Str, path: Str) -> Bool {
  let pieces = pattern.split("*")
  return path == pattern when pieces.len() == 1
  let first = pieces[0]
  let last = pieces[-1]
  return false when ! path.starts_with(first) or ! path.ends_with(last)
  let end = path.byte_len() - last.byte_len()
  var at = first.byte_len()
  return false when end < at
  for middle in pieces[1..pieces.len() - 1] {
    guard let found = path.find(middle, start: at) else { return false }
    at = found + middle.byte_len()
    return false when at > end
  }

  true
}

pure effect_of(word: Str, groups: List[Str], line: Int) -> Result[Effect, Error] {
  return EveryGroup when word == "*"
  return NoGroup when word == "-"
  let named = word.split(",")
  for group in named {
    return Err(TableError.UndeclaredGroup(line:, group:)) when group not in groups
  }

  NamedGroups(named)
}

## Reads the table: `@groups NAME...` once, before the rules, then one `PATTERN GROUPS`
## rule per line, where GROUPS is `*` for every group, `-` for none or a
## comma-separated list. `#` starts a comment. A malformed rule, an undeclared group
## and a table without groups are errors.
export pure parse_table(text: Str) -> Result[Table, Error] {
  var groups = []
  var rules = []
  var line = 0
  for raw in text.lines() {
    line += 1
    let words = raw.split("#")[0].fields()
    continue when words.is_empty()
    if words[0] == "@groups" {
      return Err(TableError.BadGroups(line:)) when ! groups.is_empty() or words.len() == 1
      groups = words[1..]
      continue
    }

    return Err(TableError.GroupsAfterRules(line:)) when groups.is_empty()
    return Err(TableError.BadRule(line:, text: words.join(" "))) when words.len() != 2
    return Err(TableError.UnsupportedGlob(line:, pattern: words[0])) when "?" in words[0] or "[" in words[0]
    rules += [Rule(words[0], effect_of(words[1], groups, line)?)]
  }

  return Err(TableError.NoGroups("the table declares no @groups")) when groups.is_empty()
  Table(groups:, rules:)
}

## The groups one path touches: those of the first rule that matches it, and every
## group when no rule names it.
export pure groups_of(table: Table, path: Str) -> List[Str] {
  for rule in table.rules {
    continue when ! glob_matches(rule.pattern, path)
    return match rule.effect {
      EveryGroup => table.groups,
      NoGroup => [],
      NamedGroups(named) => named,
    }
  }

  table.groups
}

## One `GROUP=true|false` line per declared group: true for each group some path
## touches.
export pure report(table: Table, paths: List[Str]) -> List[Str] {
  var hit = []
  for path in paths {
    for group in groups_of(table, path) {
      hit += [group] when group not in hit
    }
  }

  [f"{group}={group in hit}" for group in table.groups]
}

## The report in which every group runs.
export pure everything(table: Table) -> List[Str] {
  [f"{group}=true" for group in table.groups]
}

## Returns whether only the catalog's campaign table changed.
export pure campaign_only(before: Str, after: Str) -> Result[Bool, Error] {
  let old = toml.decode(before)?.require(Map[Any])?
  let new = toml.decode(after)?.require(Map[Any])?
  return false when "campaigns" not in old or "campaigns" not in new
  let _ = old.get("campaigns")?.require(Map[Any])?
  let _ = new.get("campaigns")?.require(Map[Any])?
  json.encode(old.remove("campaigns"))? == json.encode(new.remove("campaigns"))?
}

## Reads GitHub's event name.
export pure event_of(name: Str) -> Event {
  match name {
    "pull_request" => PullRequestEvent
    "push" => PushEvent
    else => OtherEvent(name)
  }
}

## Reads a pushed ref.
export pure ref_kind(ref: Str) -> RefKind {
  if ref.starts_with("refs/heads/") { Branch } else { Elsewhere(ref) }
}

## What a run is diffed against. `merged` says the checked-out commit has a second
## parent; `parent` is its first parent, if any; `before` is the commit a push
## replaced.
export pure plan(event: Event, ref: RefKind, before: Str, merged: Bool, parent: Str?) -> Plan {
  match event {
    PullRequestEvent => if merged { BaseOfMerge } else { RunAll(NotAMergeCommit) }
    OtherEvent(name) => RunAll(NoBase(name))
    PushEvent => {
      match ref {
        Elsewhere(name) => RunAll(NotABranchUpdate(name))
        Branch => {
          guard let tip = parent else { return RunAll(NoParent) }
          if tip == before { PushedOnto(tip) } else { RunAll(NotOnTheReplacedTip) }
        }
      }
    }
  }
}

## A run as the lookup reads it.
export pure run_of(row: RunRow) -> Run {
  {path: row.path, outcome: outcome(row.status, row.conclusion), number: row.run_number, attempt: row.run_attempt}
}

## Whether the newest run of the workflow among `runs` finished with success.
export pure newest_passed(runs: List[Run], workflow: Str) -> Bool {
  var newest: Run? = null
  for found in runs {
    continue when found.path != workflow
    if let current = newest {
      continue when found.number < current.number
      continue when found.number == current.number and found.attempt < current.attempt
    }

    newest = found
  }

  guard let latest = newest else { return false }
  latest.outcome == Passed
}

## Reads GitHub's result of a job.
export pure job_result(text: Str) -> JobResult {
  match text {
    "success" => Succeeded
    "skipped" => Skipped
    else => Unfinished(text)
  }
}

## Reads one `JOB=RESULT` entry.
export pure parse_job(entry: Str) -> Result[Job, Error] {
  guard let at = entry.find("=") else { return Err(JobError.Malformed(entry:)) }
  return Err(JobError.Malformed(entry:)) when at == 0
  Job(entry.byte_slice(0, at), job_result(entry.byte_slice(at + 1)))
}

## The jobs that fail the check, one line each: failed, cancelled, without a result,
## or skipped when the filter did not ask for it. An empty list of jobs fails too.
export pure problems(jobs: List[Job], skipped_ok: Bool) -> List[Str] {
  return ["no jobs to wait for"] when jobs.is_empty()
  collect {
    for job in jobs {
      match job.result {
        Succeeded => {}
        Skipped => yield f"{job.name} was skipped, but the filter did not skip it" when ! skipped_ok or job.name in ["changes", "fleet-policy"]
        Unfinished(text) => yield if text == "" { f"{job.name} has no result" } else { f"{job.name} {text}" }
      }
    }
  }
}

## Describes why every group runs.
export pure describe(reason: Reason) -> Str {
  match reason {
    NotAMergeCommit => "the pull request checkout is not a merge commit"
    NotABranchUpdate(name) => f"a push to {name} is not a branch update"
    NotOnTheReplacedTip => "the push does not land on the tip it replaced"
    NoParent => "the pushed commit has no parent"
    NoBase(event) => f"a {event} event has no base to diff"
    TipNotPassed(workflow) => f"{workflow} has no passing push run on the tip it replaced"
    LookupFailed(message) => f"cannot look up the tip's run: {message}"
    DiffFailed(message) => f"cannot list the changed paths: {message}"
  }
}

## Reads the command line.
export pure command(arguments: List[Str]) -> Result[Action, Error] {
  guard ! arguments.is_empty() else { fail "expected paths, ci, release or aggregate" }
  let rest = arguments[1..]
  match arguments[0] {
    "paths" if ! rest.is_empty() => Paths(rest[0], rest[1..])
    "ci" if rest.len() == 3 => Ci(rest[0], rest[1], rest[2])
    "release" if rest.len() == 5 => Release(rest[0], rest[1], rest[2], rest[3], rest[4])
    "aggregate" if ! rest.is_empty() => Aggregate(rest)
    else => fail "expected paths TABLE PATH..., ci TABLE REPOSITORY WORKFLOW, release TABLE REPOSITORY WORKFLOW BRANCH SHA or aggregate JOB=RESULT..."
  }
}

proc load(path: Str) -> Result[Table, Error] {
  parse_table(fp"{path}".read_text()?)
}

proc git(...arguments: List[Str]) -> Result[Str] {
  let response = run.capture --text git -c core.quotepath=off @arguments
  guard response.status.ok else { fail f"git {arguments.join(" ")} failed: {response.stderr.trim()}" }
  response.stdout.trim()
}

proc api(path: Str) -> Result[Str] {
  let response = run.capture --text gh api --method GET $path
  guard response.status.ok else { fail f"cannot query {path}: {response.stderr.trim()}" }
  response.stdout
}

# Whether the workflow's push run on the commit passed.
proc passed_on(repository: Str, workflow: Str, commit: Str) -> Result[Bool, Error] {
  let page = json.decode(api(f"repos/{repository}/actions/runs?head_sha={commit}&event=push&per_page=100")?)?.require(RunPage)?
  guard page.total_count == page.workflow_runs.len() else { fail f"incomplete run list for {commit}" }
  newest_passed([run_of(row) for row in page.workflow_runs], workflow)
}

# The first parent of the checked-out commit, if it has one.
proc first_parent() [process, error] -> Str? {
  let parent = try run.capture --text git rev-parse --verify --quiet "HEAD^1"
  if let Ok(found) = parent { found.stdout.trim() } else { null }
}

proc basis(repository: Str, workflow: Str) -> Basis {
  let merged = try run.capture --text git rev-parse --verify --quiet "HEAD^2"
  let event = event_of(e"GITHUB_EVENT_NAME" ?? "")
  let ref = ref_kind(e"GITHUB_REF" ?? "")
  let parent = first_parent()
  if event == PullRequestEvent and parent != (e"CHANGES_BASE" ?? "") {
    return RunAllGroups(NotOnTheReplacedTip)
  }
  match plan(event, ref, e"CHANGES_BEFORE" ?? "", merged is Ok(_), parent) {
    RunAll(reason) => RunAllGroups(reason)
    BaseOfMerge => Since("HEAD^1")
    PushedOnto(tip) => {
      match passed_on(repository, workflow, tip) {
        Ok(passed) => if passed { Since(tip) } else { RunAllGroups(TipNotPassed(workflow)) }
        Err(failure) => RunAllGroups(LookupFailed(failure.message))
      }
    }
  }
}

proc print_lines(lines: List[Str]) [io] {
  for line in lines {
    print $line
  }
}

# A move is listed under both of its paths, so a file moved out of a covered
# directory still counts.
proc changed(base: Str, head: Str) -> Result[List[Str]] {
  let result = run.capture --text git diff --name-only -z --no-renames $base $head
  guard result.status.ok and result.stdout.ends_with("\0") else { fail "incomplete or empty diff" }
  [path for path in result.stdout.split("\0") if path != ""]
}

type PushRun = {
  id: Int, path: Str, event: Str, head_sha: Str, head_branch: Str?, status: Str,
  conclusion: Str?, run_number: Int, run_attempt: Int,
}
type PushPage = {total_count: Int, workflow_runs: List[PushRun]}
type ProofJob = {name: Str, run_id: Int, run_attempt: Int, head_sha: Str, status: Str, conclusion: Str?}
type JobPage = {total_count: Int, jobs: List[ProofJob]}

enum ReleaseCheck: Str {
  Gate = "gate", ChangeSet = "changes", FleetPolicy = "fleet-policy", FleetTests = "fleet-tests",
  PythonFree = "python-free (ubuntu-26.04)", PythonFreeArm = "python-free (ubuntu-26.04-arm)",
  RustBuild = "rust (ubuntu-26.04)",
  EcosystemSmoke = "ecosystem-smoke (ubuntu-26.04)", EcosystemSmokeArm = "ecosystem-smoke (ubuntu-26.04-arm)",
  NativeWheels = "mypypi-linux-native (ubuntu-26.04)", NativeWheelsArm = "mypypi-linux-native (ubuntu-26.04-arm)",
  DynamicMusl = "dynamic-musl (ubuntu-26.04)", DynamicMuslArm = "dynamic-musl (ubuntu-26.04-arm)",
  PipelineIndependence = "pipeline-independence", WorkerRuntime = "worker-runtime",
}
type NamedCheck = {name: ReleaseCheck, job: ProofJob}

proc prove_product(repository: Str, workflow: Str, branch: Str, commit: Str, build: Bool) {
  let route = f"repos/{repository}/actions/runs"
  let page = json.decode(api(f"{route}?head_sha={commit}&event=push&per_page=100")?)?.require(PushPage)?
  fail "incomplete push history" unless page.total_count == page.workflow_runs.len()
  var latest: PushRun? = null
  for row in page.workflow_runs {
    fail "mismatched push evidence" unless row.head_sha == commit and event_of(row.event) == .PushEvent
    continue unless row.path == workflow and row.head_branch == branch
    fail "invalid run identity" unless row.id > 0 and row.run_number > 0 and row.run_attempt > 0
    if let known = latest {
      continue when row.run_number < known.run_number or (row.run_number == known.run_number and row.run_attempt < known.run_attempt)
      fail "ambiguous run identity" when row.run_number == known.run_number and row.run_attempt == known.run_attempt
    }
    latest = row
  }
  guard let proof = latest else { fail f"missing {workflow} push on {branch} at {commit}" }
  fail f"product push did not pass at {commit}" unless outcome(proof.status, proof.conclusion) == .Passed
  let jobs = json.decode(api(f"{route}/{proof.id}/attempts/{proof.run_attempt}/jobs?per_page=100")?)?.require(JobPage)?
  fail "incomplete job history" unless jobs.total_count == jobs.jobs.len()
  let checks: List[NamedCheck] = collect {
    for job in jobs.jobs {
      guard let name = job.name.require(ReleaseCheck) else { continue }
      yield {name, job}
    }
  }
  let full = [item for item in checks if item.name == .RustBuild and outcome(item.job.status, item.job.conclusion) == .Passed]
  let required: List[ReleaseCheck] = [.Gate, .ChangeSet, .FleetPolicy, .PythonFree, .PythonFreeArm]
  let product: List[ReleaseCheck] = if build or ! full.is_empty() {
    [.RustBuild, .EcosystemSmoke, .EcosystemSmokeArm, .NativeWheels, .NativeWheelsArm,
      .DynamicMusl, .DynamicMuslArm, .PipelineIndependence, .WorkerRuntime]
  } else { [.FleetTests] }
  for name in [@required, @product] {
    let matches = [item.job for item in checks if item.name == name]
    fail f"missing or ambiguous {name} at {commit}" unless matches.len() == 1
    let job = matches[0]
    fail f"unqualified {name} at {commit}" unless job.head_sha == commit and job.run_id == proof.id
      and job.run_attempt == proof.run_attempt and outcome(job.status, job.conclusion) == .Passed
  }
  print f"verified {workflow} run {proof.id} attempt {proof.run_attempt} at {commit}"
}

proc release(table: Table, repository: Str, workflow: Str, branch: Str, sha: Str) {
  fail "release checkout does not match requested SHA" unless git("rev-parse", "HEAD")? == sha
  var tip = sha
  loop {
    let parent = git("rev-parse", "--verify", f"{tip}^1")?
    let groups = mapped_paths(parent, tip, changed(parent, tip)?)? |> report(table, _)
    if "build=true" in groups or "fleet=true" in groups {
      prove_product(repository, workflow, branch, tip, "build=true" in groups)
      return
    }
    tip = parent
  }
}

proc mapped_paths(base: Str, head: Str, paths: List[Str]) -> Result[List[Str]] {
  fail "empty diff" when paths.is_empty()
  return paths when "fleet/catalog.toml" not in paths
  let before = git("show", f"{base}:fleet/catalog.toml")?
  let after = git("show", f"{head}:fleet/catalog.toml")?
  if campaign_only(before, after) { [p for p in paths if p != "fleet/catalog.toml"] } else { paths }
}

proc mapping(table: Table, source: Basis) {
  match source {
    Since(base) => {
      match changed(base, "HEAD") {
        Ok(paths) => {
          match mapped_paths(base, "HEAD", paths) {
            Ok(mapped) => print_lines(report(table, mapped))
            Err(failure) => {
              eprint f"ci_changes: {describe(DiffFailed(failure.message))}; running everything"
              print_lines(everything(table))
            }
          }
        }
        Err(failure) => {
          eprint f"ci_changes: {describe(DiffFailed(failure.message))}; running everything"
          print_lines(everything(table))
        }
      }
    }
    RunAllGroups(reason) => {
      eprint f"ci_changes: {describe(reason)}; running everything"
      print_lines(everything(table))
    }
  }
}

proc main(...arguments: List[Str]) [fs, process, env, error, io] {
  match command(arguments)? {
    Paths(path, paths) => print_lines(report(load(path)?, paths))
    Ci(path, repository, workflow) => mapping(load(path)?, basis(repository, workflow))
    Release(path, repository, workflow, branch, sha) => release(load(path)?, repository, workflow, branch, sha)
    Aggregate(entries) => {
      let jobs = [parse_job(entry)? for entry in entries]
      let found = problems(jobs, (e"SKIPPED_OK" ?? "") == "true")
      for problem in found {
        eprint f"not ok: {problem}"
      }

      exit 1 when ! found.is_empty()
    }
  }
}
