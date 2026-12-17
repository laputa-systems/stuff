##! Repository-specific musl adapter validation and workflow edits.
use alpine_repository as alpine
use casefold
use finding
use fleet.intent
use musl_docker as docker
use musl_policy as policy
use ownedpolicy

type Object = intent.Object

const id = "linux-musl-toolchain"
const cdn = "https://dl-cdn.alpinelinux.org/alpine"
const arches = ["x86_64", "aarch64"]

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure obj(value: Any) -> Object { value.require(Object) ?? {} }

pure strings(value: Any) -> List[Str] {
  let entries = value.require(List[Any]) ?? []
  collect { for item in entries { if let Ok(text) = item.require(Str) { yield text } } }
}

pure display(value: Any) -> Str {
  guard value != null else { return "None" }
  return "True" when value is true
  return "False" when value is false
  if let Ok(text) = value.require(Str) { return text }
  json.encode(value) ?? "None"
}

pure failure(
  repository: Str,
  file: Str?,
  message: Str,
  line: Int? = null,
  fixable = false,
  severity = "error",
  kind = "violation",
) -> finding.Finding {
  finding.Finding(repository:, rule: id, file:, message:, severity:, fixable:, kind:, line:, column: null, code: null)
}

pure package_version(channel: policy.Channel, arch: Str, name: Str) -> Str? {
  let row = channel.packages.get(arch) ?? {}
  if let Ok(value) = row.get(name) { value } else { null }
}

# Parse an adapter JSON object; operational errors are represented as findings.
type ObjectRead = {document: Object?, problem: Str?}

proc read_object(file: Path) -> ObjectRead {
  guard let text = file.read_text() else { |error|
    let quoted = ownedpolicy.repr(f"{file}")
    let message = if error is NotFound {
      f"[Errno 2] No such file or directory: {quoted}"
    } else if error is PermissionDenied {
      f"[Errno 13] Permission denied: {quoted}"
    } else {
      error.message
    }
    return ObjectRead(document: null, problem: message)
  }
  guard let value = codec.decode("json", text) else { |error|
    return ObjectRead(document: null, problem: error.message)
  }
  guard let document = value.require(Object) else {
    return ObjectRead(document: null, problem: "top-level value must be an object")
  }
  ObjectRead(document:, problem: null)
}

type SourceRead = {source: Str?, problem: finding.Finding?}

proc read_adapter(root: Path, relative: Str, repository: Str) -> SourceRead {
  let file = root / relative
  if (file.is_symlink() ?? false) or ! (file.is_file() ?? false) {
    return SourceRead(
      source: null,
      problem: failure(repository, relative, "adapter file is missing or not a regular file", kind: "operational"),
    )
  }

  guard let source = file.read_text() else { |error|
    return SourceRead(
      source: null,
      problem: failure(repository, relative, f"cannot read adapter file: {error.message}", kind: "operational"),
    )
  }
  SourceRead(source:, problem: null)
}

# Verify Python bootstrap image and per-architecture closure pins.
pure python_findings(
  repository: Str,
  path: Str,
  lock: policy.Lock,
  channel: policy.Channel,
  document: Object,
) -> List[finding.Finding] {
  guard let linux = field(document, "linux_toolchain").require(Object) else {
    return [failure(repository, path, "bootstrap lock has no linux_toolchain table")]
  }
  var rows: List[finding.Finding] = []
  let release = field(linux, "release")
  if release != channel.release {
    rows += [
      failure(
        repository,
        path,
        f"linux toolchain release {display(release)} is not approved {channel.release}; run the repository's bootstrap refresh",
      ),
    ]
  }

  let digest = field(linux, "image_index_digest")
  if let image = lock.alpine_image {
    if digest == channel.index_digest { rows += [docker.stock_finding(repository, image, path, channel.image, null)] }
  }

  if digest != channel.index_digest {
    rows += [
      failure(repository, path, "linux toolchain index digest is not approved; run the repository's bootstrap refresh"),
    ]
  }

  let images = obj(field(linux, "images"))
  for arch in ["amd64", "arm64"] {
    let digest_value = field(obj(field(images, arch)), "digest")
    if digest_value != (channel.manifests.get(arch) ?? "") {
      rows += [
        failure(repository, path, f"linux {arch} image digest is not approved; run the repository's bootstrap refresh"),
      ]
    }
  }

  let closure = obj(field(linux, "apk_closure"))
  for arch in arches {
    let entries = field(closure, arch).require(List[Any]) ?? []
    var versions: Map[Str, Any] = {}
    for entry in entries {
      if let Ok(item) = entry.require(Object) {
        if let Ok(name) = field(item, "name").require(Str) { versions = versions.set(name, field(item, "version")) }
      }
    }

    let expected = package_version(channel, arch, "musl") ?? ""
    for name in ["musl", "musl-dev"] {
      if (versions.get(name) ?? null) != expected {
        rows += [
          failure(repository, path, f"{arch} closure {name} must be {expected}; run the repository's bootstrap refresh"),
        ]
      }
    }
  }

  rows
}

