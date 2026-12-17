##! Extract Go module dependencies, replacements and toolchain declarations.
use dependency_model as model

type Requirement = {module: Str, version: Str, indirect: Bool, line: Int}

type Replacement = {old: Str, old_version: Str?, new: Str?, new_version: Str?, path: Str?, line: Int}

type Tool = {name: Str, line: Int}

type Toolchain = {version: Str, line: Int}

type Entry = {
  requirements: List[Requirement],
  replacements: List[Replacement],
  tools: List[Tool],
  issues: List[model.Issue],
}

type Mod = {
  path: Str,
  directory: Str,
  requirements: List[Requirement],
  replacements: List[Replacement],
  tools: List[Tool],
  toolchain: Toolchain?,
  issues: List[model.Issue],
}

type Ref = {name: Str, version: Str?, ecosystem: Str, source_kind: Str, source_key: Str, first_party: Bool}

## Recognize Go manifests, lock checksums and workspaces by their final path component.
export pure matches(path: Str) -> Bool { path.split("/")[-1] in ["go.mod", "go.sum", "go.work"] }

pure words(text: Str) -> List[Str] {
  [item for item in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") if item != ""]
}

pure empty() -> Entry { Entry(requirements: [], replacements: [], tools: [], issues: []) }

pure issue(path: Str, message: Str, kind = "parse_error", locator: Str? = null) -> model.Issue {
  model.issue(kind, message, path:, locator:)
}

pure entry(kind: Str, code: Str, comment: Str, line: Int, path: Str) -> Entry {
  let fields = words(code)
  if kind == "require" {
    guard fields.len() == 2 else {
      return Entry(requirements: [], replacements: [], tools: [], issues: [issue(path, f"malformed require: {code}")])
    }
    return Entry(
      requirements: [Requirement(module: fields[0], version: fields[1], indirect: "indirect" in words(comment), line:)],
      replacements: [],
      tools: [],
      issues: [],
    )
  }

  if kind == "tool" {
    guard fields.len() == 1 else {
      return Entry(requirements: [], replacements: [], tools: [], issues: [issue(path, f"malformed tool: {code}")])
    }
    return Entry(requirements: [], replacements: [], tools: [Tool(name: fields[0], line:)], issues: [])
  }

  return empty() unless kind == "replace"
  guard let split = code.find("=>") else {
    return Entry(requirements: [], replacements: [], tools: [], issues: [issue(path, f"malformed replace: {code}")])
  }
  let left = words(code[..split])
  let right = words(code[split + 2..])
  if left.is_empty() or right.is_empty() or left.len() > 2 or right.len() > 2 {
    return Entry(requirements: [], replacements: [], tools: [], issues: [issue(path, f"malformed replace: {code}")])
  }

  let old = left[0]
  let old_version = if left.len() == 2 { left[1] } else { null }
  let target = right[0]
  let version = if right.len() == 2 { right[1] } else { null }
  if target.starts_with("./") or target.starts_with("../") or target.starts_with("/") or target in [".", ".."] {
    return Entry(
      requirements: [],
      replacements: [Replacement(old:, old_version:, new: null, new_version: null, path: target, line:)],
      tools: [],
      issues: [],
    )
  }

  let issues = if version == null {
    [issue(path, f"replacement for {old} has no version or local path", kind: "dynamic_value")]
  } else {
    []
  }
  Entry(
    requirements: [],
    replacements: [Replacement(old:, old_version:, new: target, new_version: version, path: null, line:)],
    tools: [],
    issues:,
  )
}

pure lines(text: Str) -> List[Str] {
  rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(text, with: "\n").split("\n")
}

pure parse(content: model.InputContent) -> Mod {
  let pieces = content.path.split("/")
  let head = if pieces.len() > 1 { pieces[..pieces.len() - 1].join("/") } else { "" }
  let directory = if head == "" and content.path.starts_with("/") {
    "/"
  } else if head == "" {
    "."
  } else if head.trim() != "" and rx"^/+$".matches(head) {
    head
  } else {
    rx"/+$".replace(head, with: "")
  }
  var module = null
  var toolchain: Toolchain? = null
  var requirements: List[Requirement] = []
  var replacements: List[Replacement] = []
  var tools: List[Tool] = []
  var issues: List[model.Issue] = []
  var block = null
  for index, raw in lines(content.text) {
    let split = raw.find("//")
    let code = (if split == null { raw } else { raw[..split] }).trim()
    let comment = if split == null { "" } else { raw[split + 2..] }
    continue when code == ""
    var kind = block ?? ""
    var body = code
    if block != null {
      if code == ")" {
        block = null
        continue
      }
    } else {
      if code in ["require (", "replace (", "exclude (", "tool (", "retract ("] {
        block = code.split(" ")[0]
        continue
      }

      let separator = code.find(" ")
      kind = if separator == null { code } else { code[..separator] }
      body = if separator == null { "" } else { code[separator + 1..].trim() }
      if kind == "module" and body != "" {
        module = rx"""^"+|"+$""".replace(body, with: "")
        continue
      }

      if kind == "toolchain" and body != "" {
        let raw_version = rx"""^"+|"+$""".replace(body, with: "")
        let version = if raw_version.starts_with("go") { raw_version[2..] } else { raw_version }
        if version not in ["", "default", "local"] { toolchain = Toolchain(version:, line: index + 1) }
        continue
      }

      continue when kind in ["go", "retract", "godebug", "ignore"]
      if kind not in ["require", "replace", "exclude", "tool"] or body == "" {
        issues += [issue(content.path, f"unknown go.mod directive: {kind}")]
        continue
      }
    }

    let result = entry(kind, body, comment, index + 1, content.path)
    requirements += result.requirements
    replacements += result.replacements
    tools += result.tools
    issues += result.issues
  }

  if module == null { issues += [issue(content.path, "go.mod has no module line")] }
  Mod(path: content.path, directory:, requirements:, replacements:, tools:, toolchain:, issues:)
}

# POSIX normpath for relative local replacement identities.
pure normalize(value: Str) -> Str {
  let absolute = value.starts_with("/")
  var parts = []
  for item in value.split("/") {
    continue when item in ["", "."]
    if item == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..parts.len() - 1]
    } else if item == ".." and absolute {
      continue
    } else {
      parts += [item]
    }
  }

  let body = parts.join("/")
  if absolute { "/" + body } else if body == "" { "." } else { body }
}

