##! Snapshot line counts for catalogued repositories.
use fleet.checkout
use fleet.intent
use git_reads
use stdlib.git

## An inspection outcome.
## Incomplete is a complete inspection that could not judge some files; only the language inventory reports it.
export enum State { Complete, Incomplete, Failed, Unavailable }

## Whether the default branch could be counted at the baseline date. Absent means it had no commit yet.
export enum Earlier { Counted, Absent, Unknown }

## The default branch as it stood at the start of a date, by the commit dates on its first-parent history.
export type Baseline = {date: Str, state: Earlier, commit: Str?, payload: intent.Object?, error: Str?}

## An inspected repository. Only a complete one has a baseline.
export type Inspection = {
  repository: Str,
  state: State,
  commit: Str?,
  payload: intent.Object?,
  error: Str?,
  baseline: Baseline?,
}

## Snapshot changes and observations.
export type Snapshot = {repositories: List[Inspection], written: List[Path], deleted: List[Path]}

const unknown_version = "unknown"

pure pad(n: Int) -> Str {
  var result = ""
  for _ in range(n) { result += " " }
  result
}

## Render sorted JSON.
export pure render(value: Any, level: Int, pretty: Bool) -> Result[Str, Error] {
  if let Ok(obj) = value.require(intent.Object) {
    let keys = intent.sorted(obj.keys())
    return Ok("{}") when keys.is_empty()
    let items: List[Str] = collect {
      for key in keys {
        let prefix = if pretty { pad(level + 1) } else { "" }
        let sep = if pretty { ": " } else { ":" }
        yield prefix + codec.encode("json", key)? + sep + render(obj.get(key)?, level + 1, pretty)?
      }
    }
    let sep = if pretty { ",\n" } else { "," }
    let start = if pretty { "{\n" } else { "{" }
    let end = if pretty { "\n" + pad(level) + "}" } else { "}" }
    return Ok(start + items.join(sep) + end)
  }

  if let Ok(values) = value.require(List[Any]) {
    return Ok("[]") when values.is_empty()
    let items: List[Str] = collect {
      for item in values {
        let prefix = if pretty { pad(level + 1) } else { "" }
        yield prefix + render(item, level + 1, pretty)?
      }
    }
    let sep = if pretty { ",\n" } else { "," }
    let start = if pretty { "[\n" } else { "[" }
    let end = if pretty { "\n" + pad(level) + "]" } else { "]" }
    return Ok(start + items.join(sep) + end)
  }

  codec.encode("json", value)
}

pure valid(payload: intent.Object) -> Bool {
  guard let languages = intent.field(payload, "languages").require(List[Any]) else { return false }
  guard let _ = intent.field(payload, "totals").require(intent.Object) else { return false }
  for raw in languages {
    guard let language = raw.require(intent.Object) else { return false }
    guard let _ = intent.field(language, "name").require(Str) else { return false }
    guard let _ = intent.field(language, "file_count").require(Int) else { return false }
    guard let lines = intent.field(language, "lines").require(intent.Object) else { return false }
    for key in ["total", "code", "comment", "blank", "shebang"] {
      guard let _ = intent.field(lines, key).require(Int) else { return false }
    }
  }

  true
}

pure outcome(name: Str, state: State, commit: Str?, payload: intent.Object?, error: Str?) -> Inspection {
  {repository: name, state, commit, payload, error, baseline: null}
}

pure counts(report: intent.Object, side: Str, name: Str) -> Result[intent.Object, Error] {
  let languages: List[intent.Object] = collect {
    for language in intent.field(report, "languages").require(List[intent.Object])? {
      let counted = language.get(side)?
      continue when counted == null
      yield counted.require(intent.Object)?.set("name", intent.field(language, "name").require(Str)?)
    }
  }
  let totals = intent.object_at(intent.object_at(report, "totals")?, side)?
  Ok({languages, totals, paths: [name]})
}

# Fetch what a partial clone lacks in one request; loc would otherwise make git ask for each file separately.
proc hydrate(directory: Path, commit: Str) {
  let ids = set.from([entry.object_id for entry in git.tree(directory, commit)?.entries if entry.kind == .Blob]).to_list()
  let sizes = git.blob_sizes(directory, ids)?
  let absent = [id for id in ids if id not in sizes]
  return Ok(()) when absent.is_empty()
  let fetched = git.fetch_blobs(directory, absent)?
  let found = git.blob_sizes(directory, absent)?
  let missing = [id for id in absent if id not in found].len()
  fail f"{missing} files of {commit} are not in the partial clone and could not be fetched" unless fetched and missing == 0
  Ok(())
}

