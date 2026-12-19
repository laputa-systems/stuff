##! Snapshot line counts for catalogued repositories.
use fleet.checkout
use fleet.intent

## An inspection outcome.
## Incomplete is a complete inspection that could not judge some files; only the language inventory reports it.
export enum State { Complete, Incomplete, Failed, Unavailable }

## An inspected repository.
export type Inspection = {repository: Str, state: State, commit: Str?, payload: intent.Object?, error: Str?}

## Snapshot changes and observations.
export type Snapshot = {repositories: List[Inspection], written: List[Path], deleted: List[Path]}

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
  {repository: name, state, commit, payload, error}
}

type GitResult = {ok: Bool, stdout: Str, stderr: Str}

proc git_ref(directory: Path) -> Result[GitResult, Error] {
  let result = run.capture --text --timeout=120s git -C $directory rev-parse --verify \
    "refs/remotes/origin/HEAD^{commit}"
  Ok({ok: result.status.ok, stdout: result.stdout, stderr: result.stderr})
}

proc inspect(data: intent.Object, name: Str) -> Inspection {
  guard let directory = checkout.location(data, name) else { |problem|
    return outcome(name, .Unavailable, null, null, problem.message)
  }
  return outcome(name, .Unavailable, null, null, "no checkout at the catalogued path") unless directory.is_dir() ?? false
  guard let result = git_ref(directory) else { |problem|
    return outcome(name, .Failed, null, null, f"cannot resolve refs/remotes/origin/HEAD: {problem.message}")
  }
  if ! result.ok {
    return outcome(name, .Failed, null, null, "cannot resolve refs/remotes/origin/HEAD: " + result.stderr.trim())
  }

  let commit = result.stdout.trim()
  return outcome(name, .Failed, null, null, "git returned an invalid origin/HEAD object id") unless rx"^(?:[0-9a-f]{40}|[0-9a-f]{64})$".matches(
    commit,
  )
  guard let binary = process.which("loc") else {
    return outcome(name, .Failed, commit, null, "`loc` is required; build it from ~/repos/loc (cargo install --path .)")
  }
  let execution = cd (directory) { run.capture --text --timeout=900s $binary --git . --output json }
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
  guard let payload = decoded.require(intent.Object) else {
    return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape")
  }
  return outcome(name, .Failed, commit, null, "loc produced an unexpected JSON shape") unless valid(payload)
  outcome(name, .Complete, commit, payload.set("paths", [name]), null)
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
  guard let binary = process.which("loc") else { return Ok("unknown") }
  let result = run.capture --text --timeout=30s $binary --version
  Ok(if result.stdout.trim() == "" { "unknown" } else { result.stdout.trim() })
}

## Inspect and persist line counts.
export proc snapshot(
  data: intent.Object,
  names: List[Str],
  output: Path,
  filtered: Bool,
  workers: Int,
) -> Result[Snapshot, Error] {
  let jobs = if workers < 1 { 1 } else { workers }
  for name in names { let _ = checkout.location(data, name)? }
  let inspected = names |> par-map(jobs:) { |name| inspect(data, name) } |> collect()
  let index = fp"{output}/index.json"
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

  var entries: intent.Object = if filtered { recorded } else { {} }
  var written = []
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
    let parts = item.repository.split("/")
    let target = fp"{output}/repos/{parts[0]}/{parts[1]}.json"
    let row = {
      schema: 1,
      repository: item.repository,
      commit: item.commit,
      state: state_text(item.state),
      loc: item.payload,
      error: item.error,
    }
    if write_changed(target, render(row, 0, true)? + "\n") { written += [target] }
  }

  let version = loc_version() ?? "unknown"
  if write_changed(index, render({schema: 1, loc_version: version, repositories: entries}, 0, true)? + "\n") {
    written += [index]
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
