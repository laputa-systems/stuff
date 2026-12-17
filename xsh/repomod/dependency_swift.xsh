##! Extract Swift package dependencies from tracked manifests and lockfiles.

use casefold
use dependency_model as model
use fleet.intent

type Object = Map[Str, Any]

type Call = {line: Int, arguments: Str}

type Decl = {name: Str, url: Str?, path: Str?, constraint: Str?, locator: Str, vendored: Bool}

type Manifest = {path: Str, directory: Str, declarations: List[Decl], vendored: Bool}

type Pin = {name: Str, url: Str?, path: Str?, version: Str?, commit: Str?, locator: Str}

type Resolved = {path: Str, directory: Str, pins: List[Pin], vendored: Bool}

type Ref = {
  name: Str,
  version: Str?,
  ecosystem: Str,
  source_kind: Str,
  source_key: Str,
  resolution: Str,
  vcs_url: Str?,
  commit: Str?,
  first_party: Bool,
  qualifiers: Map[Str, Str],
}

type ParsedManifest = {manifest: Manifest, issues: List[model.Issue]}

type ParsedResolved = {resolved: Resolved?, issues: List[model.Issue]}

## Whether a tracked filename is a Swift package manifest or lockfile.
export pure matches(path: Str) -> Bool { path.split("/")[-1] in ["Package.swift", "Package.resolved"] }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure field(value: Object, key: Str) -> Any { intent.field(value, key) }

pure dirname(value: Str) -> Str {
  let parts = value.split("/")
  if parts.len() == 1 {
    "."
  } else {
    let parent = parts[..parts.len() - 1].join("/")
    if parent == "" { "/" } else { parent }
  }
}

pure repo_name(url: Str) -> Str {
  let remote = url.starts_with("http://") or url.starts_with("https://") or url.starts_with("ssh://") or url.starts_with(
    "git@",
  )
  let safe = if remote { model.redact_url(url, drop_query_and_fragment: true) } else { url }
  let trimmed = rx"/+$".replace(safe, with: "")
  let tail = trimmed.split("/")[-1]
  if tail.ends_with(".git") { tail[..tail.count_chars() - 4] } else { tail }
}

pure normalize(value: Str) -> Str {
  let trimmed = rx"/+$".replace(value, with: "")
  casefold.fold(if trimmed.ends_with(".git") { trimmed[..trimmed.count_chars() - 4] } else { trimmed })
}

pure normalize_path(base: Str, value: Str) -> Str {
  let joined = if value.starts_with("/") { value } else { base + "/" + value }
  let absolute = joined.starts_with("/")
  let double = joined.starts_with("//") and ! joined.starts_with("///")
  var parts = []
  for part in joined.split("/") {
    continue when part in ["", "."]
    if part == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..parts.len() - 1]
    } else if part == ".." and ! absolute {
      parts += [part]
    } else if part != ".." {
      parts += [part]
    }
  }

  let prefix = if double { "//" } else if absolute { "/" } else { "" }
  let result = prefix + parts.join("/")
  if result == "" { "." } else { result }
}

pure inside(value: Str) -> Bool { value == "." or ! (value.starts_with("../") or value.starts_with("/")) }

pure byte(value: Bytes, index: Int) -> Int { value.byte_at(index) ?? 0 }

pure starts(value: Bytes, index: Int, part: Str) -> Bool {
  let pattern = bytes.from_text(part)
  let end = index + pattern.len()
  end <= value.len() and value[index..end] == pattern
}

pure skip_string(value: Bytes, start: Int) -> Int {
  var index = start + 1
  while index < value.len() {
    if byte(value, index) == 92 {
      index += 2
      continue
    }

    return index + 1 when byte(value, index) == 34
    index += 1
  }

  value.len()
}

