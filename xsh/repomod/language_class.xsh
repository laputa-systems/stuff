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

## Why a file the inventory needs could not be judged: its text was not available, or it did not parse.
export enum Fault { Unread, Malformed }

## How a dependency on an interpreter shows: the file's shebang, or an exec of the interpreter.
export enum Origin { Shebang, Exec }

const skipped_dirs = [
  ".git",
  ".venv",
  ".work",
  "__pycache__",
  "dist",
  "node_modules",
  "site-packages",
  "target",
  "venv",
]
const fixture_dirs = ["fixture", "fixtures", "testdata"]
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
const xsh_launchers = ["fleet", "repomod", "xsh", "xsh-library-run", "xsh-run", "xsht"]
const runner_programs = ["npx", "bunx", "pnpx", "uvx"]
const package_managers = ["bun", "npm", "pnpm", "yarn"]
const runner_subcommands = ["dlx", "exec", "x"]
const environment_words = ["xsh", "product", "runtime", "seed"]
const interpreter_words = rx"(?i)\b(?:python[0-9.]*|nodejs|node|bun|deno|perl|ruby|tsx|ts-node)\b"
const redirection = rx"^[0-9]*[<>]"
const verification = rx"(?i)sha256|checksum|digest"
const decoration = rx"[\$\{\}\(\)\x22']"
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

## A first-party file with its language and role. Lines are known only for files whose text was read;
## executable is the file's mode.
## Covered means the policy declares a role for the file other than orchestration, or it is POSIX sh that
## only acquires and execs XSH; the legacy-scripting rule reports a new file that is not covered.
export type FileRow = {path: Str, language: Language, role: Role, lines: Int, executable: Bool, covered: Bool}

## A CI run block or Make recipe, the first line of its command, and whether XSH could replace it.
## Eligible counts it in the inventory by the heuristic roles; uncovered is what the rule reports,
## judged by the policy alone. Content is the normalized commands, to compare blocks across commits.
export type Entry = {
  kind: Kind,
  path: Str,
  line: Int,
  name: Str,
  shape: Shape,
  command: Str,
  content: Str,
  eligible: Bool,
  uncovered: Bool,
}

## A recognized interpreter a first-party file depends on, by its shebang or an exec of it.
export type Needs = {path: Str, interpreter: Interpreter, origin: Origin}

## A file the inventory needed to judge but could not.
export type Problem = {path: Str, fault: Fault}

## Everything one repository's paths and text yield.
export type Inspection = {
  files: List[FileRow],
  entries: List[Entry],
  needs: List[Needs],
  surfaces: List[surface.SurfaceFile],
  problems: List[Problem],
}

type Target = {name: Str, line: Int, prerequisites: List[Str]}

# Entries read from one workflow or Makefile, and why it could not be read if it could not.
type Parsed = {entries: List[Entry], fault: Fault?}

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

## The lowercase name used in the dataset.
export pure fault_name(fault: Fault) -> Str {
  match fault {
    Unread => "unread"
    Malformed => "malformed"
  }
}

