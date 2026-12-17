##! Report tracked platform support outside the fleet platform floor.

use casefold
use diagnostic
use finding
use fleet.intent
use ownedpolicy

const id = "platform-support"
const policy_path = "fleet/policy/platforms.toml"

const triple = rx"(?u)(x86_64|amd64|aarch64|arm64e?|i[3-6]86|x86|armv[4-8]\w*|armebv7\w*|arm|thumbv\w+|riscv(?:32|64)\w*|powerpc\w*|ppc64\w*|ppc|s390x|mips\w*|loongarch64|sparc\w*|wasm32|wasm64|bpfel|bpfeb|bpf|hexagon|avr|msp430|nvptx64)-(?:(unknown|pc|apple|w64|uwp|none|nvidia)-)?(linux|darwin\d*(?:\.\d+)*|macosx?\d*(?:\.\d+)*|windows|win32|mingw32|cygwin|freebsd\d*|netbsd|openbsd|dragonfly|illumos|solaris|android\w*|ios\w*|tvos\w*|watchos\w*|visionos\w*|wasi\w*|emscripten|fuchsia|haiku|uefi|none|unknown)(?:-(gnu\w*|musl\w*|msvc|eabi\w*|android\w*|sim|macabi|elf|uclibc\w*))?"
const pair = rx"(?u)(linux|windows|darwin|freebsd)/(amd64|arm64|arm|386|ppc64le|s390x|riscv64|mips64le)(?:/v\d)?"
const runner_line = rx"(?u)(?:^|[\s{,\[])(?:runs-on|os|runner|platform)\s*:|^\s*-\s"
const runner_token = rx"(?u)[A-Za-z0-9][\w.-]*"
const rust_cfg = rx"(?u)\bcfg(?:_attr)?!?\s*\(|\[target\.'cfg\(|\[target\.\x22cfg\("
const rust_key = rx"(?u)\btarget_(os|arch|env|family|pointer_width|endian|vendor)\s*=\s*\x22([^\x22]+)\x22"
const rust_windows = rx"(?u)windows"
const py_platform = rx"""(?u)\bsys\.platform\b[^#\n]*["'](?:win32|cygwin|msys|freebsd\w*|openbsd\w*|netbsd\w*|aix|emscripten|wasi|ios|android)["']|\bos\.name\s*[=!]=\s*["']nt["']|\bplatform\.system\(\)[^#\n]*["'](?:Windows|FreeBSD|OpenBSD|NetBSD|Java)["']"""
const py_marker = rx"""(?u)\b(?:sys_platform|platform_system|os_name)\s*[=!]=\s*[\\]?["'](?:win32|Windows|nt|cygwin|freebsd\w*|FreeBSD|emscripten)[\\]?["']"""
const node_platform = rx"""(?u)\b(?:process\.platform|os\.platform\(\))\s*[!=]==?\s*["'`](?:win32|freebsd|openbsd|netbsd|sunos|aix|android|cygwin|haiku)["'`]"""
const zig_os = rx"(?u)\bos\.tag\s*[!=]=\s*\.(?:windows|freebsd|netbsd|openbsd|dragonfly|haiku|solaris|illumos|ios|tvos|watchos|visionos|wasi|uefi|plan9|emscripten)\b|^\s*\.(?:windows|freebsd|netbsd|openbsd|dragonfly|haiku|solaris|illumos|ios|tvos|watchos|visionos|uefi|plan9)\b[^=\n]*=>"
const swift_os = rx"(?u)#(?:else)?if\b[^\n]*\bos\((?:iOS|tvOS|watchOS|visionOS|Windows|Android|FreeBSD|OpenBSD|WASI)\)"
const c_macro = rx"(?u)^\s*#\s*(?:if|ifdef|ifndef|elif)\b[^\n]*\b(?:_WIN32|_WIN64|_MSC_VER|__MINGW32__|__MINGW64__|__CYGWIN__|__FreeBSD__|__OpenBSD__|__NetBSD__|__DragonFly__|__ANDROID__|__sun|_AIX|__i386__|_M_IX86|__arm__|_M_ARM|__powerpc__|__s390x__|__riscv)\b"
const go_build = rx"(?u)^//go:build\b[^\n]*\b(?:windows|freebsd|openbsd|netbsd|dragonfly|solaris|illumos|aix|plan9|android|ios|js|wasip1|386|arm|ppc64|s390x|riscv64|mips\w*)\b"

