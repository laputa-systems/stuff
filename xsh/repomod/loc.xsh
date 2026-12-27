##! Snapshot line counts for catalogued repositories.
use fleet.checkout
use fleet.intent
use git_reads
use stdlib.git

## An inspection outcome.
## Incomplete is a complete inspection that could not judge some files; only the language inventory reports it.
export enum State { Complete, Incomplete, Failed, Unavailable }

## The days a daily history covers, both included. A day stands for the default branch at its start, 00:00 UTC.
export type Window = {since: Str, through: Str}

## The default branch's code lines by language from the start of a date until the next step. Counts are null when that tree could not be counted, and the error says why.
export type Step = {date: Str, commit: Str?, tree: Str?, code: Map[Str, Int]?, error: Str?}

## Every change of the default branch's tree between days, oldest first. Before the first step the branch had no commit.
export type History = {since: Str, steps: List[Step]}

## An inspected repository. Only a complete one has a history. A reused one is what its row already records.
export type Inspection = {
  repository: Str,
  state: State,
  commit: Str?,
  payload: intent.Object?,
  error: Str?,
  history: History?,
  reused: Bool,
}

## Snapshot changes and observations.
export type Snapshot = {repositories: List[Inspection], written: List[Path], deleted: List[Path]}

const unknown_version = "unknown"

# How loc counts a tree. Its result depends only on the tree, this and the loc version, so counts recorded under another value are not reused.
const counting = ["revisions", "--no-config", "--output", "json-compact"]

const day_seconds = 86400

type Day = {date: Str, start: Int}

type Pick = {date: Str, commit: Str, tree: Str}

type Recorded = {commit: Str, payload: intent.Object, history: History}

type Counts = {payload: intent.Object, code: Map[Str, Int]}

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
  {repository: name, state, commit, payload, error, history: null, reused: false}
}

pure code_lines(payload: intent.Object) -> Result[Map[Str, Int], Error] {
  var code: Map[Str, Int] = {}
  for language in intent.field(payload, "languages").require(List[intent.Object])? {
    let lines = intent.field(intent.object_at(language, "lines")?, "code").require(Int)?
    code = code.set(intent.field(language, "name").require()?, lines) unless lines == 0
  }

  Ok(code)
}

# The commit each day starts from: the first on the first-parent log, newest first, made before that day. Days with the same tree share a pick, dated by the oldest and naming the newest commit.
pure picks(log: Str, days: List[Day]) -> Result[List[Pick], Error] {
  var chosen: List[Pick] = []
  var index = days.len() - 1
  for line in log.split("\n") {
    break when index < 0 or line == ""
    let fields = line.split(" ")
    let made = fields[2] as Int
    while index >= 0 and made < days[index].start {
      if ! chosen.is_empty() and chosen[0].tree == fields[1] {
        chosen = [{...chosen[0], date: days[index].date}, @chosen[1..]]
      } else {
        chosen = [Pick(date: days[index].date, commit: fields[0], tree: fields[1]), @chosen]
      }
      index -= 1
    }
  }

  Ok(chosen)
}

# The objects of these trees that a partial clone lacks, without fetching them.
proc lacking(directory: Path, trees: List[Str]) -> Result[List[Str], Error] {
  let listed = git.text(directory, ["rev-list", "--objects", "--no-object-names", "--missing=print", @trees])?
  Ok([line[1..] for line in listed.split("\n") if line.starts_with("?")])
}

# Fetch what a partial clone lacks of all these trees in one request, and return the trees still incomplete. Without this loc would make git ask for each file separately.
proc hydrate(directory: Path, trees: List[Str]) -> Result[Set[Str], Error] {
  let whole: Set[Str] = set.empty()
  return Ok(whole) when trees.is_empty()
  let partial = git.text(directory, ["config", "--default", "false", "--get", "remote.origin.promisor"])?.trim()
  return Ok(whole) when partial != "true"
  let absent = lacking(directory, trees)?
  return Ok(whole) when absent.is_empty()
  # Told which commits this clone has, a server takes it to have their files too and does not send them.
  let _ = env ({
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: "fetch.negotiationAlgorithm",
    GIT_CONFIG_VALUE_0: "noop",
  }) { git.fetch_blobs(directory, absent)? }?
  return Ok(whole) when lacking(directory, trees)?.is_empty()
  Ok(set.from([tree for tree in trees if ! lacking(directory, [tree])?.is_empty()]))
}