proc earlier(directory: Path, commit: Str, date: Str) -> Result[Baseline, Error] {
  let found = git.text(directory, ["rev-list", "-1", "--first-parent", f"--before={date}T00:00:00Z", commit])?.trim()
  if found == "" {
    let shallow = git.text(directory, ["rev-parse", "--is-shallow-repository"])?.trim()
    fail "the checkout is shallow" when shallow != "false"
    return Ok(Baseline(date:, state: .Absent, commit: null, payload: null, error: null))
  }

  hydrate(directory, found)
  Ok(Baseline(date:, state: .Counted, commit: found, payload: null, error: null))
}

# The recorded counts, when this loc version took them of this commit and baseline date. An unknown baseline is tried again.
proc recorded_counts(file: Path, name: Str, commit: Str, date: Str, version: Str) -> Inspection? {
  guard let content = file.read_text() else { return null }
  guard let decoded = codec.decode("json", content) else { return null }
  guard let row = decoded.require(intent.Object) else { return null }
  return null unless intent.field(row, "state") == state_text(.Complete) and intent.field(row, "commit") == commit
  return null unless version != unknown_version and intent.field(row, "loc_version") == version
  guard let payload = intent.field(row, "loc").require(intent.Object) else { return null }
  guard let base_row = intent.field(row, "baseline").require(intent.Object) else { return null }
  return null unless valid(payload) and intent.field(base_row, "date") == date
  let found = outcome(name, .Complete, commit, payload, null)
  if intent.field(base_row, "state") == earlier_text(.Absent) {
    return {...found, baseline: Baseline(date:, state: .Absent, commit: null, payload: null, error: null)}
  }

  return null unless intent.field(base_row, "state") == earlier_text(.Counted)
  guard let before = intent.field(base_row, "loc").require(intent.Object) else { return null }
  guard let base = intent.field(base_row, "commit").require(Str) else { return null }
  return null unless valid(before)
  {...found, baseline: Baseline(date:, state: .Counted, commit: base, payload: before, error: null)}
}

proc row_file(output: Path, name: Str) -> Path {
  let parts = name.split("/")
  fp"{output}/repos/{parts[0]}/{parts[1]}.json"
}

proc inspect(data: intent.Object, name: Str, date: Str, output: Path, version: Str) -> Inspection {
  guard let directory = checkout.location(data, name) else { |problem|
    return outcome(name, .Unavailable, null, null, problem.message)
  }
  return outcome(name, .Unavailable, null, null, "no checkout at the catalogued path") unless directory.is_dir() ?? false
  guard let commit = git_reads.default_commit(directory) else { |problem|
    return outcome(name, .Failed, null, null, problem.message)
  }
  guard let binary = process.which("loc") else {
    return outcome(name, .Failed, commit, null, "`loc` is required; build it from ~/repos/loc (cargo install --path .)")
  }
  if let known = recorded_counts(row_file(output, name), name, commit, date, version) { return known }
  guard let _ = hydrate(directory, commit) else { |problem|
    return outcome(name, .Failed, commit, null, problem.message)
  }
  let baseline = earlier(directory, commit, date) ?? { |problem|
    Baseline(date:, state: .Unknown, commit: null, payload: null, error: problem.message)
  }
  let from = baseline.commit ?? commit
  let execution = cd (directory) {
    run.capture --text --timeout=900s GIT_NO_LAZY_FETCH=1 $binary diff $from --to $commit --output json
  }
  guard let counted = execution else { |problem|
    return outcome(name, .Failed, commit, null, f"cannot run loc: {problem.message}")
  }
  if ! counted.status.ok {
    let detail = if counted.stderr != "" {
      counted.stderr
    } else if counted.stdout != "" {
      counted.stdout
    } else {
      f"loc exited {counted.status.exit_code() ?? 1}"
    }
    return outcome(name, .Failed, commit, null, detail.trim())
  }

  let parsed = codec.decode("json", counted.stdout)
  guard let decoded = parsed else { |problem|
    return outcome(name, .Failed, commit, null, f"loc produced invalid JSON: {problem.message}")
  }
  guard let report = decoded.require(intent.Object) else {
    return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape")
  }
  guard let before = counts(report, "from", name) else {
    return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape")
  }
  guard let payload = counts(report, "to", name) else {
    return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape")
  }
  return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape") unless valid(before) and valid(payload)
  {
    ...outcome(name, .Complete, commit, payload, null),
    baseline: if baseline.state == .Counted { {...baseline, payload: before} } else { baseline },
  }
}

