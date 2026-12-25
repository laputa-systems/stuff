##! Report test jobs that run outside an operating-system network denial.

use casefold
use finding
use makefiles
use path_exemptions
use workflows

type Object = Map[Str, Any]

type Exposure = {file: Str, command: Str}

type Exemption = {file: Str, job: Str}

type Setting = {found: Bool, value: Any}

type Scan = {tests: Bool, exposures: List[Exposure], denied_arguments: Bool, exposed_arguments: Bool}

type MakeTarget = {targets: List[Str], directory: Str?, makefile: Str?}

type Makefile = {
  path: Str,
  directory: Str,
  recipes: Map[Str, List[Str]],
  prerequisites: Map[Str, List[Str]],
  variables: Map[Str, Str],
  default: Str?,
}

const id = "test-network-isolation"
const policy_name = "fleet/policy/network-isolation.toml"
const exemption_keys = ["file", "job", "reason", "repository"]
const shells = ["bash", "dash", "ksh", "sh", "zsh"]
const makes = ["gmake", "make"]
const containers = ["docker", "nerdctl", "podman"]
const script_runners = ["pdm", "poetry", "rye", "hatch", "uv", "uvx", "coverage"]
const package_managers = ["bun", "npm", "pnpm", "yarn"]
const inert = [
  ":",
  "[",
  "[[",
  "]]",
  "awk",
  "basename",
  "break",
  "cat",
  "cd",
  "chmod",
  "chown",
  "cksum",
  "cmp",
  "comm",
  "continue",
  "cp",
  "cut",
  "date",
  "df",
  "diff",
  "dirname",
  "du",
  "echo",
  "exit",
  "expr",
  "false",
  "file",
  "getconf",
  "grep",
  "gunzip",
  "gzip",
  "head",
  "hostname",
  "id",
  "install",
  "jaq",
  "jq",
  "kill",
  "ldd",
  "ln",
  "ls",
  "lsof",
  "mkdir",
  "mktemp",
  "mv",
  "nm",
  "nproc",
  "objdump",
  "od",
  "otool",
  "paste",
  "pgrep",
  "pkg-config",
  "printf",
  "ps",
  "pwd",
  "read",
  "readelf",
  "readlink",
  "realpath",
  "return",
  "rg",
  "rm",
  "rmdir",
  "sed",
  "seq",
  "set",
  "sha256sum",
  "sha512sum",
  "shasum",
  "shift",
  "shopt",
  "sleep",
  "sort",
  "stat",
  "strip",
  "sysctl",
  "tail",
  "tar",
  "tee",
  "test",
  "touch",
  "tr",
  "trap",
  "true",
  "type",
  "ulimit",
  "umask",
  "uname",
  "uniq",
  "unset",
  "unzip",
  "wait",
  "wc",
  "whoami",
  "xz",
  "zstd",
]
const unshare_values = [
  "--load-interp",
  "--map-group",
  "--map-groups",
  "--map-user",
  "--map-users",
  "--propagation",
  "--root",
  "--setgid",
  "--setgroups",
  "--setuid",
  "--wd",
  "-G",
  "-R",
  "-S",
  "-l",
  "-w",
]
const sudo_values = ["-C", "-D", "-g", "-h", "-p", "-R", "-r", "-T", "-t", "-U", "-u"]
const make_values = ["-C", "--directory", "-f", "--file", "--makefile", "-I", "--include-dir", "-o", "-W"]
const package_values = ["-C", "--cwd", "--dir", "--filter", "-F", "--prefix", "-w", "--workspace"]
const assignment = rx"(?u)^[A-Za-z_][A-Za-z_0-9]*(?:\[[^\]]*\])?\+?="
const dynamic = rx"[$\x60]"

enum Quote { Plain, Single, Double }

pure field(data: Object, key: Str) -> Any { data.get(key) ?? null }

pure object(data: Any) -> Object { data.require(Object) ?? {} }

pure program(name: Str) -> Str {
  var path = name
  while path.ends_with("/") and path.count_chars() > 1 { path = path[..-1] }
  path.split("/")[-1]
}

pure empty() -> Scan { {tests: false, exposures: [], denied_arguments: false, exposed_arguments: false} }

