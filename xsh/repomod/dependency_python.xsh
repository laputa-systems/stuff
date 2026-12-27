##! Extract Python dependency inventory from pyprojects, uv locks and requirements files.

use dependency_model
use dependency_requirements
use dependency_versions

type Object = Map[Str, Any]

type Declaration = {
  requirement: dependency_requirements.Requirement,
  path: Str,
  locator: Str,
  scope: Str,
  condition: Str?,
  optional: Bool,
  vendored: Bool,
}

type Package = {
  name: Str,
  version: Str?,
  source: Object?,
  dependencies: List[Object],
  optional: Object,
  dev: Object,
  markers: List[Str],
  path: Str,
  ordinal: Int,
}

type Manifest = {
  path: Str,
  directory: Str,
  name: Str,
  version: Str?,
  document: Object,
  declarations: List[Declaration],
  vendored: Bool,
  workspace: Str?,
}

type Lock = {path: Str, packages: List[Package]}

## Recognize Python project, uv lock and requirements inputs.
export pure matches(path: Str) -> Bool {
  let name = path.split("/")[-1]
  name in ["pyproject.toml", "uv.lock"] or (name.starts_with("requirements") and name.ends_with(".txt"))
}

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure list(raw: Any) -> List[Any] { raw.require(List[Any]) ?? [] }

pure string(raw: Any) -> Str? {
  let result = raw.require(Str) ?? ""
  if result == "" { null } else { result }
}

pure directory(path: Str) -> Str {
  let pieces = path.split("/")
  if pieces.len() == 1 { "." } else { pieces[..pieces.len() - 1].join("/") }
}

pure lock_path(root: Str) -> Str { if root == "." { "uv.lock" } else { f"{root}/uv.lock" } }

type TextLine = {number: Int, value: Str}

pure locator_key(value: Str) -> Str {
  if rx"^[A-Za-z0-9_-]+$".matches(value) {
    value
  } else {
    "'" + value.replace("\\", with: "\\\\").replace("'", with: "\\'") + "'"
  }
}

pure logical_lines(text: Str) -> List[TextLine] {
  var result: List[TextLine] = []
  var pending = []
  var start = 0
  for index, line in text.split("\n") {
    if pending.is_empty() { start = index + 1 }
    if line.ends_with("\\") {
      pending = [@pending, line[..line.count_chars() - 1]]
    } else {
      pending = [@pending, line]
      result = [@result, TextLine(start, pending.join(" "))]
      pending = []
    }
  }

  if ! pending.is_empty() { result = [@result, TextLine(start, pending.join(" "))] }
  result
}

type Parsed = {declarations: List[Declaration], issues: List[dependency_model.Issue]}

pure declaration_list(
  values: List[Any],
  path: Str,
  locator: Str,
  scope: Str,
  condition: Str?,
  optional: Bool,
  vendored: Bool,
) -> Parsed {
  var declarations: List[Declaration] = []
  var issues: List[dependency_model.Issue] = []
  for index, raw in values {
    let location = f"{locator}[{index}]"
    guard let text = raw.require(Str) else {
      issues = [@issues, dependency_model.issue("parse_error", "requirement is not a string", path, location)]
      continue
    }
    let parsed = dependency_requirements.parse(text)
    guard let requirement = parsed else { |problem|
      issues = [
        @issues,
        dependency_model.issue("parse_error", "invalid requirement: " + problem.message, path, location),
      ]
      continue
    }
    declarations = [
      @declarations,
      Declaration(requirement:, path:, locator: location, scope:, condition:, optional:, vendored:),
    ]
  }

  Parsed(declarations:, issues:)
}

pure text_requirements(input: dependency_model.InputContent) -> Parsed {
  var declarations: List[Declaration] = []
  var issues: List[dependency_model.Issue] = []
  for item in logical_lines(input.text) {
    var text = item.value.split("#")[0].trim()
    continue when text == "" or text.starts_with("-")
    let option = rx"\s--?[A-Za-z]".find(text)
    if ! option.is_empty() { text = (bytes.from_text(text)[..option[0].start] as Str).trim() }
    let locator = f"L{item.number}"
    let parsed = dependency_requirements.parse(text)
    guard let requirement = parsed else { |problem|
      issues = [
        @issues,
        dependency_model.issue("parse_error", "invalid requirement: " + problem.message, input.path, locator),
      ]
      continue
    }
    declarations = [
      @declarations,
      Declaration(
        requirement:,
        path: input.path,
        locator:,
        scope: "runtime",
        condition: null,
        optional: false,
        vendored: input.vendored,
      ),
    ]
  }

  Parsed(declarations:, issues:)
}

type Expanded = {values: List[Any], issues: List[dependency_model.Issue], remaining: Int, cache: Map[Str, List[Any]]}

