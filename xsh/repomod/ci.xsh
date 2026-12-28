##! Measure and compare fleet CI timing data.

use fleet.github
use fleet.intent

# The job that ends the wait when a workflow has one. Jobs that finish after it are optional.
const VERDICT_JOB = "ci result"

## The metrics for one repository in a public snapshot.
export type SnapshotRepository = {sufficient: Bool, p90: Float?, flake_rate: Float?, queue_p90: Float?}

## The reason a repository cannot be compared.
export enum Skip {
    AbsentBaseline,
    AbsentCurrent,
    InsufficientBaseline,
    MissingBaselineP90,
    InsufficientCurrent,
    MissingCurrentP90,
}

## A comparison of one repository's metrics.
export type CheckRow = {
  repository: Str,
  baseline: SnapshotRepository?,
  current: SnapshotRepository?,
  skip: Skip?,
  delta: Float?,
  flake: Bool,
  failed: Bool,
  queue_delta: Float?,
  queueing: Bool,
}

pure number(value: Any) -> Result[Float?, Error] {
  return Ok(null) when value == null
  if let Ok(n) = value.require(Float) { return Ok(n) }
  if let Ok(n) = value.require(Int) { return Ok(n.float()) }
  fail "expected a number or null"
}

## Load and validate a schema 3 CI snapshot.
export proc load_snapshot(source: Path) -> Result[Map[Str, SnapshotRepository], Error] {
  let document = codec.decode("json", source.read_text()?)?.require(intent.Object)?
  fail f"{source}: not a CI snapshot (expected schema 3)" unless intent.field(document, "schema") is 3
  guard let entries = intent.field(document, "repositories").require(intent.Object) else {
    fail f"{source}: CI snapshot has no repositories table"
  }
  var result: Map[Str, SnapshotRepository] = {}
  for {key: name, value: raw} in entries {
    guard let entry = raw.require(intent.Object) else { fail f"{source}: malformed CI snapshot entry {name}" }
    guard let default = intent.field(entry, "default_branch").require(intent.Object) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    guard let sufficient = intent.field(entry, "sufficient").require(Bool) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    guard let _ = intent.field(default, "flaky").require(Int) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    guard let p90 = number(intent.field(default, "time_to_green_p90_seconds")) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    guard let flake_rate = number(intent.field(default, "flake_rate")) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    guard let queue_p90 = number(intent.field(entry, "queue_p90_seconds")) else {
      fail f"{source}: malformed CI snapshot entry {name}"
    }
    result = result.set(name, {sufficient, p90, flake_rate, queue_p90})
  }

  Ok(result)
}

pure skip_reason(baseline: SnapshotRepository?, current: SnapshotRepository?) -> Skip? {
  return .AbsentBaseline when baseline == null
  return .AbsentCurrent when current == null
  return .InsufficientBaseline unless baseline.sufficient
  return .MissingBaselineP90 when baseline.p90 == null
  return .InsufficientCurrent unless current.sufficient
  return .MissingCurrentP90 when current.p90 == null
  null
}

pure compare(name: Str, baseline: SnapshotRepository?, current: SnapshotRepository?) -> CheckRow {
  let skip = skip_reason(baseline, current)
  var delta = null
  var queue_delta = null
  var flake = false
  var failed = false
  var queueing = false
  if baseline != null and current != null {
    if baseline.queue_p90 != null and current.queue_p90 != null {
      queue_delta = current.queue_p90 - baseline.queue_p90
    }

    if baseline.p90 != null and current.p90 != null {
      let rise = current.p90 - baseline.p90
      delta = rise
      let threshold = if baseline.p90 * 0.2 > 120.0 { baseline.p90 * 0.2 } else { 120.0 }
      if skip == null and rise > threshold {
        let added = (current.flake_rate ?? 0.0) - (baseline.flake_rate ?? 0.0)
        flake = rise <= added * baseline.p90
        failed = ! flake
        if queue_delta != null { queueing = failed and queue_delta >= rise * 0.5 }
      }
    }
  }

  {repository: name, baseline, current, skip, delta, flake, failed, queue_delta, queueing}
}

## Compare every repository in either snapshot in name order.
export pure check_snapshots(
  baseline: Map[Str, SnapshotRepository],
  current: Map[Str, SnapshotRepository],
) -> List[CheckRow] {
  let names = intent.sorted(set.from(baseline.keys() + current.keys()) |> collect())
  collect {
    for name in names {
      let before: SnapshotRepository? = if name in baseline { baseline.get(name)? } else { null }
      let after: SnapshotRepository? = if name in current { current.get(name)? } else { null }
      yield compare(name, before, after)
    }
  }
}

pure sort_floats(values: List[Float]) -> List[Float] {
  return values when values.len() < 2
  let middle = values.len() / 2
  let left = sort_floats(values[..middle])
  let right = sort_floats(values[middle..])
  var a = 0
  var b = 0
  let merged: List[Float] = collect {
    while a < left.len() and b < right.len() {
      if left[a] <= right[b] {
        yield left[a]
        a += 1
      } else {
        yield right[b]
        b += 1
      }
    }
  }
  [@merged, @left[a..], @right[b..]]
}

