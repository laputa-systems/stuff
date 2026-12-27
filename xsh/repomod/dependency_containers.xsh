##! Extract Docker images, Alpine packages and downloads from container recipes.
use casefold
use dependency_artifacts as artifacts
use dependency_model as model
use ownedpolicy

## Parsed image reference with normalized registry qualifiers.
export type Image = {name: Str, tag: Str?, digest: Str?, qualifiers: Map[Str, Str]}

## A dependency reference shared with the Actions adapter.
export type Ref = {
  name: Str,
  version: Str?,
  ecosystem: Str,
  source_kind: Str,
  qualifiers: Map[Str, Str],
  commit: Str?,
  first_party: Bool,
}

type Substitution = {value: Str, dynamic: Bool}

type Records = {refs: List[Ref], edges: List[model.Edge], issues: List[model.Issue]}

## Recognize the Dockerfile names handled by this adapter.
export pure matches(path: Str) -> Bool {
  let name = path.split("/")[-1]
  name == "Dockerfile" or name.starts_with("Dockerfile.") or name.ends_with(".Dockerfile")
}

pure strip_quotes(text: Str) -> Str { rx"""^['"]+|['"]+$""".replace(text, with: "") }

pure words(text: Str) -> List[Str] {
  [word for word in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") if word != ""]
}

## Parse an image's registry, name, optional tag and digest.
export pure parse_image(value: Str) -> Image? {
  let text = strip_quotes(value.trim())
  return null when text == ""
  let pieces = text.split("@")
  let base = pieces[0]
  let tail = pieces[1..].join("@")
  let digest = if tail == "" { null } else { tail }
  let slash = base.split("/")
  let last = slash[-1]
  let colon = last.split(":")
  let tag_text = if colon.len() > 1 { colon[-1] } else { "" }
  let path = if colon.len() > 1 { base[..base.count_chars() - tag_text.count_chars() - 1] } else { base }
  let parts = path.split("/")
  let explicit = parts.len() > 1 and ("." in parts[0] or ":" in parts[0] or parts[0] == "localhost")
  let registry = if explicit { parts[0] } else { "docker.io" }
  let name = if explicit { parts[1..].join("/") } else { path }
  return null when name == ""
  var qualifiers: Map[Str, Str] = {}
  if digest != null { qualifiers = qualifiers.set("digest", digest) }
  if registry not in ["docker.io", "index.docker.io", "registry-1.docker.io"] {
    qualifiers = qualifiers.set("repository_url", f"https://{registry}/")
  }

  Image(name:, tag: if tag_text == "" { null } else { tag_text }, digest:, qualifiers:)
}

## Construct the dependency reference for an image.
export pure image_ref(image: Image, source_kind = "image") -> Ref {
  Ref(
    name: image.name,
    version: image.tag,
    ecosystem: "docker",
    source_kind:,
    qualifiers: image.qualifiers,
    commit: null,
    first_party: false,
  )
}

## Construct a credential-redacted artifact reference.
export pure artifact_ref(url: Str, vendored: Bool) -> Ref {
  let target = model.redact_url(url, drop_query_and_fragment: true)
  let cleaned = rx"/+$".replace(target, with: "")
  let name = cleaned.split("/")[-1]
  Ref(
    name: if name == "" {
      "artifact"
    } else {
      name
    },
    version: null,
    ecosystem: "artifact",
    source_kind: if vendored {
      "vendored"
    } else {
      "url"
    },
    qualifiers: {download_url: target},
    commit: null,
    first_party: false,
  )
}

## Return the versioned package URL for a reference.
export pure ref_purl(ref: Ref) -> Result[Str, Error] {
  model.purl(ref.ecosystem, ref.name, ref.version, qualifiers: ref.qualifiers)
}

## Return the unversioned component package URL for a reference.
export pure ref_component(ref: Ref) -> Result[Str, Error] {
  model.purl(ref.ecosystem, ref.name, qualifiers: ref.qualifiers)
}

## Return the inventory instance identifier for a reference.
export pure ref_id(ref: Ref) -> Result[Str, Error] { Ok(ref_purl(ref)? + "#") }

pure substitute(value: Str, arguments: Map[Str, Str]) -> Substitution {
  var output = ""
  var dynamic = false
  var i = 0
  while i < value.count_chars() {
    if value[i..].starts_with(r"${") {
      let remaining = value[i + 2..]
      guard let end = remaining.find("}") else {
        dynamic = true
        output += value[i..]
        break
      }
      let name = remaining[..end]
      if name in arguments {
        output += arguments.get(name) ?? ""
      } else {
        dynamic = true
        output += value[i..i + end + 3]
      }

      i += end + 3
    } else if value[i..i + 1] == "$" {
      var end = i + 1
      while end < value.count_chars() and rx"(?u)^\w$".matches(value[end..end + 1]) { end += 1 }
      let name = value[i + 1..end]
      if name == "" {
        output += "$"
        i += 1
        continue
      }

      if name in arguments {
        output += arguments.get(name) ?? ""
      } else {
        dynamic = true
        output += value[i..end]
      }

      i = end
    } else {
      output += value[i..i + 1]
      i += 1
    }
  }

  Substitution(value: output, dynamic:)
}

pure shell_words(command: Str) -> List[Str] {
  var current = ""
  var quote = null
  var i = 0
  let result = collect {
    while i < command.count_chars() {
      let c = command[i..i + 1]
      if quote != null {
        if c == quote { quote = null } else { current += c }
        i += 1
        continue
      }

      if c in ["'", "\""] {
        quote = c
        i += 1
        continue
      }

      if rx"(?u)^\s$".matches(c) {
        if current != "" {
          yield current
          current = ""
        }

        i += 1
        continue
      }

      if c in [";", "&", "|"] {
        if current != "" {
          yield current
          current = ""
        }

        if c in ["&", "|"] and i + 1 < command.count_chars() and command[i + 1..i + 2] == c {
          yield c + c
          i += 2
        } else {
          yield c
          i += 1
        }

        continue
      }

      current += c
      i += 1
    }

    yield current when current != ""
  }
  result
}

pure make_edge(
  project: Str,
  path: Str,
  line: Int,
  ref: Ref,
  scope: Str,
  constraint: Str?,
  resolution: Str,
) -> Result[model.Edge, Error] {
  Ok(
    model.Edge(
      from_id: project,
      to_id: ref_id(ref)?,
      relation: "direct",
      scope:,
      optional: false,
      constraint:,
      resolved_version: ref.version,
      condition: null,
      source_kind: ref.source_kind,
      resolution:,
      evidence: [model.Evidence(path:, locator: f"L{line}")],
    ),
  )
}

pure issue(path: Str, line: Int, message: Str) -> model.Issue {
  model.issue("dynamic_value", message, path:, locator: f"L{line}")
}

pure image_records(image: Image, path: Str, line: Int, vendored: Bool, project: Str) -> Result[Records, Error] {
  let ref = image_ref(image, if vendored { "vendored" } else { "image" })
  let constraint = if image.digest != null { image.digest } else { image.tag }
  let resolution = if image.digest == null { "declared_only" } else { "resolved" }
  Ok(Records(refs: [ref], edges: [make_edge(project, path, line, ref, "image", constraint, resolution)?], issues: []))
}

pure run_records(command: Str, path: Str, line: Int, vendored: Bool, project: Str) -> Result[Records, Error] {
  let tokens = shell_words(command)
  var refs: List[Ref] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var index = 0
  while index < tokens.len() {
    guard tokens[index] == "apk" else {
      index += 1
      continue
    }
    var probe = index + 1
    while probe < tokens.len() and tokens[probe].starts_with("-") { probe += 1 }
    if probe >= tokens.len() or tokens[probe] != "add" {
      index = probe + 1
      continue
    }

    probe += 1
    while probe < tokens.len() and tokens[probe] not in ["&&", "||", ";", "|", "&"] {
      let token = tokens[probe]
      probe += 1
      if token.starts_with("-") {
        if token in ["--virtual", "-t", "--repository", "--repositories-file"] and probe < tokens.len() { probe += 1 }
        continue
      }

      continue when token.ends_with(".apk")
      let pos = token.find("=")
      let name = if pos == null { token } else { token[..pos] }
      var version: Str? = if pos == null { null } else { token[pos + 1..] }
      continue when name == ""
      if ! rx"^[a-zA-Z0-9_+@][a-zA-Z0-9_.+@:-]*$".matches(name) {
        issues += [issue(path, line, "unresolved apk package name")]
        continue
      }

      if version != null and "$" in version {
        issues += [issue(path, line, f"apk version for {name} is not literal")]
        version = null
      }

      let ref = Ref(
        name:,
        version:,
        ecosystem: "apk",
        source_kind: if vendored {
          "vendored"
        } else {
          "registry"
        },
        qualifiers: {},
        commit: null,
        first_party: false,
      )
      refs += [ref]
      edges += [
        make_edge(
          project,
          path,
          line,
          ref,
          "system",
          version,
          if version == null {
            "declared_only"
          } else {
            "resolved"
          },
        )?,
      ]
    }

    index = probe
  }

  for item in artifacts.find_artifacts(command) {
    if item.dynamic {
      issues += [
        issue(
          path,
          line,
          f"artifact URL {ownedpolicy.repr(model.redact_url(item.url, drop_query_and_fragment: true))} is not literal",
        ),
      ]
      continue
    }

    let ref = artifact_ref(item.url, vendored)
    refs += [ref]
    edges += [
      make_edge(project, path, line, ref, "build", null, if item.pinned { "resolved" } else { "declared_only" })?,
    ]
  }

  Ok(Records(refs:, edges:, issues:))
}

## Extract container, package and artifact records in source order.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var refs: List[Ref] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  for input in inputs {
    let parts = input.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project = model.project_key(directory, "generic")
    if [item for item in projects if item.id == project].is_empty() {
      projects += [model.Project(id: project, ecosystem: "generic", directory:)]
    }

    var arguments: Map[Str, Str] = {}
    var aliases: Set[Str] = set.from([])
    for command in artifacts.logical_commands(input.text) {
      let text = command.text.trim()
      continue when text == "" or text.starts_with("#")
      let separator = text.find(" ")
      let instruction = (if separator == null { text } else { text[..separator] }).upper()
      let rest = if separator == null { "" } else { text[separator + 1..].trim() }
      if instruction == "ARG" {
        if let at = rest.find("=") { arguments = arguments.set(rest[..at].trim(), strip_quotes(rest[at + 1..].trim())) }
        continue
      }

      if instruction == "FROM" {
        let raw = words(rest)
        var index = 0
        while index < raw.len() and raw[index].starts_with("--") { index += 1 }
        continue when index >= raw.len()
        let image_text = raw[index]
        let alias = if index + 2 < raw.len() and casefold.fold(raw[index + 1]) == "as" {
          casefold.fold(raw[index + 2])
        } else {
          null
        }
        let item = substitute(image_text, arguments)
        let image_name = casefold.fold(item.value)
        let prior = image_name in aliases
        if alias != null { aliases = aliases.add(alias) }
        if item.dynamic {
          issues += [issue(input.path, command.line, f"FROM image {ownedpolicy.repr(image_text)} is not literal")]
          continue
        }

        continue when image_name == "scratch" or prior
        if let image = parse_image(item.value) {
          let records = image_records(image, input.path, command.line, input.vendored, project)?
          refs += records.refs
          edges += records.edges
        }

        continue
      }

      if instruction == "COPY" {
        var source = null
        for token in words(rest) {
          if token.starts_with("--from=") {
            source = strip_quotes(token[7..])
            break
          }
        }

        guard let name = source else { continue }
        continue when rx"(?u)^\d+$".matches(name) or casefold.fold(name) in aliases
        let item = substitute(name, arguments)
        if item.dynamic {
          issues += [issue(input.path, command.line, f"COPY --from image {ownedpolicy.repr(name)} is not literal")]
          continue
        }

        if let image = parse_image(item.value) {
          let records = image_records(image, input.path, command.line, input.vendored, project)?
          refs += records.refs
          edges += records.edges
        }

        continue
      }

      if instruction == "RUN" {
        let command_text = substitute(rest, arguments).value
        let records = run_records(command_text, input.path, command.line, input.vendored, project)?
        refs += records.refs
        edges += records.edges
        issues += records.issues
      }
    }
  }

  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var seen: Set[Str] = set.from([])
  var seen_components: Set[Str] = set.from([])
  for ref in refs {
    let id = ref_id(ref)?
    continue when id in seen
    seen = seen.add(id)
    let component = ref_component(ref)?
    if component not in seen_components {
      seen_components = seen_components.add(component)
      components += [model.Component(purl: component, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
    }

    instances += [
      model.instance(
        id,
        ref_purl(ref)?,
        component,
        ref.version,
        ref.source_kind,
        commit: ref.commit,
        first_party: ref.first_party,
      ),
    ]
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