pure expand_group(
  groups: Object,
  name: Str,
  seen: List[Str],
  path: Str,
  budget: Int,
  cache: Map[Str, List[Any]],
) -> Expanded {
  if let Ok(known) = cache.get(name) { return Expanded(values: known, issues: [], remaining: budget, cache:) }
  if budget <= 0 or seen.len() >= 128 {
    return Expanded(
      values: [],
      issues: [dependency_model.issue("parse_error", f"dependency group {name} exceeds expansion limit", path)],
      remaining: 0,
      cache:,
    )
  }

  if name in seen {
    return Expanded(
      values: [],
      issues: [dependency_model.issue("parse_error", f"dependency group {name} includes itself", path)],
      remaining: budget - 1,
      cache:,
    )
  }

  guard let values = field(groups, name).require(List[Any]) else {
    return Expanded(
      values: [],
      issues: [dependency_model.issue("dynamic_value", f"dependency group {name} is not declared", path)],
      remaining: budget - 1,
      cache:,
    )
  }
  var result = Expanded(values: [], issues: [], remaining: budget - 1, cache:)
  for item in values {
    guard result.remaining > 0 else {
      result.issues = [
        @result.issues,
        dependency_model.issue("parse_error", f"dependency group {name} exceeds expansion limit", path),
      ]
      break
    }
    result.remaining = result.remaining - 1
    if item is Str {
      result.values = [@result.values, item]
      continue
    }

    let included = string(field(object(item), "include-group"))
    if included == null {
      result.issues = [
        @result.issues,
        dependency_model.issue("dynamic_value", f"dependency group {name} has an unsupported entry", path),
      ]
    } else {
      let nested = expand_group(groups, included, [@seen, name], path, result.remaining, result.cache)
      result.values = result.values + nested.values
      result.issues = result.issues + nested.issues
      result.remaining = nested.remaining
      result.cache = nested.cache
    }
  }

  result.cache = result.cache.set(name, result.values)
  result
}

pure manifest_declarations(input: dependency_model.InputContent, document: Object) -> Parsed {
  let project = object(field(document, "project"))
  var result = declaration_list(
    list(field(project, "dependencies")),
    input.path,
    "project.dependencies",
    "runtime",
    null,
    false,
    input.vendored,
  )
  let extras = object(field(project, "optional-dependencies"))
  let extra_names = toml.declared_keys(input.text, path: ["project", "optional-dependencies"]) ?? []
  for name in extra_names {
    let values = field(extras, name)
    let key = locator_key(name)
    let result_part = declaration_list(
      list(values),
      input.path,
      f"project.optional-dependencies.{key}",
      "optional",
      f"extra == '{name}'",
      true,
      input.vendored,
    )
    result.declarations = result.declarations + result_part.declarations
    result.issues = result.issues + result_part.issues
  }

  let groups = object(field(document, "dependency-groups"))
  let declared = toml.declared_keys(input.text, path: ["dependency-groups"]) ?? []
  var cache: Map[Str, List[Any]] = {}
  for name in declared {
    let expanded = expand_group(groups, name, [], input.path, 100000, cache)
    result.issues = result.issues + expanded.issues
    cache = expanded.cache
  }

  for name in (cache.keys() |> sort |> collect()) {
    let key = locator_key(name)
    let result_part = declaration_list(
      cache.get(name) ?? [],
      input.path,
      f"dependency-groups.{key}",
      "dev",
      f"group == '{name}'",
      false,
      input.vendored,
    )
    result.declarations = result.declarations + result_part.declarations
    result.issues = result.issues + result_part.issues
  }

  result
}

type LockRead = {lock: Lock?, issues: List[dependency_model.Issue]}

type RefRead = {refs: List[Object], issues: List[dependency_model.Issue]}

pure lock_refs(raw: Any, path: Str) -> RefRead {
  var refs: List[Object] = []
  var issues: List[dependency_model.Issue] = []
  for item in list(raw) {
    let entry = object(item)
    if string(field(entry, "name")) == null {
      issues = [@issues, dependency_model.issue("parse_error", "lock dependency is malformed", path)]
    } else {
      refs = [@refs, entry]
    }
  }

  RefRead(refs:, issues:)
}

pure lock_file(path: Str, document: Object) -> LockRead {
  guard let packages = field(document, "package").require(List[Any]) else {
    if document.get("package") is Err(_) and (field(document, "version").require(Int) ?? 0) > 0 {
      return LockRead(Lock(path:, packages: []), [])
    }
    return LockRead(lock: null, issues: [dependency_model.issue("parse_error", "uv.lock has no package list", path)])
  }
  var rows: List[Package] = []
  var issues: List[dependency_model.Issue] = []
  for ordinal, raw in packages {
    guard let item = raw.require(Object) else {
      issues = [@issues, dependency_model.issue("parse_error", "lock package is not a table", path)]
      continue
    }
    let name = string(field(item, "name"))
    let version = string(field(item, "version"))
    let origin = if let Ok(value) = field(item, "source").require(Object) { value } else { null }
    let local = [
      key
      for key in ["editable", "directory", "virtual", "path"]
      if string(field(origin ?? {}, key)) != null
    ]
    if name == null or (version == null and local.is_empty()) {
      issues = [@issues, dependency_model.issue("parse_error", "lock package is malformed", path)]
      continue
    }

    let refs = lock_refs(field(item, "dependencies"), path)
    issues = issues + refs.issues
    var optional: Object = {}
    var dev: Object = {}
    for section in ["optional-dependencies", "dev-dependencies"] {
      for {key: group, value: values} in object(field(item, section)) {
        let children = lock_refs(values, path)
        issues = issues + children.issues
        if section == "optional-dependencies" {
          optional = optional.set(group, children.refs)
        } else {
          dev = dev.set(group, children.refs)
        }
      }
    }

    let markers = [value for value in list(field(item, "resolution-markers")) if value is Str]
    let marker_text = [value.require(Str) ?? "" for value in markers]
    rows = [
      @rows,
      Package(
        name:,
        version:,
        source: origin,
        dependencies: refs.refs,
        optional:,
        dev:,
        markers: marker_text,
        path:,
        ordinal:,
      ),
    ]
  }

  LockRead(lock: Lock(path:, packages: rows), issues:)
}

type Draft = {
  name: Str,
  display: Str,
  version: Str?,
  ecosystem: Str,
  kind: Str,
  source_key: Str,
  registry: Str?,
  repository: Str?,
  vcs: Str?,
  commit: Str?,
  first_party: Bool,
  qualifiers: Map[Str, Str],
}