pure shell_words(source: Str) -> List[Str]? {
  let chars = [char for char in source]
  var result = []
  var current = ""
  var active = false
  var quote: Quote = .Plain
  var index = 0
  while index < chars.len() {
    let c = chars[index]
    index += 1
    if quote == .Single {
      if c == "'" { quote = .Plain } else { current += c }
      continue
    }

    if quote == .Double {
      if c == "\"" {
        quote = .Plain
        continue
      }

      if c == "\\" {
        return null when index >= chars.len()
        let next = chars[index]
        index += 1
        if next not in ["\"", "\\"] { current += "\\" }
        current += next
      } else {
        current += c
      }

      continue
    }

    if c in [" ", "\t", "\n", "\r"] {
      if active {
        result += [current]
        current = ""
        active = false
      }
    } else if c == "#" {
      while index < chars.len() and chars[index] != "\n" { index += 1 }
    } else if c == "'" {
      quote = .Single
      active = true
    } else if c == "\"" {
      quote = .Double
      active = true
    } else if c == "\\" {
      return null when index >= chars.len()
      current += chars[index]
      index += 1
      active = true
    } else if c in [";", "&", "|"] {
      if active {
        result += [current]
        current = ""
        active = false
      }

      var operator = c
      while index < chars.len() and chars[index] in [";", "&", "|"] {
        operator += chars[index]
        index += 1
      }

      result += [operator]
    } else {
      current += c
      active = true
    }
  }

  return null unless quote == .Plain
  if active { result += [current] }
  result
}

pure case_alternatives(source: Str) -> Str {
  return source when source.count_chars() > 4096
  let pattern = rx"""(?u)(?:[^\s()|;&'"]|'[^']*'|"[^"]*")+(?:\|(?:[^\s()|;&'"]|'[^']*'|"[^"]*")+)+\)"""
  var result = ""
  var cursor = 0
  for item in pattern.find(source) {
    let start = char_offset(source, item.start)
    let end = char_offset(source, item.end)
    result += source[cursor..start]
    let previous = if start == 0 { "" } else { source[start - 1..start] }
    if previous == "$" or rx"(?u)^\w$".matches(previous) {
      result += item.text
    } else {
      result += item.text.replace("|", with: ",")
    }

    cursor = end
  }

  result + source[cursor..]
}

pure segments(line: Str) -> List[List[Str]] {
  let prepared = rx"[0-9]*(?:[<>]&[0-9-]+|&>>?|>&)".replace(replace_substitutions(line), with: " ")
  let tokens = shell_words(case_alternatives(prepared)) ?? []
  var result = []
  var current = []
  for token in tokens {
    if rx"^[;&|]+$".matches(token) {
      if ! current.is_empty() {
        result += [current]
        current = []
      }
    } else {
      current += [token]
    }
  }

  if ! current.is_empty() { result += [current] }
  result
}

pure skip_options(tokens: List[Str], values: List[Str]) -> List[Str] {
  var index = 0
  while index < tokens.len() and tokens[index].starts_with("-") and tokens[index] != "-" {
    index += if tokens[index] in values { 2 } else { 1 }
  }

  tokens[if index < tokens.len() { index } else { tokens.len() }..]
}

pure strip_prefix(input: List[Str]) -> List[Str] {
  var tokens = input
  while ! tokens.is_empty() {
    let head = tokens[0]
    let name = program(head)
    if assignment.matches(head) and head.split("=")[1..].join("=").starts_with("(") and ! head.ends_with(")") {
      var end = 0
      while end + 1 < tokens.len() and ! tokens[end].ends_with(")") { end += 1 }
      tokens = tokens[end + 1..]
    } else if (head.ends_with(")") and ! ("(" in head) and ! head.starts_with("$")) or assignment.matches(head) or head in [
      "!",
      "(",
      ")",
      "{",
      "}",
      "do",
      "done",
      "elif",
      "else",
      "esac",
      "exec",
      "fi",
      "if",
      "nohup",
      "then",
      "time",
      "until",
      "while",
      "function",
    ] or rx"(?u)^[A-Za-z_][A-Za-z_0-9:.-]*\(\)$".matches(head) {
      tokens = tokens[1..]
    } else if head.starts_with("(") and head.count_chars() > 1 {
      tokens = [head[1..], @tokens[1..]]
    } else if rx"(?u)^[0-9]*(?:>>?|<<?|>\|)".matches(head) {
      let redirect = rx"(?u)^[0-9]*(?:>>?|<<?|>\|)(.*)$".captures(head)
      if redirect.len() > 1 and redirect[1] != "" {
        tokens = tokens[1..]
      } else {
        tokens = if tokens.len() > 1 { tokens[2..] } else { [] }
      }
    } else if head == "case" {
      let markers = [index for index in range(tokens.len()) if tokens[index] == "in"]
      tokens = if markers.is_empty() { [] } else { tokens[markers[0] + 1..] }
    } else if head in ["declare", "export", "for", "local", "readonly", "select", "typeset"] {
      return []
    } else if head == "command" {
      return [] when tokens.len() > 1 and tokens[1] in ["-v", "-V"]
      tokens = tokens[1..]
    } else if name == "env" {
      tokens = skip_options(tokens[1..], ["-u", "--unset", "-C", "--chdir", "-S"])
    } else if name == "sudo" {
      tokens = skip_options(tokens[1..], sudo_values)
    } else if name == "nice" {
      tokens = skip_options(tokens[1..], ["-n", "--adjustment"])
    } else if name == "timeout" {
      let rest = skip_options(tokens[1..], ["-k", "--kill-after", "-s", "--signal"])
      tokens = if rest.is_empty() { [] } else { rest[1..] }
    } else {
      return tokens
    }
  }

  tokens
}

