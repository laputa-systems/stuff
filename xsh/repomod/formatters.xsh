##! Report formatter tools, configuration and commands without executing them.

use casefold
use diagnostic
use finding
use fleet.intent
use path_exemptions
use workspace

const id = "no-formatters"
const policy_file = "no-formatters.toml"
const policy_path = "fleet/policy/no-formatters.toml"
const swift_ban = "SwiftLint is banned; use https://github.com/joshuarli/swift-bylaws"
const configs = [
  ".oxfmtrc.json",
  ".oxfmtrc.jsonc",
  "oxfmt.config.ts",
  "oxfmt.config.mts",
  "oxfmt.config.cts",
  "oxfmt.config.js",
  "oxfmt.config.mjs",
  "oxfmt.config.cjs",
  "oxfmt.config.json",
  "oxfmt.config.jsonc",
  ".prettierrc",
  ".prettierrc.json",
  ".prettierrc.json5",
  ".prettierrc.yaml",
  ".prettierrc.yml",
  ".prettierrc.js",
  ".prettierrc.cjs",
  ".prettierrc.mjs",
  "prettier.config.js",
  "prettier.config.cjs",
  "prettier.config.mjs",
  "prettier.config.ts",
  "prettier.config.mts",
  "prettier.config.cts",
  ".prettierignore",
  "rustfmt.toml",
  ".rustfmt.toml",
  "black.toml",
  ".black",
  "dprint.json",
  "dprint.jsonc",
  ".dprint.json",
  ".clang-format",
  "_clang-format",
  ".swift-format",
  ".swiftformat",
  ".style.yapf",
]
const other = [
  ".swiftlint.yml",
  ".swiftlint.yaml",
  "Package.swift",
  "package.json",
  "pyproject.toml",
  "requirements.txt",
  "requirements-*.txt",
  "setup.cfg",
  "Makefile",
  "GNUmakefile",
  "makefile",
  "justfile",
  "Justfile",
  "Taskfile.yml",
  "Taskfile.yaml",
  ".pre-commit-config.yaml",
  ".pre-commit-config.yml",
  ".gitlab-ci.yml",
  ".circleci/config.yml",
  ".circleci/config.yaml",
  ".github/workflows/*.yml",
  ".github/workflows/*.yaml",
  "Dockerfile",
  "*.sh",
  "*.bash",
  "*.zsh",
  "ruff.toml",
  ".ruff.toml",
]
const banned = ["black", "autopep8", "yapf", "prettier", "oxfmt", "dprint"]
const singles = [
  "rustfmt",
  "gofmt",
  "gofumpt",
  "oxfmt",
  "prettier",
  "dprint",
  "black",
  "autopep8",
  "yapf",
  "clang-format",
  "swift-format",
  "swiftformat",
  "shfmt",
  "google-java-format",
  "scalafmt",
  "nixfmt",
  "alejandra",
  "swiftlint",
]
const nonexec = [
  "echo",
  "printf",
  "cat",
  "grep",
  "rg",
  "sed",
  "awk",
  "head",
  "tail",
  "test",
  "true",
  "false",
  "exit",
  "return",
  "cd",
  "pwd",
  "export",
]
const command_files = [
  "makefile",
  "gnumakefile",
  "justfile",
  "taskfile.yml",
  "taskfile.yaml",
  ".pre-commit-config.yaml",
  ".pre-commit-config.yml",
  ".gitlab-ci.yml",
  "requirements.txt",
  "setup.cfg",
  "dockerfile",
]
const run_line = rx"(?u)^( *)(?:-\s*)?run\s*:\s*(.*)$"
const requirement = rx"^([A-Za-z0-9_.-]+)"

enum Quote { Plain, Single, Double }

pure shell_words(line: Str) -> List[Str]? {
  var mode: Quote = .Plain
  var word = ""
  var active = false
  var output = []
  var operator = ""
  let chars = [c for c in line]
  var index = 0
  while index < chars.len() {
    let c = chars[index]
    index += 1
    if mode == .Single {
      if c == "'" { mode = .Plain } else { word += c }
      continue
    }

    if mode == .Double {
      if c == "\"" {
        mode = .Plain
        continue
      }

      if c == "\\" {
        return null when index >= chars.len()
        let next = chars[index]
        index += 1
        if next not in ["\"", "\\"] { word += "\\" }
        word += next
      } else {
        word += c
      }

      continue
    }

    if c in [";", "&", "|"] {
      if active {
        output += [word]
        word = ""
        active = false
      }

      operator += c
      continue
    }

    if operator != "" {
      output += [operator]
      operator = ""
    }

    if c in [" ", "\t", "\r", "\n"] {
      if active {
        output += [word]
        word = ""
        active = false
      }
    } else if c == "#" {
      break
    } else if c == "'" {
      mode = .Single
      active = true
    } else if c == "\"" {
      mode = .Double
      active = true
    } else if c == "\\" {
      return null when index >= chars.len()
      word += chars[index]
      index += 1
      active = true
    } else {
      word += c
      active = true
    }
  }

  return null unless mode == .Plain
  if active { output += [word] }
  if operator != "" { output += [operator] }
  output
}

