##! Check and plan repairs for the approved buildlib artifact and bootstrap.
use action_lock
use action_uses
use casefold
use finding
use fleet.intent
use jsonout
use ownedpolicy
use workflow_plan
use workflows

type Object = Map[Str, Any]
type Native = {version: Str, revision: Str, archive: Str, sha256: Str, size: Int}
enum LegacyFile { Project, Lock, Sources }

pure legacy_file_name(file: LegacyFile) -> Str {
  match file { Project => "pyproject.toml", Lock => "uv.lock", Sources => "sources.lock.json" }
}

type Policy = {
  native: Native,
  version: Str,
  filename: Str,
  digest: Str,
  size: Int?,
  shims: Map[List[Str]],
  enrolled: Object,
  assess: Object,
  exempt: Object,
  classified: List[Str],
}

type Workflow = {file: Str, source: Str, uses: List[action_uses.Use]}

type WorkflowData = {items: List[Workflow], problems: List[finding.Finding]}

const rule = "buildlib-usage"
const policy_name = "fleet/policy/buildlib.toml"
const shims = ["buildlib-run", "python.lock"]
const task_files = ["buildlib-tasks", "buildlib-tasks.lock"]
const setup = "laputa-systems/buildlib/setup"
const names = [setup, "laputa-systems/buildlib/kache-restore", "laputa-systems/buildlib/kache-save"]
const sha = rx"^[0-9a-f]{64}$"
const requirement = rx"(?i)^laputa-buildlib(?:\[[^\]]*\])?(?:[=<>!~@;\s]|$)"
const json_token = rx"\x22(?:\\.|[^\x22\\])*\x22|[{}\[\],:]|[^\s{}\[\],:]+"
const requirement_name = rx"(?i)^laputa-buildlib(?:\[[^\]]*\])?"

pure field(row: Object, name: Str) -> Any { intent.field(row, name) }

pure object(value: Any) -> Object? { if let Ok(row) = value.require(Object) { row } else { null } }

pure text(value: Any) -> Str? { if let Ok(row) = value.require(Str) { row } else { null } }

pure keys(row: Object) -> List[Str] { row.keys() |> sort |> collect() }

pure violation(repo: Str, file: Str, message: Str, fixable = false) -> finding.Finding {
  finding.finding(repo, rule, file, message, fixable:)
}

pure operational(repo: Str, file: Str, message: Str) -> finding.Finding {
  finding.finding(repo, rule, file, message, kind: "operational")
}

pure string_list(value: Any) -> List[Str] {
  guard let items = value.require(List[Any]) else { return [] }
  collect { for raw in items { if let item = text(raw) { yield item } } }
}

pure table(doc: Object, name: Str) -> Result[Object, Error] {
  return Ok({}) unless name in doc
  guard let value = object(field(doc, name)) else { fail f"[{name}] must be a table" }
  Ok(value)
}

pure digest_table(raw: Any, label: Str) -> Result[Map[List[Str]], Error] {
  return Ok({}) when raw == null
  guard let values = object(raw) else { fail f"{label} must be a table of bootstrap shim sha256 values" }
  var result: Map[List[Str]] = {}
  for name in keys(values) {
    fail f"{label} names an unknown bootstrap shim {ownedpolicy.repr(name)}" when name not in shims and name not in task_files
    let value = field(values, name)
    let items = if let one = text(value) { [one] } else { string_list(value) }
    if items.is_empty() or (text(value) == null and value.require(List[Str]) is Err(_)) {
      fail f"{label}.{name} must be a sha256 string or a non-empty list of sha256 strings"
    }

    fail f"{label}.{name} must contain 64 lowercase hex digits" unless [item for item in items if ! sha.matches(item)].is_empty()
    result = result.set(name, items)
  }

  Ok(result)
}