# Return the position after a comment or multiline string, or the input position.
pure skip_special(value: Bytes, index: Int) -> Int {
  let count = value.len()
  if starts(value, index, "//") {
    var end = index + 2
    while end < count and byte(value, end) != 10 { end += 1 }
    return end
  }

  if starts(value, index, "/*") {
    var end = index + 2
    while end < count and ! starts(value, end, "*/") { end += 1 }
    return if end < count { end + 2 } else { count }
  }

  if starts(value, index, "\"\"\"") {
    var end = index + 3
    while end < count and ! starts(value, end, "\"\"\"") { end += 1 }
    return if end < count { end + 3 } else { count }
  }

  return skip_string(value, index) when byte(value, index) == 34
  index
}

pure matching(value: Bytes, start: Int) -> Int? {
  var depth = 1
  var index = start
  while index < value.len() {
    let next = skip_special(value, index)
    if next != index {
      index = next
      continue
    }

    let current = byte(value, index)
    if current == 40 {
      depth += 1
    } else if current == 41 {
      depth -= 1
      return index when depth == 0
    }

    index += 1
  }

  null
}

pure calls(source: Str) -> List[Call] {
  let value = bytes.from_text(source)
  var index = 0
  let result = collect {
    while index < value.len() {
      let next = skip_special(value, index)
      if next != index {
        index = next
        continue
      }

      if starts(value, index, ".package(") {
        let start = index + 9
        guard let end = matching(value, start) else { break }
        let prefix = value[..index].utf8() ?? ""
        let content = value[start..end].utf8() ?? ""
        yield Call(prefix.split("\n").len(), content)
        index = end + 1
      } else {
        index += 1
      }
    }
  }
  result
}

pure arguments(source: Str) -> List[Str] {
  let value = bytes.from_text(source)
  var result = []
  var depth = 0
  var start = 0
  var index = 0
  while index < value.len() {
    # Python's argument scanner treats multiline strings as ordinary strings.
    if starts(value, index, "//") or starts(value, index, "/*") or byte(value, index) == 34 {
      let next = if byte(value, index) == 34 { skip_string(value, index) } else { skip_special(value, index) }
      index = next
      continue
    }

    let current = byte(value, index)
    if current in [40, 91, 123] {
      depth += 1
    } else if current in [41, 93, 125] {
      depth -= 1
    } else if current == 44 and depth == 0 {
      result += [value[start..index].utf8() ?? ""]
      start = index + 1
    }

    index += 1
  }

  [@result, value[start..].utf8() ?? ""]
}

pure literal(value: Str) -> Str? {
  if value.count_chars() >= 2 and value.starts_with("\"") and value.ends_with("\"") {
    return value[1..value.count_chars() - 1].replace("\\\"", with: "\"")
      .replace("\\n", with: "\n")
      .replace("\\t", with: "\t")
      .replace("\\\\", with: "\\")
  }

  null
}