pure unshare_denies(args: List[Str]) -> Bool {
  var index = 0
  while index < args.len() {
    let token = args[index]
    return false when token == "--" or ! token.starts_with("-") or token == "-"
    return true when token == "--net" or token.starts_with("--net=")
    if token.starts_with("--") {
      index += if token in unshare_values { 2 } else { 1 }
      continue
    }

    let chars = [char for char in token[1..]]
    for position, char in chars {
      return true when char == "n"
      if f"-{char}" in unshare_values {
        if position == chars.len() - 1 { index += 1 }
        break
      }
    }

    index += 1
  }

  false
}

pure denied_profile(text: Str) -> Bool {
  (rx"(?u)\(\s*deny\s+default\s*\)".matches(text) and ! rx"(?u)\(\s*allow\s+network".matches(text)) or rx"(?u)\(\s*deny\s+network(?:\*|-outbound)\s*\)".matches(
    text,
  )
}

pure container_effect(args: List[Str]) -> Str {
  var rest = skip_options(args, ["--config", "--context", "-c", "--host", "-H", "--log-level", "-l"])
  if ! rest.is_empty() and rest[0] in ["buildx", "container", "image"] { rest = rest[1..] }
  return "exposed" when rest.is_empty()
  return "inert" when rest[0] in [
    "cp",
    "images",
    "info",
    "inspect",
    "kill",
    "load",
    "logs",
    "ls",
    "network",
    "ps",
    "rm",
    "rmi",
    "save",
    "stop",
    "tag",
    "version",
    "volume",
    "wait",
  ]
  return "exposed" when rest[0] not in ["build", "create", "run"]
  let options = rest[1..]
  for index, token in options {
    return "denied" when token in ["--network=none", "--net=none"]
    return "denied" when token in ["--network", "--net"] and index + 1 < options.len() and options[index + 1] == "none"
  }

  "exposed"
}

pure make_targets(args: List[Str]) -> MakeTarget {
  var directory = null
  var makefile = null
  var index = 0
  let targets = collect {
    while index < args.len() {
      let token = args[index]
      if token in make_values {
        let value = if index + 1 < args.len() { args[index + 1] } else { "" }
        if token in ["-C", "--directory"] { directory = value }
        if token in ["-f", "--file", "--makefile"] { makefile = value }
        index += 2
        continue
      }

      if token.starts_with("--directory=") {
        directory = token.split("=")[1..].join("=")
      } else if token.starts_with("--file=") or token.starts_with("--makefile=") {
        makefile = token.split("=")[1..].join("=")
      } else if token.starts_with("-C") and token.count_chars() > 2 {
        directory = token[2..]
      } else if token.starts_with("-f") and token.count_chars() > 2 {
        makefile = token[2..]
      } else if ! token.starts_with("-") and ! ("=" in token) and ! rx"^[0-9]+$".matches(token) {
        yield token
      }

      index += 1
    }
  }
  {targets, directory, makefile}
}

pure package_script(args: List[Str]) -> Str? {
  var rest = skip_options(args, package_values)
  return null when rest.is_empty()
  if rest[0] in ["run", "run-script", "exec"] {
    let operation = rest[0]
    rest = skip_options(rest[1..], package_values)
    return null when rest.is_empty()
    return if operation == "exec" { program(rest[0]) } else { rest[0] }
  }

  rest[0]
}