# Count whole trees, by ID.
proc count(directory: Path, name: Str, trees: List[Str]) -> Result[Map[Str, Counts], Error] {
  return Ok({}) when trees.is_empty()
  guard let binary = process.which("loc") else {
    fail "`loc` is required; build it from ~/repos/loc (cargo install --path .)"
  }
  let execution = cd (directory) {
    run.capture --text --timeout=900s GIT_NO_LAZY_FETCH=1 $binary @counting @trees
  }
  guard let counted = execution else { |problem| fail f"cannot run loc: {problem.message}" }
  if ! counted.status.ok {
    fail if counted.stderr != "" {
      counted.stderr.trim()
    } else if counted.stdout != "" {
      counted.stdout.trim()
    } else {
      f"loc exited {counted.status.exit_code() ?? 1}"
    }
  }

  guard let decoded = codec.decode("json", counted.stdout) else { |problem|
    fail f"loc produced invalid JSON: {problem.message}"
  }
  var found: Map[Str, Counts] = {}
  let shape = "loc produced an unexpected JSON shape"
  guard let report = decoded.require(intent.Object) else { fail shape }
  guard let revisions = intent.field(report, "revisions").require(List[intent.Object]) else { fail shape }
  for revision in revisions {
    guard let tree = intent.field(revision, "revision").require(Str) else { fail shape }
    let payload: intent.Object = {
      languages: intent.field(revision, "languages"),
      totals: intent.field(revision, "totals"),
      paths: [name],
    }
    fail shape unless valid(payload)
    found = found.set(tree, Counts(payload:, code: code_lines(payload)?))
  }

  fail shape unless [tree for tree in trees if tree not in found].is_empty()
  Ok(found)
}

pure read_step(value: Any) -> Result[Step, Error] {
  let row = value.require(intent.Object)?
  Ok(
    Step(
      date: intent.field(row, "date").require()?,
      commit: intent.field(row, "commit").require()?,
      tree: intent.field(row, "tree").require()?,
      code: intent.field(row, "code").require()?,
      error: intent.field(row, "error").require()?,
    ),
  )
}

## Read a stored history.
export pure read_history(value: Any) -> Result[History, Error] {
  let row = value.require(intent.Object)?
  Ok(
    History(
      intent.field(row, "since").require()?,
      [read_step(step)? for step in intent.field(row, "steps").require(List[Any])?],
    ),
  )
}

# What a row records, when this loc version took its counts the same way.
proc recorded_counts(file: Path, version: Str) -> Recorded? {
  return null when version == unknown_version
  guard let content = file.read_text() else { return null }
  guard let decoded = codec.decode("json", content) else { return null }
  guard let row = decoded.require(intent.Object) else { return null }
  return null unless intent.field(row, "state") == state_text(.Complete) and intent.field(row, "loc_version") == version
  return null unless intent.field(row, "counting") == counting.join(" ")
  guard let commit = intent.field(row, "commit").require(Str) else { return null }
  guard let payload = intent.field(row, "loc").require(intent.Object) else { return null }
  guard let history = read_history(intent.field(row, "history")) else { return null }
  return null unless valid(payload)
  Recorded(commit:, payload:, history:)
}

# Whether a history needs nothing for any later day: every tree is counted, and the last day already starts from the head.
pure settled(known: Recorded, commit: Str, since: Str) -> Bool {
  let steps = known.history.steps
  known.commit == commit and known.history.since == since and ! steps.is_empty() and steps[-1].commit == commit and [
    step
    for step in steps
    if step.code == null
  ].is_empty()
}

proc row_file(output: Path, name: Str) -> Path {
  let parts = name.split("/")
  fp"{output}/repos/{parts[0]}/{parts[1]}.json"
}

proc examine(directory: Path, name: Str, commit: Str, days: List[Day], known: Recorded?) -> Result[Inspection, Error] {
  let log = git.text(directory, ["log", "--first-parent", "--format=%H %T %ct", commit])?
  let head = log.split("\n", maxsplit: 1)[0].split(" ")[1]
  let chosen = picks(log, days)?
  var code: Map[Str, Map[Str, Int]] = {}
  if let old = known {
    for step in old.history.steps {
      if let tree = step.tree { if let lines = step.code { code = code.set(tree, lines) } }
    }
  }

  let current = if known?.commit == commit { known?.payload } else { null }
  if let payload = current { code = code.set(head, code_lines(payload)?) }
  let wanted = set.from([
    @[head for _ in [0] if current == null],
    @[pick.tree for pick in chosen if pick.tree not in code],
  ])
  let incomplete = hydrate(directory, wanted.to_list())?
  fail f"files of {commit} are not in the partial clone and could not be fetched" when head in incomplete
  let counted = count(directory, name, [tree for tree in wanted.to_list() if tree not in incomplete])?
  for {key: tree, value} in counted { code = code.set(tree, value.code) }
  var steps: List[Step] = [
    Step(
      ...pick,
      code: code.get(pick.tree) ?? null,
      error: if pick.tree in code { null } else { "some of its files are not in the partial clone and could not be fetched" },
    )
    for pick in chosen
  ]
  if steps.is_empty() or steps[0].date != days[0].date {
    if git.text(directory, ["rev-parse", "--is-shallow-repository"])?.trim() != "false" {
      steps = [Step(date: days[0].date, commit: null, tree: null, code: null, error: "the checkout is shallow"), @steps]
    }
  }

  Ok({
    ...outcome(name, .Complete, commit, current ?? counted.get(head)?.payload, null),
    history: History(since: days[0].date, steps:),
  })
}

