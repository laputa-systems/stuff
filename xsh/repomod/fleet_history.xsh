##! Fleet progress derived from tracked snapshots in Git history, compared like for like.
use dependency_load
use dependency_loc_view as loc
use dependency_model as model
use fleet.intent
use fleet_evidence as evidence
use fleet_portfolio as portfolio
use fleet_text as text
use stdlib.git

# Git output is captured in memory, which the runtime caps at 16 MiB per command.
const batch_bytes = 8388608

## What a catalog change recorded about a campaign.
export enum Change { Recorded, Moved, Evidenced }

## A campaign transition, dated by the commit that recorded it. An older catalog's unknown word leaves its typed field empty.
export type Event = {
  date: Str,
  campaign: Str,
  change: Change,
  disposition: portfolio.Disposition?,
  stage: portfolio.Stage?,
  label: Str,
  detail: Str,
  source: Str,
}

## Which direction of a measurement is progress.
export enum Better { Lower, Higher, Neither }

## Two measurements of the same repositories by the same method.
export type Comparison = {
  group: Str,
  metric: Str,
  unit: Str,
  before: Float,
  after: Float,
  from: Str,
  to: Str,
  compared: Int,
  better: Better,
}

## A measurement that has no comparable earlier value, and why.
export type Gap = {metric: Str, reason: Str}

## Progress evidence for visible repositories and campaigns.
export type History = {events: List[Event], comparisons: List[Comparison], gaps: List[Gap], dates: Map[Str, Str], orchestration: List[OrchestrationProgress], orchestration_from: Str}

## A committed version of one tracked file.
export type Version = {commit: Str, date: Str, blob: Str}

## Parse `git log --raw` output for one file, newest first, skipping deletions.
export pure versions(log: Str) -> List[Version] {
  var commit = ""
  var date = ""
  collect {
    for line in log.split("\n") {
      let head = rx"^([0-9a-f]{40}) ([0-9]{4}-[0-9]{2}-[0-9]{2})$".captures(line)
      if ! head.is_empty() {
        commit = head[1]
        date = head[2]
        continue
      }

      let raw = rx"^:[0-7]+ [0-7]+ [0-9a-f]{40} ([0-9a-f]{40}) [A-Z]".captures(line)
      continue when raw.is_empty()
      yield Version(commit:, date:, blob: raw[1]) unless raw[1].starts_with("0000000")
    }
  }
}

proc tracked(root: Path, file: Str) -> Result[List[Version], Error] {
  let result = run.capture --text --timeout=60s git -C $root log --first-parent --diff-merges=first-parent "--format=%H %cs" --raw --no-abbrev -- $file
  fail f"cannot read the history of {file}: {result.stderr.trim()}" unless result.status.ok
  Ok(versions(result.stdout))
}

proc blobs(root: Path, wanted: List[Str]) -> Result[Map[Str, Str], Error] {
  let contents = git.read_blobs(root, wanted)?
  Ok({entry.key: entry.value as Str for entry in contents})
}

## Keep the last version of each day, oldest first.
export pure daily(rows: List[Version]) -> List[Version] {
  var seen: Set[Str] = set.empty()
  var kept: List[Version] = []
  for row in rows {
    continue when row.date in seen
    seen = seen.add(row.date)
    kept = [row, @kept]
  }

  kept
}

pure string(row: intent.Object, key: Str) -> Str { intent.field(row, key).require(Str) ?? "" }

pure evidence_keys(row: intent.Object) -> Result[Map[Str, intent.Object], Error] {
  let none: List[intent.Object] = []
  let rows = (row.get("evidence") ?? none).require(List[intent.Object])?
  Ok({[string(item, "stage") + " " + string(item, "revision")]: item for item in rows})
}