pure normalize_path(base: Str, value: Str) -> Str {
  let combined = if value.starts_with("/") { value } else { base + "/" + value }
  var parts = []
  for part in combined.split("/") {
    continue when part in ["", "."]
    if part == ".." and ! parts.is_empty() and parts[-1] != ".." {
      parts = parts[..parts.len() - 1]
    } else {
      parts = [@parts, part]
    }
  }

  let result = parts.join("/")
  if combined.starts_with("/") { "/" + result } else if result == "" { "." } else { result }
}

pure workspace(document: Object) -> Object? {
  let uv = object(field(object(field(document, "tool")), "uv"))
  if let Ok(value) = field(uv, "workspace").require(Object) { value } else { null }
}

pure segment_match(value: Str, pattern: Str) -> Bool {
  let chars = [char for char in pattern]
  var index = 0
  var expression = "^"
  while index < chars.len() {
    let char = chars[index]
    if char == "*" {
      expression = expression + ".*"
    } else if char == "?" {
      expression = expression + "."
    } else if char == "[" {
      var end = index + 1
      if end < chars.len() and chars[end] == "!" { end = end + 1 }
      if end < chars.len() and chars[end] == "]" { end = end + 1 }
      while end < chars.len() and chars[end] != "]" { end = end + 1 }
      if end >= chars.len() {
        expression = expression + "\\["
      } else {
        var inner = chars[index + 1..end].join("")
        if inner.starts_with("!") { inner = "^" + inner[1..] } else if inner.starts_with("^") { inner = "\\" + inner }
        expression = expression + "[" + inner + "]"
        index = end
      }
    } else if char in [".", "+", "(", ")", "{", "}", "^", "$", "|", "\\"] {
      expression = expression + "\\" + char
    } else {
      expression = expression + char
    }

    index = index + 1
  }

  let compiled = regex.compile(expression + "$")
  if let Ok(matcher) = compiled { matcher.matches(value) } else { false }
}

type GlobState = {value: Int, pattern: Int}

pure glob_parts(values: List[Str], patterns: List[Str]) -> Bool {
  var waiting: List[GlobState] = [GlobState(value: 0, pattern: 0)]
  var seen: Set[Str] = set.empty()
  while ! waiting.is_empty() {
    let current = waiting[-1]
    waiting = waiting[..waiting.len() - 1]
    let key = f"{current.value}:{current.pattern}"
    continue when key in seen
    seen = seen.add(key)
    if current.pattern == patterns.len() {
      return true when current.value == values.len()
      continue
    }

    if patterns[current.pattern] == "**" {
      waiting = [@waiting, GlobState(value: current.value, pattern: current.pattern + 1)]
      if current.value < values.len() {
        waiting = [@waiting, GlobState(value: current.value + 1, pattern: current.pattern)]
      }
    } else if current.value < values.len() and segment_match(values[current.value], patterns[current.pattern]) {
      waiting = [@waiting, GlobState(value: current.value + 1, pattern: current.pattern + 1)]
    }
  }

  false
}

pure glob_match(value: Str, pattern: Str) -> Bool {
  glob_parts(value.split("/"), pattern.split("/"))
}

pure cover(target: Str, roots: Map[Str, Object]) -> Str? {
  return target when target in roots
  var selected = null
  for {key: root, value: _} in roots {
    if root == "." or target.starts_with(root + "/") {
      if selected == null or root.count_chars() > selected.count_chars() { selected = root }
    }
  }

  return null when selected == null
  let ws = workspace(roots.get(selected) ?? {}) ?? {}
  let relative = if selected == "." { target } else { target[selected.count_chars() + 1..] }
  let members = field(ws, "members")
  if members is List[Any] {
    var matched = false
    for item in list(members) {
      if let Ok(pattern) = item.require(Str) {
        let cleaned = if pattern.starts_with("./") { pattern[2..] } else { pattern }
        if glob_match(relative, rx"/+$".replace(cleaned, with: "")) { matched = true }
      }
    }

    return null unless matched
  }

  let excluded = list(field(ws, "exclude"))
  let parts = relative.split("/")
  for item in excluded {
    guard let pattern = item.require(Str) else { continue }
    for end in range(parts.len()) {
      if glob_match(parts[..end + 1].join("/"), rx"/+$".replace(pattern, with: "")) { return null }
    }
  }

  selected
}

pure local_directory(package: Package) -> Str? {
  for key in ["editable", "directory", "virtual", "path"] {
    if let raw = string(field(package.source ?? {}, key)) { return directory(package.path) |> normalize_path(_, raw) }
  }

  null
}