pure parse_manifest(input: model.InputContent) -> ParsedManifest {
  var declarations = []
  var issues = []
  let directory = dirname(input.path)
  for call in calls(input.text) {
    var values: Map[Str, Str] = {}
    var dynamic = false
    for argument in arguments(call.arguments) {
      let value = argument.trim()
      continue when value == ""
      if value.starts_with(".upToNextMajor(") or value.starts_with(".upToNextMinor(") {
        let part = value.split("(")[1..].join("(")
        let inner = if ")" in part { part.split(")")[..-1].join(")") } else { part }
        let stripped = inner.trim()
        let candidate = if stripped.starts_with("from:") { stripped[5..].trim() } else { stripped }
        if let item = literal(candidate) { if "from" not in values { values["from"] = item } } else { dynamic = true }
        continue
      }

      let split = value.split(":")
      if split.len() < 2 {
        dynamic = true
        continue
      }

      let label = split[0].trim()
      let candidate = split[1..].join(":").trim()
      if let item = literal(candidate) {
        if label not in values { values[label] = item }
      } else if label in ["url", "path", "name", "from", "exact", "branch", "revision"] {
        dynamic = true
      }
    }

    let locator = f"L{call.line}"
    if dynamic {
      issues += [
        model.issue(
          "dynamic_value",
          "Swift package declaration is not made of string literals",
          path: input.path,
          locator:,
        ),
      ]
      continue
    }

    let url: Str? = if "url" in values { values.get("url") ?? "" } else { null }
    let path_value: Str? = if "path" in values { values.get("path") ?? "" } else { null }
    if url == null and path_value == null {
      issues += [
        model.issue("dynamic_value", "Swift package declaration has no literal url or path", path: input.path, locator:),
      ]
      continue
    }

    var name = values.get("name") ?? ""
    if name == "" and url != null { name = repo_name(url) }
    if name == "" and path_value != null { name = rx"/+$".replace(path_value, with: "").split("/")[-1] }
    if name == "" {
      issues += [
        model.issue("dynamic_value", "Swift package declaration has no package name", path: input.path, locator:),
      ]
      continue
    }

    let selectors = [values.get(key) ?? "" for key in ["from", "exact", "branch", "revision"] if key in values]
    declarations += [
      Decl(
        name:,
        url:,
        path: if path_value == null {
          null
        } else {
          normalize_path(directory, path_value)
        },
        constraint: if selectors.is_empty() {
          null
        } else {
          selectors[0]
        },
        locator:,
        vendored: input.vendored,
      ),
    ]
  }

  ParsedManifest(manifest: Manifest(path: input.path, directory:, declarations:, vendored: input.vendored), issues:)
}

pure present_text(value: Any) -> Str? {
  if let Ok(item) = value.require(Str) { guard item == "" else { return item } }
  null
}

pure describe(value: Any) -> Str {
  guard value != null else { return "None" }
  return "True" when value is true
  return "False" when value is false
  if let Ok(text) = value.require(Str) { return "'" + text.replace("'", with: "\\'") + "'" }
  codec.encode("json", value) ?? "None"
}

pure parse_resolved(input: model.InputContent) -> ParsedResolved {
  var issues = []
  let parsed = json.decode(input.text)
  if let Err(problem) = parsed {
    return ParsedResolved(
      resolved: null,
      issues: [model.issue("parse_error", f"invalid JSON: {problem.message}", path: input.path)],
    )
  }

  let data = parsed ?? null
  guard let document = data.require(Object) else {
    return ParsedResolved(
      resolved: null,
      issues: [model.issue("parse_error", "Package.resolved is not an object", path: input.path)],
    )
  }
  let version = field(document, "version")
  let legacy = version == 1 or version is true
  if ! legacy and version != 2 and version != 3 {
    return ParsedResolved(
      resolved: null,
      issues: [
        model.issue("unsupported_format", f"unsupported Package.resolved version {describe(version)}", path: input.path),
      ],
    )
  }

  let source = if legacy { field(object(field(document, "object")), "pins") } else { field(document, "pins") }
  guard let raw_pins = source.require(List[Any]) else {
    return ParsedResolved(
      resolved: null,
      issues: [model.issue("parse_error", "Package.resolved has no pins", path: input.path)],
    )
  }
  var pins = []
  for index in range(raw_pins.len()) {
    let raw = raw_pins[index]
    let locator = if legacy { f"object.pins[{index}]" } else { f"pins[{index}]" }
    guard let pin = raw.require(Object) else {
      issues += [model.issue("parse_error", "pin is not an object", path: input.path)]
      continue
    }
    let state = object(field(pin, "state"))
    let location = present_text(field(pin, if legacy { "repositoryURL" } else { "location" }))
    var name = present_text(field(pin, if legacy { "package" } else { "identity" }))
    if name == null and location != null { name = repo_name(location) }
    if name == null or location == null {
      issues += [model.issue("parse_error", "pin has no name or location", path: input.path)]
      continue
    }

    let raw_version = field(state, "version")
    let parsed_version: Str? = if raw_version == null {
      null
    } else if let Ok(item) = raw_version.require(Str) {
      item
    } else {
      describe(raw_version)
    }
    let commit = present_text(field(state, "revision"))
    let remote = location.starts_with("http://") or location.starts_with("https://") or location.starts_with("ssh://") or location.starts_with(
      "git@",
    )
    pins += [
      Pin(
        name:,
        url: if remote {
          location
        } else {
          null
        },
        path: if remote {
          null
        } else {
          dirname(input.path) |> normalize_path(_, location)
        },
        version: parsed_version,
        commit:,
        locator:,
      ),
    ]
  }

  ParsedResolved(
    resolved: Resolved(path: input.path, directory: dirname(input.path), pins:, vendored: input.vendored),
    issues:,
  )
}