## Return the nearest-rank percentile of a sequence.
export pure percentile(values: List[Float], rank_percent: Int) -> Float? {
  return null when values.is_empty()
  let ordered = sort_floats(values)
  let index = (rank_percent * ordered.len() + 99) / 100 - 1
  ordered[if index < 0 { 0 } else { index }]
}

## Workflow events relevant to CI metrics.
export enum Event { Push, PullRequest, OtherEvent }

## Workflow outcomes relevant to CI metrics.
export enum Conclusion { Success, Failure, OtherConclusion }

## A workflow run with timestamps in microseconds since the epoch.
export type Run = {
  id: Int,
  attempt: Int,
  workflow: Str,
  event: Event,
  branch: Str,
  sha: Str,
  conclusion: Conclusion,
  created: Int,
  completed: Int?,
}

## A job with timestamps in microseconds since the epoch.
export type Job = {
  id: Int,
  run_id: Int,
  attempt: Int,
  workflow: Str,
  name: Str,
  labels: List[Str],
  conclusion: Conclusion,
  created: Int,
  started: Int?,
  completed: Int?,
  url: Str?,
}

## Commit outcome counts and successful time-to-green percentiles.
export type Commits = {count: Int, green: Int, flaky: Int, p50: Float?, p90: Float?}

## How long pull request commits waited for an answer: to the verdict when every workflow passed,
## and to the first failed job when one did not.
export type Verdicts = {passed: Int, passed_p50: Float?, passed_p90: Float?, failed: Int, failed_p50: Float?, failed_p90: Float?}

## The representative slowest job across commits.
export type Critical = {name: Str, labels: List[Str], p90: Float, job_id: Int, url: Str?}

## Aggregated CI measurements for a repository.
export type Measurement = {
  repository: Str,
  window_days: Int,
  default_branch: Commits,
  pull_requests: Commits,
  verdicts: Verdicts,
  queue_p90: Float?,
  runner_minutes: Float,
  critical: Critical?,
}

pure duration(job: Job) -> Float? {
  return null when job.started == null or job.completed == null
  let elapsed = job.completed - job.started
  if elapsed < 0 { 0.0 } else { elapsed.float() / 1000000.0 }
}

pure commit_stats(groups: Map[Str, List[Run]]) -> Commits {
  var flaky = 0
  let durations: List[Float] = collect {
    for group in groups {
      var latest: Map[Str, Run] = {}
      var first_failure: Map[Str, Int] = {}
      var is_flaky = false
      var earliest = group.value[0].created
      var completed = group.value[0].completed ?? earliest
      for item in group.value {
        if item.created < earliest { earliest = item.created }
        let finished = item.completed ?? item.created
        if finished > completed { completed = finished }
        if item.workflow in latest {
          let old = latest.get(item.workflow) ?? item
          if item.attempt > old.attempt or (item.attempt == old.attempt and item.created > old.created) or (item.attempt == old.attempt and item.created == old.created and item.id > old.id) {
            latest = latest.set(item.workflow, item)
          }
        } else {
          latest = latest.set(item.workflow, item)
        }

        if item.conclusion == .Failure {
          let old = first_failure.get(item.workflow) ?? item.attempt
          if item.attempt <= old { first_failure = first_failure.set(item.workflow, item.attempt) }
        }
      }

      for item in group.value {
        if item.conclusion == .Success and item.workflow in first_failure and item.attempt > (first_failure.get(
          item.workflow,
        ) ?? item.attempt) {
          is_flaky = true
        }
      }

      if is_flaky { flaky += 1 }
      if [item for item in latest if item.value.conclusion != .Success].is_empty() {
        yield (completed - earliest).float() / 1000000.0
      }
    }
  }
  {count: groups.len(), green: durations.len(), flaky, p50: percentile(durations, 50), p90: percentile(durations, 90)}
}

pure verdict_times(groups: Map[Str, List[Run]], jobs_by_run: Map[Str, List[Job]]) -> Verdicts {
  var passed = []
  var failed = []
  for group in groups {
    var latest: Map[Str, Run] = {}
    var earliest = group.value[0].created
    var failure = null
    for item in group.value {
      if item.created < earliest { earliest = item.created }
      let old = latest.get(item.workflow) ?? item
      if item.attempt > old.attempt or (item.attempt == old.attempt and item.created >= old.created) {
        latest = latest.set(item.workflow, item)
      }
      for job in jobs_by_run.get(f"{item.id}:{item.attempt}") ?? [] {
        if let done = job.completed {
          if job.conclusion == .Failure and done < (failure ?? done + 1) { failure = done }
        }
      }
    }

    if let done = failure {
      failed += [(done - earliest).float() / 1000000.0]
      continue
    }
    continue unless [item for item in latest if item.value.conclusion != .Success].is_empty()
    var answered = earliest
    for item in latest {
      var done = item.value.completed ?? earliest
      for job in jobs_by_run.get(f"{item.value.id}:{item.value.attempt}") ?? [] {
        if job.name == VERDICT_JOB { done = job.completed ?? done }
      }
      if done > answered { answered = done }
    }
    passed += [(answered - earliest).float() / 1000000.0]
  }
  {
    passed: passed.len(),
    passed_p50: percentile(passed, 50),
    passed_p90: percentile(passed, 90),
    failed: failed.len(),
    failed_p50: percentile(failed, 50),
    failed_p90: percentile(failed, 90),
  }
}