pure segment(tokens: List[Str]) -> List[Str] {
  var start = 0
  while start < tokens.len() and tokens[start] in ["-", "run:", "entry:", "script:", "command:"] { start += 1 }
  return [] when start >= tokens.len()
  let command = tokens[start]
  let executable = if command.starts_with("@") { command[1..] } else { command }
  let first = casefold.fold(fp"{executable}".name())
  return [] when first in nonexec
  let found = collect {
    for index in range(start, tokens.len()) {
      let original = tokens[index]
      let trimmed = if original.starts_with("@") { original[1..] } else { original }
      var name = casefold.fold(fp"{trimmed}".name())
      if rx"(?u)^\$(?:\(zig(?:_bin)?\)|\{zig(?:_bin)?\}|zig(?:_bin)?)$".matches(name) { name = "zig" }
      yield name when name in singles
      if index + 1 < tokens.len() {
        let next = casefold.fold(tokens[index + 1])
        if f"{name} {next}" in [
          "go fmt",
          "ruff format",
          "biome format",
          "zig fmt",
          "dart format",
          "mix format",
          "dotnet format",
          "terraform fmt",
        ] {
          yield f"{name} {next}"
        }
      }

      if name == "cargo" {
        var next = index + 1
        if next < tokens.len() and tokens[next].starts_with("+") { next += 1 }
        yield "cargo fmt" when next < tokens.len() and casefold.fold(tokens[next]) == "fmt"
      }

      if name == "ktlint" and "-f" in [casefold.fold(item) for item in tokens[index + 1..]] { yield "ktlint -F" }
    }
  }
  found
}

pure py_lines(source: Str) -> List[Str] {
  let normalized = rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n")
  let rows = normalized.split("\n")
  if rows[-1] == "" { rows[..rows.len() - 1] } else { rows }
}

pure paren_balance(line: Str) -> Int {
  let code = rx"(?u)(?:^|\s)#.*$".replace(line, with: "")
  let clean = rx"'[^']*'|\x22[^\x22]*\x22".replace(code, with: " ")
  [ch for ch in clean if ch == "("].len() - [ch for ch in clean if ch == ")"].len()
}

## Identify formatter command mentions in executable shell segments.
export pure commands(source: Str) -> List[Str] {
  var found = []
  var depth = 0
  for line in py_lines(source) {
    let balance = paren_balance(line)
    if depth > 0 {
      depth += balance
      if depth < 0 { depth = 0 }
      continue
    }

    let tokens = shell_words(line) ?? [part for part in rx"(?u)\s+".replace(line.trim(), with: " ").split(" ") if part != ""]
    var items = []
    for token in [@tokens, ";"] {
      if token in [";", "&&", "||", "|"] {
        found += segment(items)
        items = []
      } else {
        items += [token]
      }
    }

    depth += balance
    if depth < 0 { depth = 0 }
  }

  set.from(found).to_list() |> sort |> collect()
}

pure workflow_lines(source: Str) -> List[Str] {
  let lines = py_lines(source)
  var index = 0
  let result = collect {
    while index < lines.len() {
      let line = lines[index]
      index += 1
      continue unless run_line.matches(line)
      let groups = run_line.captures(line)
      let indent = groups[1].count_chars()
      let value = groups[2].trim()
      if value.starts_with("|") or value.starts_with(">") {
        while index < lines.len() {
          let child = lines[index]
          let current = child.count_chars() - rx"^ *".replace(child, with: "").count_chars()
          break when child.trim() != "" and current <= indent
          yield child.trim()
          index += 1
        }
      } else if value != "" {
        yield value
      }
    }
  }
  result
}

pure command_lines(relative: Str, source: Str) -> List[Str] {
  let file = fp"{relative}"
  let name = casefold.fold(file.name())
  let suffix = casefold.fold(file.ext())
  return workflow_lines(source) when "/.github/workflows/" in f"/{relative}/"
  if name in ["makefile", "gnumakefile"] { return [line.trim() for line in py_lines(source) if line.starts_with("\t")] }
  return py_lines(source) when suffix in ["sh", "bash", "zsh"] or name in command_files
  []
}

pure package_dependencies(document: intent.Object) -> List[Str] {
  let names = collect {
    for field in ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"] {
      let values = intent.field(document, field).require(intent.Object) ?? {}
      for name in values.keys() {
        let normalized = casefold.fold(name)
        yield normalized when normalized in banned
      }
    }
  }
  set.from(names).to_list() |> sort |> collect()
}

