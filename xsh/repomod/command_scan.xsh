##! Scan shell command surfaces with the approved ast-grep build.

use command_surface as surface
use diagnostic
use ownedpolicy

const rules = "id: cmd\nlanguage: bash\nrule:\n  kind: command_name"
const builtins = [
  "!",
  "(",
  ")",
  ".",
  ":",
  "[",
  "[[",
  "]]",
  "{",
  "}",
  "alias",
  "bg",
  "bind",
  "break",
  "builtin",
  "caller",
  "case",
  "cd",
  "command",
  "compgen",
  "complete",
  "compopt",
  "continue",
  "coproc",
  "declare",
  "dirs",
  "disown",
  "do",
  "done",
  "elif",
  "else",
  "enable",
  "esac",
  "eval",
  "exec",
  "exit",
  "export",
  "fc",
  "fi",
  "fg",
  "for",
  "function",
  "getopts",
  "hash",
  "help",
  "history",
  "if",
  "in",
  "jobs",
  "let",
  "local",
  "logout",
  "mapfile",
  "popd",
  "pushd",
  "pwd",
  "read",
  "readonly",
  "return",
  "select",
  "set",
  "shift",
  "shopt",
  "source",
  "suspend",
  "then",
  "time",
  "times",
  "trap",
  "type",
  "typeset",
  "ulimit",
  "umask",
  "unalias",
  "unset",
  "until",
  "wait",
  "while",
]

type Object = Map[Str, Any]

pure field(value: Object, key: Str) -> Any { value.get(key) ?? null }

## Approved scanner version and baseline commands.
export type Policy = {ast_grep_version: Str, baseline: Set[Str]}

## One raw parser match and its byte offset in the assembled stream.
export type RawMatch = {text: Str, offset: Int, line: Str, column: Int}

## A command and its source location and arguments.
export type CallSite = {path: Str, kind: Str, line: Int, name: Str, arguments: List[Str]}

## An assembly and the matches collected from its separately parsed files.
export type Scanned = {assembly: surface.Assembly, matches: List[RawMatch]}

## Load an approved command policy.
export proc load_policy(file: Path) [fs, error] -> Result[Policy, Error] {
  let text = file.read_text() ?? { fail f"cannot load command baseline policy: {.message}" }
  let decoded = codec.decode("toml", text) ?? { fail f"cannot load command baseline policy: {.message}" }
  let document = decoded.require(Object) ?? {}
  let version = (field(document, "ast_grep_version").require(Str) ?? "").trim()
  fail "command-baseline.toml needs a non-empty ast_grep_version" when version == ""
  guard let commands = field(document, "commands").require(List[Any]) else {
    fail "command-baseline.toml commands must be a non-empty list of strings"
  }
  var baseline: Set[Str] = set.empty()
  fail "command-baseline.toml commands must be a non-empty list of strings" when commands.is_empty()
  for item in commands {
    let name = (item.require(Str) ?? "").trim()
    fail "command-baseline.toml commands must be a non-empty list of strings" when name == ""
    baseline = baseline.add(name)
  }

  Ok(Policy(ast_grep_version: version, baseline:))
}

## Load the command policy next to the selected fleet catalog.
export proc policy() [fs, env, error] -> Result[Policy, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  load_policy(catalog.parent() / "policy" / "command-baseline.toml")
}

proc expanded_user(value: Str) -> Str {
  return value unless value.starts_with("~")
  let pieces = value.split("/")
  let account = pieces[0][1..]
  var directory = ""
  if account == "" {
    directory = e"HOME" ?? ""
    if directory == "" { if let Ok(info) = user.current() { directory = f"{info.home}" } }
  } else if let Ok(info) = user.lookup(account) {
    directory = f"{info.home}"
  }

  return value when directory == ""
  let suffix = if pieces.len() > 1 { "/" + pieces[1..].join("/") } else { "" }
  directory + suffix
}

## Resolve and verify the configured ast-grep binary against fleet policy.
export proc require_ast_grep() [fs, process, env, error] -> Result[Path, Error] {
  let override = e"REPOMOD_AST_GREP" ?? ""
  var executable = p"."
  if override != "" {
    let expanded = expanded_user(override)
    executable = fp"{expanded}"
    fail f"REPOMOD_AST_GREP is not an executable file: {override}" unless executable.executable() ?? false
  } else {
    guard let found = process.which("ast-grep") else {
      fail "ast-grep is required to inventory shell commands; set REPOMOD_AST_GREP or install the pinned build on PATH"
    }
    executable = found
  }

  let expected = policy()?.ast_grep_version
  let result = try { run.capture --text --timeout=30s $executable --version } ?? {
    fail f"cannot run ast-grep --version: {.message}"
  }
  let pattern = rx"(?u)ast-grep\s+(\S+)"
  if ! result.status.ok or ! pattern.matches(result.stdout) {
    let shown = ownedpolicy.repr(result.stdout.trim())
    fail f"ast-grep --version failed or is unrecognized: {shown}"
  }

  let version = pattern.captures(result.stdout)[1]
  fail f"ast-grep {version} does not match the pinned version {expected} in fleet/policy/command-baseline.toml" when version != expected
  Ok(executable)
}