## Record what changed between two catalogs, for campaigns whose repositories are visible in both.
export pure transitions(
  old: intent.Object,
  new: intent.Object,
  date: Str,
  shown: Set[Str],
  rule: text.Visibility,
) -> Result[List[Event], Error] {
  let before = intent.object_at(old, "campaigns")?
  let rows: List[Event] = collect {
    for entry in intent.object_at(new, "campaigns")? {
      let row = entry.value.require(intent.Object)?
      let names = intent.field(row, "repositories").require(List[Str])?
      continue unless [name for name in names if name not in shown].is_empty()
      let state = string(row, "disposition")
      let disposition = portfolio.parse_disposition(state) ?? null
      let why = intent.object_at(row, if disposition == .Paused { "pause" } else { "decision" })?
      if entry.key not in before {
        yield Event(
          date:,
          campaign: entry.key,
          change: .Recorded,
          disposition:,
          stage: null,
          label: state,
          detail: text.redact(string(why, "reason"), rule),
          source: text.redact(string(why, "source"), rule),
        )
        continue
      }

      let prior = before.get(entry.key)?.require(intent.Object)?
      let earlier = intent.field(prior, "repositories").require(List[Str])?
      continue unless [name for name in earlier if name not in shown].is_empty()
      let previous = string(prior, "disposition")
      if previous != state {
        yield Event(
          date:,
          campaign: entry.key,
          change: .Moved,
          disposition:,
          stage: null,
          label: f"{previous} to {state}",
          detail: text.redact(string(why, "reason"), rule),
          source: text.redact(string(why, "source"), rule),
        )
      }

      let known = evidence_keys(prior)?
      for item in evidence_keys(row)? {
        continue when item.key in known
        let stage = string(item.value, "stage")
        yield Event(
          date:,
          campaign: entry.key,
          change: .Evidenced,
          disposition: null,
          stage: portfolio.parse_stage(stage) ?? null,
          label: stage,
          detail: text.redact(string(item.value, "detail"), rule),
          source: text.redact(string(item.value, "source"), rule),
        )
      }
    }
  }
  Ok(rows)
}

## Drop transitions of campaigns not shown now, including one that gained a hidden repository later.
export pure limited(value: History, campaigns: Set[Str]) -> History {
  {...value, events: [event for event in value.events if event.campaign in campaigns]}
}

proc events(root: Path, shown: Set[Str], rule: text.Visibility) -> Result[List[Event], Error] {
  let days = daily(tracked(root, "fleet/catalog.toml")?)
  let contents = blobs(root, set.from([row.blob for row in days]).to_list())?
  var previous: intent.Object? = null
  var found: List[Event] = []
  for day in days {
    guard let raw = codec.decode("toml", contents.get(day.blob)?) else { continue }
    let current = raw.require(intent.Object)?
    if "campaigns" in current {
      if let old = previous { found = [@transitions(old, current, day.date, shown, rule)?, @found] }
      previous = current
    }
  }

  Ok(found)
}

pure median(values: List[Float]) -> Float? {
  return null when values.is_empty()
  let ordered = values |> sort |> collect()
  let middle = ordered.len() / 2
  if ordered.len() % 2 == 1 { ordered[middle] } else { (ordered[middle - 1] + ordered[middle]) / 2.0 }
}

## Compare CI aggregates for repositories measured sufficiently over equal windows in both snapshots.
export pure pipelines(
  old: List[evidence.Pipeline],
  new: List[evidence.Pipeline],
  from: Str,
  to: Str,
) -> List[Comparison] {
  let known = {row.name: row for row in old if row.sufficient}
  var before: List[evidence.Pipeline] = []
  var after: List[evidence.Pipeline] = []
  for row in new {
    if let Ok(prior) = known.get(row.name) {
      if row.sufficient and prior.window_days == row.window_days {
        before += [prior]
        after += [row]
      }
    }
  }

  let paired = before.len()
  return [] when paired == 0
  let slowest = [index for index in range(paired) if before[index].job_p90 != null and after[index].job_p90 != null]
  let green = [index for index in range(paired) if before[index].green_p90 != null and after[index].green_p90 != null]
  let paid = [index for index in range(paired) if before[index].minutes != null and after[index].minutes != null]
  var spent = 0.0
  var spending = 0.0
  for index in paid {
    spent += (before[index].minutes ?? 0.0) / before[index].window_days.float()
    spending += (after[index].minutes ?? 0.0) / after[index].window_days.float()
  }

  collect {
    if ! slowest.is_empty() {
      yield Comparison(
        group: "CI",
        metric: "Median critical job, p90",
        unit: "seconds",
        before: median([before[index].job_p90 ?? 0.0 for index in slowest]) ?? 0.0,
        after: median([after[index].job_p90 ?? 0.0 for index in slowest]) ?? 0.0,
        from:,
        to:,
        compared: slowest.len(),
        better: .Lower,
      )
    }

    if ! green.is_empty() {
      yield Comparison(
        group: "CI",
        metric: "Median time to green on the default branch, p90",
        unit: "seconds",
        before: median([before[index].green_p90 ?? 0.0 for index in green]) ?? 0.0,
        after: median([after[index].green_p90 ?? 0.0 for index in green]) ?? 0.0,
        from:,
        to:,
        compared: green.len(),
        better: .Lower,
      )
    }

    if ! paid.is_empty() {
      yield Comparison(
        group: "CI",
        metric: "Runner minutes per day",
        unit: "minutes",
        before: spent,
        after: spending,
        from:,
        to:,
        compared: paid.len(),
        better: .Lower,
      )
    }
  }
}

