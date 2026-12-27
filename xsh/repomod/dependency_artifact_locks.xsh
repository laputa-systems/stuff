##! Extract pinned artifacts from fleet tool and source locks.
use dependency_model as model
use diagnostic
use fleet.intent

type Object = Map[Str, Any]

type Locked = {url: Str, role: Str, version: Str?, sha256: Str?, target: Str?, product: Str?, locator: Str}

type Parsed = {items: List[Locked], issues: List[model.Issue]}

type Release = {repository: Str, tag: Str, asset: Str}

type Pair = {component: model.Component, instance: model.Instance}

## Recognize the supported structured and line-oriented lock formats.
export pure matches(path: Str) -> Bool {
  path.split("/")[-1] in ["tools.lock.json", "sources.lock.json", "python.lock", "setup-dev.lock"]
}

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure items(raw: Any) -> List[Any] { raw.require(List[Any]) ?? [] }

pure string_value(raw: Any) -> Str? {
  guard let value = raw.require(Str) else { return null }
  if value == "" { null } else { value }
}

pure sha(value: Str?) -> Str? {
  guard let content = value else { return null }
  if rx"^[0-9a-f]{64}$".matches(content) { content } else { null }
}

pure issue(path: Str, message: Str, locator: Str? = null, kind = "parse_error") -> model.Issue {
  model.issue(kind, message, path:, locator:)
}

pure tools_lock(path: Str, doc: Object) -> Parsed {
  guard let tools = field(doc, "tools").require(Object) else {
    return Parsed(items: [], issues: [issue(path, "tools.lock.json has no tools table")])
  }
  var result: List[Locked] = []
  var issues: List[model.Issue] = []
  for entry in tools {
    let locator = f"tools.{entry.key}"
    let tool = object(entry.value)
    let repository = string_value(field(tool, "repository"))
    let tag = string_value(field(tool, "tag"))
    let assets = field(tool, "assets").require(Object)
    if repository == null or ! ("/" in repository) or tag == null or assets is Err(_) {
      issues += [issue(path, "tool entry needs repository, tag and assets", locator:)]
      continue
    }

    let product = string_value(field(tool, "product")) ?? entry.key
    let version = string_value(field(tool, "version")) ?? tag
    for asset_entry in assets? {
      let asset = object(asset_entry.value)
      let name = string_value(field(asset, "name"))
      let digest = sha(string_value(field(asset, "sha256")))
      let position = f"{locator}.assets.{asset_entry.key}"
      if name == null or digest == null {
        issues += [issue(path, "asset needs a name and sha256", locator: position)]
        continue
      }

      result += [
        Locked(
          url: f"https://github.com/{repository}/releases/download/{tag}/{name}",
          role: "tool",
          version:,
          sha256: digest,
          target: asset_entry.key,
          product:,
          locator: position,
        ),
      ]
    }
  }

  Parsed(items: result, issues:)
}

pure sources_lock(path: Str, doc: Object) -> Parsed {
  guard let entries = field(doc, "inputs").require(List[Any]) else {
    if doc.get("inputs") is Err(_) and (field(doc, "schema_version").require(Int) ?? 0) > 0 and field(doc, "upstream") is Object {
      return Parsed(items: [], issues: [issue(path, "sources.lock.json uses a foreign lock format", kind: "unsupported_format")])
    }
    return Parsed(items: [], issues: [issue(path, "sources.lock.json has no inputs list")])
  }
  var result: List[Locked] = []
  var issues: List[model.Issue] = []
  for index, raw in entries {
    let locator = f"inputs[{index}]"
    let entry = object(raw)
    let name = string_value(field(entry, "name"))
    let choices = items(field(entry, "urls"))
    let urls = if choices.is_empty() { [field(entry, "url")] } else { choices }
    var url = null
    for candidate in urls {
      if let value = string_value(candidate) {
        if value.starts_with("https://") {
          url = value
          break
        }
      }
    }

    if let image = string_value(field(entry, "image")) { url = "oci://" + image }
    if name == null or url == null {
      issues += [issue(path, "input needs a name and an https URL or image", locator:)]
      continue
    }

    result += [
      Locked(
        url:,
        role: string_value(field(entry, "role")) ?? "source",
        version: string_value(field(entry, "version")),
        sha256: sha(string_value(field(entry, "sha256"))),
        target: string_value(field(entry, "target")),
        product: string_value(field(entry, "tool")),
        locator:,
      ),
    ]
  }

  let darwin = object(field(doc, "darwin_tools"))
  for entry in darwin {
    let tool = object(entry.value)
    let locator = f"darwin_tools.{entry.key}"
    guard let url = string_value(field(tool, "url")) else {
      issues += [issue(path, "darwin tool needs a URL", locator:)]
      continue
    }
    result += [
      Locked(
        url:,
        role: "build-tool",
        version: null,
        sha256: sha(string_value(field(tool, "sha256"))),
        target: "aarch64-apple-darwin",
        product: entry.key,
        locator:,
      ),
    ]
  }

  Parsed(items: result, issues:)
}

