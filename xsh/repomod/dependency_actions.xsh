##! Extract GitHub Actions dependencies and workflow artifacts.

use casefold
use dependency_artifacts as artifacts
use dependency_containers as containers
use dependency_model as model
use ownedpolicy

type Pair = {key: Int, value: Int}

type Node = {
  column: Int,
  end_column: Int,
  end_line: Int,
  entries: List[Pair],
  items: List[Int],
  kind: Str,
  line: Int,
  style: Str,
  text: Str,
}

type Entry = {key: Int, value: Int, inherited: Bool}

type Ref = {
  name: Str,
  version: Str?,
  ecosystem: Str,
  source_kind: Str,
  qualifiers: Map[Str, Str],
  vcs_url: Str?,
  commit: Str?,
  first_party: Bool,
  subpath: Str?,
}

type State = {refs: List[Ref], edges: List[model.Edge], issues: List[model.Issue]}

## Match direct workflow YAML files.
export pure matches(path: Str) -> Bool {
  return false unless path.starts_with(".github/workflows/")
  let suffix = path[18..]
  ! ("/" in suffix) and (suffix.ends_with(".yml") or suffix.ends_with(".yaml"))
}

pure ref_purl(ref: Ref) -> Result[Str, Error] {
  model.purl(ref.ecosystem, ref.name, ref.version, ref.qualifiers, ref.subpath)
}

pure ref_component(ref: Ref) -> Result[Str, Error] {
  model.purl(ref.ecosystem, ref.name, null, ref.qualifiers, ref.subpath)
}

pure ref_id(ref: Ref) -> Result[Str, Error] { Ok(ref_purl(ref)? + "#") }

pure add_issue(state: State, message: Str, path: Str, locator: Str) -> State {
  State(
    refs: state.refs,
    edges: state.edges,
    issues: state.issues + [model.issue("dynamic_value", message, path, locator)],
  )
}

pure add_edge(
  state: State,
  ref: Ref,
  path: Str,
  locator: Str,
  scope: Str,
  constraint: Str?,
  resolved: Str?,
  resolution: Str,
) -> Result[State, Error] {
  let id = ref_id(ref)?
  var refs = state.refs
  let ids: List[Str] = collect { for item in refs { yield ref_id(item)? } }
  if id not in ids { refs += [ref] }
  let evidence = [model.Evidence(path:, locator:)]
  let edge = model.Edge(
    from_id: ".:repo",
    to_id: id,
    relation: "direct",
    scope:,
    optional: false,
    constraint:,
    resolved_version: resolved,
    condition: null,
    source_kind: ref.source_kind,
    resolution:,
    evidence:,
  )
  Ok(State(refs:, edges: state.edges + [edge], issues: state.issues))
}

pure external_ref(shared: containers.Ref) -> Ref {
  Ref(
    name: shared.name,
    version: shared.version,
    ecosystem: shared.ecosystem,
    source_kind: shared.source_kind,
    qualifiers: shared.qualifiers,
    vcs_url: null,
    commit: shared.commit,
    first_party: shared.first_party,
    subpath: null,
  )
}

pure image_edge(state: State, value: Str, path: Str, locator: Str, vendored: Bool) -> Result[State, Error] {
  if r"${{" in value { return Ok(add_issue(state, "container image is an expression", path, locator)) }
  guard let image = containers.parse_image(value) else { return Ok(state) }
  let ref = external_ref(containers.image_ref(image, if vendored { "vendored" } else { "image" }))
  add_edge(
    state,
    ref,
    path,
    locator,
    "image",
    if image.digest != null {
      image.digest
    } else {
      image.tag
    },
    image.tag,
    if image.digest != null {
      "resolved"
    } else {
      "declared_only"
    },
  )
}