## Current eligible work and its matched historical cohort.
export type OrchestrationProgress = {metric: Str, current: Int, before: Int?, after: Int?, compared: Int}
type LanguageLabel = {key: Str, label: Str}

pure language_total(rows: List[evidence.Language], language: Str, lines: Bool) -> Int {
  var total = 0
  for row in rows {
    let counts = if lines { row.eligible_lines_by_language } else { row.eligible_files_by_language }
    total += counts.get(language) ?? 0
  }
  total
}

pure entry_total(rows: List[evidence.Language], ci: Bool) -> Int {
  var total = 0
  for row in rows { total += if ci { row.eligible_ci_runs } else { row.eligible_make_recipes } }
  total
}

## Sum current observations and compare only repositories observed in both snapshots.
export pure orchestration_progress(old: List[evidence.Language], new: List[evidence.Language], comparable: Bool) -> List[OrchestrationProgress] {
  return [] when new.is_empty()
  let names = set.from([row.name for row in old])
  let paired = if comparable { [row for row in new if row.name in names] } else { [] }
  let paired_names = set.from([row.name for row in paired])
  let prior = [row for row in old if row.name in paired_names]
  let count = paired.len()
  collect {
    for language in [LanguageLabel(key: "python", label: "Python"), LanguageLabel(key: "typescript", label: "TypeScript"), LanguageLabel(key: "javascript", label: "JavaScript"), LanguageLabel(key: "shell", label: "Shell")] {
      let label = language.label
      for lines in [false, true] {
        let unit = if lines { "lines" } else { "files" }
        yield OrchestrationProgress(metric: f"{label} eligible {unit}", current: language_total(new, language.key, lines), before: if count > 0 { language_total(prior, language.key, lines) } else { null }, after: if count > 0 { language_total(paired, language.key, lines) } else { null }, compared: count)
      }
    }
    for ci in [true, false] {
      yield OrchestrationProgress(metric: if ci { "CI run blocks" } else { "Make recipes" }, current: entry_total(new, ci), before: if count > 0 { entry_total(prior, ci) } else { null }, after: if count > 0 { entry_total(paired, ci) } else { null }, compared: count)
    }
  }
}

## One area's comparisons, gaps and newest snapshot date.
export type Part = {comparisons: List[Comparison], gaps: List[Gap], date: Str}

proc ci(root: Path, shown: Set[Str], current: evidence.Evidence) -> Result[Part, Error] {
  let rows = tracked(root, "fleet/ci/v1/index.json")?
  let contents = blobs(root, set.from([row.blob for row in rows]).to_list())?
  let date = if rows.is_empty() { "" } else { rows[0].date }
  for index in range(rows.len()) {
    let row = rows[rows.len() - 1 - index]
    guard let raw = codec.decode("json", contents.get(row.blob)?) else { continue }
    let document = raw.require(intent.Object)?
    guard let old = evidence.pipelines(document, shown) else { continue }
    let window = intent.object_at(document, "window")?
    let since = string(window, "since")
    break when since == current.ci_since
    let comparisons = pipelines(
      old,
      current.pipelines,
      f"{since} to {string(window, "until")}",
      f"{current.ci_since} to {current.ci_until}",
    )
    return Ok(Part(comparisons:, gaps: [], date:))
  }

  Ok(
    Part(
      comparisons: [],
      gaps: [Gap(metric: "CI latency and compute", reason: "Every tracked CI snapshot covers the same window.")],
      date:,
    ),
  )
}