## The lowercase name used in the dataset.
export pure origin_name(origin: Origin) -> Str {
  match origin {
    Shebang => "shebang"
    Exec => "exec"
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

# Plain prefixes and exact paths, the usual policy globs, are compared directly; any other glob is compiled.
pure matches(pattern: Str, path: Str) -> Bool {
  let open = "?" in pattern or "[" in pattern
  let stem = pattern[..pattern.count_chars() - 1]
  return true when pattern == "*"
  return path.starts_with(stem) when ! open and pattern.ends_with("*") and ! ("*" in stem)
  return path == pattern when ! open and ! ("*" in pattern)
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

## The interpreter a program name runs, or null when the inventory does not track it. A shell or
## Make variable that names an interpreter, such as "$python" or $(PYTHON), runs it too.
export pure interpreter_of(program: Str) -> Interpreter? {
  let name = decoration.replace(basename(program), with: "").lower()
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

pure without_flags(words: List[Str]) -> List[Str] {
  var rest = words
  while ! rest.is_empty() and rest[0].starts_with("-") { rest = rest[1..] }
  rest
}

# The command a package runner executes (npx tsx, pnpm exec node, uvx python), or none.
pure runner_command(found: List[Str]) -> List[Str] {
  let program = basename(found[0])
  return without_flags(found[1..]) when program in runner_programs
  return [] when found.len() < 2
  return without_flags(found[2..]) when program in package_managers and found[1] in runner_subcommands
  if program == "pipx" and found[1] == "run" { without_flags(found[2..]) } else { [] }
}

# Whether a command word is a bootstrap-classified launcher of the repository, such as ci/xsh-release.
pure handoff_word(word: Str, handoffs: List[Str]) -> Bool {
  (if word.starts_with("./") { word[2..] } else { word }) in handoffs
}

# The shape of a command already split into words. Handoffs are the repository's bootstrap launchers.
pure words_shape(found: List[Str], handoffs: List[Str]) -> Shape {
  return .Tool when found.is_empty()
  let program = basename(found[0])
  return .ViaXsh when launcher(found[0]) or handoff_word(found[0], handoffs)
  return .ViaMake when program == "make"
  if program in ["sh", "bash", "zsh", "dash"] {
    let operands = [word for word in found[1..] if ! word.starts_with("-")]
    return .ViaXsh when ! operands.is_empty() and (launcher(operands[0]) or handoff_word(operands[0], handoffs))
    return .Legacy
  }

  return .Legacy when interpreter_of(program) != null or script_path(found[0])
  return .Legacy when program == "$MAKEVAR" and ! [word for word in found[1..] if script_path(word)].is_empty()
  let inner = runner_command(found)
  return .Legacy when ! inner.is_empty() and (interpreter_of(inner[0]) != null or script_path(inner[0]))
  if program == "uv" and found.len() > 2 and found[1] == "run" and (interpreter_of(found[2]) != null or script_path(
    found[2],
  )) {
    return .Legacy
  }

  .Tool
}

## The shape of one logical command line. Handoffs are the repository's bootstrap launchers, which
## hand off to the pinned XSH like xsh-run does.
export pure command_shape(command: Str, handoffs: List[Str] = []) -> Shape {
  return .Script when composition.matches(quoted.replace(command, with: "''"))
  words_shape(command_words(command), handoffs)
}

## The shape of a run block or recipe: a block that only hands off to XSH is a hand-off, and any
## other block of more than one command line is inline orchestration.
export pure block_shape(lines: List[Str], handoffs: List[Str] = []) -> Shape {
  return .Tool when lines.is_empty()
  let shapes = [command_shape(line, handoffs) for line in lines]
  return shapes[0] when shapes.len() == 1
  if [shape for shape in shapes if shape != .ViaXsh].is_empty() { .ViaXsh } else { .Script }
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

pure normalized(lines: List[Str]) -> Str {
  [rx"\s+".replace(line, with: " ") for line in lines].join("\n")
}

# Whether a recipe line only runs an eligible script or interpreter.
pure runs_legacy(line: Str, handoffs: List[Str]) -> Bool {
  words_shape(command_words(line), handoffs) == .Legacy
}

pure make_entries(path: Str, text: Str, eligible: Bool, uncovered: Bool, handoffs: List[Str]) -> Parsed {
  let lines = text.split("\n")
  let phony = phony_names(lines)
  let targets: List[Target] = collect {
    for index, line in lines {
      if let found = header(line, index + 1) { yield found }
    }
  }

  guard let fragments = surface.located("makefile", path, text) else { return Parsed([], .Malformed) }
  var commands: Map[Str, List[Str]] = {}
  var starts: Map[Str, Int] = {}
  for fragment in fragments {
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
      let scripted = ! [line for line in recipe if runs_legacy(line, handoffs)].is_empty()
      let shape: Shape = if graph and ! scripted { .Graph } else { block_shape(recipe, handoffs) }
      yield Entry(
        kind: .MakeRecipe,
        path:,
        line: starts.get(target.name) ?? target.line,
        name: target.name,
        shape:,
        command: snippet(recipe),
        content: f"{target.name}\n{normalized(recipe)}",
        eligible: eligible and eligible_shape(shape),
        uncovered: uncovered and eligible_shape(shape),
      )
    }
  }
  Parsed(rows, null)
}

pure workflow_entries(path: Str, text: Str, eligible: Bool, uncovered: Bool, handoffs: List[Str]) -> Parsed {
  guard let fragments = surface.located("workflow", path, text) else { return Parsed([], .Malformed) }
  if fragments.is_empty() and text.trim() != "" and surface.workflow_nodes(text).is_empty() {
    return Parsed([], .Malformed)
  }

  let rows: List[Entry] = collect {
    for fragment in fragments {
      let lines = significant(fragment.text)
      let shape = block_shape(lines, handoffs)
      yield Entry(
        kind: .CiRun,
        path:,
        line: fragment.line,
        name: "run",
        shape:,
        command: snippet(lines),
        content: normalized(lines),
        eligible: eligible and eligible_shape(shape),
        uncovered: uncovered and eligible_shape(shape),
      )
    }
  }
  Parsed(rows, null)
}

pure plain(word: Str) -> Str {
  word.replace("\"", with: "").replace("'", with: "")
}

# The commands a shell file execs, as the words after exec; exec used only to redirect is not one.
pure exec_commands(lines: List[Str]) -> List[List[Str]] {
  let found: List[List[Str]] = collect {
    for line in lines {
      let words = [plain(word.text) for word in rx"\S+".find(line)]
      for index, word in words {
        continue unless word == "exec"
        let after = if index == 0 { "" } else { words[index - 1] }
        continue unless index == 0 or after in ["then", "do", "else", "elif", "&&", "||", "{", "("] or after.ends_with(
          ";",
        ) or after.ends_with(")")
        let rest = words[index + 1..]
        continue when rest.is_empty() or redirection.matches(rest[0])
        yield rest
      }
    }
  }
  found
}

pure xsh_word(word: Str) -> Bool {
  basename(word) in xsh_launchers or word.ends_with(".xsh")
}

# Whether an exec runs XSH: the xsh binary, xsh-run or a repo launcher of it (directly or through sh), or
# a variable the file names for the pinned runtime.
pure xsh_target(command: List[Str]) -> Bool {
  let words = command_words(command.join(" "))
  return false when words.is_empty()
  return true when xsh_word(words[0])
  if basename(words[0]) in ["sh", "dash", "ash"] {
    let operands = [word for word in words[1..] if ! word.starts_with("-")]
    return ! operands.is_empty() and xsh_word(operands[0])
  }

  return false unless words[0].starts_with("$")
  let name = decoration.replace(basename(words[0]), with: "").lower()
  for token in environment_words { return true when token in name }
  false
}

## Whether a shell file is POSIX sh that acquires and verifies the pinned XSH runtime, sets up the
## minimal environment and execs XSH. Every exec in it must run XSH, it must not name another
## interpreter, and it verifies a digest unless it is a thin launcher of a few lines. Comments do
## not count.
export pure bootstrap(text: Str) -> Bool {
  if let program = shebang_program(text) { return false unless program in ["sh", "dash", "ash"] }
  let lines = significant(text)
  let execs = exec_commands(lines)
  return false when execs.is_empty()
  for command in execs { return false unless xsh_target(command) }
  return false when ! [line for line in lines if ! interpreter_words.find(line).is_empty()].is_empty()
  ! verification.find(lines.join("\n")).is_empty() or lines.len() <= 15
}

# The interpreters a shell file execs, such as "$python" or node.
pure exec_needs(path: Str, text: Str) -> List[Needs] {
  let found: List[Needs] = collect {
    for command in exec_commands(significant(text)) {
      let words = command_words(command.join(" "))
      continue when words.is_empty()
      if let interpreter = interpreter_of(words[0]) { yield Needs(path:, interpreter:, origin: .Exec) }
    }
  }
  found
}

pure config_name(path: Str) -> Bool {
  basename(path).starts_with(".") or suffixed(basename(path), config_suffixes)
}

pure workflow_path(path: Str) -> Bool {
  let name = basename(path)
  return false unless extension(path) in ["yml", "yaml"]
  return ! ("/" in path[18..]) when path.starts_with(".github/workflows/")
  path.starts_with(".github/actions/") and name in ["action.yml", "action.yaml"]
}

## The role the exception table assigns to a path, or null when no exception names it.
export pure exception_role(ctx: Context, path: Str) -> Role? {
  for exception in ctx.exceptions {
    return exception.role when exception.repository == ctx.repository and matches(exception.path, path)
  }

  null
}

pure oracle_dir(path: Str) -> Bool {
  for part in directories(path) {
    return true when "oracle" in part.lower().split("-") or "oracle" in part.lower().split("_")
  }

  false
}

## The suggested role of a file of the given language, from its path, tags and text. Text is null
## when it was not read. The policy's exception table overrides it; the legacy-scripting rule uses
## only the policy and the narrow bootstrap definition.
export pure role(ctx: Context, path: Str, language: Language, text: Str?) -> Role {
  if let declared = exception_role(ctx, path) { return declared }
  return .Vendored when has_dir(path, vendored_dirs)
  return .Vendored when "fork" in ctx.tags and ! path.starts_with(".github/")
  return .Oracle when oracle_dir(path)
  return .Build when language == .Make
  return .Application when has_dir(path, fixture_dirs) or has_dir(path, documentation_dirs)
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

# Whether the policy or the narrow bootstrap definition settles a file; the rule reports a new file that is not.
pure covered(ctx: Context, path: Str, language: Language, text: Str?) -> Bool {
  if let declared = exception_role(ctx, path) { return declared != .Orchestration }
  if language == .Shell { if let source = text { return bootstrap(source) } }
  false
}

## Whether the classifier needs a file's text: shell and Make files, workflows, extensionless
## files, and scripts it would otherwise call orchestration (for their lines and shebang).
export pure wants_text(ctx: Context, path: Str) -> Bool {
  return false when has_dir(path, skipped_dirs) or has_dir(path, fixture_dirs)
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

# The bootstrap launchers among the paths: declared bootstrap by the policy, or POSIX sh that only acquires and
# execs XSH. A command that runs one is a hand-off to XSH.
pure bootstrap_paths(ctx: Context, paths: List[Str], texts: Map[Str, Str]) -> List[Str] {
  let found: List[Str] = collect {
    for path in paths {
      continue when has_dir(path, skipped_dirs)
      let declared = exception_role(ctx, path)
      yield path when declared == .Bootstrap
      continue when declared != null
      guard let source = texts.get(path) else { continue }
      yield path when file_language(path, source) == .Shell and bootstrap(source)
    }
  }
  found
}

# The surface of a workflow or composite action: the run steps in it.
pure workflow_surface(path: Str, text: Str) -> surface.SurfaceFile {
  if let found = surface.surface_file(path, text) { return found }
  let found: surface.SurfaceFile = {path, kind: "workflow", text}
  found
}

# Whether the inventory counts a Make recipe or run block as eligible: the policy decides when it names the
# path, and otherwise the suggested role does.
pure counted(declared: Role?, assigned: Role) -> Bool {
  if let named = declared { return named == .Orchestration }
  assigned == .Build or assigned == .Orchestration
}

## Classify every regular file whose language or surface is recognized; the caller leaves out symlinks
## and submodules and names the files whose mode is executable. A path missing from texts is
## classified without its text; one the inventory cannot judge without it, or whose workflow or
## Makefile does not parse, is a problem.
export pure inspect(ctx: Context, paths: List[Str], texts: Map[Str, Str], executable: List[Str] = []) -> Inspection {
  let modes = set.from(executable)
  let handoffs = bootstrap_paths(ctx, paths, texts)
  var files: List[FileRow] = []
  var entries: List[Entry] = []
  var needs: List[Needs] = []
  var surfaces: List[surface.SurfaceFile] = []
  var problems: List[Problem] = []
  for path in paths {
    continue when has_dir(path, skipped_dirs)
    let text: Str? = if let Ok(found) = texts.get(path) { found } else { null }
    let declared = exception_role(ctx, path)
    let unlisted = declared == null or declared == .Orchestration
    if workflow_path(path) {
      guard let source = text else {
        problems += [Problem(path:, fault: .Unread)]
        continue
      }

      let parsed = workflow_entries(path, source, counted(declared, .Orchestration), unlisted, handoffs)
      entries += parsed.entries
      if let fault = parsed.fault { problems += [Problem(path:, fault:)] }
      surfaces += [workflow_surface(path, source)]
      continue
    }

    guard let language = file_language(path, text) else { continue }
    let assigned = role(ctx, path, language, text)
    var settled = assigned
    var lines = 0
    if let source = text {
      lines = line_count(source)
      if let program = shebang_program(source) {
        if let interpreter = interpreter_of(program) { needs += [Needs(path:, interpreter:, origin: .Shebang)] }
      }
    }

    if assigned != .Vendored {
      if let source = text {
        if let found = surface.surface_file(path, source) { surfaces += [found] }
        if language == .Shell { needs += exec_needs(path, source) }
        if language == .Make {
          let parsed = make_entries(path, source, counted(declared, assigned), unlisted, handoffs)
          entries += parsed.entries
          if let fault = parsed.fault { problems += [Problem(path:, fault:)] }
          if declared == null and assigned == .Build and ! [row for row in parsed.entries if row.eligible].is_empty() {
            settled = .Orchestration
          }
        }
      } else if language == .Make and wants_text(ctx, path) {
        problems += [Problem(path:, fault: .Unread)]
      }
    }

    files += [
      FileRow(
        path:,
        language:,
        role: settled,
        lines:,
        executable: path in modes,
        covered: covered(ctx, path, language, text),
      ),
    ]
  }

  Inspection(files:, entries:, needs:, surfaces:, problems:)
}