pure uses_edge(
  state: State,
  value: Str,
  comment: Str?,
  path: Str,
  locator: Str,
  vendored: Bool,
) -> Result[State, Error] {
  let text = value.trim()
  if r"${{" in text { return Ok(add_issue(state, "workflow reference is an expression", path, locator)) }
  if text.starts_with("docker://") {
    guard let image = containers.parse_image(text[9..]) else { return Ok(state) }
    let ref = external_ref(containers.image_ref(image, if vendored { "vendored" } else { "image" }))
    return add_edge(
      state,
      ref,
      path,
      locator,
      "image",
      if image.digest != null {
        image.digest
      } else {
        image.tag
      },
      image.tag,
      if image.digest != null {
        "resolved"
      } else {
        "declared_only"
      },
    )
  }

  let source_kind = if vendored { "vendored" } else { "path" }
  if text.starts_with("./") or text.starts_with("$/") or text.starts_with("../") {
    let name = if text == "./" { "." } else if text.starts_with("../") { text } else { text[2..] }
    let ref = Ref(
      name:,
      version: null,
      ecosystem: "local",
      source_kind:,
      qualifiers: {},
      vcs_url: null,
      commit: null,
      first_party: true,
      subpath: null,
    )
    return add_edge(state, ref, path, locator, "ci", null, null, "resolved")
  }

  let parts = text.split("@")
  if parts.len() < 2 {
    let shown = ownedpolicy.repr(model.redact_urls(value))
    return Ok(add_issue(state, f"workflow reference {shown} cannot be parsed", path, locator))
  }

  let version = parts[-1]
  let repository = parts[..parts.len() - 1].join("@")
  let path_parts = repository.split("/")
  if version == "" or path_parts.len() < 2 or path_parts[0] == "" or path_parts[1] == "" {
    let shown = ownedpolicy.repr(model.redact_urls(value))
    return Ok(add_issue(state, f"workflow reference {shown} cannot be parsed", path, locator))
  }

  let name = casefold.fold(path_parts[0]) + "/" + casefold.fold(path_parts[1])
  let sub = path_parts[2..].join("/")
  let commit = if rx"^[0-9a-f]{40}$".matches(version) { version } else { null }
  let ref = Ref(
    name:,
    version:,
    ecosystem: "github",
    source_kind: if vendored {
      "vendored"
    } else {
      "git"
    },
    qualifiers: {},
    vcs_url: f"https://github.com/{name}",
    commit:,
    first_party: false,
    subpath: if sub == "" {
      null
    } else {
      sub
    },
  )
  add_edge(
    state,
    ref,
    path,
    locator,
    "ci",
    comment ?? version,
    version,
    if commit == null {
      "declared_only"
    } else {
      "resolved"
    },
  )
}

enum Quote { Unquoted, Single, Double }

pure shell_words(source: Str) -> List[Str]? {
  var mode: Quote = .Unquoted
  var word = ""
  var active = false
  var index = 0
  let result: List[Str] = collect {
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
          yield word
          word = ""
          active = false
        }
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
    yield word when active
  }
  result
}

pure output_targets(command: Str) -> List[Str] {
  let tokens = shell_words(command) ?? []
  return [] when tokens.is_empty()
  let name = tokens[0].split("/")[-1]
  let flags = if name == "wget" { ["-O", "--output-document"] } else { ["-o", "--output"] }
  let targets = collect {
    for index in range(tokens.len()) {
      let token = tokens[index]
      if token in flags and index + 1 < tokens.len() {
        yield tokens[index + 1]
      } else if ! [flag for flag in flags if token.starts_with(flag + "=")].is_empty() {
        yield token.split("=")[1..].join("=")
      }
    }
  }
  targets
}

pure trim_quotes(value: Str) -> Str { rx"^[\x22']+|[\x22']+$".replace(value, with: "") }

pure verified_files(commands: List[artifacts.LogicalCommand]) -> Map[Str, List[Int]] {
  let tool = rx"(?u)\bsha256sum\b|\bshasum\s+(?:-a|--algorithm)\s+256\b"
  let checksum = rx"(?u)([0-9A-Fa-f]{64})\s+\*?(\S+)"
  var found: Map[Str, List[Int]] = {}
  for command in commands {
    continue unless tool.matches(command.text) and (" -c" in command.text or "--check" in command.text)
    let bytes_data = bytes.from_text(command.text)
    for hit in checksum.find(command.text) {
      if hit.start > 0 {
        let before = bytes_data.byte_at(hit.start - 1) ?? 0
        continue when (before >= 48 and before <= 57) or (before >= 65 and before <= 70) or (before >= 97 and before <= 102)
      }

      let target = trim_quotes(checksum.captures(hit.text)[2])
      if target != "" { found = found.set(target, [@found.get(target) ?? [], command.line]) }
    }
  }

  found
}

pure target_verified(targets: List[Str], verified: Map[Str, List[Int]], line: Int) -> Bool {
  for target in targets {
    let lines = verified.get(trim_quotes(target)) ?? []
    return true unless [number for number in lines if number >= line].is_empty()
  }

  false
}

pure run_artifacts(state: State, source: Str, path: Str, locator: Str, vendored: Bool) -> Result[State, Error] {
  let commands = artifacts.logical_commands(source)
  let verified = verified_files(commands)
  var result = state
  for command in commands {
    let targets = output_targets(command.text)
    for artifact in artifacts.find_artifacts(command.text) {
      if artifact.dynamic {
        let sanitized = model.redact_url(artifact.url, drop_query_and_fragment: true)
        let shown = ownedpolicy.repr(sanitized)
        result = add_issue(result, f"artifact URL {shown} is not literal", path, locator)
        continue
      }

      let ref = external_ref(containers.artifact_ref(artifact.url, vendored))
      let pinned = artifact.pinned or target_verified(targets, verified, command.line)
      result = add_edge(result, ref, path, locator, "ci", null, null, if pinned { "resolved" } else { "declared_only" })?
    }
  }

  Ok(result)
}