type Host = {arch: List[Str], os: List[Str], abi: List[Str]}

type Exemption = {repository: Str?, reason: Str, paths: List[Str]}

type Policy = {
  hosts: List[Host],
  compile_only: List[Str],
  pairs: List[Str],
  runners: Regex,
  skip_components: List[Str],
  skip_suffixes: List[Str],
  exemptions: List[Exemption],
}

type Entry = {mode: Str, path: Str}

pure strings(doc: intent.Object, key: Str, label: Str) -> Result[List[Str]] {
  guard let value = intent.field(doc, key).require(List[Str]) else {
    fail f"{policy_path}: {label} must be a list of strings"
  }
  Ok(value)
}

pure exemption(entry: intent.Object, label: Str, fleet: Bool) -> Result[Exemption] {
  let allowed = if fleet { ["reason", "paths"] } else { ["repository", "reason", "paths"] }
  let unknown = [key for key in entry.keys() if key not in allowed] |> sort |> collect()
  fail f"{policy_path}: {label} has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  let reason = intent.field(entry, "reason").require(Str) ?? ""
  fail f"{policy_path}: {label} needs a non-empty reason" when reason.trim() == ""
  let name = if fleet { null } else { intent.field(entry, "repository").require(Str) ?? "" }
  if name != null {
    let parts = name.split("/")
    fail f"{policy_path}: {label}.repository must be an OWNER/REPO catalog key" when parts.len() != 2 or "" in parts
  }

  var paths = []
  if "paths" in entry {
    paths = strings(entry, "paths", f"{label}.paths")?
    fail f"{policy_path}: {label}.paths must name at least one glob" when paths.is_empty()
    for pattern in paths {
      fail f"{policy_path}: {label}.paths entry '{pattern}' must be a relative path glob" when pattern == "" or pattern.starts_with(
        "/",
      )
    }
  } else if fleet {
    fail f"{policy_path}: {label}.paths must name at least one glob"
  }

  Ok({repository: name, reason: reason.trim(), paths})
}

pure tables(doc: intent.Object, key: Str) -> Result[List[intent.Object]] {
  return Ok([]) when key not in doc
  guard let raw = intent.field(doc, key).require(List[Any]) else {
    fail f"{policy_path}: [[{key}]] must be an array of tables"
  }
  let rows = collect {
    for item in raw {
      guard let value = item.require(intent.Object) else { fail f"{policy_path}: [[{key}]] must be an array of tables" }
      yield value
    }
  }
  Ok(rows)
}

pure parse_policy(source: Str) -> Result[Policy] {
  let doc = (codec.decode("toml", source) ?? { fail f"{policy_path}: {.message}" }).require(intent.Object)?
  fail f"{policy_path}: version must be 1" unless intent.field(doc, "version") is 1
  let hosts = intent.field(doc, "host").require(List[intent.Object]) ?? []
  fail f"{policy_path}: [[host]] entries are required" when hosts.is_empty()
  let runner = intent.field(doc, "excluded_runners").require(Str) ?? { |problem|
    let _ = problem
    fail f"{policy_path}: excluded_runners must be a regular expression"
  }
  let runners = regex.compile("^(?:" + runner + ")$")?
  let loaded_exemptions = collect {
    for key in ["exempt", "fleet_exempt"] {
      let entries = tables(doc, key)?
      for index, entry in entries { yield exemption(entry, f"{key}[{index}]", key == "fleet_exempt")? }
    }
  }
  Ok({
    hosts: [
      {
        arch: strings(host, "arch", "host.arch")?,
        os: strings(host, "os", "host.os")?,
        abi: strings(host, "abi", "host.abi")?,
      }
      for host in hosts
    ],
    compile_only: strings(doc, "compile_only_arch", "compile_only_arch")?,
    pairs: strings(doc, "platform_pairs", "platform_pairs")?,
    runners,
    skip_components: strings(doc, "skip_components", "skip_components")?,
    skip_suffixes: strings(doc, "skip_suffixes", "skip_suffixes")?,
    exemptions: loaded_exemptions,
  })
}

