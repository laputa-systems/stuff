##! Classify first-party scripting by language and role, and find the entry points XSH can still replace.
##!
##! The heuristics are deliberately simple: a path decides most roles, a file's first lines decide
##! the rest, and a small exception table in fleet/policy/language-policy.toml names what they get
##! wrong. Callers supply the paths and file text, so one classifier serves the committed-tree
##! inventory and the working-tree rule.

use command_surface as surface
use fnmatch

## Languages the classifier recognizes in first-party files.
export enum Language {
    Python,
    TypeScript,
    JavaScript,
    Shell,
    Make,
    Xsh,
}

## What a file is for. Only Orchestration is eligible for XSH; scripts under docs are recorded
## evidence and count as Application. Bootstrap is the POSIX sh that
## acquires and execs the pinned runtime, Config is necessary tool or shell configuration, and
## Build is a real Make file-dependency graph or thin shim.
export enum Role {
    Orchestration,
    Application,
    Vendored,
    Oracle,
    Bootstrap,
    Config,
    Build,
}

## What one command line or block does: delegate to XSH or Make, run one tool, run a legacy
## interpreter or first-party script, compose commands inline, or (Make only) build a file graph.
export enum Shape {
    ViaXsh,
    ViaMake,
    Tool,
    Legacy,
    Script,
    Graph,
}

## Interpreters whose runtime dependence the inventory records.
export enum Interpreter {
    Cpython,
    Node,
    Bun,
    Deno,
    Tsx,
    Bash,
    Zsh,
    Perl,
    Ruby,
}

## Where a CI or Make entry point lives.
export enum Kind { CiRun, MakeRecipe }

const skipped_dirs = [
  ".git",
  ".venv",
  ".work",
  "__pycache__",
  "dist",
  "fixtures",
  "node_modules",
  "site-packages",
  "target",
  "testdata",
  "venv",
]
const vendored_dirs = [
  "extern",
  "external",
  "third-party",
  "third_party",
  "thirdparty",
  "upstream",
  "vendor",
  "vendors",
]
const script_dirs = [
  ".github",
  "bin",
  "buildsys",
  "ci",
  "deploy",
  "devtools",
  "hack",
  "ops",
  "release",
  "script",
  "scripts",
  "tasks",
  "tools",
]
const documentation_dirs = ["doc", "docs"]
const launchers = ["buildlib-run", "fleet", "repomod", "xsh", "xsh-run", "xsht"]
const wrappers = ["exec", "nice", "sudo", "time"]
const script_suffixes = [".sh", ".bash", ".py", ".js", ".mjs", ".cjs", ".ts", ".mts"]
const config_suffixes = [".config.js", ".config.mjs", ".config.cjs", ".config.ts", ".config.mts"]
const declaration_suffixes = [".d.ts", ".d.mts", ".d.cts", ".min.js"]
const quoted = rx"'[^']*'|\x22[^\x22]*\x22"
const composition = rx"&&|\|\||;|\||\$\(|\x60|<<|^(?:if|for|while|case|until)\b"
const assignment = rx"^[A-Za-z_][A-Za-z0-9_]*=\S*$"
const variable = rx"^[A-Za-z_][A-Za-z0-9_]*\s*[:?+]?="
const headline = rx"^(?:build|install|release|bootstrap)\b"

## A path-scoped role exception from the language policy.
export type Exception = {repository: Str, path: Str, role: Role, reason: Str}

## What the classifier needs to know about a repository.
export type Context = {repository: Str, tags: List[Str], exceptions: List[Exception]}

## A first-party file with its language and role. Lines and executable are known only for files
## whose text was read; executable means the file starts with a shebang.
export type FileRow = {path: Str, language: Language, role: Role, lines: Int, executable: Bool}

## A CI run block or Make recipe, the first line of its command, and whether XSH could replace it.
export type Entry = {
  kind: Kind,
  path: Str,
  line: Int,
  name: Str,
  shape: Shape,
  command: Str,
  eligible: Bool,
}

## A recognized interpreter named by a first-party file's shebang.
export type Shebang = {path: Str, interpreter: Interpreter}

## Everything one repository's paths and text yield.
export type Inspection = {
  files: List[FileRow],
  entries: List[Entry],
  shebangs: List[Shebang],
  surfaces: List[surface.SurfaceFile],
}