pure key_identity(node: Node) -> Str {
  guard node.kind == "scalar" else { return f"{node.kind}:{node.line}:{node.column}" }
  return "s:" + node.text when node.style != "plain"
  if rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:$|[Tt \t])".matches(node.text) { return "date:" + node.text }
  if let Ok(decoded) = yaml.decode(node.text) {
    return "s:" + node.text when decoded is Str
    return "v:1" when decoded is true
    return "v:0" when decoded is false
    if let Ok(wire) = codec.encode("json", decoded) {
      return "v:" + wire[..wire.count_chars() - 2] when wire.ends_with(".0")
      return "v:" + wire
    }
  }

  "s:" + node.text
}

pure has_duplicates(nodes: List[Node]) -> Bool {
  for node in nodes {
    continue unless node.kind == "mapping"
    var seen: Set[Str] = set.empty()
    for item in node.entries {
      let key = nodes[item.key]
      let identity = key_identity(key)
      return true when identity in seen
      seen = seen.add(identity)
    }
  }

  false
}

pure mapping(nodes: List[Node], index: Int, stack: Set[Int]) -> Result[List[Entry], Error] {
  fail "recursive YAML merge" when index in stack
  let next = stack.add(index)
  let node = nodes[index]
  return Ok([]) unless node.kind == "mapping"
  var entries: List[Entry] = []
  var names: Set[Str] = set.empty()
  var merges = []
  for pair in node.entries {
    let key = nodes[pair.key]
    if key.kind == "scalar" and key.style == "plain" and key.text == "<<" {
      merges += [pair.value]
    } else {
      names = names.add(key_identity(key))
      entries += [Entry(...pair, inherited: false)]
    }
  }

  for merged in merges {
    let value = nodes[merged]
    let sources = if value.kind == "sequence" { value.items } else { [merged] }
    for child in sources {
      fail "invalid YAML merge value" unless nodes[child].kind == "mapping"
      for pair in mapping(nodes, child, next)? {
        let identity = key_identity(nodes[pair.key])
        continue when identity in names
        names = names.add(identity)
        entries += [Entry(key: pair.key, value: pair.value, inherited: true)]
      }
    }
  }

  Ok(entries)
}

pure string_value(node: Node, lines: List[Str]) -> Str? {
  return null unless node.kind == "scalar"
  if node.line > 0 and node.line <= lines.len() {
    let line = lines[node.line - 1]
    let end = if node.column - 1 < line.count_chars() { node.column - 1 } else { line.count_chars() }
    let prefix = line[..end]
    let tag = rx"(?u)(!<[^>]+>|!!?[^\s]+)\s*$".find(prefix)
    return null unless tag.is_empty()
  }

  return node.text when node.style != "plain"
  return null when rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:$|[Tt \t])".matches(node.text)
  if let Ok(decoded) = yaml.decode(node.text) { return if decoded is Str { node.text } else { null } }
  node.text
}

pure get_entry(nodes: List[Node], index: Int, name: Str, lines: List[Str]) -> Result[Entry?, Error] {
  for entry in mapping(nodes, index, set.empty())? {
    return Ok(entry) when string_value(nodes[entry.key], lines) == name
  }

  Ok(null)
}

pure line_comment(node: Node, lines: List[Str], inherited: Bool) -> Str? {
  return null when inherited or node.end_line < 1 or node.end_line > lines.len()
  let raw = lines[node.end_line - 1]
  let offset = node.end_column - 1
  return null when offset < 0 or offset > raw.count_chars()
  let suffix = raw[offset..].trim()
  var value = if suffix.starts_with("#") { suffix } else { "" }
  for line in lines[node.end_line..] {
    let trimmed = line.trim()
    break when trimmed != "" and ! trimmed.starts_with("#")
    value += "\n" + line
  }

  value = value.trim()
  return null unless value.starts_with("#")
  let text = rx"^#+".replace(value, with: "").trim()
  if text == "" { null } else { text }
}

pure image_value(nodes: List[Node], index: Int, lines: List[Str]) -> Result[Str?, Error] {
  if nodes[index].kind == "mapping" {
    let found = get_entry(nodes, index, "image", lines)?
    return Ok(null) when found == null
    return Ok(string_value(nodes[found.value], lines))
  }

  Ok(string_value(nodes[index], lines))
}