pure earlier_text(state: Earlier) -> Str {
  match state {
    Counted => "counted"
    Absent => "absent"
    Unknown => "unknown"
  }
}

pure baseline_row(known: Baseline) -> intent.Object {
  {
    date: known.date,
    state: earlier_text(known.state),
    commit: known.commit,
    loc: known.payload,
    error: known.error,
  }
}

## The first day of the month three months before this one, so stored baselines change once a month.
export pure baseline_date(year: Int, month: Int) -> Str {
  let index = year * 12 + month - 4
  let found = index % 12 + 1
  f"{index / 12}-{if found < 10 { "0" } else { "" }}{found}-01"
}

## The name a state has in stored rows.
export pure state_text(state: State) -> Str {
  match state {
    Complete => "complete"
    Incomplete => "incomplete"
    Failed => "failed"
    Unavailable => "unavailable"
  }
}

proc write_changed(target: Path, content: Str) -> Result[Bool, Error] {
  return Ok(false) when (target.is_file() ?? false) and target.read_text()? == content
  target.dirname().mkdir()
  target.write_atomic(content)
  Ok(true)
}

proc loc_version() -> Result[Str, Error] {
  guard let binary = process.which("loc") else { return Ok(unknown_version) }
  let result = run.capture --text --timeout=30s $binary --version
  Ok(if result.stdout.trim() == "" { unknown_version } else { result.stdout.trim() })
}

## Count each repository's default branch now and at the start of a date, and persist the counts.
export proc snapshot(
  data: intent.Object,
  names: List[Str],
  output: Path,
  filtered: Bool,
  workers: Int,
  date: Str,
) -> Result[Snapshot, Error] {
  let jobs = if workers < 1 { 1 } else { workers }
  for name in names { let _ = checkout.location(data, name)? }
  let index = fp"{output}/index.json"
  let version = loc_version() ?? unknown_version
  var recorded: intent.Object = {}
  if index.is_file() ?? false {
    if let Ok(text) = index.read_text() {
      if let Ok(raw) = codec.decode("json", text) {
        if let Ok(obj) = raw.require(intent.Object) {
          recorded = intent.field(obj, "repositories").require(intent.Object) ?? {}
        }
      }
    }
  }

  let inspected = names |> par-map(jobs:) { |name| inspect(data, name, date, output, version) } |> collect()

  var entries: intent.Object = if filtered { recorded } else { {} }
  let written: List[Path] = collect {
    for item in inspected {
      let digest = hash.sha256(bytes.from_text(render(item.payload, 0, false)?)).hex()
      let previous = (recorded.get(item.repository) ?? null).require(intent.Object) ?? {}
      var commit = item.commit
      if (intent.field(previous, "state").require(Str) ?? "") == state_text(item.state) and (intent.field(
        previous,
        "loc_fingerprint",
      ).require(Str) ?? "") == digest {
        if let Ok(old_commit) = intent.field(previous, "commit").require(Str) { commit = old_commit }
      }

      entries = entries.set(item.repository, {commit, state: state_text(item.state), loc_fingerprint: digest})
      let target = row_file(output, item.repository)
      let row = {
        schema: 1,
        repository: item.repository,
        loc_version: version,
        commit: item.commit,
        state: state_text(item.state),
        loc: item.payload,
        baseline: if let known = item.baseline { baseline_row(known) } else { null },
        error: item.error,
      }
      yield target when write_changed(target, render(row, 0, true)? + "\n")
    }

    if write_changed(index, render({schema: 1, loc_version: version, repositories: entries}, 0, true)? + "\n") {
      yield index
    }
  }

  let root = fp"{output}/repos"
  let deleted: List[Path] = collect {
    if ! filtered and (root.is_dir() ?? false) {
      for owner in root.glob("*")? {
        continue when (owner.is_symlink() ?? false) or ! (owner.is_dir() ?? false)
        for file in owner.glob("*.json")? {
          continue when file.is_dir() ?? false
          let name = f"{owner.name()}/{file.name()}"
          let id = name[..name.count_chars() - 5]
          if ! (id in entries) {
            file.unlink()
            yield file
          }
        }

        if (owner.glob("*")? + owner.glob(".*")?).is_empty() { owner.remove_dir() }
      }
    }
  }
  Ok({repositories: inspected, written, deleted})
}