type Target = {name: Str, line: Int, prerequisites: List[Str]}

## The lowercase name used in the dataset and the policy.
export pure language_name(language: Language) -> Str {
  match language {
    Python => "python"
    TypeScript => "typescript"
    JavaScript => "javascript"
    Shell => "shell"
    Make => "make"
    Xsh => "xsh"
  }
}

## The lowercase name used in the dataset and the policy.
export pure role_name(role: Role) -> Str {
  match role {
    Orchestration => "orchestration"
    Application => "application"
    Vendored => "vendored"
    Oracle => "oracle"
    Bootstrap => "bootstrap"
    Config => "config"
    Build => "build"
  }
}

## The lowercase name used in the dataset.
export pure shape_name(shape: Shape) -> Str {
  match shape {
    ViaXsh => "xsh"
    ViaMake => "make"
    Tool => "tool"
    Legacy => "legacy"
    Script => "script"
    Graph => "graph"
  }
}

## The lowercase name used in the dataset.
export pure interpreter_name(interpreter: Interpreter) -> Str {
  match interpreter {
    Cpython => "python"
    Node => "node"
    Bun => "bun"
    Deno => "deno"
    Tsx => "tsx"
    Bash => "bash"
    Zsh => "zsh"
    Perl => "perl"
    Ruby => "ruby"
  }
}

## The lowercase name used in the dataset.
export pure kind_name(kind: Kind) -> Str {
  match kind {
    CiRun => "ci-run"
    MakeRecipe => "make-recipe"
  }
}

## Parse a policy role name; an unknown name is null so the loader can report it.
export pure parse_role(text: Str) -> Role? {
  let all: List[Role] = [.Orchestration, .Application, .Vendored, .Oracle, .Bootstrap, .Config, .Build]
  for candidate in all { return candidate when role_name(candidate) == text }

  null
}

## The languages whose first-party orchestration XSH replaces.
export pure legacy_language(language: Language) -> Bool {
  match language {
    Python => true
    TypeScript => true
    JavaScript => true
    Shell => true
    Make => false
    Xsh => false
  }
}

## Whether a command shape is inline or legacy orchestration that XSH could replace.
export pure eligible_shape(shape: Shape) -> Bool {
  match shape {
    Legacy => true
    Script => true
    ViaXsh => false
    ViaMake => false
    Tool => false
    Graph => false
  }
}

pure parts(path: Str) -> List[Str] { path.split("/") }

pure basename(path: Str) -> Str { parts(path)[-1] }

pure directories(path: Str) -> List[Str] {
  let all = parts(path)
  all[..all.len() - 1]
}

pure extension(path: Str) -> Str {
  let pieces = basename(path).split(".")
  if pieces.len() < 2 or (pieces[0] == "" and pieces.len() == 2) { "" } else { pieces[-1].lower() }
}

pure has_dir(path: Str, names: List[Str]) -> Bool {
  for part in directories(path) { return true when part in names }
  false
}

## Whether a glob compiles; the policy loader rejects one that does not, so `matches` never meets it.
export pure valid_glob(pattern: Str) -> Bool {
  regex.compile(fnmatch.glob_regex(pattern)) is Ok(_)
}

pure matches(pattern: Str, path: Str) -> Bool {
  guard let expression = regex.compile(fnmatch.glob_regex(pattern)) else { return false }
  expression.matches(path)
}

## Whether any glob matches the path. A glob matches the whole path, and "*" crosses directories.
export pure any_match(patterns: List[Str], path: Str) -> Bool {
  for pattern in patterns { return true when matches(pattern, path) }
  false
}

pure suffixed(name: Str, suffixes: List[Str]) -> Bool {
  for suffix in suffixes { return true when name.ends_with(suffix) }
  false
}

## The language a path's name implies, or null for other files.
export pure path_language(path: Str) -> Language? {
  let name = basename(path)
  return .Make when name in ["Makefile", "makefile", "GNUmakefile"] or extension(path) == "mk"
  return null when suffixed(name, declaration_suffixes)
  let known: Map[Str, Language] = {
    py: .Python,
    ts: .TypeScript,
    tsx: .TypeScript,
    mts: .TypeScript,
    cts: .TypeScript,
    js: .JavaScript,
    jsx: .JavaScript,
    mjs: .JavaScript,
    cjs: .JavaScript,
    sh: .Shell,
    bash: .Shell,
    zsh: .Shell,
    ash: .Shell,
    ksh: .Shell,
    xsh: .Xsh,
  }
  if let Ok(found) = known.get(extension(path)) { return found }
  null
}

