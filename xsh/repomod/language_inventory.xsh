##! Inventory the first-party scripting languages of catalogued repositories, from each default
##! branch's committed tree, with the role of each file and the entry points XSH can still replace.

use command_scan
use fleet.checkout
use fleet.intent
use git_reads
use language_class as class
use language_policy
use loc
use stdlib.git

## A catalogued repository and its tags.
export type Repository = {name: Str, tags: List[Str]}

## One repository's inspection: its dataset row, or why it has none.
export type Inspected = {repository: Str, state: loc.State, commit: Str?, row: intent.Object?, error: Str?}

## Snapshot changes and observations.
export type Snapshot = {repositories: List[Inspected], written: List[Path], deleted: List[Path]}

## The remaining work a repository's dataset row reports.
export type Totals = {
  eligible_files: Int,
  executables: Int,
  ci_runs: Int,
  make_recipes: Int,
  by_language: Map[Str, Int],
  interpreters: List[Str],
  legacy_runtimes: List[Str],
}

# The part of a stored dataset row the summary reads.
type Stored = {repository: Str, state: Str, totals: Totals?}

## A stored dataset row: a repository, how its inspection ended, and its remaining work if it completed.
export type Row = {repository: Str, state: loc.State, totals: Totals?}

# An interpreter a file or command surface depends on, and the role of that file. The surface is a
# command surface kind, "shebang" or "exec".
type Dependency = {interpreter: Str, surface: Str, path: Str, count: Int, role: Str}

## Where a committed file builds an XSH program into a native executable.
export type NativeBuild = {path: Str, line: Int}

# One repository's described row and whether every file the inventory needed could be judged.
type Checked = {row: intent.Object, complete: Bool}

const max_text_bytes = 1048576
const native_build = "cargo dev native +[^ ]+\\.xsh|\"dev\", +\"native\""
const native_build_files = ["*.xsh", "*.sh", "*.yml", "*.yaml", "Makefile", "*.mk", ":!*_test.xsh"]
const all_states: List[loc.State] = [.Complete, .Incomplete, .Failed, .Unavailable]

pure outcome(name: Str, state: loc.State, commit: Str?, row: intent.Object?, error: Str?) -> Inspected {
  {repository: name, state, commit, row, error}
}

pure path_key(row: class.FileRow) -> Str { row.path }

pure entry_key(row: class.Entry) -> Str { f"{row.path}\0{1000000 + row.line}" }

pure bump(counts: Map[Str, Int], key: Str) -> Map[Str, Int] {
  counts.set(key, (counts.get(key) ?? 0) + 1)
}

pure by_role(files: List[class.FileRow]) -> intent.Object {
  var counts: intent.Object = {}
  for row in files {
    let language = class.language_name(row.language)
    let current: Map[Str, Int] = (counts.get(language) ?? {}).require(Map[Str, Int]) ?? {}
    counts = counts.set(language, bump(current, class.role_name(row.role)))
  }

  counts
}

pure shape_counts(entries: List[class.Entry], kind: class.Kind) -> Map[Str, Int] {
  var counts: Map[Str, Int] = {}
  for row in entries { if row.kind == kind { counts = bump(counts, class.shape_name(row.shape)) } }
  counts
}

pure interpreter_rows(found: class.Inspection, sites: List[command_scan.CallSite]) -> List[Dependency] {
  let roles = {[row.path]: class.role_name(row.role) for row in found.files}
  var counts: Map[Str, Int] = {}
  for site in sites {
    if let interpreter = class.interpreter_of(site.name) {
      counts = bump(counts, f"{class.interpreter_name(interpreter)}\0{site.kind}\0{site.path}")
    }
  }

  for item in found.needs {
    counts = bump(counts, f"{class.interpreter_name(item.interpreter)}\0{class.origin_name(item.origin)}\0{item.path}")
  }

  let keys = counts.keys() |> sort |> collect()
  let rows: List[Dependency] = collect {
    for key in keys {
      let fields = key.split("\0")
      yield Dependency(interpreter: fields[0], surface: fields[1], path: fields[2], count: counts.get(key) ?? 0, role: roles.get(fields[2]) ?? class.role_name(.Orchestration))
    }
  }
  rows
}

