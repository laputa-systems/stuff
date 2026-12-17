##! Check pytest runs for the owned parallel runner and its network guard.

use finding
use workflows

const id = "pytest-parallel"
const dynamic = rx"[$\x60]"
const shells = ["bash", "sh", "dash", "zsh", "ksh"]
const uv_values = [
  "--python",
  "--project",
  "--directory",
  "--with",
  "--with-editable",
  "--with-requirements",
  "--index",
  "--index-url",
  "--extra-index-url",
  "--find-links",
  "--config-file",
  "--cache-dir",
  "--env-file",
  "--group",
  "--only-group",
  "--no-group",
  "--package",
  "--extra",
]

enum Quote { Plain, Single, Double }

pure shell_words(source: Str, punctuation = true) -> List[Str]? {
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
    } else if punctuation and c in [";", "&", "|"] {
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

type Object = Map[Str, Any]

type Call = {file: Str, directory: Str?, bypass: Str?, environment: Str?}

type Problem = {file: Str, message: Str}

type Scan = {calls: List[Call], problems: List[Problem]}

type Environment = {value: Str?, unknown: Bool}

type Project = {file: Str?, problem: Str?}

type MakeRecipes = {lines: List[Str], found: Bool}

pure obj(value: Any) -> Object { value.require(Object) ?? {} }

pure field(value: Object, name: Str) -> Any { value.get(name) ?? null }

pure prog(name: Str) -> Str { name.split("/")[-1] }

pure segments(line: Str) -> List[List[Str]] {
  let tokens = shell_words(line) ?? []
  var result = []
  var current = []
  for token in tokens {
    if token in [";", "&&", "||", "|", "&"] {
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

pure command_tokens(input: List[Str]) -> List[Str] {
  var index = 0
  while index < input.len() and (rx"^[A-Za-z_][A-Za-z_0-9]*=$".matches(input[index]) or input[index] in [
    "env",
    "time",
    "command",
    "exec",
    "nohup",
  ]) { index += 1 }

  input[index..]
}

pure module_pytest(input: List[Str]) -> List[Str]? {
  for index, token in input {
    if token == "-m" and index + 1 < input.len() {
      return if input[index + 1] == "pytest" { input[index + 2..] } else { null }
    }
  }

  null
}

pure pytest_args(input: List[Str], depth = 0) -> List[Str]? {
  return null when depth > 32
  let tokens = command_tokens(input)
  return null when tokens.is_empty()
  let name = prog(tokens[0])
  let rest = tokens[1..]
  return rest when rx"^pytest(?:-[0-9]+(?:\.[0-9]+)*)?$".matches(name)
  return module_pytest(rest) when rx"^python[0-9.]*$".matches(name)
  if name == "coverage" { return if ! rest.is_empty() and rest[0] == "run" { module_pytest(rest[1..]) } else { null } }
  if name in ["poetry", "pdm", "hatch", "rye"] {
    return if ! rest.is_empty() and rest[0] == "run" { pytest_args(rest[1..], depth + 1) } else { null }
  }

  if name in ["uv", "uvx"] {
    return null when rest.is_empty() or rest[0] != "run"
    var index = 1
    while index < rest.len() {
      let token = rest[index]
      return pytest_args(rest[index + 1..], depth + 1) when token == "--"
      if token.starts_with("-") and ! ("=" in token) {
        index += if token in uv_values { 2 } else { 1 }
        continue
      }

      break
    }

    return pytest_args(rest[if index > rest.len() { rest.len() } else { index }..], depth + 1)
  }

  null
}

pure bypass(arguments: List[Str]) -> Str? {
  var index = 0
  while index < arguments.len() {
    let token = arguments[index]
    return "--serial" when token == "--serial"
    if token in ["-j", "--jobs"] {
      return f"{token} 0" when index + 1 < arguments.len() and arguments[index + 1] == "0"
      index += 2
      continue
    }

    return token when token in ["-j0", "--jobs=0"]
    if token == "-p" {
      return "-p no:parallel" when index + 1 < arguments.len() and arguments[index + 1].lower() == "no:parallel"
      index += 2
      continue
    }

    return "-p no:parallel" when token.lower() == "-pno:parallel"
    return "-n/--numprocesses" when token in ["-n", "--numprocesses"] or token.starts_with("-n") or token.starts_with(
      "--numprocesses=",
    )
    index += 1
  }

  null
}

pure addopts(text: Str) -> Str? { bypass(shell_words(text, false) ?? []) }

pure resolve(directory: Str?, child: Str) -> Str? {
  return null when directory == null or child.starts_with("/") or child.starts_with("~") or dynamic.matches(child)
  let relative = f"{fp"{directory}/{child}".normalize()}"
  if relative == ".." or relative.starts_with("../") { null } else { relative }
}

proc script_path(root: Path, directory: Str, tokens: List[Str]) -> Str? {
  let args = command_tokens(tokens)
  return null when args.is_empty()
  var candidate = null
  if prog(args[0]) in shells {
    let values = [item for item in args[1..] if ! item.starts_with("-")]
    if ! values.is_empty() { candidate = values[0] }
  } else if "/" in args[0] {
    candidate = args[0]
  }

  return null when candidate == null
  let relative = resolve(directory, candidate)
  return null when relative == null or relative.starts_with("/")
  let file = root / relative
  return null when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  guard let base = root.resolve() else { return null }
  guard let actual = file.resolve() else { return null }
  return null unless f"{actual}" == f"{base}" or f"{actual}".starts_with(f"{base}/")
  relative
}

proc scan(
  root: Path,
  source: Str,
  file: Str,
  directory: Str,
  session: Bool,
  depth: Int,
  visited: List[Str],
  environment: Str?,
) -> Scan {
  var calls: List[Call] = []
  var problems: List[Problem] = []
  var current: Str? = directory
  let joined = source.replace("\\\r\n", with: " ").replace("\\\n", with: " ")
  for line in joined.split("\n") {
    var line_dir = current
    for raw in segments(line) {
      var tokens = raw
      if ! session and ! tokens.is_empty() and ! tokens[0].is_empty() and tokens[0][..1] in ["@", "-", "+"] {
        tokens = [tokens[0][1..], @tokens[1..]]
      }

      if ! tokens.is_empty() and tokens[0] == "cd" {
        line_dir = if tokens.len() == 2 { resolve(line_dir, tokens[1]) } else { null }
        if session { current = line_dir }
        continue
      }

      if let args = pytest_args(tokens) {
        calls += [{file, directory: line_dir, bypass: bypass(args), environment}]
        continue
      }

      continue when depth >= 2 or line_dir == null
      let relative = script_path(root, line_dir, tokens)
      continue when relative == null or relative in visited
      let path = root / relative
      guard let stat = fs.stat(path) else { |problem|
        problems += [{file: relative, message: f"cannot read test script: {problem.message}"}]
        continue
      }
      continue when stat.size > 524288
      let text = path.read_text()
      if let Err(problem) = text {
        problems += [{file: relative, message: f"cannot read test script: {problem.message}"}]
        continue
      }

      let nested = scan(root, text?, relative, line_dir ?? ".", true, depth + 1, [@visited, relative], environment)
      calls += nested.calls
      problems += nested.problems
    }

    if ! session { current = directory }
  }

  {calls, problems}
}

pure make_lines(source: Str) -> MakeRecipes {
  let text = source.replace("\\\r\n", with: " ").replace("\\\n", with: " ")
  var recipes: Map[Str, List[Str]] = {}
  var prerequisites: Map[Str, List[Str]] = {}
  var current = null
  let target = rx"(?u)^([A-Za-z0-9_./%-][^:]*?)\s*:(?!/=)([^=]*)$"
  for line in text.split("\n") {
    if line == "" or line.starts_with(" ") or line.starts_with("\t") {
      if current != null { recipes = recipes.set(current, [@recipes.get(current) ?? [], line.trim()]) }
      continue
    }

    if line.trim().starts_with("#") or ! target.matches(line) {
      current = null
      continue
    }

    let groups = target.captures(line)
    if groups[2].trim().starts_with("=") {
      current = null
      continue
    }

    let names = [item for item in groups[1].words() if ! ("%" in item) and ! ("$" in item)]
    if names.is_empty() {
      current = null
      continue
    }

    current = names[0]
    recipes = recipes.set(names[0], recipes.get(names[0]) ?? [])
    prerequisites = prerequisites.set(
      names[0],
      [
        item
        for item in groups[2].split("#")[0].words()
        if ! ("%" in item) and ! ("$" in item) and ! ("=" in item)
      ],
    )
  }

  var queue = [item for item in ["test", "test-ci"] if item in recipes]
  var seen = []
  var lines = []
  while ! queue.is_empty() {
    let name = queue[0]
    queue = queue[1..]
    continue when name in seen
    seen += [name]
    lines += recipes.get(name) ?? []
    queue += [item for item in prerequisites.get(name) ?? [] if item not in seen]
  }

  {lines, found: "test" in recipes or "test-ci" in recipes}
}

pure step_directory(document: Object, job: Object, step: Object) -> Str? {
  if "working-directory" in step {
    guard let value = field(step, "working-directory").require(Str) else { return null }
    return if dynamic.matches(value) { null } else { f"{fp"{value}".normalize()}" }
  }

  for scope in [job, document] {
    let defaults = obj(field(scope, "defaults"))
    let run_defaults = obj(field(defaults, "run"))
    if let Ok(value) = field(run_defaults, "working-directory").require(Str) {
      guard dynamic.matches(value) else { return f"{fp"{value}".normalize()}" }
    }
  }

  "."
}

pure environment_for(document: Object, job: Object, step: Object) -> Environment {
  for scope in [step, job, document] {
    let env_vars = obj(field(scope, "env"))
    if "PYTEST_ADDOPTS" in env_vars {
      guard let value = field(env_vars, "PYTEST_ADDOPTS").require(Str) else { return {value: null, unknown: true} }
      return if dynamic.matches(value) { {value: null, unknown: true} } else { {value, unknown: false} }
    }
  }

  {value: null, unknown: false}
}

proc project(root: Path, directory: Str) -> Project {
  let normalized = f"{fp"{directory}".normalize()}"
  return {file: null, problem: "pytest runs with an absolute working directory outside the repository"} when normalized.starts_with(
    "/",
  )
  return {file: null, problem: "pytest runs outside the repository"} when normalized == ".." or normalized.starts_with(
    "../",
  )
  var current = normalized
  while true {
    let relative = if current == "." { "pyproject.toml" } else { f"{current}/pyproject.toml" }
    let file = root / relative
    return {file: null, problem: f"{relative} is a symlink and is not followed"} when file.is_symlink() ?? false
    return {file: relative, problem: null} when file.is_file() ?? false
    break when current == "."
    current = f"{fp"{current}".parent()}"
  }

  {file: null, problem: null}
}

pure runner_state(document: Object) -> Str {
  let metadata = obj(field(document, "project"))
  let optional = obj(field(metadata, "optional-dependencies"))
  let groups = obj(field(document, "dependency-groups"))
  let uv = obj(field(obj(field(document, "tool")), "uv"))
  var values: List[Any] = [field(metadata, "dependencies"), field(uv, "dev-dependencies")]
  for entry in optional { values += [entry.value] }
  for entry in groups { values += [entry.value] }
  var unknown = false
  for value in values {
    continue when value == null
    guard let entries = value.require(List[Any]) else {
      unknown = true
      continue
    }
    for item in entries {
      guard let requirement = item.require(Str) else {
        unknown = true
        continue
      }
      let found = rx"^[A-Za-z0-9][A-Za-z0-9._-]*".find(requirement.trim())
      if ! found.is_empty() and rx"[-_.]+".replace(found[0].text.lower(), with: "-") == "joshuarli-pytest-parallel" {
        return "declared"
      }
    }
  }

  if unknown { "unknown" } else { "absent" }
}

pure warning(repository: Str, file: Str, message: Str) -> finding.Finding {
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
  )
}

## Inspect pytest invocations and the owning project's runner configuration.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when repository == "joshuarli/pytest-parallel"
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var findings = files.problems
  var calls: List[Call] = []
  var problems: List[Problem] = []
  var sources: Map[Str, Str] = {}
  for file in files.paths {
    let text = (root / file).read_text()
    if let Err(problem) = text {
      problems += [{file, message: f"cannot read workflow: {problem.message}"}]
      continue
    }

    sources = sources.set(file, text?)
  }

  for file in files.paths {
    guard let text = sources.get(file) else { continue }
    let parsed = yaml.decode(text)
    if let Err(problem) = parsed {
      problems += [{file, message: f"cannot parse workflow YAML: {problem.message}"}]
      continue
    }

    guard let document = parsed?.require(Object) else {
      problems += [{file, message: "cannot determine the workflow jobs"}]
      continue
    }
    let jobs = obj(field(document, "jobs"))
    for job_entry in jobs {
      let job = obj(job_entry.value)
      guard let steps = field(job, "steps").require(List[Any]) else { continue }
      for value in steps {
        let step = obj(value)
        guard let command = field(step, "run").require(Str) else { continue }
        let directory = step_directory(document, job, step)
        let environment = environment_for(document, job, step)
        if directory == null {
          for tokens in segments(command) {
            guard pytest_args(tokens) == null else {
              problems += [{file, message: "cannot resolve the working directory of a pytest step"}]
              break
            }
          }

          continue
        }

        let result = scan(root, command, file, directory, true, 0, [], addopts(environment.value ?? ""))
        calls += result.calls
        problems += result.problems
        if environment.unknown and ! result.calls.is_empty() {
          problems += [{file, message: "cannot determine PYTEST_ADDOPTS for a pytest step"}]
        }
      }
    }
  }

  for name in ["GNUmakefile", "makefile", "Makefile"] {
    let file = root / name
    continue unless (file.exists() ?? false) or (file.is_symlink() ?? false)
    if file.is_symlink() ?? false {
      problems += [{file: name, message: "Makefile is a symlink and is not followed"}]
      break
    }

    if file.is_file() ?? false {
      let text = file.read_text()
      if let Err(problem) = text {
        problems += [{file: name, message: f"cannot read Make recipes: {problem.message}"}]
        break
      }

      let lines = make_lines(text?)
      if lines.found and (rx"(?mu)^\s*-?include\s".matches(text?) or rx"(?u)\$\(eval\b".matches(text?)) {
        problems += [
          {file: name, message: "root Makefile uses includes or eval; its test recipes need manual inspection"},
        ]
      }

      for line in lines.lines {
        let result = scan(root, line, name, ".", false, 0, [], null)
        calls += result.calls
        problems += result.problems
      }
    }

    break
  }

  for problem in problems {
    findings += [finding.finding(repository, id, problem.file, problem.message, "operational")]
  }

  var reported = []
  for call in calls {
    guard call.directory != null else {
      findings += [
        finding.finding(
          repository,
          id,
          call.file,
          "cannot resolve the working directory of a pytest run",
          "operational",
        ),
      ]
      continue
    }
    let owner = project(root, call.directory)
    if owner.problem != null {
      findings += [finding.finding(repository, id, call.file, owner.problem, "operational")]
      continue
    }

    if owner.file == null {
      findings += [
        warning(
          repository,
          call.file,
          "runs pytest with no pyproject.toml declaring the owned joshuarli-pytest-parallel runner",
        ),
      ]
      continue
    }

    let manifest = root / owner.file
    let source = manifest.read_text()
    if let Err(problem) = source {
      findings += [
        finding.finding(
          repository,
          id,
          owner.file,
          f"cannot determine whether joshuarli-pytest-parallel is declared: {problem.message}",
          "operational",
        ),
      ]
      continue
    }

    let decoded = toml.decode(source?)
    if let Err(problem) = decoded {
      findings += [
        finding.finding(
          repository,
          id,
          owner.file,
          f"cannot determine whether joshuarli-pytest-parallel is declared: {problem.message}",
          "operational",
        ),
      ]
      continue
    }

    let document = obj(decoded?)
    let state = runner_state(document)
    if state == "unknown" {
      findings += [
        finding.finding(
          repository,
          id,
          owner.file,
          "cannot determine whether joshuarli-pytest-parallel is declared: unsupported entries",
          "operational",
        ),
      ]
      continue
    }

    if state == "absent" {
      findings += [
        warning(
          repository,
          call.file,
          f"runs pytest without the owned joshuarli-pytest-parallel runner in {owner.file}; add it to the project's dev dependencies",
        ),
      ]
      continue
    }

    let disabled = if call.bypass != null { call.bypass } else { call.environment }
    if disabled != null {
      findings += [
        warning(repository, call.file, f"runs pytest with {disabled}, which bypasses the pytest-parallel network guard"),
      ]
      continue
    }

    continue when owner.file in reported
    let tool = obj(field(document, "tool"))
    let pytest = obj(field(tool, "pytest"))
    let options = obj(field(pytest, "ini_options"))
    if let Ok(value) = field(options, "addopts").require(Str) {
      if let configured = addopts(value) {
        reported += [owner.file]
        findings += [
          warning(
            repository,
            owner.file,
            f"tool.pytest.ini_options.addopts runs pytest with {configured}, which bypasses the pytest-parallel network guard",
          ),
        ]
      }
    }
  }

  Ok(findings)
}