pure critical_job(jobs: List[Job]) -> Critical? {
  return null when jobs.is_empty()
  var groups: Map[Str, List[Job]] = {}
  for job in jobs {
    let name = job.workflow + " / " + job.name
    groups = groups.set(name, (groups.get(name) ?? []) + [job])
  }

  var selected = ""
  var count = 0
  for group in groups {
    if group.value.len() > count or (group.value.len() == count and group.key > selected) {
      selected = group.key
      count = group.value.len()
    }
  }

  let candidates = groups.get(selected) ?? []
  var latest = candidates[0]
  for job in candidates {
    if job.created > latest.created or (job.created == latest.created and job.id > latest.id) { latest = job }
  }

  let values = [duration(job) ?? 0.0 for job in candidates]
  {name: selected, labels: latest.labels, p90: percentile(values, 90) ?? 0.0, job_id: latest.id, url: latest.url}
}

## Measure runs and jobs in a half-open UTC window.
export pure measure(
  repository: Str,
  branch: Str,
  runs: List[Run],
  jobs: List[Job],
  start: Int,
  end: Int,
  window_days: Int,
) -> Measurement {
  var main: Map[Str, List[Run]] = {}
  var pulls: Map[Str, List[Run]] = {}
  var window_ids: Set[Int] = set.from([])
  for item in runs {
    continue unless item.created >= start and item.created < end
    window_ids = window_ids.add(item.id)
    continue unless item.completed != null and item.conclusion != .OtherConclusion
    if item.event == .Push and item.branch == branch { main = main.set(item.sha, (main.get(item.sha) ?? []) + [item]) }
    if item.event == .PullRequest { pulls = pulls.set(item.sha, (pulls.get(item.sha) ?? []) + [item]) }
  }

  var seconds = 0.0
  var jobs_by_run: Map[Str, List[Job]] = {}
  for job in jobs {
    if job.run_id in window_ids { seconds += duration(job) ?? 0.0 }
    let key = f"{job.run_id}:{job.attempt}"
    jobs_by_run = jobs_by_run.set(key, (jobs_by_run.get(key) ?? []) + [job])
  }

  var queues = []
  var slowest: List[Job] = []
  for group in main {
    var best: Job? = null
    for item in group.value {
      for job in jobs_by_run.get(f"{item.id}:{item.attempt}") ?? [] {
        if job.started != null { queues += [(job.started - job.created).float() / 1000000.0] }
        if let elapsed = duration(job) {
          if best == null or elapsed > (duration(best) ?? 0.0) or (elapsed == (duration(best) ?? 0.0) and job.id > best.id) {
            best = job
          }
        }
      }
    }

    if best != null { slowest += [best] }
  }

  {
    repository,
    window_days,
    default_branch: commit_stats(main),
    pull_requests: commit_stats(pulls),
    verdicts: verdict_times(pulls, jobs_by_run),
    queue_p90: percentile(queues, 90),
    runner_minutes: seconds / 60.0,
    critical: critical_job(slowest),
  }
}

## A repository's collected workflow runs and jobs.
export type RepositoryData = {repository: Str, default_branch: Str, runs: List[Run], jobs: List[Job]}

## A collected dataset and its date boundaries in microseconds.
export type Dataset = {
  source: Path,
  since: Int,
  until: Int,
  runs_since: Int,
  repositories: Map[Str, RepositoryData],
  private: Set[Str],
}

proc date_us(raw: Str) -> Result[Int, Error] {
  fail f"invalid ISO timestamp: {raw}" unless rx"^\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?$".matches(
    raw,
  )
  let year = raw[0..4] as Int
  let month = raw[5..7] as Int
  let day = raw[8..10] as Int
  var hour = 0
  var minute = 0
  var second = 0
  var fraction = 0
  var offset = 0
  if raw.count_chars() > 10 {
    hour = raw[11..13] as Int
    minute = raw[14..16] as Int
    second = raw[17..19] as Int
    var suffix = raw[19..]
    if suffix.starts_with(".") {
      var digits = ""
      for character in suffix[1..] {
        break unless character in "0123456789"
        digits += character
      }

      let micros = (digits + "000000")[0..6]
      fraction = micros as Int
      suffix = suffix[digits.count_chars() + 1..]
    }

    if suffix.starts_with("+") or suffix.starts_with("-") {
      let sign = if suffix.starts_with("-") { -1 } else { 1 }
      let zone = suffix[1..].replace(":", with: "")
      offset = sign * ((zone[0..2] as Int * 60 + zone[2..4] as Int) * 60000000)
    }
  }

  let epoch = time.from_calendar(year, month, day, hour:, minute:, second:, utc: true)?
  Ok(epoch / 1000 + fraction - offset)
}