pure splitlines(text: Str) -> List[Str] {
  rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(text, with: "\n").split("\n")
}

pure words(text: Str) -> List[Str] {
  [word for word in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") if word != ""]
}

pure line_lock(path: Str, text: Str) -> Parsed {
  var result: List[Locked] = []
  var issues: List[model.Issue] = []
  let role = if path.split("/")[-1] == "python.lock" { "bootstrap-oracle" } else { "dev-tool" }
  for index, raw in splitlines(text) {
    let fields = words(raw)
    continue when fields.is_empty() or fields[0].starts_with("#")
    let locator = f"L{index + 1}"
    continue when fields.len() == 2 and fields[0] in ["release", "uv_version"]
    if fields.len() == 3 and fields[0] == "wheel" {
      result += [
        Locked(
          url: fields[1],
          role: "library",
          version: null,
          sha256: sha(fields[2]),
          target: null,
          product: null,
          locator:,
        ),
      ]
    } else if fields.len() == 5 and fields[2].starts_with("https://") {
      result += [
        Locked(
          url: fields[2],
          role:,
          version: null,
          sha256: sha(fields[4]),
          target: fields[1],
          product: fields[0],
          locator:,
        ),
      ]
    } else {
      issues += [issue(path, "unrecognized lock line", locator:, kind: "unsupported_format")]
    }
  }

  Parsed(items: result, issues:)
}

pure parse(path: Str, source: Str) -> Parsed {
  let name = path.split("/")[-1]
  return line_lock(path, source) when name not in ["tools.lock.json", "sources.lock.json"]
  let attempt = json.decode(source)
  guard let decoded = attempt else { |problem|
    var line = "L1"
    match problem {
      CodecError.Syntax {line: found, ..} => if found != null { line = f"L{found}" }
      CodecError.DuplicateKey {line: found, ..} => if found != null { line = f"L{found}" }
      else => {}
    }

    return Parsed(items: [], issues: [issue(path, f"invalid JSON: {problem.message}", locator: line)])
  }
  guard let doc = decoded.require(Object) else {
    return Parsed(items: [], issues: [issue(path, "lock document must be an object")])
  }
  if name == "tools.lock.json" { tools_lock(path, doc) } else { sources_lock(path, doc) }
}

# Python unquote replaces malformed decoded UTF-8 while preserving invalid escapes.
pure unquote(value: Str) -> Str {
  if let Ok(decoded) = value.percent_decode() { return decoded }
  var i = 0
  let digits = "0123456789abcdef"
  let data: List[Int] = collect {
    while i < value.count_chars() {
      if value[i..i + 1] == "%" and i + 2 < value.count_chars() {
        let first = digits.find(value[i + 1..i + 2].lower())
        let second = digits.find(value[i + 2..i + 3].lower())
        if first != null and second != null {
          yield first * 16 + second
          i += 3
          continue
        }
      }

      let raw = bytes.from_text(value[i..i + 1])
      for pos in range(raw.len()) { yield raw.byte_at(pos) ?? 0 }
      i += 1
    }
  }
  diagnostic.lossy(bytes.from_ints(data) ?? b"")
}

pure release_reference(url: Str) -> Release? {
  let pattern = rx"^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/releases/download/([^/]+)/([^/?#]+)$"
  return null unless pattern.matches(url)
  let found = pattern.captures(url)
  Release(repository: found[1] + "/" + found[2], tag: unquote(found[3]), asset: unquote(found[4]))
}

pure asset_product(url: Str) -> Str? {
  guard let release = release_reference(url) else { return null }
  let result = collect {
    for piece in release.asset.split("-") {
      break when piece == "" or rx"(?u)^\d".matches(piece)
      var stop = false
      for target in ["aarch64", "x86_64", "arm64", "amd64", "x64", "universal", "darwin", "linux", "macos"] {
        if piece.starts_with(target) {
          stop = true
          break
        }
      }

      break when stop
      yield piece
    }
  }
  if result.is_empty() { null } else { result.join("-") }
}

pure context(item: Locked) -> Str {
  var parts = ["role=" + item.role]
  let name = if item.product == null { asset_product(item.url) } else { item.product }
  if name != null { parts += ["product=" + name] }
  if let target = item.target { parts += ["target=" + target] }
  parts.join(";")
}

pure qualifiers(item: Locked, url: Str?) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  if let value = url { result = result.set("download_url", value) }
  if let digest = item.sha256 { result = result.set("checksum", "sha256:" + digest) }
  result
}

pure scope(role: Str) -> Str {
  if role in ["source", "build-source", "bootstrap-oracle", "library"] {
    "build"
  } else if role in ["tool", "toolchain", "build-tool", "sdk"] {
    "toolchain"
  } else if role in ["builder", "rootfs"] {
    "image"
  } else if role in ["executor", "runtime"] {
    "runtime"
  } else if role == "dev-tool" {
    "dev"
  } else if role == "check" {
    "test"
  } else if role == "reference" {
    "optional"
  } else {
    "build"
  }
}