pure test_invocation(tokens: List[Str], depth = 0) -> Bool {
  return false when tokens.is_empty() or depth > 32
  let name = program(tokens[0])
  let args = tokens[1..]
  if name in makes {
    return ! [target for target in make_targets(args).targets if target == "test" or target.starts_with("test-")].is_empty()
  }

  if name == "cargo" {
    let operands = [word for word in args if ! word.starts_with("-") and ! word.starts_with("+")]
    return ! operands.is_empty() and operands[0] in ["nextest", "test"]
  }

  return true when rx"^pytest(?:-[0-9]+(?:\.[0-9]+)*)?$".matches(name) or name in ["ctest", "vitest"]
  if rx"^python[0-9.]*$".matches(name) or name in script_runners {
    for index, word in args {
      return true when word == "-m" and index + 1 < args.len() and args[index + 1] in ["pytest", "unittest"]
      return true when rx"^pytest(?:-[0-9]+(?:\.[0-9]+)*)?$".matches(program(word))
    }
  }

  if name in package_managers {
    if let item = package_script(args) { return item in ["test", "vitest"] or item.starts_with("test:") }
  }

  if name == "node" { return ! [arg for arg in args if arg == "--test" or arg.starts_with("--test-")].is_empty() }
  return ! args.is_empty() and args[0] == "test" when name in ["deno", "go", "swift"]
  return args.len() >= 2 and args[0] == "build" and args[1] == "test" when name == "zig"
  if name in [@shells, @containers, "bwrap", "sandbox-exec", "unshare"] {
    for index in range(1, tokens.len()) {
      if " " in tokens[index] {
        for segment in segments(tokens[index]) { return true when test_invocation(strip_prefix(segment), depth + 1) }
      }

      return true when test_invocation(strip_prefix(tokens[index..]), depth + 1)
    }
  }

  false
}

pure char_offset(source: Str, byte_offset: Int) -> Int {
  var bytes = 0
  var chars = 0
  for char in source {
    break when bytes >= byte_offset
    bytes += char.byte_len()
    chars += 1
  }

  chars
}

pure expand(source: Str, variables: Map[Str, Str], depth = 0) -> Str {
  return source when depth >= 8
  let pattern = rx"(?u)\$[({]([A-Za-z_][A-Za-z_0-9.-]*)[)}]"
  var result = ""
  var cursor = 0
  for found in pattern.find(source) {
    let start = char_offset(source, found.start)
    let end = char_offset(source, found.end)
    let name = pattern.captures(found.text)[1]
    result += source[cursor..start]
    if start > 0 and source[start - 1..start] == "$" {
      result += found.text
    } else if let Ok(value) = variables.get(name) {
      result += expand(value, variables, depth + 1)
    } else {
      result += found.text
    }

    cursor = end
  }

  result + source[cursor..]
}

pure parse_makefile(relative: Str, directory: Str, source: Str) -> Makefile {
  var recipes: Map[Str, List[Str]] = {}
  var prerequisites: Map[Str, List[Str]] = {}
  var variables: Map[Str, Str] = {MAKE: "make", CURDIR: "."}
  var first = null
  var current = []
  var defining = false
  let variable = rx"(?u)^\s*(?:(?:export|override|private)\s+)*([A-Za-z_][A-Za-z_0-9.-]*)\s*(:::=|::=|:=|\?=|\+=|!=|=)\s*(.*)$"
  let rule = rx"(?u)^([^:=#\s][^:=#]*?)\s*(::?)(?!=)(.*)$"
  for line in source.replace("\r\n", with: "\n").replace("\\\n", with: " ").split("\n") {
    if defining {
      defining = ! rx"(?u)^\s*endef\b".matches(line)
      continue
    }

    if line.starts_with("\t") {
      for name in current { recipes = recipes.set(name, [@recipes.get(name) ?? [], line[1..].trim()]) }
      continue
    }

    let stripped = line.trim()
    continue when stripped == "" or stripped.starts_with("#") or rx"(?u)^\s*(?:ifeq|ifneq|ifdef|ifndef|else|endif)\b".matches(
      line,
    )
    if rx"(?u)^\s*(?:(?:export|override)\s+)*define\b".matches(line) {
      defining = true
      current = []
      continue
    }

    if variable.matches(line) {
      let groups = variable.captures(line)
      let name = groups[1]
      let op = groups[2]
      let value = groups[3].split(" #")[0].trim()
      if op == "?=" {
        if name not in variables { variables = variables.set(name, value) }
      } else if op == "+=" {
        variables = variables.set(name, ((variables.get(name) ?? "") + " " + value).trim())
      } else if op == "!=" {
        variables = variables.remove(name)
      } else {
        variables = variables.set(name, value)
      }

      current = []
      continue
    }

    if ! rule.matches(line) {
      current = []
      continue
    }

    let groups = rule.captures(line)
    let tail = groups[3].split(";")
    let listed = tail[0]
    if "=" in listed {
      current = []
      continue
    }

    current = [name for name in groups[1].words() if ! ("%" in name) and ! ("$" in name)]
    for name in current {
      recipes = recipes.set(name, recipes.get(name) ?? [])
      prerequisites = prerequisites.set(name, (prerequisites.get(name) ?? []) + listed.split("#")[0].words())
      if first == null and ! name.starts_with(".") { first = name }
      if tail.len() > 1 and tail[1..].join(";").trim() != "" {
        recipes = recipes.set(name, [@recipes.get(name) ?? [], tail[1..].join(";").trim()])
      }
    }
  }

  {path: relative, directory, recipes, prerequisites, variables, default: first}
}