proc load(file: Path) -> Result[Policy, Error] {
  fail "buildlib policy is a symlink" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot load buildlib policy: {.message}" }
  let decoded = toml.decode(source) ?? { fail f"cannot load buildlib policy: {.message}" }
  let doc = object(decoded) ?? {}
  fail "unknown or missing buildlib policy, or invalid version" when ! (field(doc, "version") is 1) or ! [name for name in keys(
    doc,
  ) if name not in ["version", "native", "artifact", "enrolled", "assess", "exempt"]].is_empty()
  let native = field(doc, "native").require_exact(Native)?
  fail "invalid native Buildlib identity" unless rx"^\d+\.\d+\.\d+$".matches(native.version) and rx"^[0-9a-f]{40}$".matches(native.revision) and native.archive == "buildlib-xsh.zip" and sha.matches(native.sha256) and native.size > 0
  guard let artifact = object(field(doc, "artifact")) else { fail "buildlib policy needs an [artifact] table" }
  let unknown = [
    name
    for name in keys(artifact)
    if name not in [
      "wheel_version",
      "wheel_filename",
      "wheel_sha256",
      "wheel_size",
      "bootstrap_sha256",
      "bootstrap_revision",
    ]
  ]
  fail f"unknown artifact keys: {unknown.join(", ")}" unless unknown.is_empty()
  let version = text(field(artifact, "wheel_version")) ?? ""
  fail "artifact wheel_version must be an exact version" unless rx"(?u)^\d+\.\d+\.\d+$".matches(version)
  let filename = text(field(artifact, "wheel_filename")) ?? ""
  fail "artifact wheel_filename must name a wheel" unless filename.ends_with(".whl")
  fail "artifact wheel_filename must agree with wheel_version" unless filename.starts_with(
    f"laputa_buildlib-{version}-",
  )
  let digest = text(field(artifact, "wheel_sha256")) ?? ""
  fail "artifact wheel_sha256 must be 64 lowercase hex digits" unless sha.matches(digest)
  let size = if "wheel_size" in artifact { field(artifact, "wheel_size").require(Int) ?? 0 } else { null }
  fail "artifact wheel_size must be a positive byte count when present" when size != null and size <= 0
  if "bootstrap_revision" in artifact {
    fail "artifact bootstrap_revision must be a 40-hex revision when present" unless rx"^[0-9a-f]{40}$".matches(
      text(field(artifact, "bootstrap_revision")) ?? "",
    )
  }

  let assess = table(doc, "assess")?
  for name in keys(assess) {
    guard let row = object(field(assess, name)) else { fail f"assess {name} must be an empty table" }
    fail f"assess {name} must be an empty table" unless row.is_empty()
  }

  Ok(
    {
      native,
      version,
      filename,
      digest,
      size,
      shims: digest_table(field(artifact, "bootstrap_sha256"), "artifact.bootstrap_sha256")?,
      enrolled: table(doc, "enrolled")?,
      assess,
      exempt: table(doc, "exempt")?,
      classified: [
        @toml.declared_keys(source, path: ["enrolled"]) ?? [],
        @toml.declared_keys(source, path: ["assess"]) ?? [],
        @toml.declared_keys(source, path: ["exempt"]) ?? [],
      ],
    },
  )
}

pure requirements(doc: Object) -> List[Str] {
  let project = object(field(doc, "project")) ?? {}
  var items = string_list(field(project, "dependencies"))
  let optional = object(field(project, "optional-dependencies")) ?? {}
  for {key: _, value: raw} in optional { items += string_list(raw) }
  let groups = object(field(doc, "dependency-groups")) ?? {}
  for {key: _, value: raw} in groups { items += string_list(raw) }
  items
}

pure exact(req: Str, version: Str) -> Bool {
  let head = req.split(";")[0].trim()
  let hits = requirement_name.find(head)
  return false when hits.is_empty()
  let rest = head[hits[0].end..].trim()
  rest.starts_with("==") and rest[2..].trim() == version
}

pure repair_project(source: Str, policy: Policy) -> Str? {
  guard let decoded = toml.decode(source) else { return null }
  let doc = object(decoded) ?? {}
  var output = source
  for raw in requirements(doc) {
    let core = raw.trim()
    continue unless requirement.matches(core)
    let prefix = requirement_name.find(core)[0].text
    let semicolon = core.find(";")
    let marker = if let at = semicolon { core[at..] } else { "" }
    let start = raw.find(core) ?? 0
    let new = raw[0..start] + prefix + "==" + policy.version + marker + raw[start + core.byte_len()..]
    continue when new == raw
    var replaced = false
    for quote in ["\"", "'"] {
      let before = quote + raw + quote
      if before in output {
        output = output.replace(before, with: quote + new + quote)
        replaced = true
      }
    }

    return null unless replaced
  }

  guard let repaired = toml.decode(output) else { return null }
  let doc2 = object(repaired) ?? {}
  return null unless [row for row in requirements(doc2) if requirement.matches(row.trim()) and ! exact(
    row.trim(),
    policy.version,
  )].is_empty()
  output
}

type Wheel = {matched: Bool, digests: List[Str?]}

pure wheel(raw: Any, filename: Str) -> Wheel {
  var result = Wheel(false, [])
  if let row = object(raw) {
    if let url = text(field(row, "url")) {
      if fp"{url.split("?")[0]}".name() == filename {
        let digest = text(field(row, "hash"))
        let hash = if let value = digest { if value.starts_with("sha256:") { value[7..] } else { value } } else { null }
        result = {matched: true, digests: [hash]}
      }
    }

    for {key: _, value: child} in row {
      let nested = wheel(child, filename)
      result = {matched: result.matched or nested.matched, digests: [@result.digests, @nested.digests]}
    }
  } else if let Ok(items) = raw.require(List[Any]) {
    for child in items {
      let nested = wheel(child, filename)
      result = {matched: result.matched or nested.matched, digests: [@result.digests, @nested.digests]}
    }
  }

  result
}