proc inspect(data: intent.Object, name: Str, days: List[Day], output: Path, version: Str) -> Inspection {
  guard let directory = checkout.location(data, name) else { |problem|
    return outcome(name, .Unavailable, null, null, problem.message)
  }
  return outcome(name, .Unavailable, null, null, "no checkout at the catalogued path") unless directory.is_dir() ?? false
  guard let commit = git_reads.default_commit(directory) else { |problem|
    return outcome(name, .Failed, null, null, problem.message)
  }
  let known = recorded_counts(row_file(output, name), version)
  if let old = known {
    if settled(old, commit, days[0].date) {
      return {...outcome(name, .Complete, commit, old.payload, null), history: old.history, reused: true}
    }
  }

  examine(directory, name, commit, days, known) ?? { |problem|
    outcome(name, .Failed, commit, null, problem.message)
  }
}

## The first day of the month three months before this one, so a history covers at least 89 days and its start moves once a month.
export pure history_start(year: Int, month: Int) -> Str {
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

# Each step takes one line, so a new day is a one-line change.
pure history_text(history: History) -> Result[Str, Error] {
  let steps: List[Str] = collect {
    for step in history.steps {
      let row: intent.Object = {date: step.date, commit: step.commit, tree: step.tree, code: step.code, error: step.error}
      yield "\n   " + render(row, 0, false)?
    }
  }
  let end = if steps.is_empty() { "" } else { "\n  " }
  Ok(f"{{\n  \"since\": {render(history.since, 0, false)?},\n  \"steps\": [{steps.join(",")}{end}]\n }}")
}

pure row_text(item: Inspection, version: Str) -> Result[Str, Error] {
  let row: intent.Object = {
    schema: 2,
    repository: item.repository,
    loc_version: version,
    counting: counting.join(" "),
    commit: item.commit,
    state: state_text(item.state),
    loc: item.payload,
    error: item.error,
  }
  let fields = {key: render(value, 1, true)? for {key, value} in row}
  let written = fields.set("history", if let known = item.history { history_text(known)? } else { "null" })
  let lines = [" " + render(key, 0, false)? + ": " + written.get(key)? for key in intent.sorted(written.keys())]
  Ok("{\n" + lines.join(",\n") + "\n}\n")
}

proc covered(window: Window) -> Result[List[Day], Error] {
  let first = midnight(window.since)?
  let last = midnight(window.through)?
  fail f"a history cannot run from {window.since} to {window.through}" when last < first
  Ok([
    Day(time.format((first + index * day_seconds) * 1000000000, "%Y-%m-%d", utc: true)?, first + index * day_seconds)
    for index in range((last - first) / day_seconds + 1)
  ])
}

proc midnight(date: Str) -> Result[Int, Error] {
  let parts = rx"^([0-9]{4})-([0-9]{2})-([0-9]{2})$".captures(date)
  fail f"not a date: {date}" when parts.is_empty()
  Ok(time.from_calendar(parts[1] as Int, parts[2] as Int, parts[3] as Int, utc: true)? / 1000000000)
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

## Count each repository's default branch now and at the start of every day of a window, and persist the counts. A tree already recorded is not counted again.
export proc snapshot(
  data: intent.Object,
  names: List[Str],
  output: Path,
  filtered: Bool,
  workers: Int,
  window: Window,
) -> Result[Snapshot, Error] {
  let days = covered(window)?
  let jobs = if workers < 1 { 1 } else { workers }
  for name in names { let _ = checkout.location(data, name)? }
  let index = fp"{output}/index.json"
  let version = loc_version() ?? unknown_version
  var recorded: intent.Object = {}
  var span: Any = {since: window.since, through: window.through}
  if index.is_file() ?? false {
    if let Ok(text) = index.read_text() {
      if let Ok(raw) = codec.decode("json", text) {
        if let Ok(obj) = raw.require(intent.Object) {
          recorded = intent.field(obj, "repositories").require(intent.Object) ?? {}
          # Only a full snapshot takes every repository to the last day.
          if filtered and intent.field(obj, "history") != null { span = intent.field(obj, "history") }
        }
      }
    }
  }

  let inspected = names |> par-map(jobs:) { |name| inspect(data, name, days, output, version) } |> collect()

  var entries: intent.Object = if filtered { recorded } else { {} }
  let written: List[Path] = collect {
    for item in inspected {
      if item.reused {
        if let Ok(entry) = recorded.get(item.repository) {
          entries = entries.set(item.repository, entry)
          continue
        }
      }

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
      yield target when write_changed(target, row_text(item, version)?)
    }

    if write_changed(index, render({schema: 2, loc_version: version, history: span, repositories: entries}, 0, true)? + "\n") {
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
