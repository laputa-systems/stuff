##! Check literal workflow make targets against the root Makefile.

use finding
use language_sources
use makefiles
use workflows

const id = "workflow-make-targets"
const target = rx"^[A-Za-z0-9_./%-]+$"
const run_line = rx"(?u)^( *)(?:-\s*)?run\s*:\s*(.*)$"
const github_expression = rx"\$\{\{.*?\}\}"
const assignment = rx"(?u)^ *[A-Za-z_][A-Za-z0-9_.-]*\s*(?:::?=|[+?]?=)"
const options_with_value = ["-C", "-f", "-I", "-j", "-l", "-o", "-W", "--directory", "--file"]
const operators = [";", "&&", "||", "|"]

pure py_trim(value: Str) -> Str {
  rx"(?u)^\s+|\s+$".replace(value, with: "")
}

pure py_words(value: Str) -> List[Str] {
  let text = py_trim(value)
  if text == "" { [] } else { rx"(?u)\s+".replace(text, with: " ").split(" ") }
}

enum Quote { Unquoted, Single, Double }

pure shell_words(source: Str) -> List[Str]? {
  var mode: Quote = .Unquoted
  var word = ""
  var active = false
  var result = []
  var index = 0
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
        result += [word]
        word = ""
        active = false
      }
    } else if c == "#" {
      while index < source.count_chars() and source[index..index + 1] != "\n" { index += 1 }
    } else if c == "'" {
      mode = .Single
      active = true
    } else if c == "\"" {
      mode = .Double
      active = true
    } else if c == "\\" {
      return null when index == source.count_chars()
      word += source[index..index + 1]
      index += 1
      active = true
    } else {
      word += c
      active = true
    }
  }

  return null unless mode == .Unquoted
  if active { result += [word] }
  result
}

## Extract literal make targets using the Python rule's POSIX shell tokenization.
export pure targets(command: Str) -> List[Str] {
  let tokens = shell_words(github_expression.replace(command, with: " ")) ?? []
  var found = []
  var index = 0
  while index < tokens.len() {
    if tokens[index] != "make" or (index > 0 and ! (tokens[index - 1] in operators)) {
      index += 1
      continue
    }

    index += 1
    let invocation: List[Str] = collect {
      while index < tokens.len() and ! (tokens[index] in operators) {
        yield tokens[index]
        index += 1
      }
    }
    continue unless [option for option in invocation if option in options_with_value].is_empty()
    found += [item for item in invocation if ! item.starts_with("-") and ! ("=" in item) and target.matches(item)]
  }

  found
}

pure lines(source: Str) -> List[Str] {
  let normalized = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n")
  let items = normalized.split("\n")
  if items[-1] == "" { items[..items.len() - 1] } else { items }
}

pure commands(source: Str) -> List[Str] {
  let items = lines(source)
  var index = 0
  let result: List[Str] = collect {
    while index < items.len() {
      let line = items[index]
      index += 1
      continue unless run_line.matches(line)
      let captures = run_line.captures(line)
      let indent = captures[1].count_chars()
      var value = py_trim(captures[2])
      if value.count_chars() >= 2 and value.starts_with("\"") and value.ends_with("\"") {
        if let Ok(decoded) = codec.decode("json", value) { value = decoded.require(Str) ?? value }
      } else if value.count_chars() >= 2 and value.starts_with("'") and value.ends_with("'") {
        value = value[1..value.count_chars() - 1].replace("''", with: "'")
      }

      if value.starts_with("|") or value.starts_with(">") {
        while index < items.len() {
          let child = items[index]
          let leading = child.count_chars() - rx"^ *".replace(child, with: "").count_chars()
          break when py_trim(child) != "" and leading <= indent
          yield py_trim(child)
          index += 1
        }
      } else if value != "" {
        yield value
      }
    }
  }
  result
}