pure string(entry: intent.Object, key: Str) -> Str { intent.field(entry, key).require(Str) ?? "" }

pure attempt(entry: intent.Object) -> Int {
  let value = intent.field(entry, "attempt").require(Int) ?? 1
  if value < 1 { 1 } else { value }
}

pure conclusion_of(entry: intent.Object) -> Conclusion {
  match string(entry, "conclusion") {
    "success" => .Success,
    "failure" => .Failure,
    else => .OtherConclusion,
  }
}

proc read_run(raw: Any) -> Result[Run?, Error] {
  let entry = raw.require(intent.Object) ?? {}
  guard let id = intent.field(entry, "id").require(Int) else { return Ok(null) }
  guard let created_text = intent.field(entry, "createdAt").require(Str) else { return Ok(null) }
  let created = date_us(created_text)?
  var completed = null
  if let Ok(text) = intent.field(entry, "completedAt").require(Str) { completed = date_us(text)? }
  let event: Event = match string(entry, "event") {
    "push" => .Push,
    "pull_request" => .PullRequest,
    else => .OtherEvent,
  }
  Ok({
    id,
    attempt: attempt(entry),
    workflow: string(entry, "name"),
    event,
    branch: string(entry, "branch"),
    sha: string(entry, "sha"),
    conclusion: conclusion_of(entry),
    created,
    completed,
  })
}

proc read_job(raw: Any) -> Result[Job?, Error] {
  let entry = raw.require(intent.Object) ?? {}
  guard let id = intent.field(entry, "id").require(Int) else { return Ok(null) }
  guard let run_id = intent.field(entry, "runId").require(Int) else { return Ok(null) }
  guard let created_text = intent.field(entry, "createdAt").require(Str) else { return Ok(null) }
  let created = date_us(created_text)?
  var started = null
  var completed = null
  if let Ok(text) = intent.field(entry, "startedAt").require(Str) { started = date_us(text)? }
  if let Ok(text) = intent.field(entry, "completedAt").require(Str) { completed = date_us(text)? }
  let url: Str? = if let Ok(value) = intent.field(entry, "url").require(Str) { value } else { null }
  let label_values = intent.field(entry, "labels").require(List[Any]) ?? []
  let labels = collect {
    for candidate in label_values {
      if let Ok(label) = candidate.require(Str) { yield label }
    }
  }
  Ok({
    id,
    run_id,
    attempt: attempt(entry),
    workflow: string(entry, "workflow"),
    name: string(entry, "name"),
    labels,
    conclusion: conclusion_of(entry),
    created,
    started,
    completed,
    url,
  })
}

## Load collector output, deduplicating run and job attempts across windows.
export proc load_dataset(source: Path) -> Result[Dataset, Error] {
  let manifest = codec.decode("json", (source / "manifest.json").read_text()?)?.require(intent.Object)?
  let since_text = string(manifest, "since")
  let until_text = string(manifest, "until")
  fail f"{source}/manifest.json has no since/until range" when since_text == "" or until_text == ""
  let since = date_us(since_text)?
  let end = date_us(until_text)?
  let runs_text = string(manifest, "runSince")
  let runs_since = date_us(if runs_text == "" { since_text } else { runs_text })?
  let listed = intent.field(manifest, "repositories").require(List[Any]) ?? []
  var repositories: Map[Str, RepositoryData] = {}
  var private: Set[Str] = set.from([])
  for raw in listed {
    let entry = raw.require(intent.Object) ?? {}
    let name = string(entry, "slug")
    continue when name == ""
    if string(entry, "visibility") != "public" { private = private.add(name) }
    let branch = string(entry, "defaultBranch")
    let directory = fp"{source}/repositories/{name}"
    var runs: Map[Str, Run] = {}
    var jobs: Map[Str, Job] = {}
    let windows = if directory.is_dir() ?? false { directory.glob("window-*.json")? |> sort |> collect() } else { [] }
    for file in windows {
      let doc = codec.decode("json", file.read_text()?)?.require(intent.Object)?
      for item in intent.field(doc, "runs").require(List[Any]) ?? [] {
        if let row = read_run(item)? { runs = runs.set(f"{row.id}:{row.attempt}", row) }
      }

      for item in intent.field(doc, "jobs").require(List[Any]) ?? [] {
        if let job = read_job(item)? { jobs = jobs.set(f"{job.id}:{job.attempt}", job) }
      }
    }

    repositories = repositories.set(
      name,
      {
        repository: name,
        default_branch: if branch == "" { "main" } else { branch },
        runs: [row.value for row in runs],
        jobs: [row.value for row in jobs],
      },
    )
  }

  Ok({source, since, until: end, runs_since, repositories, private})
}