pure cmake_bootstrap(
  repository: Str,
  path: Str,
  lock: policy.Lock,
  channel: policy.Channel,
  document: Object,
) -> List[finding.Finding] {
  guard let base = field(document, "alpine").require(Object) else {
    return [failure(repository, path, "bootstrap lock has no alpine object")]
  }
  var expected: Map[Str, Str] = {alpine: channel.index_digest}
  if let image = lock.alpine_image { expected = expected.set(image.reference, image.digest) }
  let reference = (base.get("image") ?? "alpine").require(Str) ?? ""
  if reference not in expected or field(base, "release") != channel.release or field(base, "image_index_digest") != (expected.get(
    reference,
  ) ?? "") {
    return [failure(repository, path, "bootstrap lock must pin the approved stable Alpine image")]
  }

  guard let repositories = field(base, "repositories").require(Object) else {
    return [failure(repository, path, "bootstrap lock must record Alpine repositories and targets")]
  }
  guard let targets = field(document, "targets").require(Object) else {
    return [failure(repository, path, "bootstrap lock must record Alpine repositories and targets")]
  }
  let main = f"{cdn}/v{channel.branch}/main"
  let community = f"{cdn}/v{channel.branch}/community"
  var rows: List[finding.Finding] = []
  for arch in arches {
    let target = f"{arch}-unknown-linux-musl"
    let declared = field(repositories, target)
    let both = declared == [main, community]
    if declared != [main] and ! both { rows += [failure(repository, path, f"{target} must use {main}")] }
    let allowed = if both { [main, community] } else { [main] }
    let section = obj(field(targets, target))
    guard let packages = field(section, "packages").require(List[Any]) else {
      rows += [failure(repository, path, f"{target} must lock its APK packages")]
      continue
    }
    if packages.is_empty() {
      rows += [failure(repository, path, f"{target} must lock its APK packages")]
      continue
    }

    var versions: Map[Str, Str] = {}
    for item in packages {
      guard let entry = item.require(Object) else {
        rows += [failure(repository, path, f"{target} has an invalid APK entry")]
        continue
      }
      let name = field(entry, "name").require(Str) ?? ""
      let version = field(entry, "version").require(Str) ?? ""
      let digest = field(entry, "sha256").require(Str) ?? ""
      let size = field(entry, "size").require(Int) ?? 0
      if ! rx"^[a-z0-9_+.-]+$".matches(name) or ! rx"^[a-zA-Z0-9_+.-]+$".matches(version) or ! rx"^[0-9a-f]{64}$".matches(
        digest,
      ) or size <= 0 {
        rows += [failure(repository, path, f"{target} has an APK without a valid version, SHA-256 or size")]
        continue
      }

      let approved = [f"{base_url}/{arch}/{name}-{version}.apk" for base_url in allowed]
      if field(entry, "url") not in approved {
        rows += [failure(repository, path, f"{target} APK {name} must use its stable repository URL")]
      }

      versions = versions.set(name, version)
    }

    let approved = channel.packages.get(arch) ?? {}
    for item in approved {
      if (item.key == "musl" or item.key in versions) and (versions.get(item.key) ?? "") != item.value {
        rows += [failure(repository, path, f"{target} APK {item.key} must be {item.value}")]
      }
    }
  }

  rows
}