pure package_draft(package: Package, index: Str?, workspaces: List[Str]) -> Draft {
  let local = local_directory(package)
  if local != null {
    let owned = local == "." or ! (local.starts_with("../") or local.starts_with("/"))
    return Draft(
      name: package.name,
      display: package.name,
      version: package.version,
      ecosystem: "local",
      kind: if local in workspaces {
        "workspace"
      } else {
        "path"
      },
      source_key: "path:" + local,
      registry: null,
      repository: null,
      vcs: null,
      commit: null,
      first_party: owned,
      qualifiers: {},
    )
  }

  let name = dependency_requirements.normalize(package.name)
  if let raw = string(field(package.source ?? {}, "git")) {
    let chunks = raw.split("#")
    let url = dependency_model.redact_url(chunks[0], drop_query_and_fragment: true)
    let fragment = if chunks.len() > 1 { chunks[1] } else { "" }
    let commit = if rx"^[0-9a-f]{40}$".matches(fragment) { fragment } else { null }
    let suffix = commit ?? ""
    let qualifiers: Map[Str, Str] = {vcs_url: url}
    return Draft(
      name:,
      display: package.name,
      version: package.version,
      ecosystem: "pypi",
      kind: "git",
      source_key: f"git:{url}:{suffix}",
      registry: null,
      repository: null,
      vcs: url,
      commit:,
      first_party: false,
      qualifiers:,
    )
  }

  if let raw = string(field(package.source ?? {}, "url")) {
    let url = dependency_model.redact_url(raw, drop_query_and_fragment: true)
    let qualifiers: Map[Str, Str] = {download_url: url}
    return Draft(
      name:,
      display: package.name,
      version: package.version,
      ecosystem: "pypi",
      kind: "url",
      source_key: "url:" + url,
      registry: null,
      repository: null,
      vcs: null,
      commit: null,
      first_party: false,
      qualifiers:,
    )
  }

  if let raw = string(field(package.source ?? {}, "registry")) {
    let url = dependency_model.redact_url(raw, drop_query_and_fragment: true)
    let normalized = rx"/+$".replace(url, with: "")
    let is_public = normalized == "https://pypi.org/simple" or (index != null and normalized == rx"/+$".replace(
      index,
      with: "",
    ))
    let qualifiers: Map[Str, Str] = if is_public { {} } else { {repository_url: url} }
    return Draft(
      name:,
      display: package.name,
      version: package.version,
      ecosystem: "pypi",
      kind: "registry",
      source_key: if is_public {
        "pypi:public"
      } else {
        "registry:" + url
      },
      registry: url,
      repository: if is_public {
        null
      } else {
        url
      },
      vcs: null,
      commit: null,
      first_party: false,
      qualifiers:,
    )
  }

  let identity = if package.source == null { "None" } else { codec.encode("json", package.source) ?? "{}" }
  Draft(
    name:,
    display: package.name,
    version: package.version,
    ecosystem: "pypi",
    kind: "registry",
    source_key: "unknown:" + identity,
    registry: null,
    repository: null,
    vcs: null,
    commit: null,
    first_party: false,
    qualifiers: {},
  )
}

pure package_id(package: Package) -> Str { f"{package.path}\0{package.ordinal}" }

pure variant_draft(package: Package, index: Str?, workspaces: List[Str], variants: Map[Str, Str]) -> Draft {
  var draft = package_draft(package, index, workspaces)
  if let Ok(identity) = variants.get(package_id(package)) { draft.source_key = identity }
  draft
}

pure variant_keys(locks: Map[Str, Lock], index: Str?, workspaces: List[Str]) -> Map[Str, Str] {
  var groups: Map[Str, List[Str]] = {}
  for lock_entry in locks {
    for package in lock_entry.value.packages {
      let draft = package_draft(package, index, workspaces)
      let version = package.version ?? ""
      let key = dependency_requirements.normalize(package.name) + "\0" + version + "\0" + draft.source_key
      let marker = package.markers.join("\0")
      let existing = groups.get(key) ?? []
      if marker not in existing { groups = groups.set(key, [@existing, marker]) }
    }
  }

  var result: Map[Str, Str] = {}
  for lock_entry in locks {
    for package in lock_entry.value.packages {
      let draft = package_draft(package, index, workspaces)
      let version = package.version ?? ""
      let key = dependency_requirements.normalize(package.name) + "\0" + version + "\0" + draft.source_key
      var identity = draft.source_key
      if (groups.get(key) ?? []).len() > 1 {
        identity = identity + "|" + bytes.from_text(package.markers.join("\0")).sha256().hex()[..16]
      }

      result = result.set(package_id(package), identity)
    }
  }

  result
}

pure draft_purl(draft: Draft, with_version: Bool) -> Result[Str] {
  dependency_model.purl(
    draft.ecosystem,
    draft.name,
    if with_version {
      draft.version
    } else {
      null
    },
    qualifiers: draft.qualifiers,
  )
}

pure draft_key(draft: Draft) -> Result[Str] { Ok(draft_purl(draft, true)? + "\0" + draft.source_key) }

pure plain_draft(requirement: dependency_requirements.Requirement, vendored: Bool) -> Draft {
  Draft(
    name: requirement.name,
    display: requirement.display,
    version: null,
    ecosystem: "pypi",
    kind: if vendored {
      "vendored"
    } else {
      "registry"
    },
    source_key: if vendored {
      "vendored:" + requirement.name
    } else {
      "pypi:public"
    },
    registry: null,
    repository: null,
    vcs: null,
    commit: null,
    first_party: false,
    qualifiers: {},
  )
}

type Source = {kind: Str, value: Str, base: Str, rev: Str?}

pure source_spec(raw: Any, base: Str) -> Source? {
  if raw is List[Any] {
    for item in list(raw) { if let value = source_spec(item, base) { return value } }
    return null
  }

  let row = object(raw)
  let revision = string(field(row, "rev")) ?? string(field(row, "tag")) ?? string(field(row, "branch")) ?? ""
  let rev = if revision == "" { null } else { revision }
  if field(row, "workspace") is true { return Source(kind: "path", value: "workspace", base:, rev:) }
  for kind in ["path", "git", "url"] {
    if let value = string(field(row, kind)) { return Source(kind:, value:, base:, rev:) }
  }

  null
}

pure source_table(document: Object, base: Str) -> Map[Str, Source] {
  let table = object(field(object(field(object(field(document, "tool")), "uv")), "sources"))
  var result: Map[Str, Source] = {}
  for {key: name, value: raw} in table {
    if let source = source_spec(raw, base) { result = result.set(dependency_requirements.normalize(name), source) }
  }

  result
}