pure resolve(directory: Str?, value: Str) -> Str? {
  return null when directory == null or value == "" or dynamic.matches(value) or value.starts_with("/") or value.starts_with(
    "~",
  )
  let relative = f"{fp"{directory}/{value}".normalize()}"
  if relative == ".." or relative.starts_with("../") { null } else { relative }
}

proc read_file(root: Path, relative: Str?) -> Str? {
  return null when relative == null
  let file = root / relative
  return null when file.kind()? != "file"
  guard let base = root.resolve() else { return null }
  guard let real = file.resolve() else { return null }
  return null unless f"{real}" == f"{base}" or f"{real}".starts_with(f"{base}/")
  guard let stat = fs.stat(file) else { return null }
  return null when stat.size > 524288
  if let Ok(text) = file.read_text() { text.replace("\r\n", with: "\n").replace("\r", with: "\n") } else { null }
}

proc load_makefile(root: Path, directory: Str?, name: Str?) -> Makefile? {
  return null when directory == null or resolve(directory, "Makefile") == null
  let choices = if name != null {
    [name]
  } else if (root / directory).kind(follow_symlinks: true)? == "dir" {
    makefiles.listed(root / directory)?
  } else {
    []
  }
  for candidate in choices {
    guard let relative = resolve(directory, candidate) else { return null }
    if let text = read_file(root, relative) { return parse_makefile(relative, directory, text) }
  }

  null
}

pure replace_substitutions(source: Str) -> Str {
  let chars = [char for char in source]
  var result = ""
  var index = 0
  while index < chars.len() {
    if chars[index] == "$" and index + 1 < chars.len() and chars[index + 1] in ["(", "{"] {
      let start = index
      let opener = chars[index + 1]
      let closer = if opener == "(" { ")" } else { "}" }
      var depth = 0
      index += 1
      while index < chars.len() {
        if chars[index] == opener { depth += 1 }
        if chars[index] == closer {
          depth -= 1
          break when depth == 0
        }

        index += 1
      }

      if index < chars.len() { index += 1 }
      let reference = chars[start..index].join("")
      if opener == "{" and rx"^\$\{[A-Za-z_][A-Za-z_0-9]*\}$".matches(reference) {
        result += reference
      } else {
        result += r"$(...)"
      }

      continue
    }

    if chars[index] == "$" and index + 1 < chars.len() and chars[index + 1] == "#" {
      result += r"$(...)"
      index += 2
      continue
    }

    if chars[index] == "`" {
      index += 1
      while index < chars.len() and chars[index] != "`" { index += 1 }
      if index < chars.len() { index += 1 }
      result += r"$(...)"
      continue
    }

    result += chars[index]
    index += 1
  }

  result
}

pure logical_lines(source: Str) -> List[Str] {
  var rows = []
  var pending = []
  var heredoc = null
  for raw in source.replace("\r\n", with: "\n").split("\n") {
    guard heredoc == null else {
      if raw.trim() == heredoc { heredoc = null }
      continue
    }
    pending += [raw]
    let joined = pending.join("\n")
    if joined.ends_with("\\") {
      pending = [@pending[..pending.len() - 1], raw[..raw.count_chars() - 1]]
      continue
    }

    let parsed = shell_words(joined)
    continue when parsed == null and pending.len() < 200
    pending = []
    let tokens = parsed ?? []
    for index, token in tokens {
      if token.starts_with("<<") and ! token.starts_with("<<<") {
        var delimiter = token[2..]
        while delimiter.starts_with("-") { delimiter = delimiter[1..] }
        heredoc = if delimiter != "" { delimiter } else if index + 1 < tokens.len() { tokens[index + 1] } else { null }
        break
      }
    }

    rows += [joined]
  }

  if ! pending.is_empty() { rows += [pending.join("\n")] }
  rows
}