pure third_party(rows: Map[Str, model.RepositoryData], names: List[Str]) -> Int {
  var found: Set[Str] = set.empty()
  for name in names {
    guard let data = rows.get(name) else { continue }
    for item in data.instances {
      continue when item.first_party or item.source_kind in ["path", "workspace"]
      found = found.add(item.component) when item.component.starts_with("pkg:cargo/") or item.component.starts_with(
        "pkg:npm/",
      ) or item.component.starts_with("pkg:pypi/")
    }
  }

  found.len()
}

pure readable(rows: Map[Str, model.RepositoryData], shown: Set[Str]) -> Set[Str] {
  set.from([entry.key for entry in rows if entry.key in shown and model.state(entry.value.issues) not in ["failed", "unavailable"]])
}

pure uses(rows: List[evidence.Link], names: Set[Str], pending: Bool) -> Int {
  [
    row
    for row in rows
    if row.consumer in names and (if pending { row.tie == .Unadopted } else { row.tie == .Toolchain or row.tie == .Foundation })
  ].len()
}

## Compare dependency snapshots taken by one parser version for repositories readable in both.
export pure dependencies(
  old: Map[Str, model.RepositoryData],
  old_links: List[evidence.Link],
  new: Map[Str, model.RepositoryData],
  new_links: List[evidence.Link],
  shown: Set[Str],
  from: Str,
  to: Str,
) -> List[Comparison] {
  let later = readable(new, shown)
  let both = [name for name in readable(old, shown).to_list() if name in later]
  let names = set.from(both)
  let base = Comparison(
    group: "Dependencies",
    metric: "Distinct third-party packages",
    unit: "packages",
    before: third_party(old, both).float(),
    after: third_party(new, both).float(),
    from:,
    to:,
    compared: both.len(),
    better: .Lower,
  )
  [
    base,
    {
      ...base,
      metric: "Repositories' uses of owned tools and libraries",
      unit: "uses",
      before: uses(old_links, names, false).float(),
      after: uses(new_links, names, false).float(),
      better: .Higher,
    },
    {
      ...base,
      metric: "Uses of an upstream tool with an owned replacement",
      unit: "uses",
      before: uses(old_links, names, true).float(),
      after: uses(new_links, names, true).float(),
      better: .Lower,
    },
  ]
}

proc copy(root: Path, entries: List[git.TreeEntry], base: Path, destination: FsRoot) {
  let contents = git.read_blobs(root, set.from([entry.object_id for entry in entries]).to_list())?
  for entry in entries {
    let file = fp"{entry.path}".require(RelPath)?
    (base / file.parent()).mkdir()
    destination.write(file, contents.get(entry.object_id)?)
  }

  Ok()
}

proc materialize(root: Path, commit: Str, prefix: Str, destination: FsRoot) {
  let entries = [entry for entry in git.tree(root, commit)?.entries if entry.path.starts_with(prefix) and entry.kind == .Blob]
  let sizes = git.blob_sizes(root, set.from([entry.object_id for entry in entries]).to_list())?
  let base = destination.host_path()?
  var batch: List[git.TreeEntry] = []
  var held = 0
  for entry in entries {
    let size = sizes.get(entry.object_id)?
    if ! batch.is_empty() and held + size > batch_bytes {
      copy(root, batch, base, destination)
      batch = []
      held = 0
    }

    batch += [entry]
    held += size
  }

  copy(root, batch, base, destination)
}

## The earliest comparable snapshot and the newest snapshot's date.
export type Baseline = {oldest: Version?, newest: Str, newest_commit: Str}