pure manifest_source(manifest: Manifest, name: Str, roots: Map[Str, Object]) -> Source? {
  var sources: Map[Str, Source] = {}
  if let root = manifest.workspace { sources = source_table(roots.get(root) ?? {}, root) }
  for {key, value: item} in source_table(manifest.document, manifest.directory) { sources = sources.set(key, item) }
  if let Ok(source) = sources.get(name) { source } else { null }
}

pure shape(package: Package) -> Str {
  guard local_directory(package) == null else { return "path" }
  return "git" when string(field(package.source ?? {}, "git")) != null
  return "url" when string(field(package.source ?? {}, "url")) != null
  "registry"
}

pure declaration_draft(
  declaration: Declaration,
  manifest: Manifest,
  manifests: Map[Str, Manifest],
  roots: Map[Str, Object],
) -> Draft {
  let req = declaration.requirement
  let fallback = plain_draft(req, declaration.vendored)
  let selected = manifest_source(manifest, req.name, roots)
  if let source = selected {
    if source.kind == "path" {
      var target_path = if source.value == "workspace" {
        manifest.directory
      } else {
        normalize_path(source.base, source.value)
      }
      var target: Manifest? = null
      for entry in manifests {
        if (source.value == "workspace" and dependency_requirements.normalize(entry.value.name) == req.name) or (source.value != "workspace" and entry.value.directory == target_path) {
          target = entry.value
          target_path = entry.value.directory
          break
        }
      }

      let owned = target_path == "." or ! (target_path.starts_with("../") or target_path.starts_with("/"))
      let kind = if target != null and target.workspace != null { "workspace" } else { "path" }
      return Draft(
        name: req.display,
        display: req.display,
        version: if target == null {
          null
        } else {
          target.version
        },
        ecosystem: "local",
        kind: if declaration.vendored {
          "vendored"
        } else {
          kind
        },
        source_key: if declaration.vendored {
          "vendored:" + req.name
        } else {
          kind + ":" + target_path
        },
        registry: null,
        repository: null,
        vcs: null,
        commit: null,
        first_party: owned,
        qualifiers: {},
      )
    }

    if source.kind == "git" {
      let chunks = source.value.split("#")
      let url = dependency_model.redact_url(chunks[0], drop_query_and_fragment: true)
      let fragment = if chunks.len() > 1 { chunks[1] } else { "" }
      let revision = source.rev ?? ""
      let sha = if rx"^[0-9a-f]{40}$".matches(fragment) {
        fragment
      } else if rx"^[0-9a-f]{40}$".matches(revision) {
        revision
      } else {
        ""
      }
      let qualifiers: Map[Str, Str] = {vcs_url: url}
      return Draft(
        name: req.name,
        display: req.display,
        version: null,
        ecosystem: "pypi",
        kind: if declaration.vendored {
          "vendored"
        } else {
          "git"
        },
        source_key: if declaration.vendored {
          "vendored:" + req.name
        } else {
          f"git:{url}:{sha}"
        },
        registry: null,
        repository: null,
        vcs: url,
        commit: if sha == "" {
          null
        } else {
          sha
        },
        first_party: false,
        qualifiers:,
      )
    }
  }

  let direct = if let source = selected { if source.kind == "url" { source.value } else { req.url } } else { req.url }
  if direct != null {
    let url = dependency_model.redact_url(direct, drop_query_and_fragment: true)
    let qualifiers: Map[Str, Str] = {download_url: url}
    return Draft(
      name: req.name,
      display: req.display,
      version: null,
      ecosystem: "pypi",
      kind: if declaration.vendored {
        "vendored"
      } else {
        "url"
      },
      source_key: if declaration.vendored {
        "vendored:" + req.name
      } else {
        "url:" + url
      },
      registry: null,
      repository: null,
      vcs: null,
      commit: null,
      first_party: false,
      qualifiers:,
    )
  }

  fallback
}

type DraftEdge = {
  project: Str,
  source: Draft?,
  target: Draft,
  relation: Str,
  vendored: Bool,
  scope: Str,
  optional: Bool,
  constraint: Str?,
  condition: Str?,
  resolution: Str,
  evidence: List[dependency_model.Evidence],
}

type Graph = {
  projects: List[dependency_model.Project],
  drafts: List[Draft],
  edges: List[DraftEdge],
  issues: List[dependency_model.Issue],
}