pure python_dependencies(document: intent.Object) -> List[Str] {
  var candidates = []
  if let Ok(project) = intent.field(document, "project").require(intent.Object) {
    let dependencies = intent.field(project, "dependencies").require(List[Any]) ?? []
    candidates += dependencies
    for mapping in [intent.field(project, "optional-dependencies"), intent.field(document, "dependency-groups")] {
      if let Ok(groups) = mapping.require(intent.Object) {
        for entry in groups { candidates += entry.value.require(List[Any]) ?? [] }
      }
    }
  }

  let tool = intent.field(document, "tool").require(intent.Object) ?? {}
  let poetry = intent.field(tool, "poetry").require(intent.Object) ?? {}
  for field in ["dependencies", "dev-dependencies"] {
    let values = intent.field(poetry, field).require(intent.Object) ?? {}
    candidates += [name for name in values.keys()]
  }

  let groups = intent.field(poetry, "group").require(intent.Object) ?? {}
  for group in groups {
    let table = group.value.require(intent.Object) ?? {}
    let dependencies = intent.field(table, "dependencies").require(intent.Object) ?? {}
    candidates += [name for name in dependencies.keys()]
  }

  let names = collect {
    for candidate in candidates {
      guard let value = candidate.require(Str) else { continue }
      if requirement.matches(value) {
        let name = casefold.fold(requirement.captures(value)[1])
        yield name when name in banned
      }
    }
  }
  set.from(names).to_list() |> sort |> collect()
}

pure document_findings(repository: Str, relative: Str, source: Str) -> List[finding.Finding] {
  let original = fp"{relative}".name()
  let name = casefold.fold(original)
  var rows = []
  if original == "Package.swift" and rx"(?iu)github\.com/(?:realm|SimplyDanny)/SwiftLint\b".matches(source) {
    rows += [finding.finding(repository, id, relative, swift_ban)]
  }

  if name == "package.json" {
    let parsed = codec.decode("json", source)
    if let Err(problem) = parsed {
      rows += [
        finding.finding(
          repository,
          id,
          relative,
          f"cannot inspect formatter dependencies in invalid package JSON: {problem.message}",
          "operational",
        ),
      ]
    } else if let Ok(value) = parsed {
      if let Ok(document) = value.require(intent.Object) {
        let scripts = intent.field(document, "scripts").require(intent.Object) ?? {}
        let texts = [entry.value.require(Str) ?? "" for entry in scripts if entry.value is Str]
        let offenders = set.from(package_dependencies(document) + commands(texts.join("\n"))).to_list()
          |> sort
          |> collect()
        if ! offenders.is_empty() {
          rows += [
            finding.finding(
              repository,
              id,
              relative,
              "formatter dependencies or scripts are banned: " + offenders.join(", "),
            ),
          ]
        }
      }
    }
  }

  if name in ["ruff.toml", ".ruff.toml"] {
    let parsed = codec.decode("toml", source)
    if let Err(problem) = parsed {
      rows += [
        finding.finding(
          repository,
          id,
          relative,
          f"cannot inspect Ruff formatter configuration in invalid TOML: {problem.message}",
          "operational",
        ),
      ]
    } else if let Ok(value) = parsed {
      let document = value.require(intent.Object) ?? {}
      if "format" in document {
        rows += [finding.finding(repository, id, relative, "Ruff formatter configuration is banned: format")]
      }
    }
  }

  if name == "pyproject.toml" {
    let parsed = codec.decode("toml", source)
    if let Err(problem) = parsed {
      rows += [
        finding.finding(
          repository,
          id,
          relative,
          f"cannot inspect formatter configuration in invalid TOML: {problem.message}",
          "operational",
        ),
      ]
    } else if let Ok(value) = parsed {
      let document = value.require(intent.Object) ?? {}
      let tool = intent.field(document, "tool").require(intent.Object) ?? {}
      let ruff = intent.field(tool, "ruff").require(intent.Object) ?? {}
      var offenders = python_dependencies(document)
      if "black" in tool { offenders += ["tool.black"] }
      if "format" in ruff { offenders += ["tool.ruff.format"] }
      if ! offenders.is_empty() {
        let sorted = set.from(offenders).to_list() |> sort |> collect()
        rows += [
          finding.finding(
            repository,
            id,
            relative,
            "formatter configuration or dependencies are banned: " + sorted.join(", "),
          ),
        ]
      }
    }
  }

  if name == "setup.cfg" and rx"(?imu)^\s*\[(?:black|yapf)\]\s*$".matches(source) {
    rows += [finding.finding(repository, id, relative, "black and yapf configuration sections are banned")]
  }

  if name == "requirements.txt" or name.starts_with("requirements-") {
    var packages = []
    for line in py_lines(source) {
      let value = line.split("#")[0].trim()
      if requirement.matches(value) {
        let item = casefold.fold(requirement.captures(value)[1])
        if item in banned { packages += [item] }
      }
    }

    let sorted = set.from(packages).to_list() |> sort |> collect()
    if ! sorted.is_empty() {
      rows += [finding.finding(repository, id, relative, "formatter dependencies are banned: " + sorted.join(", "))]
    }
  }

  rows
}