## The program a shebang line names, looking through env; null without a shebang.
export pure shebang_program(text: Str) -> Str? {
  let first = text.split("\n")[0]
  return null unless first.starts_with("#!")
  let found = [word.text for word in rx"\S+".find(first[2..])]
  return null when found.is_empty()
  var index = 0
  if basename(found[0]) == "env" {
    index = 1
    while index < found.len() and (found[index].starts_with("-") or assignment.matches(found[index])) { index += 1 }
  }

  return null when index >= found.len()
  let name = basename(found[index])
  if rx"^python[0-9.]*$".matches(name) { "python" } else { name }
}

## The language a shebang program runs, or null for an unrecognized one.
export pure program_language(program: Str) -> Language? {
  return .Python when program == "python"
  return .JavaScript when program in ["node", "nodejs", "bun", "deno"]
  return .TypeScript when program in ["tsx", "ts-node"]
  return .Shell when program in ["sh", "bash", "dash", "ash", "zsh", "ksh"]
  return .Xsh when program == "xsh"
  null
}

## The interpreter a program name runs, or null when the inventory does not track it.
export pure interpreter_of(program: Str) -> Interpreter? {
  let name = basename(program)
  return .Cpython when rx"^python[0-9.]*$".matches(name)
  let known: Map[Str, Interpreter] = {
    node: .Node,
    nodejs: .Node,
    bun: .Bun,
    deno: .Deno,
    tsx: .Tsx,
    "ts-node": .Tsx,
    bash: .Bash,
    zsh: .Zsh,
    perl: .Perl,
    ruby: .Ruby,
  }
  if let Ok(found) = known.get(name) { return found }
  null
}

pure significant(text: Str) -> List[Str] {
  var pending = ""
  let lines = collect {
    for raw in text.split("\n") {
      let line = pending + raw.trim()
      if line.ends_with("\\") {
        pending = line[..line.count_chars() - 1] + " "
        continue
      }

      pending = ""
      continue when line == "" or line.starts_with("#") or line.starts_with("set -") or line.starts_with("set +")
      yield line
    }
  }
  lines
}

pure command_words(command: Str) -> List[Str] {
  var found = [word.text for word in rx"\S+".find(command)]
  while ! found.is_empty() and (assignment.matches(found[0]) or found[0] in wrappers) { found = found[1..] }
  found
}

pure launcher(word: Str) -> Bool {
  basename(word) in launchers or word.ends_with(".xsh")
}

pure script_path(word: Str) -> Bool {
  suffixed(word, script_suffixes) or word.starts_with("./")
}

## The shape of one logical command line.
export pure command_shape(command: Str) -> Shape {
  return .Script when composition.matches(quoted.replace(command, with: "''"))
  let found = command_words(command)
  return .Tool when found.is_empty()
  let program = basename(found[0])
  return .ViaXsh when launcher(found[0])
  return .ViaMake when program == "make"
  if program in ["sh", "bash", "zsh", "dash"] {
    let operands = [word for word in found[1..] if ! word.starts_with("-")]
    return .ViaXsh when ! operands.is_empty() and launcher(operands[0])
    return .Legacy
  }

  return .Legacy when interpreter_of(program) != null or script_path(found[0])
  if program == "uv" and found.len() > 2 and found[1] == "run" and (interpreter_of(found[2]) != null or script_path(
    found[2],
  )) {
    return .Legacy
  }

  .Tool
}

## The shape of a run block or recipe: more than one command line is inline orchestration.
export pure block_shape(lines: List[Str]) -> Shape {
  return .Tool when lines.is_empty()
  return .Script when lines.len() > 1
  command_shape(lines[0])
}

pure snippet(lines: List[Str]) -> Str {
  let first = if lines.is_empty() { "" } else { lines[0] }
  if first.count_chars() > 100 { first[..100] + "..." } else { first }
}