pure uv_approved(doc: Object, policy: Policy) -> Bool {
  let packages = field(doc, "package").require(List[Any]) ?? []
  var found = false
  for raw in packages {
    let row = object(raw) ?? {}
    if field(row, "name") is "laputa-buildlib" {
      found = true
      return false unless text(field(row, "version")) == policy.version
    }
  }

  let recorded = wheel(doc, policy.filename)
  found and recorded.matched and [value for value in recorded.digests if value != policy.digest].is_empty()
}

pure repair_uv(source: Str, policy: Policy) -> Str? {
  guard let _ = toml.decode(source) else { return null }
  var output = ""
  var package = false
  var target = false
  var version_done = false
  for part in source.split("\n") {
    let ending = if part.ends_with("\r") { "\r\n" } else { "\n" }
    let body = if part.ends_with("\r") { part[0..part.byte_len() - 1] } else { part }
    if body.starts_with("[[") {
      package = true
      target = false
      version_done = false
    } else if package and rx"^name = \x22laputa-buildlib\x22\s*$".matches(body) {
      target = true
    }

    var updated = body
    if target and ! version_done and rx"^version = \x22[^\x22]*\x22\s*$".matches(body) {
      updated = f"version = \"{policy.version}\""
      version_done = true
    } else if target and "laputa_buildlib-" in body and ".whl" in body {
      updated = rx"laputa_buildlib-[^\s\x22']*\.whl".replace(body, with: policy.filename)
      updated = rx"sha256:[0-9a-f]{64}".replace(updated, with: "sha256:" + policy.digest)
    } else if "laputa-buildlib" in body and "specifier = \"" in body {
      let hit = rx"specifier = \x22[^\x22]*\x22".find(body)
      if ! hit.is_empty() {
        updated = body[0..hit[0].start] + f"specifier = \"=={policy.version}\"" + body[hit[0].end..]
      }
    }

    output += updated + ending
  }

  if source.ends_with("\n") {
    output = output[0..output.byte_len() - 1]
  } else {
    output = output[0..output.byte_len() - 1]
  }

  return source when output == source
  guard let value = toml.decode(output) else { return null }
  if uv_approved(object(value) ?? {}, policy) { output } else { null }
}

pure basename(value: Str) -> Str { fp"{value.split("?")[0]}".name() }

pure urls(row: Object) -> List[Str] {
  let single = if let value = text(field(row, "url")) { [value] } else { [] }
  [@single, @string_list(field(row, "urls"))]
}

pure buildlib_source(row: Object) -> Bool {
  field(row, "name") in ["laputa-buildlib", "buildlib-wheel"] or basename(text(field(row, "filename")) ?? "").starts_with(
    "laputa_buildlib-",
  ) or ! [url for url in urls(row) if basename(url).starts_with("laputa_buildlib-")].is_empty()
}

pure legacy_source(row: Object) -> Bool {
  let files = [basename(text(field(row, "filename")) ?? ""), @[basename(url) for url in urls(row)]]
  field(row, "name") is "buildlib-wheel" or ! [name for name in files if name.starts_with("laputa_buildlib-") and name.ends_with(".whl")].is_empty()
}

pure display(value: Any) -> Str {
  guard value != null else { return "None" }
  if let Ok(item) = value.require(Str) { return item }
  if let Ok(item) = value.require(Bool) { return if item { "True" } else { "False" } }
  if let Ok(item) = value.require(Int) { return f"{item}" }
  if let Ok(item) = value.require(Float) { return f"{item}" }
  json.encode(value) ?? "None"
}

pure source_findings(doc: Object, repo: Str, policy: Policy, fixable: Bool) -> List[finding.Finding] {
  let inputs = field(doc, "inputs").require(List[Any]) ?? []
  let result: List[finding.Finding] = collect {
    for raw in inputs {
      guard let row = object(raw) else { continue }
      continue unless buildlib_source(row)
      let filename = text(field(row, "filename"))
      let all = [basename(url) for url in urls(row)]
      if let name = filename {
        let actual = basename(name)
        if actual != policy.filename {
          yield violation(
            repo,
            "sources.lock.json",
            f"sources.lock.json records wheel filename {actual}; policy approves {policy.filename}",
            fixable:,
          )
        }
      }

      for name in all {
        if name != policy.filename {
          yield violation(
            repo,
            "sources.lock.json",
            f"sources.lock.json records wheel URL basename {name}; policy approves {policy.filename}",
            fixable:,
          )
        }
      }

      if filename == null and all.is_empty() {
        yield violation(
          repo,
          "sources.lock.json",
          "sources.lock.json buildlib entry does not record the approved wheel filename or URL",
          fixable:,
        )
      }

      if field(row, "version") != null and ! (text(field(row, "version")) == policy.version) {
        let value = display(field(row, "version"))
        yield violation(
          repo,
          "sources.lock.json",
          f"sources.lock.json records wheel version {value}; policy approves {policy.version}",
          fixable:,
        )
      }

      let digest = text(field(row, "sha256")) ?? "missing"
      if digest != policy.digest {
        yield violation(
          repo,
          "sources.lock.json",
          f"sources.lock.json records wheel sha256 {digest}; policy approves {policy.digest}",
          fixable:,
        )
      }
    }
  }
  result
}