## Extract unconditional Makefile targets, or return null when the file is dynamic.
export pure declared(source: Str, include_phony = true) -> List[Str]? {
  return null when rx"(?mu)^\s*-?include\s".matches(source)
  return null when rx"(?u)\$\(eval\b".matches(source)
  var result = []
  var depth = 0
  var literal_guard = false
  for line in lines(source) {
    let statement = py_trim(line.split("#")[0])
    continue when statement == ""
    let directive = if line.starts_with("\t") { "" } else { py_words(statement)[0] }
    if directive in ["ifeq", "ifneq", "ifdef", "ifndef"] {
      literal_guard = depth == 0 and rx"^ifn?eq[ \t]+\(.+?,.*\)$".matches(statement)
      depth += 1
      continue
    }

    if directive in ["else", "endif"] {
      return null when depth == 0
      return null when directive == "endif" and statement != "endif"
      literal_guard = false
      if directive == "endif" { depth -= 1 }
      continue
    }

    if depth > 0 {
      continue when literal_guard and ! line.starts_with("\t") and rx"^\$\(error [^$()#\\]+\)$".matches(py_trim(line))
      return null when ! assignment.matches(line) or statement.ends_with("\\")
      continue
    }

    continue when rx"(?u)^\s$".matches(line[0..1])
    let colon = line.find(":")
    continue when colon == null
    let left = line[..colon]
    let right = line[colon + 1..]
    continue when right.starts_with("=") or "=" in left
    if left == ".PHONY" {
      continue unless include_phony
      for value in py_words(right) { if target.matches(value) and ! (value in result) { result += [value] } }
    } else {
      for value in py_words(left) {
        if ! ("%" in value) and ! ("$" in value) and ! (value in result) { result += [value] }
      }
    }
  }

  if depth == 0 { result } else { null }
}

## Check workflows against literal root Makefile declarations.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var problems = files.problems
  let requested: List[Request] = collect {
    for relative in files.paths {
      guard let source = (root / relative).read_text() else { |problem|
        problems += [
          finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational"),
        ]
        continue
      }
      continue when rx"(?mu)^\s*working-directory\s*:".matches(source)
      for command in commands(source) {
        for item in targets(command) { yield {file: relative, target: item} }
      }
    }
  }
  return Ok(problems) when requested.is_empty()
  let file = makefiles.selected(root)?
  if file == null {
    for row in requested {
      problems += [
        finding.finding(
          repository,
          id,
          row.file,
          f"workflow runs make target '{row.target}', but the repository has no root Makefile",
        ),
      ]
    }

    return Ok(problems)
  }

  if file.kind()? == "symlink" {
    problems += [
      finding.finding(repository, id, file.name(), "root makefile is a symlink and was not inspected", "operational"),
    ]
    return Ok(problems)
  }

  let source = file.read_text()?
  guard let names = declared(source) else { return Ok(problems) }
  for row in requested {
    if ! (row.target in names) {
      problems += [
        finding.finding(
          repository,
          id,
          row.file,
          f"workflow runs make target '{row.target}', but the root Makefile does not define it",
        ),
      ]
    }
  }

  Ok(problems)
}

type Request = {file: Str, target: Str}

## True only when a root Makefile exists, is not a symlink, reads cleanly, and
## unconditionally declares the target. Anything else (missing file, symlink,
## unreadable, dynamic Makefile) counts as undefined so callers stay manual.
export proc defines_target(root: Path, name: Str) [fs, error] -> Bool {
  guard let file = makefiles.selected(root) ?? null else { return false }
  return false when file.kind()? == "symlink"
  guard let source = file.read_text() else { return false }
  guard let names = declared(source, include_phony: name == "lint") else { return false }
  name in names
}

pure literal_lint_command(source: Str, name: Str) -> Str? {
  return null when "$(eval" in source
  var command = null
  for line in lines(source) {
    continue when line.starts_with("\t")
    let statement = py_trim(line)
    return null when statement.ends_with("\\")
    return null when rx"^(?:-?include|ifeq|ifneq|ifdef|ifndef|else|endif|define|endef)\b".matches(statement)
    continue unless name in statement
    let parts = rx"^([A-Za-z_][A-Za-z0-9_]*)\s*(?::=|=)\s*(.*)$".captures(statement)
    return null when parts.is_empty() or parts[1] != name or command != null
    let value = py_trim(parts[2])
    return null unless rx"^(?:[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./-]+[ \t]+)*cargo[ \t]+check(?:[ \t]+[A-Za-z0-9_./=-]+)*$".matches(value)
    command = value
  }
  command
}