## Build one repository's dataset row from its classified files and scanned commands.
export pure describe(
  repository: Repository,
  found: class.Inspection,
  sites: List[command_scan.CallSite],
  compiled: List[NativeBuild] = [],
) -> intent.Object {
  let eligible = [row for row in found.files if row.role == .Orchestration and class.legacy_language(row.language)]
  let files = [
    {path: row.path, language: class.language_name(row.language), lines: row.lines, executable: row.executable}
    for row in eligible |> sort-by(path_key) |> collect()
  ]
  let ordered = found.entries |> sort-by(entry_key) |> collect()
  let entries = [
    {
      kind: class.kind_name(row.kind),
      path: row.path,
      line: row.line,
      name: row.name,
      shape: class.shape_name(row.shape),
      command: row.command,
    }
    for row in ordered
    if row.eligible
  ]
  var languages: Map[Str, Int] = {}
  for row in eligible { languages = bump(languages, class.language_name(row.language)) }
  let interpreters = interpreter_rows(found, sites)
  let names = set.from([item.interpreter for item in interpreters]) |> sort |> collect()
  let runs = [class.role_name(.Orchestration), class.role_name(.Bootstrap)]
  let legacy = set.from([item.interpreter for item in interpreters if item.role in runs]) |> sort |> collect()
  let ci_runs = [row for row in entries if row.kind == class.kind_name(.CiRun)].len()
  {
    tags: repository.tags,
    files: by_role(found.files),
    eligible: {
      files,
      entries,
    },
    shapes: {
      ci_runs: shape_counts(found.entries, .CiRun),
      make_recipes: shape_counts(found.entries, .MakeRecipe),
    },
    interpreters,
    compiled,
    problems: [{path: item.path, fault: class.fault_name(item.fault)} for item in found.problems],
    totals: {
      eligible_files: files.len(),
      executables: [row for row in eligible if row.executable].len(),
      ci_runs,
      make_recipes: entries.len() - ci_runs,
      by_language: languages,
      interpreters: names,
      legacy_runtimes: legacy,
    },
  }
}

## Classify a committed tree, reading only the files the classifier wants. A blob a partial clone
## lacks is fetched first; one that stays missing, is over a mebibyte or is not UTF-8 text is left
## unread, and the inspection reports it as a problem when the inventory needed it.
export proc committed(
  directory: Path,
  ctx: class.Context,
  commit: Str,
) [process, error] -> Result[class.Inspection, Error] {
  let tree = git.tree(directory, commit)?
  let blobs = [entry for entry in tree.entries if entry.kind == .Blob]
  let wanted = [entry for entry in blobs if class.wants_text(ctx, entry.path)]
  let ids = [entry.object_id for entry in wanted]
  var sizes = git.blob_sizes(directory, ids)?
  let absent = [entry.object_id for entry in wanted if ! (entry.object_id in sizes)]
  if ! absent.is_empty() and git.fetch_blobs(directory, absent) { sizes = git.blob_sizes(directory, ids)? }
  let readable = [entry for entry in wanted if (sizes.get(entry.object_id) ?? max_text_bytes + 1) <= max_text_bytes]
  let contents = git.read_blobs(directory, [entry.object_id for entry in readable])?
  var texts: Map[Str, Str] = {}
  for entry in readable {
    guard let data = contents.get(entry.object_id) else { continue }
    if let Ok(text) = data.utf8() { texts = texts.set(entry.path, text) }
  }

  let found = class.inspect(ctx, [entry.path for entry in blobs], texts, [entry.path for entry in blobs if entry.executable])
  let unnamed: List[class.Problem] = [{path: name.decode_lossy(), fault: .Unread} for name in tree.undecodable]
  Ok({...found, problems: found.problems + unnamed})
}