## Decode ast-grep matches, ignoring malformed individual entries.
export pure matches_from_json(source: Str) -> Result[List[RawMatch], Error] {
  let decoded = codec.decode("json", source) ?? { fail f"ast-grep returned invalid JSON: {.message}" }
  guard let entries = decoded.require(List[Any]) else { fail "ast-grep returned a non-list JSON document" }
  let result: List[RawMatch] = collect {
    for raw in entries {
      guard let entry = raw.require(Object) else { continue }
      guard let text = field(entry, "text").require(Str) else { continue }
      let region = field(entry, "range").require(Object) ?? {}
      let offsets = field(region, "byteOffset").require(Object) ?? {}
      guard let offset = field(offsets, "start").require(Int) else { continue }
      let position = field(region, "start").require(Object) ?? {}
      let column = field(position, "column").require(Int) ?? 0
      let line = field(entry, "lines").require(Str) ?? ""
      yield RawMatch(text:, offset:, line:, column:)
    }
  }
  Ok(result)
}

## Run one independent Bash parse using an already validated binary.
export proc scan(data: Bytes, binary: Path) [process, error] -> Result[List[RawMatch], Error] {
  let result = try {
    run.capture --bytes --timeout=300s $binary scan --inline-rules $rules --json=compact --stdin < $data
  } ?? { fail f"cannot run ast-grep scan: {.message}" }
  if ! result.status.ok {
    let detail = diagnostic.lossy(result.stderr).trim()
    let status = if result.status.signaled() {
      0 - (result.status.signal_number() ?? 0)
    } else {
      result.status.exit_code() ?? 1
    }
    let shown = if detail == "" { f"exit {status}" } else { detail }
    fail f"ast-grep scan failed: {shown}"
  }

  let output = result.stdout.utf8() ?? { fail f"ast-grep returned invalid JSON: {.message}" }
  matches_from_json(output)
}

## Assemble surfaces and scan each file separately to contain Bash parser errors.
export proc scan_files(files: List[surface.SurfaceFile], binary: Path? = null) -> Result[Scanned, Error] {
  let assembly = surface.assemble(files)?
  return Ok(Scanned(assembly:, matches: [])) when assembly.data.is_empty()
  let executable = if binary == null { require_ast_grep()? } else { binary }
  let matches: List[RawMatch] = collect {
    for span in assembly.spans {
      let data = assembly.data[span.start..span.end]
      for hit in scan(data, executable)? {
        yield RawMatch(text: hit.text, offset: hit.offset + span.start, line: hit.line, column: hit.column)
      }
    }
  }
  Ok(Scanned(assembly:, matches:))
}

pure span_at(assembly: surface.Assembly, offset: Int) -> surface.Span? {
  var low = 0
  var high = assembly.spans.len()
  while low < high {
    let middle = (low + high) / 2
    if assembly.spans[middle].start <= offset { low = middle + 1 } else { high = middle }
  }

  return null when low == 0
  let found = assembly.spans[low - 1]
  if offset < found.end { found } else { null }
}

pure defined_functions(assembly: surface.Assembly, span: surface.Span) -> List[Str] {
  let contents = diagnostic.lossy(assembly.data[span.start..span.end])
  let definition = rx"(?mu)^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*\([ \t]*\)[ \t]*(?:\{|$)"
  let keyword = rx"(?mu)^\s*function[ \t]+([A-Za-z_][A-Za-z0-9_]*)"
  var names: List[Str] = [definition.captures(hit.text)[1] for hit in definition.find(contents)]
  for hit in keyword.find(contents) { names += [keyword.captures(hit.text)[1]] }
  names
}

pure normalize(value: Str) -> Str? {
  let trimmed = value.trim()
  return null when trimmed == ""
  let name = trimmed.split("/")[-1]
  if rx"^[A-Za-z0-9_][A-Za-z0-9_.+-]*$".matches(name) { name } else { null }
}

pure source_line(assembly: surface.Assembly, offset: Int) -> Int {
  var low = 0
  var high = assembly.marks.len()
  while low < high {
    let middle = (low + high) / 2
    if assembly.marks[middle].offset <= offset { low = middle + 1 } else { high = middle }
  }

  return 1 when low == 0
  let mark = assembly.marks[low - 1]
  let preceding = diagnostic.lossy(assembly.data[mark.offset..offset])
  mark.line + preceding.split("\n").len() - 1
}

