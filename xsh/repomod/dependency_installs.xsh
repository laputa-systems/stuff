##! Extract operating-system package installations from command surfaces.
use casefold
use dependency_containers as containers
use dependency_model as model

## One continuation-joined line and its first source line.
export type LogicalLine = {line: Int, text: Str}

## A package manager and package name found in a command.
export type Install = {manager: Str, name: Str}

const ignored = [
  ".git",
  ".work",
  "work",
  "node_modules",
  "vendor",
  "dist",
  "build",
  "target",
  ".venv",
  "venv",
  "__pycache__",
  ".zig-cache",
  "zig-cache",
  "zig-pkg",
  ".next",
  ".nuxt",
  "third_party",
  "fixtures",
  "generated",
  "tests",
  "test",
  "testing",
  "docs",
  "doc",
  "examples",
  "example",
  "samples",
  ".cache",
  "coverage",
  ".tox",
  "eggs",
  ".direnv",
  "result",
  "Pods",
  "DerivedData",
  ".cargo-home",
  ".idea",
  ".vscode",
]

pure lines(text: Str) -> List[Str] {
  rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(text, with: "\n").split("\n")
}

pure strip_comment(text: Str) -> Str { rx"(?u)(^|\s)#.*$".replace(text, with: "") }

pure words(text: Str) -> List[Str] {
  [word for word in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") if word != ""]
}

pure strip_quotes(text: Str) -> Str { rx"""^['"]+|['"]+$""".replace(text, with: "") }

## Return the install surface kind, excluding fixture and generated trees.
export pure install_surface(path: Str) -> Str? {
  let parts = [part for part in path.split("/") if part not in ["", "."]]
  return null when parts.is_empty()
  for part in parts[..parts.len() - 1] { return null when part in ignored }
  let name = casefold.fold(parts[-1])
  if parts.len() == 3 and parts[0] == ".github" and parts[1] == "workflows" and (name.ends_with(".yml") or name.ends_with(
    ".yaml",
  )) {
    return "workflow"
  }

  if name in ["cargo.toml", "pyproject.toml", "package.json"] or (name.starts_with("requirements") and name.ends_with(
    ".txt",
  )) {
    return null
  }

  if parts.len() >= 2 and parts[-2] == ".cargo" and name in ["config", "config.toml"] { return null }
  if name in ["makefile", "gnumakefile", "flake.nix"] or name.ends_with(".mk") or name.starts_with("dockerfile") or name.starts_with(
    "containerfile",
  ) or name.ends_with(".dockerfile") {
    return "text"
  }

  if "scripts" in parts[..parts.len() - 1] or "docker" in parts[..parts.len() - 1] { return "text" }
  null
}

## Test whether a path is a supported install surface.
export pure matches(path: Str) -> Bool { install_surface(path) != null }

## Collect shell assignments used for simple package-list expansion.
export pure assignments(text: Str) -> Map[Str, Str] {
  let expression = rx"(?u)^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$"
  var result: Map[Str, Str] = {}
  for row in lines(text) {
    let cleaned = strip_comment(row)
    continue unless expression.matches(cleaned)
    let groups = expression.captures(cleaned)
    var value = groups[2].trim()
    if value.count_chars() >= 2 and value[..1] == value[-1..] and value[..1] in ["'", "\""] {
      value = value[1..value.count_chars() - 1]
    }

    result = result.set(groups[1], value)
  }

  result
}

## Join shell continuation lines after stripping comments.
export pure logical_lines(text: Str) -> List[LogicalLine] {
  var pending = ""
  var start = 0
  let rows = lines(text)
  let result: List[LogicalLine] = collect {
    for index, row in rows {
      break when index == rows.len() - 1 and row == ""
      let piece = pending + strip_comment(row)
      let begin = if pending == "" { index + 1 } else { start }
      let right = rx"(?u)\s+$".replace(piece, with: "")
      if right.ends_with("\\") {
        pending = right[..right.count_chars() - 1] + " "
        start = begin
        continue
      }

      pending = ""
      yield LogicalLine(begin, piece)
    }

    yield LogicalLine(start, pending) when pending != ""
  }
  result
}

## Expand simple shell variables while bounding recursive substitutions.
export pure expand(token: Str, values: Map[Str, Str], depth: Int, keep_unresolved = false) -> List[Str] {
  let pattern = rx"^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?$"
  return [token] unless pattern.matches(token)
  let name = pattern.captures(token)[1]
  return if keep_unresolved { [token] } else { [] } when depth >= 3 or name not in values
  let result = collect {
    for word in words(values[name]) { yield @expand(word, values, depth + 1, keep_unresolved:) }
  }
  result
}

## Strip package version constraints for command-policy checks.
export pure package_name(token: Str) -> Str {
  var value = strip_quotes(token.trim())
  for marker in ["=", "<", ">", "!", "~", "^"] {
    if let index = value.find(marker) {
      if index > 0 {
        value = value[..index]
        break
      }
    }
  }

  value.split(":")[0]
}

pure package_tokens(text: Str, values: Map[Str, Str], manager: Str, pacman: Bool, keep_unresolved: Bool) -> List[Install] {
  var syncing = false
  let result: List[Install] = collect {
    var redirect = false
    for raw in words(text.split(";")[0]) {
      let token = strip_quotes(raw)
      break when token in ["&&", "||", "|", "#"]
      if redirect {
        redirect = false
        continue
      }
      if rx"^[0-9]*[<>]".matches(token) {
        redirect = rx"^[0-9]*[<>]+$".matches(token)
        continue
      }
      if pacman and (rx"^-[a-zA-Z]*S[a-zA-Z]*$".matches(token) or token in ["--sync", "--sysupgrade"]) {
        syncing = true
        continue
      }

      continue when token.starts_with("-") or (pacman and token.starts_with("+"))
      break when pacman and ! syncing
      for item in expand(token, values, 0, keep_unresolved:) {
        let name = package_name(item)
        yield Install(manager:, name:) when name != ""
      }
    }
  }
  result
}

## Extract supported package-manager installations from one logical line.
export pure system_package_installs(line: Str, values: Map[Str, Str], keep_unresolved = false) -> List[Install] {
  let patterns = [
    rx"(?u)\bapk\s+add\b",
    rx"(?u)\b(?:apt|apt-get|aptitude)\s+install\b",
    rx"(?u)\bbrew\s+install\b",
    rx"(?u)\b(?:dnf|yum)\s+install\b",
  ]
  let names = ["apk", "apt", "brew", "dnf"]
  let source = bytes.from_text(line)
  let result: List[Install] = collect {
    for index, pattern in patterns {
      for hit in pattern.find(line) {
        let suffix = source[hit.end..] as Str
        yield @package_tokens(suffix, values, names[index], false, keep_unresolved)
      }
    }

    for hit in rx"(?u)\bpacman".find(line) {
      let suffix = source[hit.end..] as Str
      continue when suffix != "" and rx"(?u)^[\w-]".matches(suffix)
      yield @package_tokens(suffix, values, "pacman", true, keep_unresolved)
      break
    }
  }
  result
}

## Extract system-package inventory records from supplied surfaces.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var seen: Set[Str] = set.from([])
  var components_seen: Set[Str] = set.from([])
  for input in inputs {
    let parts = input.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project = model.project_key(directory, "generic")
    let values = assignments(input.text)
    for line in logical_lines(input.text) {
      var uncertain = false
      for item in system_package_installs(line.text, values, keep_unresolved: true) {
        continue when item.manager == "apk" and containers.matches(input.path)
        if ! rx"^[a-zA-Z0-9_+@][a-zA-Z0-9_.+@-]*(/[a-zA-Z0-9_+@][a-zA-Z0-9_.+@-]*)*$".matches(item.name) {
          if ! uncertain {
            issues += [model.issue("dynamic_value", "unresolved package install arguments", path: input.path, locator: f"L{line.line}")]
            uncertain = true
          }
          continue
        }
        let ecosystem = if item.manager == "apk" { "apk" } else { "system" }
        let name = if item.manager == "apk" { item.name } else { item.manager + "/" + item.name }
        let component = model.purl(ecosystem, name)?
        let id = component + "#"
        let source = if input.vendored { "vendored" } else { "registry" }
        if [existing for existing in projects if existing.id == project].is_empty() {
          projects += [model.Project(id: project, ecosystem: "generic", directory:)]
        }

        if id not in seen {
          seen = seen.add(id)
          if component not in components_seen {
            components_seen = components_seen.add(component)
            components += [model.Component(purl: component, ecosystem:, name:, display_name: name)]
          }

          instances += [model.instance(id, component, component, null, source)]
        }

        edges += [
          model.Edge(
            from_id: project,
            to_id: id,
            relation: "direct",
            scope: "system",
            optional: false,
            constraint: null,
            resolved_version: null,
            condition: null,
            source_kind: source,
            resolution: "declared_only",
            evidence: [
              model.Evidence(path: input.path, locator: f"L{line.line}"),
            ],
          ),
        ]
      }
    }
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