pure precedes(a: Measurement, b: Measurement) -> Bool {
  let a_sufficient = a.default_branch.count >= 5
  let b_sufficient = b.default_branch.count >= 5
  return a_sufficient when a_sufficient != b_sufficient
  let a_p90 = if a.default_branch.p90 == null or a.default_branch.p90 == 0.0 { -1.0 } else { a.default_branch.p90 }
  let b_p90 = if b.default_branch.p90 == null or b.default_branch.p90 == 0.0 { -1.0 } else { b.default_branch.p90 }
  return a_p90 > b_p90 when a_p90 != b_p90
  let a_flake = if a.default_branch.count == 0 {
    0.0
  } else {
    a.default_branch.flaky.float() / a.default_branch.count.float()
  }
  let b_flake = if b.default_branch.count == 0 {
    0.0
  } else {
    b.default_branch.flaky.float() / b.default_branch.count.float()
  }
  return a_flake < b_flake when a_flake != b_flake
  a.repository < b.repository
}

## Rank repositories, widening insufficient samples to the available 30-day window.
export pure rank(dataset: Dataset, days: Int?) -> List[Measurement] {
  let requested = if days == null { dataset.since } else { dataset.until - days * 86400000000 }
  let since = if days != null and requested < dataset.runs_since { dataset.runs_since } else { requested }
  let fallback = dataset.until - 30 * 86400000000
  let wide = if fallback < dataset.runs_since { dataset.runs_since } else { fallback }
  var ordered: List[Measurement] = []
  for entry in dataset.repositories {
    let repo = entry.value
    var row = measure(
      repo.repository,
      repo.default_branch,
      repo.runs,
      repo.jobs,
      since,
      dataset.until,
      (dataset.until - since) / 86400000000,
    )
    if row.default_branch.count < 5 and wide < since {
      row = measure(
        repo.repository,
        repo.default_branch,
        repo.runs,
        repo.jobs,
        wide,
        dataset.until,
        (dataset.until - wide) / 86400000000,
      )
    }

    var inserted = false
    let next: List[Measurement] = collect {
      for existing in ordered {
        if ! inserted and precedes(row, existing) {
          yield row
          inserted = true
        }

        yield existing
      }

      yield row unless inserted
    }
    ordered = next
  }

  ordered
}

pure rounded(value: Float?, digits: Int) -> Result[Float?, Error] {
  guard value != null else { return Ok(null) }
  Ok(value.format_number("f", precision: digits)?.parse_float()?)
}

pure commits_json(value: Commits) -> Result[intent.Object, Error] {
  let success: Float? = if value.count == 0 { null } else { value.green.float() / value.count.float() }
  let flake: Float? = if value.count == 0 { null } else { value.flaky.float() / value.count.float() }
  Ok({
    commits: value.count,
    green: value.green,
    success_rate: rounded(success, 3)?,
    flaky: value.flaky,
    flake_rate: rounded(flake, 3)?,
    time_to_green_p50_seconds: rounded(value.p50, 1)?,
    time_to_green_p90_seconds: rounded(value.p90, 1)?,
  })
}

pure verdicts_json(value: Verdicts) -> Result[intent.Object, Error] {
  Ok({
    passed: value.passed,
    push_to_verdict_p50_seconds: rounded(value.passed_p50, 1)?,
    push_to_verdict_p90_seconds: rounded(value.passed_p90, 1)?,
    failed: value.failed,
    push_to_first_failure_p50_seconds: rounded(value.failed_p50, 1)?,
    push_to_first_failure_p90_seconds: rounded(value.failed_p90, 1)?,
  })
}

## Convert a measurement to the established JSON schema.
export pure measurement_json(value: Measurement, with_urls: Bool) -> Result[intent.Object, Error] {
  var critical: Any = null
  if let job = value.critical {
    var data: intent.Object = {name: job.name, labels: job.labels, p90_seconds: rounded(job.p90, 1)?}
    if with_urls { data = data.set("latest_job_id", job.job_id).set("latest_job_url", job.url) }
    critical = data
  }

  Ok({
    window_days: value.window_days,
    sufficient: value.default_branch.count >= 5,
    default_branch: commits_json(value.default_branch)?,
    pull_requests: commits_json(value.pull_requests)?,
    pull_request_verdicts: verdicts_json(value.verdicts)?,
    queue_p90_seconds: rounded(value.queue_p90, 1)?,
    runner_minutes: rounded(value.runner_minutes, 1)?,
    critical_job: critical,
  })
}