## Find the oldest language snapshot with the current schema and measurement method.
export proc language_baseline(root: Path) -> Result[Baseline, Error] {
  let file = "fleet/languages/v1/index.json"
  let rows = tracked(root, file)?
  return Ok(Baseline(oldest: null, newest: "", newest_commit: "")) when rows.is_empty()
  let date = rows[0].date
  let newest_commit = rows[0].commit
  let method_paths = ["fleet/policy/language-policy.toml", "fleet/xsh-runtime.toml", "xsh/repomod/language_class.xsh", "xsh/repomod/language_inventory.xsh", "xsh/repomod/language_policy.xsh", "xsh/repomod/command_surface.xsh"]
  let clean = run.status git -C $root diff --quiet HEAD -- @method_paths
  fail "cannot compare language inventory methods" unless clean.exit_code()? in [0, 1]
  return Ok(Baseline(oldest: null, newest: date, newest_commit:)) unless clean.ok
  let contents = blobs(root, set.from([row.blob for row in rows]).to_list())?
  let current = codec.read("json", root / file)?.require(intent.Object)?
  let schema = intent.field(current, "schema").require(Int)?
  var oldest: Version? = null
  for row in rows {
    let document = codec.decode("json", contents.get(row.blob)?)?.require(intent.Object)?
    let matches_schema = intent.field(document, "schema").require(Int)? == schema
    if row.commit == newest_commit and ! matches_schema { return Ok(Baseline(oldest: null, newest: date, newest_commit:)) }
    continue unless matches_schema
    let commit = row.commit
    let same = run.status git -C $root diff --quiet $commit HEAD -- @method_paths
    fail "cannot compare language inventory methods" unless same.exit_code()? in [0, 1]
    if row.commit == newest_commit and ! same.ok { return Ok(Baseline(oldest: null, newest: date, newest_commit:)) }
    oldest = row when same.ok
  }
  Ok(Baseline(oldest:, newest: date, newest_commit:))
}

proc baseline(root: Path, file: Str, same: Str) -> Result[Baseline, Error] {
  let rows = tracked(root, file)?
  let contents = blobs(root, set.from([row.blob for row in rows]).to_list())?
  var oldest: Version? = null
  var wanted = ""
  for row in rows {
    guard let raw = codec.decode("json", contents.get(row.blob)?) else { break }
    guard let document = raw.require(intent.Object) else { break }
    let method = codec.encode("json", intent.field(document, same))?
    wanted = method when wanted == ""
    break when method != wanted
    oldest = row
  }

  Ok(Baseline(oldest:, newest: if rows.is_empty() { "" } else { rows[0].date }, newest_commit: if rows.is_empty() { "" } else { rows[0].commit }))
}

proc inventory(
  root: Path,
  shown: Set[Str],
  current: Map[Str, model.RepositoryData],
  links: List[evidence.Link],
  rule: text.Visibility,
) -> Result[Part, Error] {
  let found = baseline(root, "fleet/dependencies/v1/index.json", "parser_version")?
  guard let oldest = found.oldest else {
    return Ok(Part(comparisons: [], gaps: [Gap(metric: "Dependencies", reason: "No tracked inventory.")], date: ""))
  }
  if oldest.date == found.newest {
    return Ok(
      Part(
        comparisons: [],
        gaps: [Gap(metric: "Dependencies", reason: "Every inventory from the current parser version is from one day.")],
        date: found.newest,
      ),
    )
  }

  let scratch = fs.tempdir()?
  defer { scratch.close() }
  materialize(root, oldest.commit, "fleet/dependencies/v1/", scratch)
  let snapshot = scratch.host_path()? / "fleet/dependencies/v1"
  let earlier = dependency_load.load_inventory(snapshot)?
  Ok(
    Part(
      comparisons: dependencies(
        earlier.repositories,
        evidence.relationships(root, snapshot, shown, rule)?,
        current,
        links,
        shown,
        oldest.date,
        found.newest,
      ),
      gaps: [],
      date: found.newest,
    ),
  )
}

pure scripting(old: List[evidence.Language], new: List[evidence.Language], from: Str, to: Str) -> List[Comparison] {
  let known = {row.name: row for row in old}
  let both = [row for row in new if row.name in known]
  let prior = [row for row in old if row.name in set.from([item.name for item in both])]
  var files = 0
  var entries = 0
  var earlier_files = 0
  var earlier_entries = 0
  for row in both {
    files += row.files_left
    entries += row.entries_left
  }

  for row in prior {
    earlier_files += row.files_left
    earlier_entries += row.entries_left
  }

  let base = Comparison(
    group: "XSH migration",
    metric: "Orchestration files still to port",
    unit: "files",
    before: earlier_files.float(),
    after: files.float(),
    from:,
    to:,
    compared: both.len(),
    better: .Lower,
  )
  [
    base,
    {
      ...base,
      metric: "CI and Make entry points still to port",
      unit: "entry points",
      before: earlier_entries.float(),
      after: entries.float(),
    },
  ]
}

