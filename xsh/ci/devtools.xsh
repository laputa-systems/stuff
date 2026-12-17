##! Install pinned developer tools through Buildlib and prove PATH selections.
use tool_cache
use tool_install
use jsonout
use ownedpolicy

type Object = Map[Str, Any]
## One installed tool and the programs it supplies.
export type Installed = {tool: Str, tag: Str, version: Str, directory: Path, programs: List[Str]}
## A selected tool in Buildlib's receipt schema.
export type Selected = {programs: Map[Str, Str], tag: Str, version: Str}
## Selection receipt.
export type Receipt = {schema: Int, tools: Map[Str, Selected]}
## Receipt and ordered installed directories.
export type Outcome = {receipt: Receipt, directories: List[Path]}

pure field(row: Object, name: Str) -> Any { row.get(name) ?? null }
pure quote(text: Str) -> Str {
  if text != "" and rx"^[A-Za-z0-9_@%+=:,./-]+$".matches(text) { return text }
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}
## Produce the POSIX shell exports used by local development and CI.
export pure shell_lines(directories: List[Path]) -> Str {
  let joined = [f"{directory}" for directory in directories].join(":")
  "export PATH=" + quote(joined) + ":\"$PATH\"\nexport UV_PYTHON_DOWNLOADS=never\nexport UV_PYTHON_PREFERENCE=only-system\n"
}
## Choose locked tools with a native asset, folding the paired Kache engine.
export pure default_tools(names: List[Str], entries: Object, triple: Str) -> List[Str] {
  var selected: List[Str] = []
  for name in names {
    let item = field(entries, name).require(Object) ?? {}
    let assets = field(item, "assets").require(Object) ?? {}
    if triple in assets { selected += [name] }
  }
  if "kache" in selected and "kache-engine" in selected { selected = [name for name in selected if name != "kache-engine"] }
  selected
}
pure reports(output: Str, version: Str) -> Result[Bool, Error] {
  let escaped = version.replace(".", with: "\\.").replace("+", with: "\\+")
  Ok(regex.compile("(?:^|[^0-9.])" + escaped + "(?:$|[^0-9])")?.matches(output))
}
proc executable(location: Path) [fs] -> Bool {
  if let Ok(info) = fs.stat(location, follow_symlinks: true) { return info.kind != "dir" and (fs.access(location, execute: true) ?? false) }
  false
}
proc which(name: Str, search: Str) [fs] -> Path? {
  if "/" in name { let file = fp"{name}"; return if executable(file) { file } else { null } }
  return null when search == ""
  for dir in search.split(":") {
    let file = if dir == "" { fp"{name}" } else { fp"{dir}/{name}" }
    if executable(file) { return file }
  }
  null
}
## Validate selected program paths and versions, accumulating every selection failure.
export proc prove(installed: List[Installed], search: Str) [fs, process, error] -> Result[Receipt, Error] {
  var tools: Map[Str, Selected] = {}
  var errors: List[Str] = []
  for item in installed {
    var programs: Map[Str, Str] = {}
    for name in item.programs {
      let expected = item.directory / name
      guard let found = which(name, search) else { errors += [f"{item.tool}: {name} is not on PATH; want {expected}"]; continue }
      if found.resolve()? != expected.resolve()? {
        errors += [f"{item.tool}: {name} resolves to {found}, not the locked {expected}"]
        continue
      }
      if item.version != "" {
        let output = run.capture --text --timeout=60s $expected --version
        let combined = output.stdout + output.stderr
        if !reports(combined, item.version)? {
          let lines = combined.trim().split("\n")
          let first = if combined.trim() == "" { "no output" } else { lines[0] }
          errors += [f"{item.tool}: {expected} --version reports {ownedpolicy.repr(first)}, want {item.version}"]
          continue
        }
      }
      programs = programs.set(name, f"{expected}")
    }
    tools = tools.set(item.tool, Selected(programs:, tag: item.tag, version: item.version))
  }
  fail errors.join("\n") unless errors.is_empty()
  Ok(Receipt(schema: 1, tools:))
}
## Validate a Buildlib setup receipt against the selected tools.
export proc check_receipt(raw: Any, selected: Receipt) [fs, error] -> Result[Unit, Error] {
  let document = raw.require(Object) ?? {}
  guard field(document, "schema") is Int and field(document, "schema") is 1 else { fail "buildlib receipt is not schema 1" }
  guard let recorded = field(document, "tools").require(Object) else { fail "buildlib receipt is not schema 1" }
  var errors: List[Str] = []
  for item in selected.tools {
    guard let entry = field(recorded, item.key).require(Object) else { errors += [f"{item.key}: the buildlib receipt does not record it"]; continue }
    for name in ["tag", "version"] {
      let expected = if name == "tag" { item.value.tag } else { item.value.version }
      let value = field(entry, name).require(Str)
      if value is Err(_) or value? != expected {
        let shown = if let Ok(text) = value { ownedpolicy.repr(text) } else { "None" }
        errors += [f"{item.key}: the buildlib receipt records {name} {shown}, the lock {ownedpolicy.repr(expected)}"]
      }
    }
    guard let programs = field(entry, "programs").require(Object) else { errors += [f"{item.key}: the buildlib receipt records no programs"]; continue }
    for program in item.value.programs {
      let other = field(programs, program.key).require(Str)
      let valid = if let Ok(location) = other { (fp"{location}".resolve() ?? p"") == (fp"{program.value}".resolve() ?? p"?") } else { false }
      if !valid {
        let shown = if let Ok(location) = other { location } else { "None" }
        errors += [f"{item.key}: the buildlib receipt records {program.key} at {shown}, PATH selects {program.value}"]
      }
    }
  }
  fail errors.join("\n") unless errors.is_empty()
  Ok(())
}
## Download a release for Buildlib's size and digest checked installer.
export proc fetch_release(url: Str, size: Int, dest: Path) [net, error] -> Result[Unit, Error] {
  let _ = net.download({url, dest, max_body_bytes: size + 1, fail_status: true})?
  Ok(())
}
## Resolve or install locked tools, then prove the effective PATH and return a receipt.
export proc select(lock: Path, names: List[Str], cache: Path, install: Bool, search: Str, fetch: tool_install.Fetch = fetch_release) -> Result[Outcome, Error] {
  let triple = tool_cache.native_target()?
  guard let target = triple else { fail "no native tool target; pass --target TRIPLE" }
  let raw = codec.decode("json", lock.read_text()?)?.require(Object)?
  let entries = field(raw, "tools").require(Object)?
  let order = json.declared_keys(lock.read_text()?, path: ["tools"]) ?? entries.keys()
  let chosen = if install and names.is_empty() { default_tools(order, entries, target) } else { names }
  let _ = tool_cache.installation_plans(lock, chosen, target)?
  var installed: List[Installed] = []
  var directories: List[Path] = []
  for name in chosen {
    let directory = if install { tool_install.install(lock, name, cache, target, fetch)? } else { tool_cache.cached_directory(lock, name, cache, target)? }
    let entry = field(entries, name).require(Object)?
    installed += [Installed(tool: name, tag: field(entry, "tag").require(Str)?, version: field(entry, "version").require(Str)?, directory:, programs: tool_cache.program_names(name)?)]
    if directory not in directories { directories += [directory] }
  }
  let path = if install { [@[f"{dir}" for dir in directories], search].join(":") } else { search }
  Ok(Outcome(receipt: prove(installed, path)?, directories:))
}
## Format a selection receipt in Python's sorted, indented JSON layout.
export pure render(receipt: Receipt) -> Result[Str, Error] {
  var tools: Object = {}
  for row in receipt.tools {
    let entry: Object = {programs: row.value.programs, tag: row.value.tag, version: row.value.version}
    tools = tools.set(row.key, entry)
  }
  let output: Object = {schema: receipt.schema, tools}
  Ok(jsonout.sorted_value(output, 0)? + "\n")
}