pure assemble(graph: Graph) -> Result[dependency_model.AdapterResult] {
  var drafts: Map[Str, Draft] = {}
  var order = []
  var versions: Map[Str, List[Str]] = {}
  for item in graph.drafts {
    let url = draft_purl(item, true)?
    let key = draft_key(item)?
    if key not in drafts {
      drafts = drafts.set(key, item)
      order = [@order, key]
      versions = versions.set(url, [@versions.get(url) ?? [], item.source_key])
    }
  }

  var ids: Map[Str, Str] = {}
  var components: List[dependency_model.Component] = []
  var base_ids = []
  var instances: List[dependency_model.Instance] = []
  for key in order {
    let draft = drafts.get(key)?
    let url = draft_purl(draft, true)?
    let base = draft_purl(draft, false)?
    let context = if (versions.get(url) ?? []).len() > 1 {
      bytes.from_text(url + "\0" + draft.source_key).sha256().hex()[..16]
    } else {
      ""
    }
    let identifier = url + "#" + context
    ids = ids.set(key, identifier)
    if base not in base_ids {
      components = [
        @components,
        dependency_model.Component(
          purl: base,
          ecosystem: draft.ecosystem,
          name: draft.name,
          display_name: draft.display,
        ),
      ]
      base_ids = [@base_ids, base]
    }

    instances = [
      @instances,
      dependency_model.instance(
        identifier,
        url,
        base,
        draft.version,
        draft.kind,
        context:,
        registry_url: draft.registry,
        repository_url: draft.repository,
        vcs_url: draft.vcs,
        commit: draft.commit,
        first_party: draft.first_party,
      ),
    ]
  }

  var edges: List[dependency_model.Edge] = []
  for edge in graph.edges {
    let target = ids.get(draft_key(edge.target)?)?
    edges = [
      @edges,
      dependency_model.Edge(
        from_id: if let from = edge.source {
          ids.get(draft_key(from)?)?
        } else {
          edge.project
        },
        to_id: target,
        relation: edge.relation,
        scope: edge.scope,
        optional: edge.optional,
        constraint: edge.constraint,
        resolved_version: edge.target.version,
        condition: edge.condition,
        source_kind: if edge.vendored {
          "vendored"
        } else {
          edge.target.kind
        },
        resolution: edge.resolution,
        evidence: edge.evidence,
      ),
    ]
  }

  var issues: List[dependency_model.Issue] = []
  var missing_paths = []
  for issue in graph.issues {
    if issue.kind == "missing_lock" {
      let path = issue.path ?? ""
      continue when path in missing_paths
      missing_paths = [@missing_paths, path]
    }

    issues = [@issues, issue]
  }

  Ok(dependency_model.adapter_result(projects: graph.projects, components:, instances:, edges:, issues:))
}

pure conditions(declaration: Declaration, own: Package?, reference: Object?) -> Str? {
  var pieces = []
  if let marker = declaration.requirement.marker { pieces = [@pieces, marker] }
  if let condition = declaration.condition { if condition not in pieces { pieces = [@pieces, condition] } }
  if let package = own {
    if ! package.markers.is_empty() {
      let normalized = [dependency_requirements.marker(value) ?? value for value in package.markers]
      let joined = normalized.join(" or ")
      if joined not in pieces { pieces = [@pieces, joined] }
    }
  }

  if let row = reference {
    if let value = string(field(row, "marker")) {
      let normalized = dependency_requirements.marker(value) ?? value
      if normalized not in pieces { pieces = [@pieces, normalized] }
    }
  }

  if pieces.is_empty() { null } else { pieces.join("; ") }
}

pure resolve_ref(lock: Lock, ref: Object, markers: List[Str]) -> Package? {
  let wanted = dependency_requirements.normalize(string(field(ref, "name")) ?? "")
  let expected = string(field(ref, "version"))
  let source = field(ref, "source")
  var candidates: List[Package] = []
  for package in lock.packages {
    continue unless dependency_requirements.normalize(package.name) == wanted
    continue when expected != null and package.version != expected
    if source is Object {
      let left = codec.encode("json", package.source) ?? ""
      let right = codec.encode("json", source) ?? "?"
      continue when left != right
    }

    candidates = [@candidates, package]
  }

  if candidates.len() > 1 and ! markers.is_empty() {
    let overlap = [
      package
      for package in candidates
      if ! [marker for marker in package.markers if marker in markers].is_empty()
    ]
    if ! overlap.is_empty() { candidates = overlap }
  }

  if candidates.is_empty() { null } else { candidates[0] }
}

type Selected = {package: Package, ref: Object?, locator: Str?}

pure select_package(lock: Lock, own: Package, declaration: Declaration, preferred: Str?) -> Selected? {
  let wanted = declaration.requirement.name
  var groups: List[Record] = []
  if declaration.scope in ["optional", "dev"] {
    let parts = (declaration.condition ?? "").split("'")
    if parts.len() > 1 {
      let name = parts[1]
      let section = if declaration.scope == "optional" { "optional-dependencies" } else { "dev-dependencies" }
      let entries = if declaration.scope == "optional" { own.optional } else { own.dev }
      groups = [@groups, {locator: f"{section}.{name}", refs: [object(item) for item in list(field(entries, name))]}]
    }
  }

  groups = [@groups, {locator: "dependencies", refs: own.dependencies}]
  for group in groups {
    let refs = group.refs.require(List[Object]) ?? []
    let group_name = group.locator.require(Str) ?? ""
    for index, ref in refs {
      let name = string(field(ref, "name")) ?? ""
      continue unless dependency_requirements.normalize(name) == wanted
      if let package = resolve_ref(lock, ref, own.markers) {
        let own_version = own.version ?? "None"
        let locator = f"package[name={own.name},version={own_version}].{group_name}[{index}]"
        return Selected(package:, ref:, locator:)
      }
    }
  }

  var candidates = [package for package in lock.packages if dependency_requirements.normalize(package.name) == wanted]
  if ! own.markers.is_empty() {
    let overlapping = [
      package
      for package in candidates
      if ! [marker for marker in package.markers if marker in own.markers].is_empty()
    ]
    if ! overlapping.is_empty() { candidates = overlapping }
  }

  if preferred != null {
    let matching = [package for package in candidates if shape(package) == preferred]
    if ! matching.is_empty() { candidates = matching }
  }

  var best: Package? = null
  for package in candidates {
    guard best != null else {
      best = package
      continue
    }
    let candidate_version = package.version
    let previous = best.version
    if candidate_version != null and previous == null {
      best = package
      continue
    }

    if candidate_version != null and previous != null {
      let constraint = declaration.requirement.specifier ?? ""
      let candidate_matches = dependency_versions.satisfies(candidate_version, constraint) ?? true
      let previous_matches = dependency_versions.satisfies(previous, constraint) ?? true
      if candidate_matches and ! previous_matches {
        best = package
        continue
      }

      if candidate_matches == previous_matches {
        let candidate_valid = dependency_versions.valid(candidate_version)
        let previous_valid = dependency_versions.valid(previous)
        if candidate_valid and ! previous_valid {
          best = package
        } else if candidate_valid == previous_valid {
          let order = if candidate_valid {
            dependency_versions.order(candidate_version, previous) ?? 0
          } else if candidate_version == previous {
            0
          } else if candidate_version < previous {
            -1
          } else {
            1
          }
          if order < 0 { best = package }
        }
      }
    }
  }

  if let package = best { Selected(package:, ref: null, locator: null) } else { null }
}