type LanguagePart = {part: Part, progress: List[OrchestrationProgress], from: Str}

proc languages(root: Path, shown: Set[Str], current: List[evidence.Language]) -> Result[LanguagePart, Error] {
  let found = language_baseline(root)?
  let date = found.newest
  if let oldest = found.oldest {
    guard oldest.commit == found.newest_commit else {
      let scratch = fs.tempdir()?
      defer { scratch.close() }
      materialize(root, oldest.commit, "fleet/languages/v1/", scratch)
      let earlier = evidence.languages(scratch.host_path()?, shown)?
      return Ok(LanguagePart(part: Part(comparisons: scripting(earlier, current, oldest.date, date), gaps: [], date:), progress: orchestration_progress(earlier, current, true), from: oldest.date))
    }
  }

  let reason = "No earlier language inventory was measured with the current schema and method. Commit another snapshot to enable comparison."
  Ok(LanguagePart(part: Part(comparisons: [], gaps: [Gap(metric: "XSH migration", reason:)], date:), progress: orchestration_progress([], current, false), from: ""))
}

## Compare code lines at the newest baseline date and now, for repositories counted at both.
export pure code_sizes(rows: List[loc.Repository], to: Str) -> List[Comparison] {
  let date = loc.baseline_date(rows)
  var paired = 0
  var before = 0
  var after = 0
  var xsh_before = 0
  var xsh_after = 0
  for row in rows {
    guard let known = loc.baseline(row) else { continue }
    continue when row.state != .Complete or known.state != .Counted or known.date != date
    paired += 1
    before += loc.recorded_lines(known.code)
    after += loc.code_lines(row.languages)
    xsh_before += loc.recorded_lines(known.code, only: "XSH")
    xsh_after += loc.code_lines(row.languages, only: "XSH")
  }

  let base = Comparison(
    group: "Code size",
    metric: "Lines of code",
    unit: "lines",
    before: before.float(),
    after: after.float(),
    from: date,
    to:,
    compared: paired,
    better: .Neither,
  )
  [base, {...base, metric: "Lines of XSH", before: xsh_before.float(), after: xsh_after.float()}]
}

proc line_counts(root: Path, shown: Set[Str]) -> Result[Part, Error] {
  let rows = tracked(root, "fleet/loc/v1/index.json")?
  let date = if rows.is_empty() { "" } else { rows[0].date }
  let counted = loc.load(root / "fleet/loc/v1")?.repositories
  Ok(Part(comparisons: code_sizes([row for row in counted if row.name in shown], date), gaps: [], date:))
}

## Drop comparisons that pair no repository, and say so when none is left.
export pure settled(metric: Str, value: Part) -> Part {
  let comparisons = [row for row in value.comparisons if row.compared > 0]
  return {...value, comparisons: comparisons} unless comparisons.is_empty() and value.gaps.is_empty()
  let gap = Gap(metric:, reason: "No repository was measured the same way in both the oldest and newest snapshots.")
  {...value, comparisons: comparisons, gaps: [gap]}
}

## Derive progress from the history of the tracked catalog and snapshots.
export proc load(
  root: Path,
  shown: Set[Str],
  ported: Set[Str],
  owned: Set[Str],
  rule: text.Visibility,
  measured: evidence.Evidence,
  repositories: Map[Str, model.RepositoryData],
) [fs, process, env, time, error] -> Result[History, Error] {
  let language = languages(root, ported, [row for row in measured.languages if row.name in ported])?
  let parts = [
    settled("Dependencies", inventory(root, shown, repositories, measured.links, rule)?),
    settled("XSH migration", language.part),
    settled("CI latency and compute", ci(root, shown, measured)?),
    settled("Code size", line_counts(root, owned)?),
  ]
  Ok(
    History(
      events: events(root, shown, rule)?,
      orchestration: language.progress,
      orchestration_from: language.from,
      comparisons: [row for part in parts for row in part.comparisons],
      gaps: [@[row for part in parts for row in part.gaps], Gap(
        metric: "Dependency weight",
        reason: "Weight needs the registry metadata of the day, which isn't tracked.",
      )],
      dates: {
        "Dependency inventory": parts[0].date,
        "Language inventory": parts[1].date,
        "CI aggregates": parts[2].date,
        "Line counts": parts[3].date,
      },
    ),
  )
}