pure arguments(hit: RawMatch) -> Str {
  let line = hit.line
  return "" when line == ""
  let end = hit.column + hit.text.count_chars()
  if hit.column >= 0 and end <= line.count_chars() and line[hit.column..end] == hit.text { return line[end..].trim() }
  let byte_index = line.find(hit.text)
  return "" when byte_index == null
  let start = line.byte_slice(0, byte_index).count_chars()
  line[start + hit.text.count_chars()..].trim()
}

enum Quote { Unquoted, Single, Double }

pure shlex_words(source: Str) -> List[Str]? {
  var mode: Quote = .Unquoted
  var word = ""
  var active = false
  var index = 0
  let punctuation = "();<>|&"
  let result: List[Str] = collect {
    while index < source.count_chars() {
      let c = source[index..index + 1]
      index += 1
      if mode == .Single {
        if c == "'" { mode = .Unquoted } else { word += c }
        continue
      }

      if mode == .Double {
        if c == "\"" {
          mode = .Unquoted
          continue
        }

        if c == "\\" {
          return null when index == source.count_chars()
          let next = source[index..index + 1]
          index += 1
          if next != "\"" and next != "\\" { word += "\\" }
          word += next
        } else {
          word += c
        }

        continue
      }

      if c in [" ", "\t", "\r", "\n"] {
        if active {
          yield word
          word = ""
          active = false
        }
      } else if c in ["'", "\""] {
        mode = if c == "'" { .Single } else { .Double }
        active = true
      } else if c == "\\" {
        return null when index == source.count_chars()
        word += source[index..index + 1]
        index += 1
        active = true
      } else if c in punctuation {
        if active {
          yield word
          word = ""
          active = false
        }

        var punct = c
        while index < source.count_chars() and source[index..index + 1] in punctuation {
          punct += source[index..index + 1]
          index += 1
        }

        yield punct
      } else {
        word += c
        active = true
      }
    }

    return null unless mode == .Unquoted
    yield word when active
  }
  result
}

## Split shell arguments with Python shlex punctuation and malformed-quote fallback.
export pure argument_words(source: Str) -> List[Str] {
  return [] when source == ""
  let fallback = [item.text for item in rx"(?u)\S+".find(source)]
  let words = shlex_words(source) ?? fallback
  let result: List[Str] = collect {
    for word in words {
      break when word.starts_with(";") or word.starts_with("|") or word.starts_with(")") or word == "&" or word.starts_with(
        "&&",
      )
      yield word
    }
  }
  result
}

## Convert parser matches to source-located external command calls.
export pure sites(assembly: surface.Assembly, matches: List[RawMatch]) -> List[CallSite] {
  var functions: Map[Str, List[Str]] = {}
  for span in assembly.spans { functions = functions.set(span.path, defined_functions(assembly, span)) }
  let result: List[CallSite] = collect {
    for hit in matches {
      guard let span = span_at(assembly, hit.offset) else { continue }
      guard let name = normalize(hit.text) else { continue }
      continue when name in builtins or name in (functions.get(span.path) ?? [])
      yield CallSite(
        path: span.path,
        kind: span.kind,
        line: source_line(assembly, hit.offset),
        name:,
        arguments: argument_words(arguments(hit)),
      )
    }
  }
  result
}

## Collect external command calls from command surfaces.
export proc call_sites(files: List[surface.SurfaceFile]) -> Result[List[CallSite], Error] {
  let scanned = scan_files(files)?
  Ok(sites(scanned.assembly, scanned.matches))
}

## Aggregate counts and distinct argument strings for one source file.
export type FileCommands = {kind: Str, counts: Map[Str, Int], arguments: Map[Str, Set[Str]]}

## Count external commands and record their unparsed argument strings by file.
export pure file_commands(
  assembly: surface.Assembly,
  matches: List[RawMatch],
) -> Result[Map[Str, FileCommands], Error] {
  var functions: Map[Str, List[Str]] = {}
  for span in assembly.spans { functions = functions.set(span.path, defined_functions(assembly, span)) }
  var result: Map[Str, FileCommands] = {}
  for hit in matches {
    guard let span = span_at(assembly, hit.offset) else { continue }
    guard let name = normalize(hit.text) else { continue }
    continue when name in builtins or name in (functions.get(span.path) ?? [])
    let entry = result.get(span.path) ?? FileCommands(kind: span.kind, counts: {}, arguments: {})
    fail f"conflicting surface kinds for {span.path}" unless entry.kind == span.kind
    let counts = entry.counts.set(name, (entry.counts.get(name) ?? 0) + 1)
    let raw = arguments(hit)
    var by_name = entry.arguments
    if raw != "" { by_name = by_name.set(name, (by_name.get(name) ?? set.empty()).add(raw)) }
    result = result.set(span.path, FileCommands(kind: entry.kind, counts:, arguments: by_name))
  }

  Ok(result)
}