## Find the committed files that build an XSH program natively. A comment that mentions the command isn't a build.
export proc native_builds(directory: Path, commit: Str) [process, error] -> Result[List[NativeBuild], Error] {
  let args = ["grep", "--null", "-n", "-I", "-E", native_build, commit, "--", @native_build_files]
  let result = run.capture --text --timeout=120s GIT_TERMINAL_PROMPT=0 git -C $directory @args
  let code = result.status.exit_code()?
  fail f"git grep exited {code}: {result.stderr.trim()}" when code > 1
  let found: List[NativeBuild] = collect {
    for line in result.stdout.split("\n") {
      let fields = line.split("\0")
      continue when line == ""
      fail "git grep printed an unexpected record" when fields.len() < 3
      yield NativeBuild(fields[0][commit.count_chars() + 1..], fields[1] as Int) unless fields[2].trim().starts_with("#")
    }
  }
  Ok(found)
}

proc inspect_tree(
  directory: Path,
  repository: Repository,
  policy: language_policy.Policy,
  commit: Str,
) [fs, process, env, error] -> Result[Checked, Error] {
  let ctx = language_policy.context(policy, repository.name, repository.tags)
  let found = committed(directory, ctx, commit)?
  Ok(
    Checked(describe(repository, found, command_scan.call_sites(found.surfaces)?, native_builds(directory, commit)?), found.problems.is_empty()),
  )
}

proc inspect(
  data: intent.Object,
  repository: Repository,
  policy: language_policy.Policy,
) [fs, process, env, error] -> Inspected {
  let name = repository.name
  guard let directory = checkout.location(data, name) else { |problem|
    return outcome(name, .Unavailable, null, null, problem.message)
  }
  return outcome(name, .Unavailable, null, null, "no checkout at the catalogued path") unless directory.is_dir() ?? false
  guard let commit = git_reads.default_commit(directory) else { |problem|
    return outcome(name, .Failed, null, null, problem.message)
  }
  guard let checked = inspect_tree(directory, repository, policy, commit) else { |problem|
    return outcome(name, .Failed, commit, null, problem.message)
  }
  return outcome(name, .Complete, commit, checked.row, null) when checked.complete
  outcome(name, .Incomplete, commit, checked.row, "some files could not be judged: see problems")
}

proc write_changed(target: Path, content: Str) [fs, error] -> Result[Bool, Error] {
  return Ok(false) when (target.is_file() ?? false) and target.read_text()? == content
  target.dirname().mkdir()
  target.write_atomic(content)
  Ok(true)
}

proc stale_files(root: Path, entries: intent.Object) [fs, error] -> Result[List[Path], Error] {
  var deleted = []
  return Ok(deleted) unless root.is_dir() ?? false
  for owner in root.glob("*")? {
    continue when (owner.is_symlink() ?? false) or ! (owner.is_dir() ?? false)
    for file in owner.glob("*.json")? {
      continue when file.is_dir() ?? false
      let name = f"{owner.name()}/{file.name()}"
      if ! (name[..name.count_chars() - 5] in entries) {
        file.unlink()
        deleted += [file]
      }
    }

    if (owner.glob("*")? + owner.glob(".*")?).is_empty() { owner.remove_dir() }
  }

  Ok(deleted)
}

# The dataset row stored for an inspected repository: its outcome fields, then the described row.
pure persisted(item: Inspected) -> intent.Object {
  var row: intent.Object = {
    schema: 1,
    repository: item.repository,
    commit: item.commit,
    state: loc.state_text(item.state),
    error: item.error,
  }
  for field in item.row ?? {} { row = row.set(field.key, field.value) }
  row
}

## Inspect the selected repositories and persist their dataset rows under output.
export proc snapshot(
  data: intent.Object,
  repositories: List[Repository],
  policy: language_policy.Policy,
  output: Path,
  filtered: Bool,
  workers: Int,
) [fs, process, env, error] -> Result[Snapshot, Error] {
  fail "workers must be at least one" when workers < 1
  for repository in repositories { let _ = checkout.location(data, repository.name)? }
  let inspected = repositories |> par-map(jobs: workers) { |repository| inspect(data, repository, policy) } |> collect()
  let index = fp"{output}/index.json"
  var entries: intent.Object = {}
  if filtered and (index.is_file() ?? false) {
    let raw = codec.decode("json", index.read_text()?)?.require(intent.Object)?
    entries = intent.field(raw, "repositories").require(intent.Object) ?? {}
  }

  for item in inspected {
    let digest = hash.sha256(bytes.from_text(loc.render(item.row, 0, false)?)).hex()
    entries = entries.set(
      item.repository,
      {commit: item.commit, state: loc.state_text(item.state), fingerprint: digest},
    )
  }

  let rows: List[Path] = collect {
    for item in inspected {
      let parts = item.repository.split("/")
      let target = fp"{output}/repos/{parts[0]}/{parts[1]}.json"
      yield target when write_changed(target, loc.render(persisted(item), 0, true)? + "\n")
    }
  }
  let written = if write_changed(index, loc.render({schema: 1, repositories: entries}, 0, true)? + "\n") {
    [@rows, index]
  } else {
    rows
  }
  let deleted = if filtered { [] } else { stale_files(fp"{output}/repos", entries)? }
  Ok({repositories: inspected, written, deleted})
}