pure pin_ref(pin: Pin, vendored: Bool) -> Ref {
  if let path = pin.path {
    return Ref(
      name: pin.name,
      version: pin.version,
      ecosystem: "local",
      source_kind: if vendored {
        "vendored"
      } else {
        "path"
      },
      source_key: "path:" + path,
      resolution: "resolved",
      vcs_url: null,
      commit: null,
      first_party: inside(path),
      qualifiers: {},
    )
  }

  let url = model.redact_url(pin.url ?? "", drop_query_and_fragment: true)
  Ref(
    name: pin.name,
    version: pin.version,
    ecosystem: "swift",
    source_kind: if vendored {
      "vendored"
    } else {
      "git"
    },
    source_key: "swift:" + url,
    resolution: "resolved",
    vcs_url: url,
    commit: pin.commit,
    first_party: false,
    qualifiers: {vcs_url: url},
  )
}

pure resolve(declaration: Decl, pins: Resolved?) -> Ref {
  if let path = declaration.path {
    if let lock = pins {
      for pin in lock.pins {
        if pin.path != null and normalize(pin.path) == normalize(path) { return pin_ref(pin, declaration.vendored) }
      }
    }

    return Ref(
      name: declaration.name,
      version: null,
      ecosystem: "local",
      source_kind: if declaration.vendored {
        "vendored"
      } else {
        "path"
      },
      source_key: "path:" + path,
      resolution: "resolved",
      vcs_url: null,
      commit: null,
      first_party: inside(path),
      qualifiers: {},
    )
  }

  if let url = declaration.url {
    if let lock = pins {
      for pin in lock.pins {
        if pin.url != null and normalize(pin.url) == normalize(url) { return pin_ref(pin, declaration.vendored) }
      }

      for pin in lock.pins {
        if casefold.fold(pin.name) == casefold.fold(declaration.name) { return pin_ref(pin, declaration.vendored) }
      }
    }

    let redacted = model.redact_url(url, drop_query_and_fragment: true)
    let candidate = declaration.constraint ?? ""
    let sha: Str? = if rx"^[0-9a-f]{40}$".matches(candidate) { candidate } else { null }
    return Ref(
      name: declaration.name,
      version: null,
      ecosystem: "swift",
      source_kind: if declaration.vendored {
        "vendored"
      } else {
        "git"
      },
      source_key: "swift:" + redacted,
      resolution: if sha == null {
        "declared_only"
      } else {
        "resolved"
      },
      vcs_url: redacted,
      commit: sha,
      first_party: false,
      qualifiers: {vcs_url: redacted},
    )
  }

  Ref(
    name: declaration.name,
    version: null,
    ecosystem: "swift",
    source_kind: if declaration.vendored {
      "vendored"
    } else {
      "git"
    },
    source_key: "swift:" + declaration.name,
    resolution: "declared_only",
    vcs_url: null,
    commit: null,
    first_party: false,
    qualifiers: {},
  )
}

pure ref_purl(ref: Ref) -> Result[Str, Error] {
  model.purl(ref.ecosystem, ref.name, ref.version, qualifiers: ref.qualifiers)
}