pure merge(left: Scan, right: Scan) -> Scan {
  {
    tests: left.tests,
    exposures: left.exposures + right.exposures,
    denied_arguments: left.denied_arguments or right.denied_arguments,
    exposed_arguments: left.exposed_arguments or right.exposed_arguments,
  }
}

proc denial(root: Path, name: Str, args: List[Str], variables: Map[Str, Str], directory: Str?) -> Str? {
  return if unshare_denies(args) { "denied" } else { "exposed" } when name == "unshare"
  if name == "bwrap" {
    return if "--unshare-net" in args or ("--unshare-all" in args and "--share-net" not in args) {
      "denied"
    } else {
      "exposed"
    }
  }

  return container_effect(args) when name in containers
  if name == "sandbox-exec" {
    var index = 0
    while index + 1 < args.len() and args[index] in ["-D", "-f", "-n", "-p"] {
      let option = args[index]
      var value = args[index + 1]
      let reference = rx"(?u)^\$(?:\{([A-Za-z_][A-Za-z_0-9]*)\}|([A-Za-z_][A-Za-z_0-9]*))$"
      if reference.matches(value) {
        let groups = reference.captures(value)
        let key = if groups[1] != "" { groups[1] } else { groups[2] }
        value = variables.get(key) ?? value
      }

      return "denied" when option == "-n" and value in ["no-internet", "no-network"]
      return "denied" when option == "-p" and denied_profile(value)
      if option == "-f" {
        if let text = read_file(root, resolve(directory, value)) { return "denied" when denied_profile(text) }
      }

      index += 2
    }

    return "exposed"
  }

  null
}

pure inert_command(name: Str, args: List[Str]) -> Bool {
  return true when name in inert
  if name == "git" {
    let words = skip_options(args, ["-C", "-c", "--git-dir", "--work-tree"])
    return ! words.is_empty() and words[0] not in ["clone", "fetch", "ls-remote", "pull", "push", "remote", "submodule"]
  }

  if name in ["fd", "find"] {
    for index, token in args {
      if token in ["-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch"] {
        let executed = strip_prefix(args[index + 1..])
        return false when executed.is_empty() or ! inert_command(program(executed[0]), executed[1..])
      }
    }

    return true
  }

  false
}

proc scan_make(root: Path, tokens: List[Str], file: Str, directory: Str?, depth: Int) -> Scan {
  var result = empty()
  let request = make_targets(tokens[1..])
  let base = if request.directory == null { directory } else { resolve(directory, request.directory) }
  let config = load_makefile(root, base, request.makefile)
  if config == null {
    return {
      tests: false,
      exposures: [{file, command: tokens.join(" ")}],
      denied_arguments: false,
      exposed_arguments: false,
    }
  }

  var targets = request.targets
  if targets.is_empty() and config.default != null { targets = [config.default] }
  var queue = [name for name in targets if name in config.recipes]
  for target in targets {
    if target not in config.recipes {
      result.exposures += [{file: config.path, command: f"make {target} (no readable recipe)"}]
    }
  }

  var seen: Set[Str] = set.empty()
  while ! queue.is_empty() {
    let target = queue[0]
    queue = queue[1..]
    continue when target in seen
    seen = seen.add(target)
    for prerequisite in config.prerequisites.get(target) ?? [] {
      for name in expand(prerequisite, config.variables).words() {
        if name in config.recipes and name not in seen { queue += [name] }
      }
    }

    for line in config.recipes.get(target) ?? [] {
      var command = line
      while command.starts_with("@") or command.starts_with("+") or command.starts_with("-") { command = command[1..] }
      command = expand(command, config.variables).replace("$$", with: "$")
      result = merge(result, scan(root, command, config.path, config.directory, false, false, depth + 1, {}, []))
    }
  }

  result
}