pure parse_state(text: Str) -> Result[loc.State, Error] {
  for state in all_states { return Ok(state) when loc.state_text(state) == text }
  fail f"unknown language inventory state {text}"
}

## Read the stored rows of the selected repositories; a repository without one is unavailable.
export proc read(output: Path, names: List[Str]) [fs, error] -> Result[List[Row], Error] {
  let rows: List[Row] = collect {
    for name in names {
      let parts = name.split("/")
      let file = fp"{output}/repos/{parts[0]}/{parts[1]}.json"
      if file.is_file() ?? false {
        let stored = codec.decode("json", file.read_text()?)?.require(Stored)?
        yield Row(repository: stored.repository, state: parse_state(stored.state)?, totals: stored.totals)
      } else {
        yield Row(repository: name, state: .Unavailable, totals: null)
      }
    }
  }
  Ok(rows)
}

pure padded(text: Str, width: Int) -> Str {
  var result = text
  for _ in range(width - text.count_chars()) { result += " " }
  result
}

pure remaining(totals: Totals) -> Int {
  totals.eligible_files + totals.ci_runs + totals.make_recipes
}

pure order(row: Row) -> Str {
  let total = if let found = row.totals { remaining(found) } else { 0 }
  f"{1000000 - total}\0{row.repository.lower()}"
}

pure language_count(totals: Totals, language: class.Language) -> Int {
  totals.by_language.get(class.language_name(language)) ?? 0
}

## Render the summary table, fleet totals included; repositories without remaining work are listed
## only when everything is requested.
export pure summary(rows: List[Row], everything: Bool) -> List[Str] {
  var lines = [
    f"{padded("repository", 40)} {padded("py", 5)}{padded("ts", 5)}{padded("js", 5)}{padded("sh", 5)}{padded("ci", 5)}{padded("make", 6)}interpreters",
  ]
  var python = 0
  var typescript = 0
  var javascript = 0
  var shell = 0
  var ci = 0
  var make = 0
  var executables = 0
  for row in (rows |> sort-by(order) |> collect()) {
    guard let totals = row.totals else { continue }
    python += language_count(totals, .Python)
    typescript += language_count(totals, .TypeScript)
    javascript += language_count(totals, .JavaScript)
    shell += language_count(totals, .Shell)
    ci += totals.ci_runs
    make += totals.make_recipes
    executables += totals.executables
    continue when remaining(totals) == 0 and ! everything
    let counts = [
      language_count(totals, .Python),
      language_count(totals, .TypeScript),
      language_count(totals, .JavaScript),
      language_count(totals, .Shell),
      totals.ci_runs,
    ]
    let columns = [padded(f"{count}", 5) for count in counts].join("")
    lines += [
      f"{padded(row.repository, 40)} {columns}{padded(f"{totals.make_recipes}", 6)}{totals.interpreters.join(", ")}",
    ]
  }

  let outcomes = [
    f"{loc.state_text(state)} {[row for row in rows if row.state == state].len()}"
    for state in all_states
  ]
  lines += [f"{rows.len()} repositories ({outcomes.join(", ")})"]
  lines += [
    f"eligible files: python {python}, typescript {typescript}, javascript {javascript}, shell {shell}; executables among them {executables}",
  ]
  lines += [f"eligible CI run blocks {ci}; eligible Make recipes {make}"]
  lines
}