proc cmake_qualification(root: Path, repository: Str) -> List[finding.Finding] {
  let path = "sources.lock.json"
  let read = read_object(root / path)
  guard let document = read.document else {
    return [
      failure(
        repository,
        path,
        "cannot read CMake source lock: " + (read.problem ?? "unknown error"),
        kind: "operational",
      ),
    ]
  }
  guard let entries = field(document, "inputs").require(List[Any]) else {
    return [failure(repository, path, "CMake source lock must record its inputs")]
  }
  let result: List[finding.Finding] = collect {
    for item in entries {
      let name = field(obj(item), "name").require(Str) ?? ""
      if name in ["openssl-test-x86_64", "openssl-test-aarch64"] {
        yield failure(repository, path, f"remove {name} from ordinary CMake qualification")
      }
    }
  }
  result
}

pure chromium_archives(repository: Str, path: Str, channel: policy.Channel, document: Object) -> List[finding.Finding] {
  let resolved = strings(field(document, "resolved"))
  let archives = obj(field(document, "archives"))
  let main = f"{cdn}/v{channel.branch}/main/x86_64"
  var rows: List[finding.Finding] = []
  for package in ["musl", "musl-dev"] {
    let version = package_version(channel, "x86_64", package) ?? ""
    let name = f"{package}-{version}"
    let raw = field(archives, name)
    guard let record = raw.require(Object) else {
      rows += [failure(repository, path, f"offline package lock must resolve and archive {name}")]
      continue
    }
    if name not in resolved {
      rows += [failure(repository, path, f"offline package lock must resolve and archive {name}")]
      continue
    }

    let sha256 = field(record, "sha256").require(Str) ?? ""
    let sha512 = field(record, "sha512").require(Str) ?? ""
    let size = field(record, "size").require(Int) ?? 0
    if field(record, "url") != f"{main}/{name}.apk" or ! rx"^[0-9a-f]{64}$".matches(sha256) or ! rx"^[0-9a-f]{128}$".matches(
      sha512,
    ) or size <= 0 {
      rows += [failure(repository, path, f"offline package lock needs a verified stable APK for {name}")]
    }
  }

  rows
}

proc chromium_findings(
  root: Path,
  repository: Str,
  path: Str,
  lock: policy.Lock,
  channel: policy.Channel,
  document: Object,
) -> List[finding.Finding] {
  var rows: List[finding.Finding] = []
  let release = field(document, "base_release")
  if release != channel.release {
    rows += [
      failure(
        repository,
        path,
        f"package lock base_release {display(release)} is not approved {channel.release}; run update-lock",
      ),
    ]
  }

  let expected = package_version(channel, "x86_64", "musl-dev") ?? ""
  let world = field(document, "world").require(List[Any]) ?? []
  var versions: Map[Str, Str] = {}
  for entry in world {
    if let Ok(text) = entry.require(Str) {
      let parts = text.split("=")
      if parts.len() > 1 { versions = versions.set(parts[0], parts[1..].join("=")) }
    }
  }

  if (versions.get("musl-dev") ?? "") != expected {
    rows += [failure(repository, path, f"package lock musl-dev must be {expected}; run update-lock")]
  }

  let read = read_adapter(root, "Dockerfile", repository)
  guard let source = read.source else {
    if let problem = read.problem { rows += [problem] }
    return rows
  }
  let lines = alpine.logical_lines(source)
  let arguments = alpine.arg_values(lines)
  let base = alpine.expand(arguments.get("BASE_IMAGE") ?? "", arguments)
  let image = docker.split_image(base)
  let stock = [channel.index_digest, @channel.manifests.values()]
  var approved = stock
  if let fleet_image = lock.alpine_image { approved += [fleet_image.digest] }
  if image.digest == null or image.digest not in approved {
    rows += [failure(repository, "Dockerfile", "BASE_IMAGE digest is not approved; run update-lock")]
  } else if let fleet_image = lock.alpine_image {
    if image.digest in stock { rows += [docker.stock_finding(repository, fleet_image, "Dockerfile", base, null)] }
  }

  var direct: Map[Str, Str?] = {}
  var offline = []
  for line in lines {
    if let from = alpine.from_instruction(line.text, arguments) {
      if docker.is_alpine_edge(from.image) {
        rows += [failure(repository, "Dockerfile", "Alpine edge is not approved", line: line.line)]
      }

      let parts = docker.split_image(from.image)
      if docker.repository_name(parts.repository) in ["debian", "ubuntu"] and parts.digest == null {
        rows += [failure(repository, "Dockerfile", "compiler host image must be digest-pinned", line: line.line)]
      }
    }

    let prefix = rx"(?i)^\s*RUN\b".find(line.text)
    continue when prefix.is_empty()
    let command_text = line.text.byte_slice(prefix[0].end, line.text.byte_len())
    let tokens = [item.text for item in alpine.shell_tokens(command_text)]
    if docker.writes_edge_repository_file(command_text, arguments) {
      rows += [failure(repository, "Dockerfile", "Alpine edge is not approved", line: line.line)]
    }

    for command in alpine.apk_commands(command_text) {
      for url in command.repositories {
        if "/alpine/edge/" in alpine.expand(url, arguments) {
          rows += [failure(repository, "Dockerfile", "Alpine edge is not approved", line: line.line)]
        }
      }

      let first = if tokens.len() < 2 { tokens } else { tokens[..2] }
      let correct = "--network=none" in first and "--mount=type=bind,from=locked-apks,target=/locked-apks" in first and rx"(?:^|;)\s*set -- /locked-apks/\*\.apk\s*;".matches(
        command_text,
      ) and command.arguments == ["--no-cache", "--repositories-file", "/dev/null", "$@"]
      offline += [correct]
      for item in command.packages {
        let parts = item.text.split("=")
        let version = if parts.len() > 1 { parts[1..].join("=") } else { null }
        direct = direct.set(parts[0], version)
      }
    }
  }

  if offline == [true] {
    rows += chromium_archives(repository, path, channel, document)
  } else if "archives" in document {
    rows += [failure(repository, "Dockerfile", "builder APKs must be installed offline from locked-apks")]
  } else if (direct.get("musl-dev") ?? null) != expected {
    rows += [failure(repository, "Dockerfile", f"Dockerfile musl-dev must be {expected}; run update-lock")]
  }

  if "apt-get" in casefold.fold(source) {
    rows += [failure(repository, "Dockerfile", "musl builder must not use apt-get")]
  }

  if "unknown-linux-gnu" in source.replace("x86_64-unknown-linux-gnu", with: "") {
    rows += [failure(repository, "Dockerfile", "musl builder must not build unknown-linux-gnu targets")]
  }

  rows
}