proc scan_command(
  root: Path,
  tokens: List[Str],
  file: Str,
  directory: Str?,
  depth: Int,
  variables: Map[Str, Str],
  functions: List[Str],
) -> Scan {
  let name = program(tokens[0])
  let args = tokens[1..]
  let effect = denial(root, name, args, variables, directory)
  if effect == "denied" {
    return {tests: false, exposures: [], denied_arguments: r"$@" in args or r"$*" in args, exposed_arguments: false}
  }

  return empty() when effect == "inert" or (effect == null and inert_command(name, args))
  if tokens[0] in [r"$@", r"$*"] {
    return {tests: false, exposures: [], denied_arguments: false, exposed_arguments: true}
  }

  if effect == null and depth < 4 {
    return scan_make(root, tokens, file, directory, depth) when name in makes
    if name in shells {
      var index = 0
      while index < args.len() and (args[index].starts_with("-") or args[index].starts_with("+")) and args[index] != "--" {
        let flag = args[index]
        if flag in ["-o", "+o"] {
          index += 2
          continue
        }

        if ! flag.starts_with("--") and "c" in flag[1..] and index + 1 < args.len() {
          return scan(root, args[index + 1], file, directory, true, false, depth + 1, variables, functions)
        }

        index += 1
      }
    }

    var script = null
    var arguments = []
    var is_shell = false
    if name in shells or tokens[0] in [".", "source"] {
      let rest = skip_options(args, ["-o", "+o"])
      if ! rest.is_empty() {
        script = rest[0]
        arguments = rest[1..]
        is_shell = true
      }
    } else if "/" in tokens[0] {
      script = tokens[0]
      arguments = args
    }

    if script != null {
      let relative = resolve(directory, script)
      if let text = read_file(root, relative) {
        var eligible = is_shell or (relative ?? "").ends_with(".sh")
        if ! eligible {
          let first = text.split("\n")[0]
          if first.starts_with("#!") {
            let interpreter = first[2..].words()
            if ! interpreter.is_empty() {
              let tool = program(interpreter[0])
              let non_options = [word for word in interpreter[1..] if ! word.starts_with("-")]
              eligible = tool in shells or (tool == "env" and ! non_options.is_empty() and program(non_options[0]) in shells)
            }
          }
        }

        if eligible {
          let nested = scan(root, text, relative ?? "", directory, true, false, depth + 1, {}, [])
          var result = empty()
          result.exposures = nested.exposures
          return result when nested.denied_arguments and ! nested.exposed_arguments
          if nested.exposed_arguments and ! arguments.is_empty() {
            result = merge(result, scan_command(root, arguments, file, directory, depth + 1, variables, functions))
          }

          return result
        }
      }
    }
  }

  {tests: false, exposures: [{file, command: tokens.join(" ")}], denied_arguments: false, exposed_arguments: false}
}

proc scan(
  root: Path,
  source: Str,
  file: Str,
  directory: Str?,
  session: Bool,
  tests_only: Bool,
  depth: Int,
  initial: Map[Str, Str],
  functions: List[Str],
) -> Scan {
  var result = empty()
  var variables = initial
  var defined = functions
  let pattern = rx"(?um)^[ \t]*(?:function[ \t]+([A-Za-z_][A-Za-z_0-9:.-]*)|([A-Za-z_][A-Za-z_0-9:.-]*)[ \t]*\(\))"
  for match_value in pattern.find(source) {
    let groups = pattern.captures(match_value.text)
    defined += [if groups[1] != "" { groups[1] } else { groups[2] }]
  }

  var current = directory
  for line in logical_lines(source) {
    var line_directory = current
    for raw in segments(line) {
      for token in raw {
        if assignment.matches(token) {
          let parts = token.split("=")
          let key = if parts[0].ends_with("+") { parts[0][..parts[0].count_chars() - 1] } else { parts[0] }
          variables = variables.set(key, parts[1..].join("="))
        }
      }

      let tokens = strip_prefix(raw)
      continue when tokens.is_empty()
      if tokens[0] == "cd" {
        line_directory = if tokens.len() == 2 { resolve(line_directory, tokens[1]) } else { null }
        if session { current = line_directory }
        continue
      }

      let testing = test_invocation(tokens)
      result.tests = result.tests or testing
      continue when tests_only and ! testing
      continue when tokens[0] in defined
      result = merge(result, scan_command(root, tokens, file, line_directory, depth, variables, defined))
    }

    if ! session { current = directory }
  }

  result
}

pure setting(document: Object, job: Object, step: Object, key: Str) -> Setting {
  return {found: true, value: field(step, key)} when key in step
  for scope in [job, document] {
    let defaults = object(field(scope, "defaults"))
    let run_defaults = object(field(defaults, "run"))
    return {found: true, value: field(run_defaults, key)} when key in run_defaults
  }

  {found: false, value: null}
}

pure step_directory(document: Object, job: Object, step: Object) -> Str? {
  let value = setting(document, job, step, "working-directory")
  return "." unless value.found
  guard let text = value.value.require(Str) else { return null }
  return null when dynamic.matches(text) or text.starts_with("/") or text.starts_with("~")
  f"{fp"{text}".normalize()}"
}

pure posix_shell(document: Object, job: Object, step: Object) -> Bool {
  let value = setting(document, job, step, "shell")
  return true unless value.found
  guard let text = value.value.require(Str) else { return false }
  let tokens = text.words()
  ! tokens.is_empty() and program(tokens[0]) in shells
}