pure glob_regex(pattern: Str) -> Str {
  let chars = [c for c in pattern]
  var expression = "(?s)^"
  var index = 0
  while index < chars.len() {
    let c = chars[index]
    if c == "*" {
      if index + 1 < chars.len() and chars[index + 1] == "*" {
        if index + 2 < chars.len() and chars[index + 2] == "/" {
          expression += "(?:.*/)?"
          index += 2
        } else {
          expression += ".*"
          index += 1
        }
      } else {
        expression += "[^/]*"
      }
    } else if c == "?" {
      expression += "[^/]"
    } else if c == "[" {
      var end = index + 1
      while end < chars.len() and chars[end] != "]" { end += 1 }
      if end == chars.len() {
        expression += "\\["
      } else {
        var group = chars[index + 1..end].join("")
        if group.starts_with("!") { group = "^" + group[1..] }
        expression += "[" + group + "]"
        index = end
      }
    } else {
      if c in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { expression += "\\" }
      expression += c
    }

    index += 1
  }

  expression + "$"
}

pure covers(patterns: List[Str], path: Str) -> Result[Bool] {
  for pattern in patterns {
    return Ok(true) when regex.compile(glob_regex(pattern))?.matches(path)
  }

  Ok(false)
}

pure warn(
  repository: Str,
  file: Str,
  message: Str,
  code: Str,
  line: Int? = null,
  column: Int? = null,
) -> finding.Finding {
  finding.Finding(
    repository:,
    rule: id,
    file:,
    message:,
    severity: "warning",
    fixable: false,
    kind: "violation",
    line:,
    column:,
    code:,
  )
}

pure operational(repository: Str, file: Str?, message: Str) -> finding.Finding {
  finding.finding(repository, id, file, message, "operational")
}

pure boundary(line: Str, start: Int, end: Int, right_slash: Bool) -> Result[Bool] {
  let bytes = bytes.from_text(line)
  let left = bytes[..start] as Str
  let right = bytes[end..] as Str
  return Ok(false) when left != "" and rx"(?u)[\w./-]$".matches(left)
  if right != "" and (if right_slash { rx"(?u)^[\w/-]".matches(right) } else { rx"(?u)^[\w-]".matches(right) }) {
    return Ok(false)
  }

  Ok(true)
}

pure column_at(line: Str, offset: Int) -> Result[Int] { Ok(bytes.from_text(line)[..offset].utf8()?.count_chars() + 1) }

pure supported(policy: Policy, text: Str) -> Bool? {
  let groups = triple.captures(text)
  let arch = groups[1]
  let vendor = groups[2]
  let system = rx"(?u)[\d.]+$".replace(groups[3], with: "")
  let abi = groups[4]
  return true when arch in policy.compile_only
  return null when system in ["unknown", "none"] and vendor == ""
  return null when system == "linux" and abi == ""
  for host in policy.hosts {
    if arch in host.arch and system in host.os and (host.abi.is_empty() or ! [prefix for prefix in host.abi if abi.starts_with(
      prefix,
    )].is_empty()) {
      return true
    }
  }

  false
}

pure rust_hits(line: Str) -> Result[List[Str]] {
  return Ok([]) unless rust_cfg.matches(line)
  var hits = []
  for item in rust_key.find(line) {
    let groups = rust_key.captures(item.text)
    let allowed = match groups[1] {
      "os" => ["linux", "macos", "none", "unknown", "wasi"],
      "arch" => ["x86_64", "aarch64", "wasm32", "bpf"],
      "env" => ["musl", "", "p1", "p2"],
      "family" => ["unix", "wasm"],
      "pointer_width" => ["64"],
      "endian" => ["little"],
      "vendor" => ["apple", "unknown", "pc"],
      else => [],
    }
    if groups[2] not in allowed { hits += [f"target_{groups[1]} = \"{groups[2]}\""] }
  }

  let rest = rust_key.replace(line, with: "")
  for item in rust_windows.find(rest) {
    let bytes = bytes.from_text(rest)
    let before = bytes[..item.start] as Str
    let after = bytes[item.end..] as Str
    if (before == "" or ! rx"(?u)[\w\x22-]$".matches(before)) and (after == "" or ! rx"(?u)^[\w\x22-]".matches(after)) {
      hits += ["windows"]
      break
    }
  }

  Ok(hits)
}

pure kind(path: Str) -> Str? {
  let suffix = fp"{path}".ext()
  match suffix {
    "rs" => "rust"
    "py" | "pyi" => "python"
    "ts" | "tsx" | "js" | "mjs" | "cjs" => "node"
    "zig" => "zig"
    "swift" => "swift"
    "go" => "go"
    "c" | "h" | "cc" | "cpp" | "hpp" | "m" | "mm" => "c"
    else => null
  }
}