pure marker_key(package: Package) -> Str { package.markers.join("\0") }

pure project_key(project: dependency_model.Project) -> Str { project.id }

pure edge_project_key(edge: DraftEdge) -> Str { edge.project }

## Extract Python dependency inventory from supplied inputs.
export pure extract(
  inputs: List[dependency_model.InputContent],
  index: Str?,
) -> Result[dependency_model.AdapterResult, Error] {
  var manifests: Map[Str, Manifest] = {}
  var raw_docs: Map[Str, Object] = {}
  var texts: Map[Str, Parsed] = {}
  var locks: Map[Str, Lock] = {}
  var lock_order = []
  var issues: List[dependency_model.Issue] = []
  for input in inputs {
    let name = input.path.split("/")[-1]
    if name.starts_with("requirements") and name.ends_with(".txt") {
      let read = text_requirements(input)
      texts = texts.set(input.path, read)
      issues = issues + read.issues
      continue
    }

    let decoded = codec.decode("toml", input.text) ?? {
      issues = [@issues, dependency_model.issue("parse_error", "invalid TOML: " + .message, input.path)]
      continue
    }
    let document = object(decoded)
    if name == "uv.lock" {
      let read = lock_file(input.path, document)
      issues = issues + read.issues
      if let lock = read.lock {
        if input.path not in locks { lock_order = [@lock_order, input.path] }
        locks = locks.set(input.path, lock)
      }
    } else {
      raw_docs = raw_docs.set(input.path, document)
      let project = object(field(document, "project"))
      guard let project_name = string(field(project, "name")) else { continue }
      let read = manifest_declarations(input, document)
      issues = issues + read.issues
      manifests = manifests.set(
        input.path,
        Manifest(
          path: input.path,
          directory: directory(input.path),
          name: project_name,
          version: string(field(project, "version")),
          document:,
          declarations: read.declarations,
          vendored: input.vendored,
          workspace: null,
        ),
      )
    }
  }

  var roots: Map[Str, Object] = {}
  for {key: path, value: document} in raw_docs {
    if workspace(document) != null { roots = roots.set(directory(path), document) }
  }

  var no_workspace = []
  for {key: path, value: entry} in manifests {
    var updated = entry
    updated.workspace = cover(entry.directory, roots)
    if updated.workspace != null { no_workspace = [@no_workspace, entry.directory] }
    manifests = manifests.set(path, updated)
  }

  let variants = variant_keys(locks, index, no_workspace)
  var graph = Graph(projects: [], drafts: [], edges: [], issues:)
  for path in lock_order {
    let lock = locks.get(path)?
    for package in lock.packages {
      let draft = variant_draft(package, index, no_workspace, variants)
      graph.drafts = [@graph.drafts, draft]
      if draft.source_key.starts_with("unknown:") {
        graph.issues = [
          @graph.issues,
          dependency_model.issue("dynamic_value", f"unsupported uv.lock source for {package.name}", path),
        ]
      }
    }
  }

  let locked_drafts = graph.drafts
  var project_directories = []
  for path in (manifests.keys() |> sort |> collect()) {
    let entry = manifests.get(path)?
    let project_id = f"{entry.directory}:pypi"
    project_directories = [@project_directories, entry.directory]
    graph.projects = [
      @graph.projects,
      dependency_model.Project(id: project_id, ecosystem: "pypi", directory: entry.directory),
    ]
    let lock_name = lock_path(entry.workspace ?? entry.directory)
    let lock = if let Ok(found) = locks.get(lock_name) { found } else { null }
    if lock == null and ! entry.declarations.is_empty() {
      graph.issues = [@graph.issues, dependency_model.issue("missing_lock", f"no lockfile at {lock_name}", lock_name)]
    }

    var owns: List[Package] = []
    if lock != null {
      for package in lock.packages {
        if dependency_requirements.normalize(package.name) == dependency_requirements.normalize(entry.name) and local_directory(
          package,
        ) != null {
          owns = [@owns, package]
        }
      }

      if entry.version != null {
        let exact = [package for package in owns if package.version == entry.version]
        let unversioned = [package for package in owns if package.version == null]
        if ! exact.is_empty() {
          owns = exact
        } else if ! unversioned.is_empty() {
          owns = unversioned
        } else {
          owns = owns |> sort-by(marker_key) |> collect()
        }
      } else {
        owns = owns |> sort-by(marker_key) |> collect()
      }

      if owns.is_empty() and ! entry.declarations.is_empty() {
        graph.issues = [
          @graph.issues,
          dependency_model.issue("lock_mismatch", f"{lock_name} has no package entry for {entry.name}", entry.path),
        ]
      }
    }

    for declaration in entry.declarations {
      var selections: List[Record] = []
      if lock != null {
        for own in owns {
          let source = manifest_source(entry, declaration.requirement.name, roots)
          let preferred = source?.kind
          if let selected = select_package(lock, own, declaration, preferred) {
            selections = [@selections, {own, selected}]
          }
        }
      }

      if ! selections.is_empty() {
        for item in selections {
          let own = item.own.require(Package)?
          let selected = item.selected.require(Selected)?
          let draft = variant_draft(selected.package, index, no_workspace, variants)
          var evidence = [dependency_model.Evidence(path: declaration.path, locator: declaration.locator)]
          if let locator = selected.locator {
            evidence = [@evidence, dependency_model.Evidence(path: lock_name, locator:)]
          }

          let condition = conditions(declaration, own, selected.ref)
          graph.drafts = [@graph.drafts, draft]
          graph.edges = [
            @graph.edges,
            DraftEdge(
              project: project_id,
              source: null,
              target: draft,
              relation: "direct",
              vendored: declaration.vendored,
              scope: declaration.scope,
              optional: declaration.optional,
              constraint: declaration.requirement.specifier,
              condition:,
              resolution: if condition == null {
                "resolved"
              } else {
                "conditional"
              },
              evidence:,
            ),
          ]
        }
      } else {
        let draft = declaration_draft(declaration, entry, manifests, roots)
        var resolution = if lock == null { "declared_only" } else { "unknown" }
        if lock == null and (draft.kind == "path" or draft.kind == "workspace" or (draft.kind == "git" and draft.commit != null)) {
          resolution = "resolved"
        }

        if lock != null and ! owns.is_empty() {
          let display = declaration.requirement.display
          graph.issues = [
            @graph.issues,
            dependency_model.issue(
              "lock_mismatch",
              f"{display} is not resolved in {lock_name}",
              entry.path,
              declaration.locator,
            ),
          ]
        }

        graph.drafts = [@graph.drafts, draft]
        graph.edges = [
          @graph.edges,
          DraftEdge(
            project: project_id,
            source: null,
            target: draft,
            relation: "direct",
            vendored: declaration.vendored,
            scope: declaration.scope,
            optional: declaration.optional,
            constraint: declaration.requirement.specifier,
            condition: conditions(declaration, null, null),
            resolution:,
            evidence: [
              dependency_model.Evidence(path: declaration.path, locator: declaration.locator),
            ],
          ),
        ]
      }
    }
  }

  for path in (texts.keys() |> sort |> collect()) {
    let root = directory(path)
    let project_id = f"{root}:pypi"
    if root not in project_directories {
      graph.projects = [@graph.projects, dependency_model.Project(id: project_id, ecosystem: "pypi", directory: root)]
      let missing = lock_path(root)
      if missing not in locks {
        graph.issues = [@graph.issues, dependency_model.issue("missing_lock", f"no lockfile at {missing}", missing)]
      }
    }

    for declaration in texts.get(path)?.declarations {
      let draft = plain_draft(declaration.requirement, declaration.vendored)
      graph.drafts = [@graph.drafts, draft]
      graph.edges = [
        @graph.edges,
        DraftEdge(
          project: project_id,
          source: null,
          target: draft,
          relation: "direct",
          vendored: declaration.vendored,
          scope: "runtime",
          optional: false,
          constraint: declaration.requirement.specifier,
          condition: null,
          resolution: "declared_only",
          evidence: [
            dependency_model.Evidence(path:, locator: declaration.locator),
          ],
        ),
      ]
    }
  }

  graph.projects = graph.projects |> sort-by(project_key) |> collect()
  graph.edges = graph.edges |> sort-by(edge_project_key) |> collect()
  graph.drafts = locked_drafts + [edge.target for edge in graph.edges]
  for path in lock_order {
    let lock = locks.get(path)?
    for package in lock.packages {
      continue when local_directory(package) != null
      let origin = variant_draft(package, index, no_workspace, variants)
      var groups: List[Record] = [{name: "dependencies", condition: null, optional: false, refs: package.dependencies}]
      for {key: name, value: refs} in package.optional {
        groups = [
          @groups,
          {
            name: f"optional-dependencies.{name}",
            condition: f"extra == '{name}'",
            optional: true,
            refs: [object(item) for item in list(refs)],
          },
        ]
      }

      for group in groups {
        let group_name = group.name.require(Str) ?? ""
        let group_optional = group.optional.require(Bool) ?? false
        let group_condition = if let Ok(value) = group.condition.require(Str) { value } else { null }
        let refs = group.refs.require(List[Object]) ?? []
        for ordinal, ref in refs {
          let name = string(field(ref, "name")) ?? ""
          let target = resolve_ref(lock, ref, [])
          let original_version = package.version ?? "None"
          let locator = f"package[name={package.name},version={original_version}].{group_name}[{ordinal}]"
          if target == null {
            graph.issues = [
              @graph.issues,
              dependency_model.issue("parse_error", f"lock dependency {name} does not resolve in {path}", path, locator),
            ]
            continue
          }

          let draft = variant_draft(target, index, no_workspace, variants)
          let marker = string(field(ref, "marker"))
          let condition = if group_condition != null and marker != null and group_condition != marker {
            group_condition + "; " + marker
          } else if group_condition != null {
            group_condition
          } else {
            marker
          }
          graph.edges = [
            @graph.edges,
            DraftEdge(
              project: "",
              source: origin,
              target: draft,
              relation: "transitive",
              vendored: false,
              scope: if group_optional {
                "optional"
              } else {
                "runtime"
              },
              optional: group_optional,
              constraint: null,
              condition:,
              resolution: if condition == null {
                "resolved"
              } else {
                "conditional"
              },
              evidence: [
                dependency_model.Evidence(path:, locator:),
              ],
            ),
          ]
        }
      }
    }
  }

  assemble(graph)
}