## Project measurements into the public schema while retaining private fleet totals.
export proc snapshot(dataset: Dataset, rows: List[Measurement], days: Int?) -> Result[intent.Object, Error] {
  let requested = if days == null { dataset.since } else { dataset.until - days * 86400000000 }
  let start = if days == null or requested >= dataset.runs_since { requested } else { dataset.runs_since }
  let since_text = time.format_ms(start / 1000, "%Y-%m-%d", utc: true)?
  let until_text = time.format_ms(dataset.until / 1000, "%Y-%m-%d", utc: true)?
  var published: intent.Object = {}
  var runner = 0.0
  var p50 = []
  var p90 = []
  var pull_p90 = []
  var success = []
  var sufficient = 0
  for row in rows {
    runner += row.runner_minutes
    if ! (row.repository in dataset.private) {
      published = published.set(row.repository, measurement_json(row, false)?)
    }

    if row.default_branch.count >= 5 {
      sufficient += 1
      if let value = row.default_branch.p50 { p50 += [value] }
      if let value = row.default_branch.p90 { p90 += [value] }
      success += [row.default_branch.green.float() / row.default_branch.count.float()]
    }

    if row.pull_requests.count >= 5 {
      if let value = row.pull_requests.p90 { pull_p90 += [value] }
    }
  }

  let fleet: intent.Object = {
    repositories: rows.len(),
    sufficient,
    runner_minutes: rounded(runner, 1)?,
    median_default_branch_time_to_green_p50_seconds: rounded(percentile(p50, 50), 1)?,
    median_default_branch_time_to_green_p90_seconds: rounded(percentile(p90, 50), 1)?,
    median_pull_request_time_to_green_p90_seconds: rounded(percentile(pull_p90, 50), 1)?,
    median_default_branch_success_rate: rounded(percentile(success, 50), 1)?,
  }
  Ok({
    schema: 3,
    window: {since: since_text, until: until_text, fallback_days: 30},
    min_commits: 5,
    fleet,
    repositories: published,
  })
}

## Locate the dataset with the latest declared end date, breaking ties by directory name.
export proc latest_dataset(root: Path) -> Result[Path, Error] {
  var best = null
  var best_end = ""
  for manifest in root.glob("*/manifest.json")? {
    let data = codec.decode("json", manifest.read_text()?)?.require(intent.Object)?
    let end = string(data, "until")
    let directory = manifest.dirname()
    if best == null or end > best_end or (end == best_end and directory.name() > best.name()) {
      best = directory
      best_end = end
    }
  }

  guard let found = best else { fail f"no CI dataset under {root}; run `repomod ci refresh`" }
  Ok(found)
}

## Project a current measurement into the regression comparison schema.
export pure measurement_for_check(row: Measurement) -> SnapshotRepository {
  let flake_rate: Float? = if row.default_branch.count == 0 {
    null
  } else {
    row.default_branch.flaky.float() / row.default_branch.count.float()
  }
  {sufficient: row.default_branch.count >= 5, p90: row.default_branch.p90, flake_rate, queue_p90: row.queue_p90}
}

## Compare a saved baseline with current measurements.
export pure check(baseline: Map[Str, SnapshotRepository], rows: List[Measurement]) -> List[CheckRow] {
  var current: Map[Str, SnapshotRepository] = {}
  for row in rows { current = current.set(row.repository, measurement_for_check(row)) }
  check_snapshots(baseline, current)
}

pure pad_left(text: Str, width: Int) -> Str {
  var result = text
  for _ in range(width - text.count_chars()) { result = " " + result }
  result
}

pure pad_right(text: Str, width: Int) -> Str {
  var result = text
  for _ in range(width - text.count_chars()) { result += " " }
  result
}

pure minutes(value: Float?) -> Result[Str, Error] {
  guard value != null else { return Ok("-") }
  Ok((value / 60.0).format_number("f", precision: 1)? + "m")
}

pure signed_minutes(value: Float?) -> Result[Str, Error] {
  guard value != null else { return Ok("-") }
  let sign = if value >= 0.0 { "+" } else { "" }
  Ok(sign + (value / 60.0).format_number("f", precision: 1)? + "m")
}

pure percent(value: Float?) -> Result[Str, Error] {
  guard value != null else { return Ok("-") }
  Ok((value * 100.0).format_number("f", precision: 0)? + "%")
}

pure skip_text(reason: Skip) -> Str {
  match reason {
    AbsentBaseline => "absent from baseline"
    AbsentCurrent => "absent from dataset"
    InsufficientBaseline => "insufficient baseline"
    MissingBaselineP90 => "no baseline p90"
    InsufficientCurrent => "insufficient current window"
    MissingCurrentP90 => "no current p90"
  }
}

pure verdict(row: CheckRow) -> Result[Str, Error] {
  if let skip = row.skip { return Ok("skip (" + skip_text(skip) + ")") }
  if row.flake {
    let before = if row.baseline == null { null } else { row.baseline.flake_rate }
    let after = if row.current == null { null } else { row.current.flake_rate }
    return Ok(f"flake regression ({percent(before)?} -> {percent(after)?} flake)")
  }

  if row.queueing {
    let before = if row.baseline == null { null } else { row.baseline.queue_p90 }
    let after = if row.current == null { null } else { row.current.queue_p90 }
    return Ok(
      f"regressed, explained by queueing (queue p90 {minutes(before)?} -> {minutes(after)?}, {signed_minutes(row.queue_delta)?} of the rise)",
    )
  }

  return Ok("regressed") when row.failed
  let delta = row.delta ?? 0.0
  if delta < 0.0 { Ok("improved") } else if delta == 0.0 { Ok("stable") } else { Ok("within threshold") }
}