pure platform_file(path: Str, tracked: Set[Str]) -> Result[Bool] {
  let file = fp"{path}"
  let name = file.name()
  let pattern = rx"(?u)(?:^|[_./-])(windows|win32|win64|freebsd|openbsd|netbsd|android|ios)(?:[_.-][^/]*)?\.(?:rs|go|py|ts|tsx|js|mjs|c|h|cc|cpp|zig|swift)$"
  let matches = pattern.find(name)
  return Ok(false) when matches.is_empty()
  let matched = matches[0]
  let os = pattern.captures(matched.text)[1]
  return Ok(true) when os != "windows" or rx"(?u)_windows(?:_\w+)?\.go$".matches(name)
  let word = rx"windows".find(matched.text)[0]
  let before = bytes.from_text(name)[..matched.start + word.start] as Str
  let after = bytes.from_text(name)[matched.start + word.end..] as Str
  let parent = f"{file.parent()}"
  for other in ["unix", "linux", "macos", "darwin", "posix", "apple"] {
    let sibling = if parent in ["", "."] { before + other + after } else { f"{parent}/{before}{other}{after}" }
    return Ok(true) when sibling in tracked
  }

  Ok(false)
}

pure source_hits(language: Str, line: Str) -> Result[List[Str]] {
  return rust_hits(line) when language == "rust"
  let matches = match language {
    "python" => py_platform.find(line),
    "node" => node_platform.find(line),
    "zig" => zig_os.find(line),
    "swift" => swift_os.find(line),
    "c" => c_macro.find(line),
    "go" => go_build.find(line),
    else => [],
  }
  Ok(if matches.is_empty() { [] } else { [matches[0].text.trim()] })
}

pure file_findings(
  policy: Policy,
  repository: Str,
  file: Str,
  text: Str,
  tracked: Set[Str],
) -> Result[List[finding.Finding]] {
  var rows = []
  let name = fp"{file}".name()
  let ext = fp"{file}".ext()
  let workflow = file.starts_with(".github/workflows/") and ext in ["yml", "yaml"]
  let language = kind(file)
  if language != null and platform_file(file, tracked) {
    rows += [warn(repository, file, "file exists for an excluded platform", "code")]
  }

  let manifest = name in ["Cargo.toml", "pyproject.toml", "package.json"] or name.starts_with("requirements")
  for index, line in text.lines() {
    let number = index + 1
    for hit in triple.find(line) {
      continue unless boundary(line, hit.start, hit.end, false)
      if supported(policy, hit.text) is false {
        rows += [
          warn(
            repository,
            file,
            f"names excluded target '{hit.text}'",
            "target",
            line: number,
            column: column_at(line, hit.start)?,
          ),
        ]
      }
    }

    for hit in pair.find(line) {
      continue unless boundary(line, hit.start, hit.end, true)
      if hit.text not in policy.pairs {
        rows += [
          warn(
            repository,
            file,
            f"names excluded platform '{hit.text}'",
            "target",
            line: number,
            column: column_at(line, hit.start)?,
          ),
        ]
      }
    }

    let uncommented = line.split("#")[0]
    if workflow and runner_line.matches(uncommented) {
      for token in runner_token.find(uncommented) {
        if policy.runners.matches(token.text) {
          rows += [
            warn(
              repository,
              file,
              f"runs on excluded runner '{token.text}'",
              "runner",
              line: number,
              column: column_at(line, token.start)?,
            ),
          ]
        }
      }
    }

    var hits = []
    if name == "Cargo.toml" or file.ends_with(".cargo/config.toml") {
      hits = rust_hits(line)?
    } else if manifest {
      hits = [hit.text for hit in py_marker.find(line)]
    } else if language != null {
      hits = source_hits(language, line)?
    }

    for hit in hits {
      rows += [
        warn(
          repository,
          file,
          f"conditional for an excluded platform: {hit}",
          if manifest {
            "dependency"
          } else {
            "code"
          },
          line: number,
        ),
      ]
    }
  }

  Ok(rows)
}

pure repr_path(value: Str) -> Str {
  let digits = "0123456789abcdef"
  var output = ""
  for character in ownedpolicy.repr(value) {
    let encoded = bytes.from_text(character)
    let first = encoded.byte_at(0) ?? 0
    if encoded.len() == 1 and (first < 32 or first == 127) {
      output += "\\x" + digits[first / 16..first / 16 + 1] + digits[first % 16..first % 16 + 1]
    } else {
      output += character
    }
  }

  output
}