pure phony_names(lines: List[Str]) -> Set[Str] {
  var names: Set[Str] = set.empty()
  var index = 0
  while index < lines.len() {
    var line = lines[index]
    index += 1
    continue unless line.starts_with(".PHONY")
    while line.trim().ends_with("\\") and index < lines.len() {
      line = line.trim()[..line.trim().count_chars() - 1] + " " + lines[index]
      index += 1
    }

    let colon = line.find(":") ?? -1
    continue when colon < 0
    for name in line[colon + 1..].split(" ") { names = names.add(name.trim()) }
  }

  names
}

pure header(line: Str, number: Int) -> Target? {
  return null when line == "" or line.starts_with("\t") or line.starts_with("#") or line.starts_with(" ")
  return null when line.starts_with(".")
  let colon = line.find(":") ?? -1
  return null when colon <= 0
  let name = line[..colon].trim()
  return null when "=" in name
  let rest = line[colon + 1..]
  return null when rest.starts_with("=") or rest.starts_with(":")
  let after = rx"\s+".replace(rest, with: " ").trim()
  let uncommented = if "#" in after { after[..after.find("#") ?? after.count_chars()].trim() } else { after }
  return null when variable.matches(uncommented)
  let first = name.split(" ")[0]
  return null when first in [
    "ifeq",
    "ifneq",
    "ifdef",
    "ifndef",
    "else",
    "endif",
    "define",
    "endef",
    "include",
    "-include",
    "export",
    "override",
  ]
  Target(first, number, [word.text for word in rx"\S+".find(uncommented)])
}

pure file_like(word: Str) -> Bool {
  "." in word or "/" in word or "%" in word
}

pure make_entries(path: Str, text: Str, eligible: Bool) -> List[Entry] {
  let lines = text.split("\n")
  let phony = phony_names(lines)
  let targets: List[Target] = collect {
    for index, line in lines {
      if let found = header(line, index + 1) { yield found }
    }
  }

  var commands: Map[Str, List[Str]] = {}
  var starts: Map[Str, Int] = {}
  for fragment in surface.located("makefile", path, text) ?? [] {
    var owner = ""
    for target in targets { if target.line < fragment.line { owner = target.name } }
    continue when owner == ""
    commands = commands.set(owner, [@commands.get(owner) ?? [], fragment.text])
    if ! (owner in starts) { starts = starts.set(owner, fragment.line) }
  }

  let rows: List[Entry] = collect {
    for target in targets {
      let recipe = commands.get(target.name) ?? []
      continue when recipe.is_empty()
      let automatic = ! [line for line in recipe if "$@" in line or "$<" in line or "$^" in line].is_empty()
      let prerequisite_files = ! [word for word in target.prerequisites if file_like(word)].is_empty()
      let graph = ! (target.name in phony) and (file_like(target.name) or automatic or prerequisite_files)
      let shape: Shape = if graph { .Graph } else { block_shape(recipe) }
      yield Entry(
        kind: .MakeRecipe,
        path:,
        line: starts.get(target.name) ?? target.line,
        name: target.name,
        shape:,
        command: snippet(recipe),
        eligible: eligible and eligible_shape(shape),
      )
    }
  }
  rows
}

pure workflow_entries(path: Str, text: Str, eligible: Bool) -> List[Entry] {
  let rows: List[Entry] = collect {
    # A workflow that cannot be parsed has no run blocks to inventory.
    for fragment in surface.located("workflow", path, text) ?? [] {
      let lines = significant(fragment.text)
      let shape = block_shape(lines)
      yield Entry(
        kind: .CiRun,
        path:,
        line: fragment.line,
        name: "run",
        shape:,
        command: snippet(lines),
        eligible: eligible and eligible_shape(shape),
      )
    }
  }
  rows
}

## Whether a shell file only acquires the pinned XSH runtime and execs it: it execs XSH and either
## verifies a digest or is a few lines long.
export pure bootstrap(text: Str) -> Bool {
  let lines = significant(text)
  let execs = ! [line for line in lines if line.starts_with("exec ") or " exec " in line].is_empty()
  return false unless "xsh" in text.lower() and execs
  let verifies = "sha256" in text or "checksum" in text.lower() or "digest" in text.lower()
  verifies or lines.len() <= 15
}

pure config_name(path: Str) -> Bool {
  let name = basename(path)
  name.starts_with(".") or extension(path) in ["zsh", "fish"] or suffixed(name, config_suffixes)
}