pure url_basename(url: Str, name: Str) -> Str {
  let parts = url.split("?")
  let prefix = parts[0]
  let segments = prefix.split("/")
  return name when segments.len() == 1
  segments[..segments.len() - 1].join("/") + "/" + name + (if parts.len() > 1 { "?" + parts[1..].join("?") } else { "" })
}

type Render = {render: Str, next: Int}

pure ordered_json(value: Any, tokens: List[Str], start: Int, level: Int) -> Render {
  let token = tokens[start]
  if token == "{" {
    let row = object(value) ?? {}
    var index = start + 1
    var seen: Set[Str] = set.from([])
    let members: List[jsonout.Member] = collect {
      while tokens[index] != "}" {
        let name = (json.decode(tokens[index]) ?? "").require(Str) ?? ""
        let nested = ordered_json(field(row, name), tokens, index + 2, level + 1)
        if name in row {
          yield {key: name, value: nested.render}
          seen = seen.add(name)
        }

        index = nested.next
        if tokens[index] == "," { index += 1 }
      }

      for name in keys(row) {
        if name not in seen { yield {key: name, value: jsonout.sorted_value(field(row, name), level + 1) ?? "null"} }
      }
    }
    return {render: jsonout.object(level, members), next: index + 1}
  }

  if token == "[" {
    let rows = value.require(List[Any]) ?? []
    var index = start + 1
    var position = 0
    let items = collect {
      while tokens[index] != "]" {
        let child = if position < rows.len() { rows[position] } else { null }
        let nested = ordered_json(child, tokens, index, level + 1)
        yield nested.render when position < rows.len()
        index = nested.next
        position += 1
        if tokens[index] == "," { index += 1 }
      }
    }
    return {render: jsonout.array(level, items), next: index + 1}
  }

  {render: jsonout.sorted_value(value, level) ?? "null", next: start + 1}
}

pure repair_sources(source: Str, repo: Str, policy: Policy, approved_url: Str?) -> Str? {
  guard let document = json.decode(source) else { return null }
  guard let doc = object(document) else { return null }
  guard let inputs = field(doc, "inputs").require(List[Any]) else { return source }
  var changed = false
  var updated: List[Any] = []
  for raw in inputs {
    guard let item = object(raw) else {
      updated += [raw]
      continue
    }
    if ! buildlib_source(item) {
      updated += [raw]
      continue
    }

    var row = item
    if field(row, "version") != null and ! (text(field(row, "version")) == policy.version) {
      row = row.set("version", policy.version)
      changed = true
    }

    if let name = text(field(row, "filename")) {
      if basename(name) != policy.filename {
        row = row.set("filename", policy.filename)
        changed = true
      }
    }

    if let url = text(field(row, "url")) {
      if basename(url) != policy.filename {
        row = row.set("url", url_basename(url, policy.filename))
        changed = true
      }
    }

    if let Ok(many) = field(row, "urls").require(List[Any]) {
      let replacement: List[Any] = collect {
        for raw_url in many {
          if let url = text(raw_url) {
            if basename(url) != policy.filename {
              yield url_basename(url, policy.filename)
              changed = true
            } else {
              yield url
            }
          } else {
            yield raw_url
          }
        }
      }
      row = row.set("urls", replacement)
    }

    if ! (text(field(row, "sha256")) == policy.digest) {
      row = row.set("sha256", policy.digest)
      changed = true
    }

    if "size" in row and ! ((field(row, "size").require(Int) ?? 0) == (policy.size ?? 0)) {
      guard let size = policy.size else { return null }
      row = row.set("size", size)
      changed = true
    }

    if field(row, "filename") == null and field(row, "url") == null and field(row, "urls").require(List[Any]) is Err(_) {
      guard let url = approved_url else { return null }
      row = row.set("url", url)
      changed = true
    }

    updated += [row]
  }

  return source unless changed
  let revised = doc.set("inputs", updated)
  return null unless source_findings(revised, repo, policy, false).is_empty()
  let tokens = [hit.text for hit in json_token.find(source)]
  ordered_json(revised, tokens, 0, 0).render + "\n"
}

proc safe(root: Path, relative: Str) -> Bool {
  var current = root
  for part in relative.split("/") {
    continue when part == "" or part == "."
    return false when part == ".."
    current = current / part
    return false when current.kind()? == "symlink"
  }

  true
}

proc read_safe(root: Path, relative: Str) -> Str? {
  return null unless safe(root, relative)
  let file = root / relative
  return null unless file.is_file() ?? false
  if let Ok(content) = file.read_text() { content } else { null }
}

proc approved_shim(policy_file: Path, name: Str, policy: Policy) -> Str? {
  let file = policy_file.parent() / "buildlib-bootstrap" / name
  let content = file.read_text() ?? { |_| return null }
  if bytes.from_text(content).sha256().hex() in (policy.shims.get(name) ?? []) { content } else { null }
}