pure edge(
  source: Str,
  ref: Ref,
  relation: Str,
  constraint: Str?,
  file: Str,
  locator: Str,
) -> Result[model.Edge, Error] {
  Ok(
    model.Edge(
      from_id: source,
      to_id: ref_purl(ref)? + "#",
      relation:,
      scope: "runtime",
      optional: false,
      constraint:,
      resolved_version: ref.version,
      condition: null,
      source_kind: ref.source_kind,
      resolution: ref.resolution,
      evidence: [model.Evidence(path: file, locator:)],
    ),
  )
}

## Extract project, package and edge records from supplied manifest and lock contents.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var issues = []
  var manifests = []
  var locks = []
  for input in inputs {
    if input.path.split("/")[-1] == "Package.resolved" {
      let parsed = parse_resolved(input)
      issues += parsed.issues
      if let lock = parsed.resolved { locks += [lock] }
    } else {
      let parsed = parse_manifest(input)
      issues += parsed.issues
      manifests += [parsed.manifest]
    }
  }

  var projects = []
  var project_ids = []
  var refs = []
  var ref_keys = []
  var edges = []
  for manifest in manifests {
    let project_id = manifest.directory + ":swift"
    if project_id not in project_ids {
      projects += [model.Project(id: project_id, ecosystem: "swift", directory: manifest.directory)]
      project_ids += [project_id]
    }

    let candidates = [lock for lock in locks if lock.directory == manifest.directory]
    let lock = if candidates.is_empty() { null } else { candidates[0] }
    var used = []
    for declaration in manifest.declarations {
      let ref = resolve(declaration, lock)
      if ref.vcs_url != null {
        used += [normalize(ref.vcs_url)]
      } else if ref.source_key.starts_with("path:") {
        used += [normalize(ref.source_key[5..])]
      }

      let key = ref_purl(ref)? + "\0" + ref.source_key
      if key not in ref_keys {
        refs += [ref]
        ref_keys += [key]
      }

      edges += [edge(project_id, ref, "direct", declaration.constraint, manifest.path, declaration.locator)?]
    }

    if let resolved = lock {
      for pin in resolved.pins {
        let key = pin.url ?? pin.path ?? ""
        continue when normalize(key) in used
        let ref = pin_ref(pin, resolved.vendored)
        let draft_key = ref_purl(ref)? + "\0" + ref.source_key
        if draft_key not in ref_keys {
          refs += [ref]
          ref_keys += [draft_key]
        }

        edges += [edge(project_id, ref, "transitive", null, resolved.path, pin.locator)?]
      }
    }
  }

  for lock in locks {
    continue when ! [manifest for manifest in manifests if manifest.directory == lock.directory].is_empty()
    let project_id = lock.directory + ":swift"
    if project_id not in project_ids {
      projects += [model.Project(id: project_id, ecosystem: "swift", directory: lock.directory)]
      project_ids += [project_id]
    }

    for pin in lock.pins {
      let ref = pin_ref(pin, lock.vendored)
      let key = ref_purl(ref)? + "\0" + ref.source_key
      if key not in ref_keys {
        refs += [ref]
        ref_keys += [key]
      }

      edges += [edge(project_id, ref, "transitive", null, lock.path, pin.locator)?]
    }
  }

  var components = []
  var component_ids = []
  var instances = []
  for ref in refs {
    let component = model.purl(ref.ecosystem, ref.name, qualifiers: ref.qualifiers)?
    let purl = ref_purl(ref)?
    if component not in component_ids {
      components += [model.Component(purl: component, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
      component_ids += [component]
    }

    instances += [
      model.instance(
        purl + "#",
        purl,
        component,
        ref.version,
        ref.source_kind,
        vcs_url: ref.vcs_url,
        commit: ref.commit,
        first_party: ref.first_party,
      ),
    ]
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