pure lint_recipe(source: Str) -> Str {
  var recipes: Map[Str, List[Str]] = {}
  var prerequisites: Map[Str, List[Str]] = {}
  var current = ""
  var continued = false
  for line in lines(source) {
    if line == "" or line.starts_with(" ") or line.starts_with("\t") {
      let text = py_trim(line)
      let reference = rx"^@?\$\(([A-Za-z_][A-Za-z0-9_]*)\)$".captures(text)
      let chunk = if line.starts_with("\t") and ! continued and ! reference.is_empty() {
        literal_lint_command(source, reference[1]) ?? text
      } else { text }
      if current != "" and chunk != "" { recipes = recipes.set(current, [@recipes.get(current) ?? [], chunk]) }
      continued = text.ends_with("\\")
      continue
    }

    continued = false
    current = ""
    let parts = rx"^([A-Za-z0-9_./%-][^:]*):([^=]*)$".captures(line)
    continue when parts.is_empty()
    let names = [name for name in py_words(parts[1]) if ! ("%" in name or "$" in name)]
    continue when names.is_empty()
    current = names[0]
    let words = py_words(parts[2].split("#")[0])
    prerequisites = prerequisites.set(
      current,
      [
        word
        for word in words
        if ! ("%" in word or "$" in word or "=" in word)
      ],
    )
  }

  var queue = ["lint"]
  var chunks = []
  var index = 0
  while index < queue.len() {
    let name = queue[index]
    index += 1
    chunks += recipes.get(name) ?? []
    for item in prerequisites.get(name) ?? [] {
      if item not in queue { queue += [item] }
    }
  }

  chunks.join("\n")
}

pure lint_problems(recipe: Str, languages: Set[Str]) -> List[Str] {
  let lower = recipe.lower()
  collect {
    yield "lint target must be a non-mutating check; remove --fix" when "--fix" in lower
    if "rust" in languages {
      yield "lint target must run cargo check for Rust sources" unless "check" in lower
      yield "lint target must not run Clippy; use cargo check with warnings denied" when "clippy" in lower
    }

    if "python" in languages {
      yield "lint target must run ruff for Python sources" unless "ruff" in lower
      yield "lint target must never run flake8; use ruff" when "flake8" in lower
    }

    if ("typescript" in languages or "javascript" in languages) and ! ("oxlint" in lower)
      and ! rx"(?u)\b(?:(?:pnpm|npm|yarn)\b[^\n]*\brun|pnpm)\s+(?:lint|check)\b".matches(recipe) {
      yield "lint target must run oxlint for TypeScript sources"
    }
  }
}

## Check a required root target and the reachable lint recipes.
export proc required(
  root: Path,
  repository: Str,
  name: Str,
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let rule = f"make-{name}-target"
  guard let file = makefiles.selected(root)? else {
    let suffix = if name == "lint" { " so the lint workflow can run make lint" } else { "" }
    return Ok([finding.finding(repository, rule, "Makefile", f"add a root Makefile with a {name} target{suffix}")])
  }
  let relative = file.name()
  if (file.kind()? ?? "symlink") == "symlink" {
    return Ok(
      [finding.finding(repository, rule, relative, "root makefile is a symlink and was not inspected", "operational")],
    )
  }

  guard let source = file.read_text() else { |problem|
    return Ok(
      [finding.finding(repository, rule, relative, f"cannot read root Makefile: {problem.message}", "operational")],
    )
  }
  let present = if let names = declared(source, include_phony: name == "lint") {
    name in names
  } else {
    let matches = rx"(?mu)^([a-z]+)\s*:".find(source)
    ! [item for item in matches if py_trim(item.text.split(":")[0]) == name].is_empty()
  }
  if ! present {
    let suffix = if name == "lint" { "; add one so the lint workflow can run make lint" } else { "" }
    return Ok([finding.finding(repository, rule, relative, f"root Makefile does not define a {name} target{suffix}")])
  }

  return Ok([]) when name != "lint"
  let messages = lint_recipe(source) |> lint_problems(_, language_sources.sources(root)?)
  Ok([finding.finding(repository, rule, relative, message) for message in messages])
}