pure url_path(target: Str) -> Str {
  var path_value = target
  let scheme = rx"^[A-Za-z][A-Za-z0-9+.-]*:".find(path_value)
  if ! scheme.is_empty() { path_value = path_value[scheme[0].text.count_chars()..] }
  if path_value.starts_with("//") {
    let tail = path_value[2..]
    if let slash = tail.find("/") { return tail[slash..] }
    return ""
  }

  path_value
}

pure instance(item: Locked, vendored: Bool) -> Result[Pair, Error] {
  let source = if vendored { "vendored" } else { "url" }
  let ctx = context(item)
  if item.url.starts_with("oci://") {
    let reference = item.url[6..]
    let at = reference.find("@")
    let image = if at == null { reference } else { reference[..at] }
    let digest = if at == null { "" } else { reference[at + 1..] }
    let last = image.split("/")[-1]
    let name = if ":" in last { image[..image.count_chars() - last.split(":")[-1].count_chars() - 1] } else { image }
    let component = model.purl("docker", name)?
    let version = if digest == "" { null } else { digest }
    let purl = model.purl("docker", name, version, qualifiers: qualifiers(item, null))?
    return Ok(
      Pair(
        component: model.Component(purl: component, ecosystem: "docker", name:, display_name: name),
        instance: model.instance(
          purl + "#" + item.role,
          purl,
          component,
          if version == null {
            item.version
          } else {
            version
          },
          "image",
          context: ctx,
        ),
      ),
    )
  }

  let target = model.redact_url(item.url, drop_query_and_fragment: true)
  let filename = rx"/+$".replace(url_path(target), with: "").split("/")[-1]
  let name = if filename == "" { "artifact" } else { filename }
  let wheel = rx"^([A-Za-z0-9_.]+)-([^-]+)-[^-]+-[^-]+-[^-]+\.whl$"
  if wheel.matches(name) {
    let matched = wheel.captures(name)
    let normalized = matched[1].replace("_", with: "-").lower()
    let version = matched[2]
    let component = model.purl("pypi", normalized)?
    let purl = model.purl("pypi", normalized, version, qualifiers: qualifiers(item, target))?
    return Ok(
      Pair(
        component: model.Component(purl: component, ecosystem: "pypi", name: normalized, display_name: normalized),
        instance: model.instance(purl + "#" + item.role, purl, component, version, source, context: ctx),
      ),
    )
  }

  let release = release_reference(target)
  let component = model.purl("artifact", name)?
  let purl = model.purl("artifact", name, qualifiers: qualifiers(item, target))?
  let version = if item.version != null { item.version } else if release != null { release.tag } else { null }
  let repository = if release == null { null } else { "https://github.com/" + release.repository }
  let revision = if release != null and rx"^release-[0-9a-f]{40}$".matches(release.tag) {
    release.tag[8..]
  } else {
    null
  }
  Ok(
    Pair(
      component: model.Component(purl: component, ecosystem: "artifact", name:, display_name: name),
      instance: model.instance(
        purl + "#" + item.role,
        purl,
        component,
        version,
        source,
        context: ctx,
        repository_url: repository,
        commit: revision,
      ),
    ),
  )
}

## Extract inventory edges and parse issues from supported artifact locks.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  var projects: List[model.Project] = []
  var components: List[model.Component] = []
  var instances: List[model.Instance] = []
  var edges: List[model.Edge] = []
  var issues: List[model.Issue] = []
  var component_keys: Set[Str] = set.from([])
  var instance_keys: Set[Str] = set.from([])
  for input in inputs {
    let parsed = parse(input.path, input.text)
    issues += parsed.issues
    continue when parsed.items.is_empty()
    let parts = input.path.split("/")
    let directory = if parts.len() == 1 { "." } else { parts[..parts.len() - 1].join("/") }
    let project = model.project_key(directory, "generic")
    if [prior for prior in projects if prior.id == project].is_empty() {
      projects += [model.Project(id: project, ecosystem: "generic", directory:)]
    }

    for item in parsed.items {
      let pair = instance(item, input.vendored)?
      if pair.component.purl not in component_keys {
        component_keys = component_keys.add(pair.component.purl)
        components += [pair.component]
      }

      if pair.instance.id not in instance_keys {
        instance_keys = instance_keys.add(pair.instance.id)
        instances += [pair.instance]
      }

      let role_scope = scope(item.role)
      let condition = if item.target == null { null } else { f"target == {item.target}" }
      edges += [
        model.Edge(
          from_id: project,
          to_id: pair.instance.id,
          relation: "direct",
          scope: role_scope,
          optional: role_scope == "optional",
          constraint: null,
          resolved_version: item.version,
          condition:,
          source_kind: pair.instance.source_kind,
          resolution: if item.sha256 == null {
            "declared_only"
          } else {
            "resolved"
          },
          evidence: [
            model.Evidence(path: input.path, locator: item.locator),
          ],
        ),
      ]
    }
  }

  Ok(model.AdapterResult(projects:, components:, instances:, edges:, issues:))
}