pure resolve(mod: Mod, requirement: Requirement) -> Ref {
  var selected: Replacement? = null
  for candidate in mod.replacements {
    if candidate.old == requirement.module and candidate.old_version == requirement.version {
      selected = candidate
      break
    }
  }

  if selected == null {
    for candidate in mod.replacements {
      if candidate.old == requirement.module and candidate.old_version == null {
        selected = candidate
        break
      }
    }
  }

  if let replacement = selected {
    if let target = replacement.path {
      let path_value = if target.starts_with(".") { normalize(mod.directory + "/" + target) } else { target }
      let inside = path_value == "." or (! path_value.starts_with("../") and ! path_value.starts_with("/"))
      return Ref(
        name: requirement.module,
        version: null,
        ecosystem: "local",
        source_kind: "path",
        source_key: "path:" + path_value,
        first_party: inside,
      )
    }

    if let name = replacement.new {
      return Ref(
        name:,
        version: replacement.new_version,
        ecosystem: "golang",
        source_kind: "registry",
        source_key: "golang:" + name,
        first_party: false,
      )
    }
  }

  Ref(
    name: requirement.module,
    version: requirement.version,
    ecosystem: "golang",
    source_kind: "registry",
    source_key: "golang:" + requirement.module,
    first_party: false,
  )
}