pure workflow_owned(relative: Str) -> Bool {
  let head = relative.split("@")[0]
  let name = fp"{head}".name()
  let pieces = name.split(".")
  let stem = if pieces.len() > 1 and pieces[0] != "" { pieces[..pieces.len() - 1].join(".") } else { name }
  casefold.fold(stem) in ["ci", "lint", "test", "android", "prerelease", "release"]
}

pure order(path: Str) -> Str { casefold.fold(path) }

proc read_file(root: Path, relative: Str) -> Result[Str] {
  let parts = relative.split("/")
  fail "path escapes the repository" when relative.starts_with("/") or ".." in parts
  var current = root
  for part in parts {
    current = current / part
    fail "symbolic links are not followed" when current.is_symlink() ?? false
  }

  let directory = fs.open_root(root)?
  defer { directory.close() }
  let wanted = fp"{relative}".require(RelPath)?
  let content = directory.read_regular(wanted, max_bytes: 16777216)?
  content.data.utf8()
}

proc inspect(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let specs = [f":(glob)**/{name}" for name in configs + other]
  let attempt = try {
    run.capture --bytes --timeout=120s git -C $root ls-files -z --cached --others --exclude-standard -- @specs
  }
  guard let response = attempt else { |problem|
    return Ok(
      [
        finding.finding(
          repository,
          id,
          null,
          f"cannot list formatter policy files: git ls-files failed: {problem.message}",
          "operational",
        ),
      ],
    )
  }
  if ! response.status.ok {
    let detail = diagnostic.lossy(response.stderr).trim()
    return Ok(
      [
        finding.finding(
          repository,
          id,
          null,
          "cannot list formatter policy files: " + (if detail == "" { "git ls-files failed" } else { detail }),
          "operational",
        ),
      ],
    )
  }

  let paths = [name for name in diagnostic.lossy(response.stdout).split("\0") if name != ""]
    |> sort-by(order)
    |> collect()
  let excluded = workspace.workspace_excluded(root)
  var findings = []
  for relative in paths {
    let parts = relative.split("/")
    continue when workspace.excluded(excluded, relative) or "vendor" in parts[..parts.len() - 1]
    continue when "fork" in tags and parts.len() >= 2 and parts[0] == ".github" and parts[1] == "workflows" and ! workflow_owned(
      relative,
    )
    let name = casefold.fold(fp"{relative}".name())
    if name in configs {
      findings += [finding.finding(repository, id, relative, "formatter-specific configuration files are banned")]
      continue
    }

    if name in [".swiftlint.yml", ".swiftlint.yaml"] {
      findings += [finding.finding(repository, id, relative, swift_ban)]
      continue
    }

    let read = read_file(root, relative)
    guard let source = read else { |problem|
      findings += [
        finding.finding(repository, id, relative, f"cannot read policy file: {problem.message}", "operational"),
      ]
      continue
    }
    findings += document_findings(repository, relative, source)
    let offenders = commands(command_lines(relative, source).join("\n"))
    if "swiftlint" in offenders { findings += [finding.finding(repository, id, relative, swift_ban)] }
    let other_commands = [item for item in offenders if item != "swiftlint"]
    if ! other_commands.is_empty() {
      findings += [
        finding.finding(repository, id, relative, "formatter commands are banned: " + other_commands.join(", ")),
      ]
    }
  }

  Ok(findings)
}

## Report banned formatters, configurations and command invocations in a checkout, less the findings
## that supplied policy text exempts by path.
export proc check_with_policy(
  root: Path,
  repository: Str,
  tags: List[Str],
  source: Str,
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  guard let exemptions = path_exemptions.parse(source, policy_path) else { |problem|
    return Ok([finding.finding(repository, id, policy_path, problem.message, "operational")])
  }
  path_exemptions.apply(exemptions, id, policy_path, repository, inspect(root, repository, tags)?)
}

## Report banned formatters, configurations and command invocations in a checkout, less the paths
## exempted in the fleet policy.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  guard let source = path_exemptions.read(policy_file, policy_path) else { |problem|
    return Ok([finding.finding(repository, id, policy_path, problem.message, "operational")])
  }
  check_with_policy(root, repository, tags, source)
}