proc wheel_url(policy_file: Path) -> Str? {
  let file = policy_file.parent() / "buildlib-bootstrap/python.lock"
  let source = file.read_text() ?? { |_| return null }
  for line in source.split("\n") {
    if line.starts_with("wheel ") {
      let words = [item.text for item in rx"(?u)\S+".find(line)]
      return words[1] when words.len() > 1
    }
  }

  null
}

proc check_pin(root: Path, repo: Str, policy: Policy) -> List[finding.Finding] {
  let file = root / "pyproject.toml"
  let expected = f"laputa-buildlib=={policy.version}"
  return [violation(repo, "pyproject.toml", f"missing pyproject.toml; enrolled consumers must pin {expected}")] unless file.kind(follow_symlinks: true)? != null
  let loaded = file.read_text()
  guard let source = loaded else { |problem| return [operational(repo, "pyproject.toml", problem.message)] }
  let decoded = toml.decode(source)
  guard let raw = decoded else { |problem| return [operational(repo, "pyproject.toml", problem.message)] }
  let entries = [row.trim() for row in requirements(object(raw) ?? {}) if requirement.matches(row.trim())]
  return [
    violation(repo, "pyproject.toml", f"missing laputa-buildlib dependency; enrolled consumers must pin {expected}"),
  ] when entries.is_empty()
  return [] when [row for row in entries if ! exact(row, policy.version)].is_empty()
  let repaired = repair_project(source, policy)
  [
    violation(
      repo,
      "pyproject.toml",
      f"laputa-buildlib must be pinned exactly as {expected}; found {entries.join(", ")}",
      fixable: repaired != null and repaired != source,
    ),
  ]
}

proc check_uv(root: Path, repo: Str, policy: Policy) -> List[finding.Finding] {
  let file = root / "uv.lock"
  return [violation(repo, "uv.lock", f"missing uv.lock; cannot verify the approved {policy.filename} sha256")] unless file.kind(follow_symlinks: true)? != null
  let loaded = file.read_text()
  guard let source = loaded else { |problem| return [operational(repo, "uv.lock", problem.message)] }
  let decoded = toml.decode(source)
  guard let raw = decoded else { |problem| return [operational(repo, "uv.lock", problem.message)] }
  let doc = object(raw) ?? {}
  let repaired = repair_uv(source, policy)
  let fixable = repaired != null and repaired != source
  var result: List[finding.Finding] = []
  for entry in field(doc, "package").require(List[Any]) ?? [] {
    let row = object(entry) ?? {}
    if field(row, "name") is "laputa-buildlib" and text(field(row, "version")) != policy.version {
      let version = display(field(row, "version"))
      result += [
        violation(
          repo,
          "uv.lock",
          f"uv.lock records laputa-buildlib version {version}; policy approves {policy.version}",
          fixable:,
        ),
      ]
    }
  }

  let recorded = wheel(doc, policy.filename)
  if ! recorded.matched {
    return [
      @result,
      violation(repo, "uv.lock", f"uv.lock does not record the approved {policy.filename} wheel", fixable:),
    ]
  }

  for value in recorded.digests {
    if value != policy.digest {
      result += [
        violation(
          repo,
          "uv.lock",
          f"uv.lock records wheel sha256 {value ?? "missing"}; policy approves {policy.digest}",
          fixable:,
        ),
      ]
    }
  }

  result
}

proc check_sources(root: Path, repo: Str, policy: Policy, policy_file: Path) -> List[finding.Finding] {
  let file = root / "sources.lock.json"
  return [operational(repo, "sources.lock.json", "sources.lock.json is a symlink and was not inspected")] when file.kind()? == "symlink"
  return [] unless file.kind(follow_symlinks: true)? != null
  let loaded = file.read_text()
  guard let source = loaded else { |problem|
    return [violation(repo, "sources.lock.json", f"sources.lock.json is not a valid JSON object: {problem.message}")]
  }
  let decoded = json.decode(source)
  guard let raw = decoded else { |problem|
    return [violation(repo, "sources.lock.json", f"sources.lock.json is not a valid JSON object: {problem.message}")]
  }
  guard let doc = object(raw) else {
    return [
      violation(repo, "sources.lock.json", "sources.lock.json is not a valid JSON object: expected a JSON object"),
    ]
  }
  let repaired = repair_sources(source, repo, policy, wheel_url(policy_file))
  source_findings(doc, repo, policy, repaired != null and repaired != source)
}