## Check repository-specific bootstrap and package lock adapters.
export proc lock_findings(
  root: Path,
  repository: Str,
  lock: policy.Lock,
  adapter: policy.Adapter,
) [fs, error] -> Result[List[finding.Finding], Error] {
  guard let path = adapter.lock else {
    return Ok([failure(repository, null, "adapter has no lock path", kind: "operational")])
  }
  let read = read_object(root / path)
  guard let document = read.document else {
    return Ok(
      [failure(repository, path, "cannot read adapter lock: " + (read.problem ?? "unknown error"), kind: "operational")],
    )
  }
  let channel = policy.channel(lock, "stable")?
  if adapter.kind == "cmake-build" {
    return Ok(cmake_bootstrap(repository, path, lock, channel, document) + cmake_qualification(root, repository))
  }

  if adapter.kind == "python-build" { return Ok(python_findings(repository, path, lock, channel, document)) }
  if adapter.kind == "chromium-build" { return Ok(chromium_findings(root, repository, path, lock, channel, document)) }
  Ok([])
}

type RawLine = {text: Str, number: Int}

pure source_lines(source: Str) -> List[RawLine] {
  let data = bytes.from_text(source)
  var start = 0
  var number = 1
  let result: List[RawLine] = collect {
    for hit in rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".find(source) {
      yield RawLine(text: data[start..hit.end] as Str, number:)
      number += 1
      start = hit.end
    }

    yield RawLine(text: data[start..] as Str, number:) when start < data.len()
  }
  result
}

pure workflow_packages(line: Str) -> List[alpine.ShellToken] {
  let hit = rx"(?u)\bapk\s+add\b".find(line)
  return [] when hit.is_empty()
  let tail = line.byte_slice(hit[0].start, line.byte_len())
  [item for command in alpine.apk_commands(tail) for item in command.packages]
}