## Rendered check output and exit status.
export type CheckOutput = {stdout: Str, stderr: Str, status: Int}

## Compare the observation to the previous accepted bytes. Only that observation may be promoted.
export proc snapshot_gate(previous: Path, baseline: Path, observed: Path) -> Result[CheckOutput, Error] {
  let accepted = previous.read_text()?
  let proposed = baseline.read_text()?
  let promoting = proposed != accepted
  fail "CI baseline must match the observed snapshot" if promoting and proposed != observed.read_text()?
  let before = load_snapshot(previous)?
  let after = load_snapshot(observed)?
  fail "CI observation has no public repositories" if after.is_empty()
  let report = render_check(check_snapshots(before, after), false)?
  if promoting { return Ok(report) }
  Ok(CheckOutput(stdout: report.stdout, stderr: report.stderr + "CI baseline unchanged\n", status: 0))
}

## Render threshold checks, including queueing acknowledgement diagnostics.
export pure render_check(rows: List[CheckRow], acknowledge_queueing: Bool) -> Result[CheckOutput, Error] {
  var lines = ["repository                                baseline   current     delta  verdict"]
  var failed = 0
  var queued = 0
  for row in rows {
    let before = if row.baseline == null { null } else { row.baseline.p90 }
    let after = if row.current == null { null } else { row.current.p90 }
    lines += [
      pad_right(row.repository, 40) + " " + pad_left(minutes(before)?, 9) + " " + pad_left(minutes(after)?, 9) + " " + pad_left(
        signed_minutes(row.delta)?,
        9,
      ) + "  " + verdict(row)?,
    ]
    if row.queueing { queued += 1 }
    if row.failed and ! (acknowledge_queueing and row.queueing) { failed += 1 }
  }

  let errors: List[Str] = collect {
    yield f"repomod: {failed} CI regression(s) beyond the threshold" when failed > 0
    if queued > 0 {
      if acknowledge_queueing {
        yield f"repomod: accepted {queued} regression(s) explained by queueing (--acknowledge-queueing)"
      } else {
        yield f"repomod: {queued} of them explained by queueing; pass --acknowledge-queueing to accept those"
      }
    }
  }
  Ok({
    stdout: lines.join("\n") + "\n",
    stderr: if errors.is_empty() { "" } else { errors.join("\n") + "\n" },
    status: if failed > 0 { 1 } else { 0 },
  })
}

## Select the displayed rank rows, omitting repositories without commits.
export pure displayed(rows: List[Measurement], limit: Int?) -> List[Measurement] {
  let visible = [row for row in rows if row.default_branch.count > 0 or row.pull_requests.count > 0]
  return visible when limit == null
  let end = if limit < 0 { visible.len() + limit } else { limit }
  let count = if end < 0 { 0 } else if end > visible.len() { visible.len() } else { end }
  visible[..count]
}

## Render the tabular rank view.
export pure render_rank(rows: List[Measurement]) -> Result[Str, Error] {
  var lines = [
    "repository                               days commits green flaky flake     p50     p90  prs  pr-p50  pr-p90 fail-p50 queue90 runner-min  critical job",
  ]
  var insufficient = false
  for row in rows {
    let {default_branch: main, pull_requests: pulls, verdicts, ..} = row
    let enough = main.count >= 5
    if ! enough { insufficient = true }
    let success: Float? = if main.count == 0 { null } else { main.green.float() / main.count.float() }
    let flake: Float? = if main.count == 0 { null } else { main.flaky.float() / main.count.float() }
    let critical = if row.critical == null { "-" } else { row.critical.name + " (" + minutes(row.critical.p90)? + ")" }
    let name = row.repository + (if enough { "" } else { "*" })
    lines += [
      pad_right(name, 40) + " " + pad_left(f"{row.window_days}", 4) + " " + pad_left(f"{main.count}", 7) + " " + pad_left(
        percent(success)?,
        5,
      ) + " " + pad_left(f"{main.flaky}", 5) + " " + pad_left(percent(flake)?, 5) + " " + pad_left(
        minutes(main.p50)?,
        7,
      ) + " " + pad_left(minutes(main.p90)?, 7) + " " + pad_left(f"{pulls.count}", 4) + " " + pad_left(
        minutes(verdicts.passed_p50)?,
        7,
      ) + " " + pad_left(minutes(verdicts.passed_p90)?, 7) + " " + pad_left(minutes(verdicts.failed_p50)?, 8) + " " + pad_left(minutes(row.queue_p90)?, 7) + " " + pad_left(
        row.runner_minutes.format_number("f", precision: 0)?,
        10,
      ) + "  " + critical,
    ]
  }

  if insufficient { lines += ["* fewer than 5 default-branch commits even over the widened window"] }
  Ok(lines.join("\n") + "\n")
}