proc reject_legacy(root: Path, repo: Str, native: Native) -> List[finding.Finding] {
  var result: List[finding.Finding] = []
  let confined = fs.open_root(root)?
  for selected in [Project, Lock, Sources] {
    let name = legacy_file_name(selected)
    let relative: RelPath = fp"{name}".require()?
    continue unless confined.exists(relative, follow_symlinks: false)?
    let data = confined.read_regular(relative, max_bytes: 16777216) ?? { result += [operational(repo, name, .message)]; continue }
    let source = data.data.utf8() ?? { result += [operational(repo, name, .message)]; continue }
    let decoded = if selected == .Sources { json.decode(source) } else { toml.decode(source) }
    guard let raw = decoded else { |problem|
      result += [operational(repo, name, problem.message)]
      continue
    }
    guard let doc = object(raw) else {
      result += [operational(repo, name, f"{name} must be an object")]
      continue
    }
    let found = if selected == .Project {
      ! [item for item in requirements(doc) if requirement.matches(item.trim())].is_empty()
    } else if selected == .Lock {
      ! [item for item in (field(doc, "package").require(List[Any]) ?? []) if field(object(item) ?? {}, "name") is "laputa-buildlib"].is_empty()
    } else {
      ! [item for item in (field(doc, "inputs").require(List[Any]) ?? []) if legacy_source(object(item) ?? {})].is_empty()
    }
    if found { result += [violation(repo, name, f"{name} retains the legacy Python Buildlib wheel in a native tasks consumer")] }
    if selected == .Sources {
      for item in field(doc, "inputs").require(List[Any]) ?? [] {
        let row = object(item) ?? {}
        let files = [basename(text(field(row, "filename")) ?? ""), @[basename(url) for url in urls(row)]]
        if ! legacy_source(row) and (field(row, "name") in ["laputa-buildlib", "buildlib-xsh"] or native.archive in files) and (native.archive not in files or text(field(row, "sha256")) != native.sha256 or field(row, "size") != native.size) {
          result += [violation(repo, name, f"{name} native Buildlib archive must match the approved sha256 and size")]
        }
      }
    }
  }
  result
}

pure bootstrap_directory(row: Object) -> Str {
  if "bootstrap_directory" in row { text(field(row, "bootstrap_directory")) ?? "" } else { "bootstrap" }
}

pure vendored_names(row: Object) -> List[Str] { if field(row, "tasks") is true { task_files } else { shims } }

proc bootstrap(
  root: Path,
  repo: Str,
  directory: Str,
  files: List[Str],
  required: Bool,
  local: Map[List[Str]],
  policy: Policy,
  policy_file: Path,
) -> List[finding.Finding] {
  var result: List[finding.Finding] = []
  for name in files {
    let relative = f"{directory}/{name}"
    if ! safe(root, relative) {
      result += [operational(repo, relative, f"{relative} is a symlink and was not inspected")]
      continue
    }

    let file = root / relative
    let vendored = approved_shim(policy_file, name, policy)
    if file.kind(follow_symlinks: true)? == null {
      if required {
        result += [violation(repo, relative, f"missing bootstrap shim {relative}", fixable: vendored != null)]
      }

      continue
    }

    let loaded = file.read_bytes()
    guard let content = loaded else { |problem|
      result += [operational(repo, relative, problem.message)]
      continue
    }
    let digest = content.sha256().hex()
    if digest not in (policy.shims.get(name) ?? []) and digest not in (local.get(name) ?? []) {
      result += [
        violation(
          repo,
          relative,
          f"{relative} sha256 {digest} is not an approved identity or declared local difference",
          fixable: vendored != null,
        ),
      ]
    }
  }

  result
}

proc enrolled(root: Path, repo: Str, raw: Any, policy: Policy, policy_file: Path) -> List[finding.Finding] {
  guard let row = object(raw) else { return [violation(repo, policy_name, f"enrolled {repo} must be a table")] }
  var result: List[finding.Finding] = []
  let unknown = [
    name
    for name in keys(row)
    if name not in ["entrypoints", "bootstrap", "bootstrap_directory", "bootstrap_sha256", "tasks"]
  ]
  if ! unknown.is_empty() {
    result += [violation(repo, policy_name, f"enrolled {repo} has unknown keys: {unknown.join(", ")}")]
  }

  let paths = field(row, "entrypoints").require(List[Str])
  var entrypoints = []
  if let Ok(items) = paths {
    if ! items.is_empty() and [item for item in items if item.trim() == ""].is_empty() {
      entrypoints = [item.trim() for item in items]
    }
  }

  if entrypoints.is_empty() {
    result += [
      violation(repo, policy_name, f"enrolled {repo} needs a non-empty entrypoints list of repository-relative paths"),
    ]
  }

  let tasks = field(row, "tasks") is true
  if "tasks" in row and (! tasks or "bootstrap" in row) {
    result += [violation(repo, policy_name, f"enrolled {repo} must declare either tasks = true or bootstrap, not both")]
  }

  let boot = field(row, "bootstrap").require(Bool)
  if ! tasks and boot is Err(_) {
    result += [violation(repo, policy_name, f"enrolled {repo} must declare bootstrap = true or false")]
  }

  let local_result = digest_table(field(row, "bootstrap_sha256"), f"enrolled {repo}.bootstrap_sha256")
  let local = if let Ok(value) = local_result { value } else { {} }
  if let Err(problem) = local_result { result += [violation(repo, policy_name, problem.message)] }
  let required = tasks or (boot ?? false)
  if ! tasks and (! required or (root / "pyproject.toml").kind(follow_symlinks: true)? != null) {
    result += check_pin(root, repo, policy)
    result += check_uv(root, repo, policy)
  }

  let directory = bootstrap_directory(row)
  let outside = [part for part in directory.split("/") if part in ["", ".", ".."]]
  if ! outside.is_empty() {
    return [
      @result,
      violation(repo, policy_name, f"enrolled {repo} bootstrap_directory must be a repository-relative path"),
    ]
  }

  if tasks { result += reject_legacy(root, repo, policy.native) } else { result += check_sources(root, repo, policy, policy_file) }
  result += bootstrap(root, repo, directory, vendored_names(row), required, local, policy, policy_file)
  for entry in entrypoints {
    if entry.starts_with("/") or ".." in entry.split("/") {
      result += [
        violation(repo, policy_name, f"enrolled entrypoint {ownedpolicy.repr(entry)} must be repository-relative"),
      ]
      continue
    }

    let file = root / entry
    if ! safe(root, entry) {
      result += [violation(repo, entry, f"declared entrypoint {entry} must not traverse a symlink")]
    } else if file.kind(follow_symlinks: true)? == null {
      result += [violation(repo, entry, f"declared entrypoint {entry} does not exist")]
    } else if file.kind()? != "file" {
      result += [violation(repo, entry, f"declared entrypoint {entry} is not a regular file")]
    }
  }

  result
}