pure workflow_path(path: Str) -> Bool {
  path.starts_with(".github/workflows/") and extension(path) in ["yml", "yaml"]
}

## The role the exception table assigns to a path, or null when no exception names it.
export pure exception_role(ctx: Context, path: Str) -> Role? {
  for exception in ctx.exceptions {
    return exception.role when exception.repository == ctx.repository and matches(exception.path, path)
  }

  null
}

## The role of a file of the given language. Text is null when it was not read.
export pure role(ctx: Context, path: Str, language: Language, text: Str?) -> Role {
  if let declared = exception_role(ctx, path) { return declared }
  return .Vendored when has_dir(path, vendored_dirs)
  return .Vendored when "fork" in ctx.tags and ! path.starts_with(".github/")
  return .Oracle when ! [part for part in parts(path) if "oracle" in part.lower()].is_empty()
  return .Application when has_dir(path, documentation_dirs) and language != .Make
  return .Build when language == .Make
  if language == .Shell {
    if let source = text { return .Bootstrap when bootstrap(source) }
    return .Config when config_name(path)
    return .Orchestration
  }

  return .Config when config_name(path)
  return .Orchestration when "build" in ctx.tags
  return .Orchestration when has_dir(path, script_dirs)
  let top_level = directories(path).is_empty()
  let named = headline.matches(basename(path))
  if top_level and named { .Orchestration } else { .Application }
}

## Whether the classifier needs a file's text: shell and Make files, workflows, extensionless
## files, and scripts it would otherwise call orchestration (for their lines and shebang).
export pure wants_text(ctx: Context, path: Str) -> Bool {
  return false when has_dir(path, skipped_dirs)
  return true when workflow_path(path)
  let declared = exception_role(ctx, path)
  let vendored = declared == .Vendored or (declared == null and (has_dir(path, vendored_dirs) or ("fork" in ctx.tags and ! path.starts_with(
    ".github/",
  ))))
  return false when vendored
  return true when ! ("." in basename(path))
  guard let language = path_language(path) else { return false }
  return true when language == .Shell or language == .Make
  legacy_language(language) and role(ctx, path, language, null) == .Orchestration
}

pure line_count(text: Str) -> Int {
  let count = text.split("\n").len()
  if text.ends_with("\n") { count - 1 } else { count }
}

pure file_language(path: Str, text: Str?) -> Language? {
  if let found = path_language(path) { return found }
  return null when "." in basename(path)
  guard let source = text else { return null }
  guard let program = shebang_program(source) else { return null }
  program_language(program)
}

## Classify every path whose language or surface is recognized. A path missing from texts is
## classified without its text.
export pure inspect(ctx: Context, paths: List[Str], texts: Map[Str, Str]) -> Inspection {
  var files: List[FileRow] = []
  var entries: List[Entry] = []
  var shebangs: List[Shebang] = []
  var surfaces: List[surface.SurfaceFile] = []
  for path in paths {
    continue when has_dir(path, skipped_dirs)
    let text: Str? = if let Ok(found) = texts.get(path) { found } else { null }
    if workflow_path(path) {
      let declared = exception_role(ctx, path)
      if let source = text {
        entries += workflow_entries(path, source, declared == null or declared == .Orchestration)
        if let found = surface.surface_file(path, source) { surfaces += [found] }
      }

      continue
    }

    guard let language = file_language(path, text) else { continue }
    let assigned = role(ctx, path, language, text)
    var settled = assigned
    var executable = false
    var lines = 0
    if let source = text {
      lines = line_count(source)
      if let program = shebang_program(source) {
        executable = true
        if let interpreter = interpreter_of(program) { shebangs += [Shebang(path:, interpreter:)] }
      }
    }

    if assigned != .Vendored {
      if let source = text {
        if let found = surface.surface_file(path, source) { surfaces += [found] }
        if language == .Make {
          let declared = exception_role(ctx, path)
          let rows = make_entries(path, source, declared == null or declared == .Orchestration)
          entries += rows
          if declared == null and ! [row for row in rows if row.eligible].is_empty() { settled = .Orchestration }
        }
      }
    }

    files += [FileRow(path:, language:, role: settled, lines:, executable:)]
  }

  Inspection(files:, entries:, shebangs:, surfaces:)
}