pure tree_findings(repository: Str, entries: List[Entry]) -> List[finding.Finding] {
  var folded: Map[Str, List[Str]] = {}
  var keys = []
  var rows = []
  for entry in entries {
    let key = casefold.fold(entry.path)
    if key not in folded { keys += [key] }
    folded = folded.set(key, [@folded.get(key) ?? [], entry.path])
    if entry.mode == "120000" {
      rows += [warn(repository, entry.path, "committed symlink; exfat checkouts cannot hold it", "tree")]
    }

    for part in entry.path.split("/") {
      if rx"[\x00-\x1f\x22*:<>?\\|]".matches(part) or bytes.from_text(part).len() > 255 {
        rows += [warn(repository, entry.path, f"path component {repr_path(part)} is invalid on exfat", "tree")]
        break
      }
    }
  }

  for key in keys {
    let sorted = folded.get(key) ?? [] |> sort |> collect()
    if sorted.len() > 1 {
      for file in sorted[1..] {
        rows += [
          warn(
            repository,
            file,
            f"differs from {repr_path(sorted[0])} only by case; apfs and exfat see one file",
            "tree",
          ),
        ]
      }
    }
  }

  rows
}

pure vendored(policy: Policy, file: Str) -> Bool {
  let parts = file.split("/")
  ! [part for part in parts[..parts.len() - 1] if part in policy.skip_components].is_empty()
}

pure scanned(policy: Policy, file: Str) -> Bool {
  ! vendored(policy, file) and [suffix for suffix in policy.skip_suffixes if file.ends_with(suffix)].is_empty()
}

type Read = {text: Str?, problem: Str?}

proc optional_read(file: Path) -> Read {
  let exists = file.exists()
  if let Err(problem) = exists { return {text: null, problem: problem.message} }
  return {text: null, problem: null} unless exists ?? false
  let content = file.read_text()
  if let Ok(text) = content { return {text, problem: null} }
  if let Err(problem) = content { return {text: null, problem: problem.message} }
  {text: null, problem: "cannot read file"}
}

proc resolution(root: Path, repository: Str, tracked: List[Str]) -> List[finding.Finding] {
  let rows = collect {
    for lock in tracked {
      let base = fp"{lock}".parent()
      if fp"{lock}".name() == "uv.lock" {
        let project = if f"{base}" in ["", "."] { "pyproject.toml" } else { f"{base}/pyproject.toml" }
        let read = optional_read(root / project)
        if let problem = read.problem {
          yield operational(repository, project, f"cannot read {project}: {problem}")
          continue
        }

        guard let text = read.text else { continue }
        let parsed = codec.decode("toml", text)
        if let Err(problem) = parsed {
          yield operational(repository, project, f"cannot read {project}: {problem.message}")
          continue
        }

        let doc = parsed?.require(intent.Object) ?? {}
        let tool = intent.object_at(doc, "tool") ?? {}
        let uv = intent.field(tool, "uv").require(intent.Object) ?? {}
        if "environments" not in uv {
          yield warn(
            repository,
            project,
            "uv resolves for every platform; set [tool.uv] environments to Linux and macOS",
            "resolution",
          )
        }
      }
    }

    for lock in tracked {
      let base = fp"{lock}".parent()
      continue unless fp"{lock}".name() == "pnpm-lock.yaml"
      let names = ["pnpm-workspace.yaml", "package.json", ".npmrc"]
      let configs = [if f"{base}" in ["", "."] { name } else { f"{base}/{name}" } for name in names]
      var text = ""
      for config in configs {
        let read = optional_read(root / config)
        if let problem = read.problem { yield operational(repository, config, f"cannot read {config}: {problem}") }
        if let content = read.text { text += content }
      }

      if "supportedArchitectures" not in text and "supported-architectures" not in text {
        yield warn(
          repository,
          configs[0],
          "pnpm installs packages for every platform; set supportedArchitectures",
          "resolution",
        )
      }
    }
  }
  rows
}