pure workflow(state: State, nodes: List[Node], lines: List[Str], path: Str, vendored: Bool) -> Result[State, Error] {
  var result = state
  let jobs = get_entry(nodes, 0, "jobs", lines)?
  return Ok(result) when jobs == null or nodes[jobs.value].kind != "mapping"
  for job_item in mapping(nodes, jobs.value, set.empty())? {
    let job_name = string_value(nodes[job_item.key], lines)
    continue when job_name == null or nodes[job_item.value].kind != "mapping"
    let job = job_item.value
    let uses = get_entry(nodes, job, "uses", lines)?
    if uses != null {
      let value = string_value(nodes[uses.value], lines)
      if value != null {
        let comment = line_comment(nodes[uses.value], lines, uses.inherited)
        result = uses_edge(result, value, comment, path, f"jobs.{job_name}.uses", vendored)?
      }
    }

    let container = get_entry(nodes, job, "container", lines)?
    if container != null {
      let value = image_value(nodes, container.value, lines)?
      if value != null { result = image_edge(result, value, path, f"jobs.{job_name}.container", vendored)? }
    }

    let services = get_entry(nodes, job, "services", lines)?
    if services != null and nodes[services.value].kind == "mapping" {
      for service in mapping(nodes, services.value, set.empty())? {
        let name = string_value(nodes[service.key], lines)
        continue when name == null
        let value = image_value(nodes, service.value, lines)?
        if value != null { result = image_edge(result, value, path, f"jobs.{job_name}.services.{name}", vendored)? }
      }
    }

    let steps = get_entry(nodes, job, "steps", lines)?
    continue when steps == null or nodes[steps.value].kind != "sequence"
    for index, step_index in nodes[steps.value].items {
      continue unless nodes[step_index].kind == "mapping"
      let step_uses = get_entry(nodes, step_index, "uses", lines)?
      if step_uses != null {
        let value = string_value(nodes[step_uses.value], lines)
        if value != null {
          let comment = line_comment(nodes[step_uses.value], lines, step_uses.inherited)
          result = uses_edge(result, value, comment, path, f"jobs.{job_name}.steps[{index}].uses", vendored)?
        }
      }

      let run_entry = get_entry(nodes, step_index, "run", lines)?
      if run_entry != null {
        let value = string_value(nodes[run_entry.value], lines)
        if value != null {
          result = run_artifacts(result, value, path, f"jobs.{job_name}.steps[{index}].run", vendored)?
        }
      }
    }
  }

  Ok(result)
}

## Extract workflow references, images, artifact downloads and coverage issues.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var state = State(refs: [], edges: [], issues: [])
  for input in inputs {
    let parsed = yaml.compose(input.text)
    guard let documents = parsed else { |problem|
      state = State(
        refs: state.refs,
        edges: state.edges,
        issues: state.issues + [model.issue("parse_error", f"invalid YAML: {problem.message}", input.path)],
      )
      continue
    }
    if documents.len() > 1 {
      state = State(
        refs: state.refs,
        edges: state.edges,
        issues: state.issues + [model.issue("parse_error", "invalid YAML: expected a single document", input.path)],
      )
      continue
    }

    if documents.is_empty() or documents[0].is_empty() or documents[0][0].kind != "mapping" {
      state = State(
        refs: state.refs,
        edges: state.edges,
        issues: state.issues + [model.issue("parse_error", "workflow is not a mapping", input.path)],
      )
      continue
    }

    let nodes = documents[0]
    if has_duplicates(nodes) {
      state = State(
        refs: state.refs,
        edges: state.edges,
        issues: state.issues + [model.issue("parse_error", "invalid YAML: duplicate mapping key", input.path)],
      )
      continue
    }

    var invalid = null
    for node_index in range(nodes.len()) {
      if nodes[node_index].kind == "mapping" {
        if let Err(problem) = mapping(nodes, node_index, set.empty()) {
          invalid = problem.message
          break
        }
      }
    }

    if invalid != null {
      state = State(
        refs: state.refs,
        edges: state.edges,
        issues: state.issues + [model.issue("parse_error", f"invalid YAML: {invalid}", input.path)],
      )
      continue
    }

    let lines = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(input.text, with: "\n").split("\n")
    state = workflow(state, nodes, lines, input.path, input.vendored)?
  }

  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var seen: Set[Str] = set.empty()
  for ref in state.refs {
    let component = ref_component(ref)?
    let purl = ref_purl(ref)?
    let id = ref_id(ref)?
    if component not in seen {
      seen = seen.add(component)
      components += [model.Component(purl: component, ecosystem: ref.ecosystem, name: ref.name, display_name: ref.name)]
    }

    instances += [
      model.instance(
        id,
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

  let projects = if state.edges.is_empty() {
    []
  } else {
    [model.Project(id: model.project_key(".", "generic"), ecosystem: "generic", directory: ".")]
  }
  Ok(model.AdapterResult(projects:, components:, instances:, edges: state.edges, issues: state.issues))
}