pure shown(value: Str) -> Str {
  let text = value.words().join(" ")
  if text.count_chars() <= 80 { text } else { text[..77] + "..." }
}

pure exemptions(source: Str, repository: Str) -> Result[List[Exemption], Error] {
  let document = toml.decode(source)?.require(Object)?
  fail "version must be 1" unless field(document, "version") is 1
  fail "only version and [[exempt]] are allowed" unless [key for key in document.keys() if key not in ["version", "exempt"]].is_empty()
  let entries = if "exempt" in document {
    field(document, "exempt").require(List[Any]) ?? { |_| fail "[[exempt]] must be an array of tables" }
  } else {
    []
  }
  var seen: Set[Str] = set.empty()
  let selected: List[Exemption] = collect {
    for index, raw in entries {
      let where = f"exempt entry {index + 1}"
      let row = object(raw)
      fail f"{where} must have exactly the keys {exemption_keys.join(", ")}" unless ([key for key in row.keys()]
        |> sort
        |> collect()) == exemption_keys
      for key in exemption_keys {
        fail f"{where} needs a non-empty {key}" when (field(row, key).require(Str) ?? "").trim() == ""
      }

      let owner = casefold.fold(field(row, "repository").require()?)
      let file = field(row, "file").require(Str)?
      let job = field(row, "job").require(Str)?
      let scope = json.encode([owner, file, job])?
      fail f"{where} repeats an earlier one" when scope in seen
      seen = seen.add(scope)
      yield {file, job} when owner == casefold.fold(repository)
    }
  }

  Ok(selected)
}

## Inspect workflow test jobs for operating-system network isolation, and refuse exemptions no job needs.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, env, error] -> Result[List[finding.Finding], Error] {
  let policy = path_exemptions.read("network-isolation.toml", policy_name)?
  let exempt = exemptions(policy, repository) ?? {
    return Ok([finding.finding(repository, id, policy_name, .message, "operational")])
  }
  var existing: List[Exemption] = []
  var used: List[Exemption] = []
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var rows = files.problems
  var sources: Map[Str, Str] = {}
  for file in files.paths {
    let source = (root / file).read_text()
    if let Err(problem) = source {
      rows += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]
      continue
    }

    sources = sources.set(file, source?)
  }

  for file in files.paths {
    guard let source = sources.get(file) else { continue }
    let decoded = yaml.decode(source)
    if let Err(problem) = decoded {
      rows += [finding.finding(repository, id, file, f"cannot parse workflow YAML: {problem.message}", "operational")]
      continue
    }

    guard let document = decoded?.require(Object) else { continue }
    let jobs = object(field(document, "jobs"))
    for job_entry in jobs {
      let scope = Exemption(file:, job: job_entry.key)
      existing += [scope]
      guard let job = job_entry.value.require(Object) else { continue }
      continue when "uses" in job
      guard let steps = field(job, "steps").require(List[Any]) else { continue }
      var tests = false
      var exposures: List[Exposure] = []
      for value in steps {
        guard let step = value.require(Object) else { continue }
        guard let text = field(step, "run").require(Str) else { continue }
        continue unless posix_shell(document, job, step)
        let result = scan(root, text, file, step_directory(document, job, step), true, true, 0, {}, [])
        tests = tests or result.tests
        for item in result.exposures { if item not in exposures { exposures += [item] } }
      }

      if tests and ! exposures.is_empty() {
        if scope in exempt {
          used += [scope]
          continue
        }

        let first = exposures[0]
        let more = if exposures.len() > 1 { f" ({exposures.len() - 1} more)" } else { "" }
        let message = f"job '{job_entry.key}' runs tests with network access: {first.file} runs '{shown(first.command)}' outside an OS network denial{more}; run tests under docker --network none, unshare -n, or a sandbox-exec profile that denies network"
        rows += [
          finding.Finding(
            repository:,
            rule: id,
            file:,
            message:,
            severity: "warning",
            fixable: false,
            kind: "violation",
            line: null,
            column: null,
            code: null,
          ),
        ]
      }
    }
  }

  for item in exempt {
    continue when item in used
    let problem = if item in existing {
      "runs no test with network access, so it needs no exemption"
    } else {
      "does not exist"
    }
    rows += [
      finding.finding(
        repository,
        id,
        policy_name,
        f"job '{item.job}' in {item.file} {problem}; delete its entry from {policy_name}",
      ),
    ]
  }

  Ok(rows)
}