## Check Node and Zig adapter workflows using the caller's selected workflow sources.
export proc workflow_findings(
  root: Path,
  repository: Str,
  lock: policy.Lock,
  adapter: policy.Adapter,
  workflows: Map[Str, Str],
) [fs, error] -> Result[List[finding.Finding], Error] {
  if adapter.kind == "node-build" {
    guard let path = adapter.workflow else { return Ok([]) }
    let read = read_adapter(root, path, repository)
    guard let source = read.source else {
      if let problem = read.problem { return Ok([problem]) }
      return Ok([])
    }
    let channel = policy.channel(lock, "stable")?
    var result: List[finding.Finding] = []
    let image = rx"(?m)^\s*ALPINE_AMD64:\s*(\S+)\s*$".captures(source)
    let digest = if image.is_empty() { null } else { docker.split_image(image[1]).digest }
    if digest == null or (digest != channel.index_digest and digest not in channel.manifests.values()) {
      result += [failure(repository, path, "ALPINE_AMD64 digest is not the approved stable digest")]
    }

    let lines = source_lines(source)
    let packages = [
      token
      for row in lines
      for token in workflow_packages(row.text)
    ]
    let versions = channel.packages.get("x86_64") ?? {}
    let fixable = ! packages.is_empty() and [token for token in packages if token.text.split("=")[0] not in versions].is_empty()
    for row in lines {
      for token in workflow_packages(row.text) {
        let diagnosis = docker.package_finding(repository, lock, path, row.number, token, "stable", true, fixable)?
        if let issue = diagnosis.finding { result += [issue] }
      }
    }

    return Ok(result)
  }

  if adapter.kind == "zzz" {
    var result: List[finding.Finding] = []
    let paths = workflows.keys() |> sort |> collect()
    for path in paths {
      let source = workflows.get(path) ?? ""
      let hits = rx"""https://ziglang\.org/download/([0-9][^/\s"']*)/zig-[^\s"']+\.tar\.xz""".find(source)
      continue when hits.is_empty()
      for hit in hits {
        let capture = rx"""https://ziglang\.org/download/([0-9][^/\s"']*)/zig-[^\s"']+\.tar\.xz""".captures(hit.text)
        if capture[1] != adapter.zig_version {
          result += [
            failure(repository, path, f"Zig archive {capture[1]} is not approved {display(adapter.zig_version)}"),
          ]
        }
      }

      if let checksum = adapter.zig_archive_sha256 {
        if checksum not in source {
          result += [
            failure(repository, path, "Zig archive download must verify the approved sha256 checksum", fixable: true),
          ]
        }
      }
    }

    return Ok(result)
  }

  Ok([])
}

## Pin every Node workflow APK package only when every package is covered by the lock.
export pure fixed_node_workflow(source: Str, lock: policy.Lock, channel_name: Str) -> Result[Str, Error] {
  let channel = policy.channel(lock, channel_name)?
  let versions = channel.packages.get("x86_64") ?? {}
  let lines = source_lines(source)
  let packages = [
    item
    for line in lines
    for item in workflow_packages(line.text)
  ]
  return Ok(source) when packages.is_empty()
  return Ok(source) when ! [item for item in packages if item.text.split("=")[0] not in versions].is_empty()
  let output: List[Str] = collect {
    for row in lines {
      var text = row.text
      let hit = rx"(?u)\bapk\s+add\b".find(text)
      if ! hit.is_empty() {
        let offset = text.byte_slice(0, hit[0].start).count_chars()
        let tokens = workflow_packages(text)
        var index = tokens.len()
        while index > 0 {
          index -= 1
          let token = tokens[index]
          let name = token.text.split("=")[0]
          let expected = versions.get(name) ?? ""
          text = text[..offset + token.start] + name + "=" + expected + text[offset + token.end..]
        }
      }

      yield text
    }
  }
  Ok(output.join(""))
}

## Replace the direct Zig download pipeline with checksum verification.
export pure fixed_zig_workflow(source: Str, checksum: Str) -> Str {
  let pattern = rx"(?m)^(\s*(?:run:\s*)?)curl\s+-fsSL\s+(https://ziglang\.org/download/\S+\.tar\.xz)\s*\|\s*tar\s+xJ\s*$"
  let data = bytes.from_text(source)
  var cursor = 0
  var result = ""
  for hit in pattern.find(source) {
    let capture = pattern.captures(hit.text)
    result += data[cursor..hit.start] as Str
    result += capture[1] + "curl -fsSL -o zig.tar.xz " + capture[2] + " && echo \"" + checksum + "  zig.tar.xz\" | sha256sum -c - && tar xJf zig.tar.xz"
    cursor = hit.end
  }

  result + data[cursor..] as Str
}