proc workflow_data(root: Path, repo: Str) -> Result[WorkflowData, Error] {
  return Ok({items: [], problems: []}) unless (root / ".github/tools.lock.json").kind()? == "file"
  let files = workflows.files(root, repo, rule, false)?
  var problems = files.problems
  let items: List[Workflow] = collect {
    for file in files.paths {
      let source_result = (root / file).read_text()
      guard let source = source_result else { |problem|
        problems += [operational(repo, file, f"cannot inspect workflow: {problem.message}")]
        continue
      }
      let discovered = action_uses.discover(source, true)
      guard let uses = discovered else { |problem|
        problems += [operational(repo, file, f"cannot inspect workflow: {problem.message}")]
        continue
      }
      let selected = [item for item in uses if item.reference != null and item.reference.name.lower() in names]
      yield {file, source, uses: selected} unless selected.is_empty()
    }
  }
  Ok({items, problems})
}

proc setup_findings(root: Path, repo: Str, policy_file: Path, items: List[Workflow]) -> List[finding.Finding] {
  let loaded = action_lock.read(root, policy_file.parent() / "actions.toml")
  guard let pins = loaded else { |problem| return [operational(repo, "fleet/policy/actions.toml", problem.message)] }
  let result: List[finding.Finding] = collect {
    for item in items {
      for usage in item.uses {
        guard let reference = usage.reference else { continue }
        guard let issue = action_lock.issue(pins, reference, item.file) else { continue }
        let row = violation(
          repo,
          item.file,
          issue.message,
          fixable: usage.rewritable and action_lock.action_name(reference) in pins.pins,
        )
        yield {...row, line: usage.line, code: issue.kind}
      }
    }
  }
  result
}

proc exempt(repo: Str, raw: Any) -> List[finding.Finding] {
  guard let row = object(raw) else {
    return [violation(repo, policy_name, f"exempt {repo} must be a table with reason and reassess")]
  }
  var result: List[finding.Finding] = []
  let unknown = [name for name in keys(row) if name not in ["reason", "reassess"]]
  if ! unknown.is_empty() {
    result += [violation(repo, policy_name, f"exempt {repo} has unknown keys: {unknown.join(", ")}")]
  }

  if (text(field(row, "reason")) ?? "").trim() == "" {
    result += [violation(repo, policy_name, f"exempt {repo} needs a non-empty reason")]
  }

  let condition = (text(field(row, "reassess")) ?? "").trim()
  if condition == "" {
    return [@result, violation(repo, policy_name, f"exempt {repo} needs a non-empty reassessment condition")]
  }

  if rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}$".matches(condition) {
    let pieces = condition.split("-")
    let date = time.from_calendar(pieces[0] as Int, pieces[1] as Int, pieces[2] as Int, utc: true)
    if let Err(_) = date {
      result += [
        violation(repo, policy_name, f"exempt {repo} reassess {ownedpolicy.repr(condition)} is not a valid date"),
      ]
    } else if condition < (time.format_ms(time.now(), "%Y-%m-%d") ?? "") {
      result += [
        violation(repo, policy_name, f"exempt {repo} expired on {condition}; reassess it against current conditions"),
      ]
    }
  }

  result
}

pure folded(value: Str) -> Str { casefold.fold(value) }