pure edge(
  mod: Mod,
  ref: Ref,
  relation: Str,
  scope: Str,
  constraint: Str?,
  resolution: Str,
  line: Int,
) -> Result[model.Edge, Error] {
  let purl = model.purl(ref.ecosystem, ref.name, ref.version)?
  Ok(
    model.Edge(
      from_id: mod.directory + ":golang",
      to_id: purl + "#",
      relation:,
      scope:,
      optional: false,
      constraint:,
      resolved_version: ref.version,
      condition: null,
      source_kind: ref.source_kind,
      resolution:,
      evidence: [model.Evidence(path: mod.path, locator: f"L{line}")],
    ),
  )
}

## Extract Go module records in input order, retaining coverage problems.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var refs: List[Ref] = []
  for input in inputs {
    continue when input.path.split("/")[-1] in ["go.sum", "go.work"]
    let mod = parse(input)
    issues += mod.issues
    let project = model.Project(id: mod.directory + ":golang", ecosystem: "golang", directory: mod.directory)
    if [item for item in projects if item.id == project.id].is_empty() { projects += [project] }
    for requirement in mod.requirements {
      let ref = resolve(mod, requirement)
      var resolution = "resolved"
      if ! requirement.version.starts_with("v") {
        issues += [
          issue(
            mod.path,
            f"{requirement.module} has a non-version requirement: {requirement.version}",
            kind: "dynamic_value",
            locator: f"L{requirement.line}",
          ),
        ]
        resolution = "unknown"
      }

      refs += [ref]
      edges += [
        edge(
          mod,
          ref,
          if requirement.indirect {
            "transitive"
          } else {
            "direct"
          },
          "runtime",
          requirement.version,
          resolution,
          requirement.line,
        )?,
      ]
    }

    for tool in mod.tools {
      var candidate: Requirement? = null
      for requirement in mod.requirements {
        if tool.name == requirement.module or tool.name.starts_with(requirement.module + "/") {
          if candidate == null or requirement.module.count_chars() > candidate.module.count_chars() {
            candidate = requirement
          }
        }
      }

      var ref: Ref? = null
      if candidate != null { ref = resolve(mod, candidate) }
      if ref == null {
        issues += [
          issue(
            mod.path,
            f"tool {tool.name} is not required by this module",
            kind: "dynamic_value",
            locator: f"L{tool.line}",
          ),
        ]
        ref = Ref(
          name: tool.name,
          version: null,
          ecosystem: "golang",
          source_kind: "registry",
          source_key: "golang:" + tool.name,
          first_party: false,
        )
      }

      guard let resolved = ref else { fail "missing tool reference" }
      refs += [resolved]
      edges += [
        edge(
          mod,
          resolved,
          "direct",
          "toolchain",
          null,
          if resolved.version == null {
            "declared_only"
          } else {
            "resolved"
          },
          tool.line,
        )?,
      ]
    }

    if let toolchain = mod.toolchain {
      let ref = Ref(
        name: "go",
        version: toolchain.version,
        ecosystem: "toolchain",
        source_kind: "url",
        source_key: "toolchain:go:" + toolchain.version,
        first_party: false,
      )
      refs += [ref]
      edges += [edge(mod, ref, "direct", "toolchain", toolchain.version, "resolved", toolchain.line)?]
    }
  }

  var keys: Set[Str] = set.from([])
  var components_seen: Set[Str] = set.from([])
  for ref in refs {
    let purl = model.purl(ref.ecosystem, ref.name, ref.version)?
    let key = codec.encode("json", [purl, ref.source_key])?
    continue when key in keys
    keys = keys.add(key)
    let component = model.purl(ref.ecosystem, ref.name)?
    if component not in components_seen {
      components_seen = components_seen.add(component)
      components += [model.Component(purl: component, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
    }

    instances += [
      model.instance(purl + "#", purl, component, ref.version, ref.source_kind, first_party: ref.first_party),
    ]
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