## Build the structured rank output for the selected rows.
export proc rank_json(dataset: Dataset, rows: List[Measurement]) -> Result[intent.Object, Error] {
  var entries: intent.Object = {}
  for row in rows { entries = entries.set(row.repository, measurement_json(row, true)?) }
  Ok({
    dataset: f"{dataset.source}",
    until: time.format_ms(dataset.until / 1000, "%Y-%m-%d", utc: true)?,
    repositories: entries,
  })
}

## Backfill one dataset through the owned collector.
export proc refresh(
  cli: Path,
  names: List[Str],
  work: Path,
  days: Int,
  html: Bool,
  now: Int,
  node: Path,
) -> Result[Path, Error] {
  fail "--days must be positive" when days < 1
  fail f"missing {cli}; run `fleet/repomod sync --repo joshuarli/github-actions-report` or set CI_REPORT_REPO" unless cli.is_file() ?? false
  let today = time.to_calendar_ms(now, utc: true)?
  let midnight = time.from_calendar(today.year, today.month, today.day, utc: true)? / 1000000
  let end = midnight + 86400000
  let start = end - days * 86400000
  let since_text = time.format_ms(start, "%Y-%m-%d", utc: true)?
  let until_text = time.format_ms(end, "%Y-%m-%d", utc: true)?
  let dataset = f"fleet-{since_text}-{until_text}"
  work.mkdir()
  let listing = work / "repos.txt"
  let sorted = intent.sorted(names)
  listing.write([name + "\n" for name in sorted].join(""))
  let data = work / "data"
  let cwd = cli.dirname().dirname()
  cd (cwd) {
    run $node $cli backfill f"--dataset={dataset}" f"--repos-from={listing}" f"--since={since_text}" \
      f"--until={until_text}" "--rate-reserve=1500" f"--data={data}"
    if html { run $node $cli build f"--dataset={dataset}" f"--data={data}" f"--out={work}/index.html" }
  }
  Ok(data / dataset)
}

## A workflow step and its elapsed time.
export type Step = {number: Int, name: Str, seconds: Float?, conclusion: Str?}

## A GitHub workflow job with its measured steps.
export type StepReport = {repository: Str, job: Str, url: Str, steps: List[Step]}

## Fetch step timings for a measured critical job.
export proc steps(connection: github.Client, row: Measurement) -> Result[StepReport?, Error] {
  guard let critical = row.critical else { return Ok(null) }
  let route = f"repos/{row.repository}/actions/jobs/{critical.job_id}"
  let reply = github.exchange(connection, [github.Call(path: route, query: null)])?[0]
  if let problem = reply.error { fail problem }
  Ok(parse_steps(row.repository, critical.name, reply.value.require()?)?)
}

## Decode the GitHub workflow job response.
export proc parse_steps(repository: Str, job_name: Str, data: intent.Object) -> Result[StepReport, Error] {
  let url = intent.field(data, "html_url").require(Str)?
  let raw_steps = intent.field(data, "steps").require(List[Any]) ?? []
  let result: List[Step] = collect {
    for raw in raw_steps {
      let item = raw.require(intent.Object)?
      let step_number = intent.field(item, "number").require(Int)?
      let name = intent.field(item, "name").require(Str)?
      let conclusion: Str? = if let Ok(value) = intent.field(item, "conclusion").require(Str) { value } else { null }
      var seconds = null
      if let Ok(started) = intent.field(item, "started_at").require(Str) {
        if let Ok(completed) = intent.field(item, "completed_at").require(Str) {
          seconds = (date_us(completed)? - date_us(started)?).float() / 1000000.0
        }
      }

      yield {number: step_number, name, seconds, conclusion}
    }
  }
  Ok({repository, job: job_name, url, steps: result})
}

## Convert step timings to JSON output.
export pure steps_json(report: StepReport) -> intent.Object {
  {
    repository: report.repository,
    job: report.job,
    url: report.url,
    steps: [
      {
        number: step.number,
        name: step.name,
        seconds: step.seconds,
        conclusion: step.conclusion,
      }
      for step in report.steps
    ],
  }
}

## Render step timings in descending duration order, keeping ties in API order.
export pure render_steps(report: StepReport) -> Result[Str, Error] {
  var ordered: List[Step] = []
  for step in report.steps {
    var inserted = false
    let next: List[Step] = collect {
      for old in ordered {
        if ! inserted and (step.seconds ?? 0.0) > (old.seconds ?? 0.0) {
          yield step
          inserted = true
        }

        yield old
      }

      yield step unless inserted
    }
    ordered = next
  }

  var lines = [f"{report.repository}: {report.job} {report.url}"]
  for step in ordered { lines += ["  " + pad_left(minutes(step.seconds)?, 7) + "  " + step.name] }
  Ok(lines.join("\n") + "\n")
}