## Check buildlib policy, source pins, bootstrap identities and owned workflows.
export proc check(
  root: Path,
  repository: Str,
  policy_file: Path,
  catalog_repositories: List[Str],
) [fs, process, env, time, error] -> Result[List[finding.Finding], Error] {
  let loaded = load(policy_file)
  guard let policy = loaded else { |problem| return Ok([operational(repository, policy_name, problem.message)]) }
  var result: List[finding.Finding] = []
  let catalog = catalog_repositories |> sort-by(folded) |> collect()
  if ! catalog.is_empty() and repository == catalog[0] {
    var seen: Set[Str] = set.from([])
    for name in policy.classified {
      continue when name in seen
      seen = seen.add(name)
      if name not in catalog {
        let target = if name.split("/").len() == 2 { name } else { repository }
        result += [
          violation(
            target,
            policy_name,
            f"buildlib policy classifies {name}, which is not an active catalog repository",
          ),
        ]
      }
    }
  }

  var classes = [
    name
    for name in ["enrolled", "assess", "exempt"]
    if repository in (if name == "enrolled" { policy.enrolled } else if name == "assess" { policy.assess } else { policy.exempt })
  ]
  let data = workflow_data(root, repository)?
  if "enrolled" not in classes { result += data.problems }
  var adopted = false
  for item in data.items {
    for usage in item.uses { if (usage.reference?.name?.lower() ?? "") == setup { adopted = true } }
  }

  if "exempt" in classes and ("enrolled" in classes or adopted) {
    let basis = if "enrolled" in classes { "enrolled" } else { "adopted through buildlib owned tools" }
    result += [
      violation(
        repository,
        policy_name,
        f"stale exempt.{repository} entry: the repository is {basis}; delete [exempt.\"{repository}\"] from {policy_name}",
      ),
    ]
    classes = [name for name in classes if name != "exempt"]
  }

  if classes.len() > 1 {
    return Ok(
      [
        @result,
        violation(
          repository,
          policy_name,
          f"{repository} is classified more than once in the buildlib policy: {classes.join(", ")}",
        ),
      ],
    )
  }

  if "enrolled" in classes {
    result += enrolled(root, repository, field(policy.enrolled, repository), policy, policy_file)
  } else if adopted {
    result += setup_findings(root, repository, policy_file, data.items)
  } else if "exempt" in classes {
    result += exempt(repository, field(policy.exempt, repository))
  } else {
    let message = if "assess" in classes {
      "buildlib assessment pending: repository is eligible but not yet enrolled; no blocking check"
    } else {
      "unclassified buildlib disposition; add this repository to fleet/policy/buildlib.toml as enrolled, assess, or exempt"
    }
    let item = violation(repository, policy_name, message)
    result += [{...item, severity: "info"}]
  }

  Ok(result)
}

## Plan conservative repairs using the policy-approved bytes and workflow pins.
export proc plan(
  root: Path,
  repository: Str,
  policy_file: Path,
) [fs, process, env, error] -> Result[Map[Str, Str], Error] {
  guard let policy = load(policy_file) else { return Ok({}) }
  guard let entry = object(field(policy.enrolled, repository)) else {
    let data = workflow_data(root, repository)?
    return Ok({}) when data.items.is_empty()
    let pins = action_lock.read(root, policy_file.parent() / "actions.toml")?
    var changes: Map[Str] = {}
    for item in data.items {
      var needs = false
      for usage in item.uses {
        if let reference = usage.reference {
          if usage.rewritable and action_lock.issue(pins, reference, item.file) != null { needs = true }
        }
      }

      if needs {
        changes = changes.set(item.file, action_uses.rewrite(item.source, true, pins.pins, set.from(names))?.source)
      }
    }

    return workflow_plan.lock(root, changes)
  }
  var changes: Map[Str] = {}
  let tasks = field(entry, "tasks") is true
  let required = tasks or field(entry, "bootstrap") is true
  if ! tasks and (! required or ((root / "pyproject.toml").exists() ?? false)) {
    if let source = read_safe(root, "pyproject.toml") {
      if let repaired = repair_project(source, policy) {
        if repaired != source { changes = changes.set("pyproject.toml", repaired) }
      }
    }

    if let source = read_safe(root, "uv.lock") {
      if let repaired = repair_uv(source, policy) {
        if repaired != source { changes = changes.set("uv.lock", repaired) }
      }
    }
  }

  if ! tasks {
    if let source = read_safe(root, "sources.lock.json") {
      if let repaired = repair_sources(source, repository, policy, wheel_url(policy_file)) {
        if repaired != source { changes = changes.set("sources.lock.json", repaired) }
      }
    }
  }

  let local = digest_table(field(entry, "bootstrap_sha256"), "enrolled bootstrap_sha256") ?? {}
  for name in vendored_names(entry) {
    let relative = f"{bootstrap_directory(entry)}/{name}"
    continue unless safe(root, relative)
    guard let vendored = approved_shim(policy_file, name, policy) else { continue }
    let file = root / relative
    if ! (file.exists() ?? false) {
      if required { changes = changes.set(relative, vendored) }
      continue
    }

    guard let content = file.read_bytes() else { continue }
    let digest = content.sha256().hex()
    if digest not in (policy.shims.get(name) ?? []) and digest not in (local.get(name) ?? []) {
      changes = changes.set(relative, vendored)
    }
  }

  Ok(changes)
}