pure exemptions(policy: Policy, repository: Str, findings: List[finding.Finding]) -> Result[List[finding.Finding]] {
  let selected = [
    item
    for item in policy.exemptions
    if item.repository == null or casefold.fold(item.repository) == casefold.fold(repository)
  ]
  var counts = [0 for _ in selected]
  let rows = collect {
    for item in findings {
      var chosen = -1
      if item.kind == "violation" and item.file != null {
        for index, exclusion in selected {
          if (exclusion.repository != null and exclusion.paths.is_empty()) or covers(exclusion.paths, item.file) {
            chosen = index
            break
          }
        }
      }

      if chosen < 0 {
        yield item
      } else {
        counts = [if index == chosen { counts[index] + 1 } else { counts[index] } for index in range(counts.len())]
      }
    }

    for index, exclusion in selected {
      let count = counts[index]
      let scope = if exclusion.repository == null {
        "under fleet-wide paths"
      } else if exclusion.paths.is_empty() {
        "in the whole repository"
      } else {
        f"under {exclusion.paths.join(", ")}"
      }
      if count > 0 {
        let noun = if count == 1 { "finding" } else { "findings" }
        let message = f"{count} {noun} exempted {scope}: {exclusion.reason}"
        yield finding.Finding(
          repository:,
          rule: id,
          file: policy_path,
          message:,
          severity: "info",
          fixable: false,
          kind: "violation",
          line: null,
          column: null,
          code: null,
        )
      } else if exclusion.repository != null {
        let message = f"stale exemption {scope}: it exempts no finding; remove it ({exclusion.reason})"
        yield finding.Finding(
          repository:,
          rule: id,
          file: policy_path,
          message:,
          severity: "warning",
          fixable: false,
          kind: "violation",
          line: null,
          column: null,
          code: null,
        )
      }
    }
  }
  Ok(rows)
}

proc scan(root: Path, repository: Str, tags: List[Str], policy: Policy) -> Result[List[finding.Finding]] {
  return exemptions(policy, repository, []) when "fork" in tags and "fork-diverged" not in tags
  let attempt = try { run.capture --bytes --timeout=120s git -C $root ls-files -s -z }
  guard let output = attempt else { |problem|
    return Ok([operational(repository, null, f"git ls-files failed: {problem.message}")])
  }
  if ! output.status.ok {
    let detail = diagnostic.lossy(output.stderr).trim()
    return Ok([operational(repository, null, if detail == "" { "git ls-files failed" } else { detail })])
  }

  let entries = collect {
    for record in diagnostic.lossy(output.stdout).split("\0") {
      continue when record == ""
      let parts = record.split("\t")
      let name = parts[1..].join("\t")
      let mode = parts[0].split(" ")[0]
      yield Entry(mode:, path: name)
    }
  }
  var findings = tree_findings(repository, entries)
  let tracked = set.from([entry.path for entry in entries if entry.mode != "120000"])
  let sorted = tracked.to_list() |> sort |> collect()
  findings += resolution(root, repository, [file for file in sorted if ! vendored(policy, file)])
  for relative in sorted {
    continue unless scanned(policy, relative)
    let file = root / relative
    continue unless file.is_file() ?? false
    guard let info = file.metadata() else { |problem|
      findings += [operational(repository, relative, f"cannot read {relative}: {problem.message}")]
      continue
    }
    var size = info.size
    if info.kind == "symlink" {
      guard let target = file.resolve() else { |problem|
        findings += [operational(repository, relative, f"cannot read {relative}: {problem.message}")]
        continue
      }
      guard let actual = target.metadata() else { |problem|
        findings += [operational(repository, relative, f"cannot read {relative}: {problem.message}")]
        continue
      }
      size = actual.size
    }

    continue when size > 1048576
    guard let data = file.read_bytes() else { |problem|
      findings += [operational(repository, relative, f"cannot read {relative}: {problem.message}")]
      continue
    }
    var binary = false
    for index in range(if data.len() < 8192 { data.len() } else { 8192 }) {
      if data.byte_at(index) == 0 {
        binary = true
        break
      }
    }

    continue when binary
    findings += file_findings(policy, repository, relative, diagnostic.lossy(data), tracked)?
  }

  exemptions(policy, repository, findings)
}

## Check a checkout against supplied platform policy text.
export proc check_with_policy(
  root: Path,
  repository: Str,
  tags: List[Str],
  source: Str,
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  guard let policy = parse_policy(source) else { |problem|
    return Ok([operational(repository, policy_path, problem.message)])
  }
  scan(root, repository, tags, policy)
}

## Report platform-support violations in tracked repository files.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  guard let source = (catalog.parent() / "policy" / "platforms.toml").read_text() else { |problem|
    return Ok([operational(repository, policy_path, f"{policy_path}: {problem.message}")])
  }
  check_with_policy(root, repository, tags, source)
}
