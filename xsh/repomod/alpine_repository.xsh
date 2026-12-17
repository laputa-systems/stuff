##! Shared parsing primitives for Alpine repository checks.

use casefold
use finding

const pathspecs = [":(glob)**/Dockerfile", ":(glob)**/Dockerfile.*", ":(glob)**/*.Dockerfile", ":(glob)**/Containerfile", ":(glob)**/*.sh", ":(glob)**/Makefile", ":(glob)**/GNUmakefile", ":(glob)**/*.mk", ":(glob).github/workflows/*.yml", ":(glob).github/workflows/*.yaml", ":(glob).github/actions/**/action.yml", ":(glob).github/actions/**/action.yaml"]

## A shell token and its half-open character span in the source.
export type ShellToken = {text: Str, start: Int, end: Int, separator: Bool}

## Tokenize Docker RUN shell text, retaining original source spans.
export pure shell_tokens(source: Str) -> List[ShellToken] {
  var index = 0
  let length = source.count_chars()
  let result: List[ShellToken] = collect {
    while index < length {
      let character = source[index..index + 1]
      if rx"(?u)^\s$".matches(character) { index += 1; continue }
      if index + 1 < length and source[index..index + 2] in ["&&", "||"] {
        yield ShellToken(text: source[index..index + 2], start: index, end: index + 2, separator: true)
        index += 2
        continue
      }
      if character in [";", "&", "|", "(", ")"] {
        yield ShellToken(text: character, start: index, end: index + 1, separator: true)
        index += 1
        continue
      }
      let start = index
      var value = ""
      while index < length {
        let character_value = source[index..index + 1]
        break when rx"(?u)^\s$".matches(character_value) or character_value in [";", "&", "|", "(", ")"]
        if character_value in ["'", "\""] {
          let quote = character_value
          index += 1
          while index < length and source[index..index + 1] != quote {
            if quote == "\"" and source[index..index + 1] == "\\" and index + 1 < length { index += 1 }
            value += source[index..index + 1]
            index += 1
          }
          index += 1
          continue
        }
        if character_value == "\\" and index + 1 < length { index += 1 }
        value += source[index..index + 1]
        index += 1
      }
      yield ShellToken(text: value, start:, end: index, separator: false)
    }
  }
  result
}

## A parsed apk invocation, preserving package spans and option values.
export type ApkCommand = {packages: List[ShellToken], repositories: List[Str], arguments: List[Str]}

## Parse apk add invocations at shell command boundaries.
export pure apk_commands(source: Str) -> List[ApkCommand] {
  let tokens = shell_tokens(source)
  let value_options = ["--virtual", "-t", "--repositories-file", "--keys-dir", "--cache-dir", "--root", "-p", "--arch"]
  var result: List[ApkCommand] = []
  var index = 0
  while index < tokens.len() {
    let token = tokens[index]
    if token.separator or token.text != "apk" or (index > 0 and !tokens[index - 1].separator) or index + 1 >= tokens.len() or tokens[index + 1].text != "add" {
      index += 1
      continue
    }
    var cursor = index + 2
    var packages: List[ShellToken] = []
    var repositories = []
    while cursor < tokens.len() and !tokens[cursor].separator {
      let token_value = tokens[cursor]
      if token_value.text in value_options { cursor += 2; continue }
      if token_value.text in ["--repository", "-X"] {
        if cursor + 1 < tokens.len() and !tokens[cursor + 1].separator { repositories += [tokens[cursor + 1].text] }
        cursor += 2
        continue
      }
      if token_value.text.starts_with("--repository=") { repositories += [token_value.text[13..]]; cursor += 1; continue }
      if token_value.text.starts_with("-X") { repositories += [token_value.text[2..]]; cursor += 1; continue }
      if token_value.text.starts_with("-") { cursor += 1; continue }
      packages += [token_value]
      cursor += 1
    }
    let end = if cursor > tokens.len() { tokens.len() } else { cursor }
    let arguments = [entry.text for entry in tokens[index + 2..end]]
    result += [ApkCommand(packages:, repositories:, arguments:)]
    index = cursor
  }
  result
}

## Logical Dockerfile instruction with a source offset for each character.
export type LogicalLine = {text: Str, offsets: List[Int], line: Int}

type RawLine = {text: Str, offset: Int}

pure raw_lines(source: Str) -> List[RawLine] {
  var offset = 0
  let result: List[RawLine] = collect {
    for boundary in rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".find(source) {
      let end = source.byte_slice(0, boundary.start).count_chars()
      yield RawLine(text: source[offset..end], offset:)
      offset = source.byte_slice(0, boundary.end).count_chars()
    }
    yield RawLine(text: source[offset..], offset:) when offset < source.count_chars()
  }
  result
}

## Join Dockerfile continuations while retaining character positions.
export pure logical_lines(source: Str) -> List[LogicalLine] {
  let rows = raw_lines(source)
  var result: List[LogicalLine] = []
  var text = ""
  var offsets = []
  var start = 0
  var number = 0
  for raw in rows {
    number += 1
    let {text: content, offset: line_offset, ..} = raw
    if text == "" {
      continue when content.trim() == "" or content.trim().starts_with("#")
      start = number
    }
    let trimmed = rx"(?u)\s+$".replace(content, with: "")
    let continuation = trimmed.ends_with("\\")
    let piece = if continuation { trimmed[..trimmed.count_chars() - 1] } else { content }
    text += piece
    for i in range(piece.count_chars()) { offsets += [line_offset + i] }
    if continuation {
      text += " "
      offsets += [line_offset + (if !piece.is_empty() { piece.count_chars() - 1 } else { 0 })]
      continue
    }
    if text.trim() != "" and !text.trim().starts_with("#") { result += [LogicalLine(text:, offsets:, line: start)] }
    text = ""
    offsets = []
  }
  if text.trim() != "" and !text.trim().starts_with("#") { result += [LogicalLine(text:, offsets:, line: start)] }
  result
}

## Return the original contiguous span for a range within a logical line.
export pure source_span(line: LogicalLine, start: Int, end: Int) -> List[Int]? {
  return null when start >= end or start < 0 or end > line.offsets.len()
  let first = line.offsets[start]
  let last = line.offsets[end - 1]
  if last - first == end - start - 1 { [first, last + 1] } else { null }
}

## Expand Docker ARG references once, leaving unknown references unchanged.
export pure expand(value: Str, arguments: Map[Str, Str]) -> Str {
  let pattern = rx"\$\{[A-Za-z_][A-Za-z0-9_]*\}|\$[A-Za-z_][A-Za-z0-9_]*"
  var result = ""
  var index = 0
  for hit in pattern.find(value) {
    let start = value.byte_slice(0, hit.start).count_chars()
    result += value[index..start]
    let raw = hit.text
    let name = if raw.starts_with(r"${") { raw[2..raw.count_chars() - 1] } else { raw[1..] }
    result += arguments.get(name) ?? raw
    index = value.byte_slice(0, hit.end).count_chars()
  }
  result + value[index..]
}

## Collect Docker ARG defaults in instruction order.
export pure arg_values(lines: List[LogicalLine]) -> Map[Str, Str] {
  let pattern = rx"(?i)^\s*ARG\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)\s*$"
  var result: Map[Str, Str] = {}
  for line in lines {
    continue unless pattern.matches(line.text)
    let parts = pattern.captures(line.text)
    var raw = parts[2].trim()
    if raw.count_chars() >= 2 and ((raw.starts_with("'") and raw.ends_with("'")) or (raw.starts_with("\"") and raw.ends_with("\""))) {
      raw = raw[1..raw.count_chars() - 1]
    }
    if raw != "" { result = result.set(parts[1], expand(raw, result)) }
  }
  result
}

## Validated contents of the Alpine mirror manifest.
export type Manifest = {branch: Str, key: Str, served: Map[Str, List[Str]]}
type Object = Map[Str, Any]
pure field(object: Object, key: Str) -> Any { object.get(key) ?? null }
pure keys(object: Object) -> List[Str] { [entry.key for entry in object] |> sort() |> collect() }

## Parse and validate the manifest before using it as an authority for fixes.
export pure parse_manifest(source: Str) -> Result[Manifest, Error] {
  let decoded = codec.decode("toml", source) ?? { fail f"alpine.toml is invalid TOML: {.message}" }
  guard let data = decoded.require(Object) else { fail "alpine.toml must be a table" }
  let unknown = [key for key in keys(data) if key not in ["schema_version", "branch", "key", "package"]]
  fail f"alpine.toml has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  fail "alpine.toml schema_version must be 1" unless field(data, "schema_version") is 1 or field(data, "schema_version") is true
  let branch = field(data, "branch").require(Str) ?? ""
  fail "alpine.toml branch must look like v3.24" unless rx"^v[0-9]+\.[0-9]+$".matches(branch)
  let key = field(data, "key").require(Str) ?? ""
  fail "alpine.toml key must be keys/stuff-<8 hex>.rsa.pub" unless rx"^keys/stuff-[0-9a-f]{8}\.rsa\.pub$".matches(key)
  guard let packages = (data.get("package") ?? []).require(List[Any]) else { fail "alpine.toml package must be an array of tables" }
  var served: Map[Str, List[Str]] = {}
  var index = 0
  for raw in packages {
    index += 1
    let label = f"alpine.toml package {index}"
    guard let entry = raw.require(Object) else { fail f"{label} must be a table" }
    let fields = ["arch", "name", "repository", "sha256", "url", "version"]
    fail f"{label} must contain only string repository, arch, name, version, url, sha256" unless keys(entry) == fields and [name for name in fields if !(field(entry, name) is Str)].is_empty()
    let arch = field(entry, "arch").require(Str) ?? ""
    let name = field(entry, "name").require(Str) ?? ""
    let version = field(entry, "version").require(Str) ?? ""
    let repository = field(entry, "repository").require(Str) ?? ""
    let url = field(entry, "url").require(Str) ?? ""
    let sha = field(entry, "sha256").require(Str) ?? ""
    fail f"{label} repository must be main or community" unless repository in ["main", "community"]
    fail f"{label} arch must be x86_64 or aarch64" unless arch in ["x86_64", "aarch64"]
    fail f"{label} is not an Alpine package name and version" unless rx"^[A-Za-z0-9][A-Za-z0-9+._-]*$".matches(name) and rx"^[0-9][A-Za-z0-9+._~-]*$".matches(version)
    fail f"{label} url must be an https URL" unless url.starts_with("https://") and !rx"(?u)\s".matches(url)
    fail f"{label} sha256 must be 64 lowercase hexadecimal characters" unless rx"^[0-9a-f]{64}$".matches(sha)
    let pin = f"{name}={version}"
    let arches = served.get(pin) ?? []
    fail f"alpine.toml lists {arch} {pin} twice" when arch in arches
    served = served.set(pin, [@arches, arch])
  }
  Ok(Manifest(branch:, key:, served:))
}

## A resolved repository policy used by checks and plans.
export type Repository = {base: Str, branch: Str, key_name: Str, key_sha256: Str, served: Map[Str, List[Str]]}

## Load an explicitly supplied mirror manifest and public key.
export proc load(base: Str, file: Path) [fs, error] -> Result[Repository, Error] {
  fail f"alpine.toml is a symlink: {file}" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read {file}: {.message}" }
  let manifest = parse_manifest(source)?
  let key_file = file.parent() / manifest.key
  fail f"Alpine public key is a symlink: {key_file}" when key_file.is_symlink() ?? false
  let bytes = key_file.read_bytes() ?? { fail f"cannot read the Alpine public key: {.message}" }
  Ok(Repository(base:, branch: manifest.branch, key_name: key_file.name(), key_sha256: hash.sha256(bytes).hex(), served: manifest.served))
}

## Canonical key installation line.
export pure key_instruction(policy: Repository) -> Str {
  f"ADD --checksum=sha256:{policy.key_sha256} {policy.base}keys/{policy.key_name} /etc/apk/keys/{policy.key_name}"
}

## A parsed Docker stage header.
export type From = {image: Str, alias: Str?}

## Parse a FROM instruction, including optional build flags and stage alias.
export pure from_instruction(line: Str, arguments: Map[Str, Str]) -> From? {
  let pattern = rx"(?i)^\s*FROM\s+((?:--\S+\s+)*)(\S+)(?:\s+AS\s+(\S+))?\s*$"
  return null unless pattern.matches(line)
  let parts = pattern.captures(line)
  let alias = if parts[3] == "" { null } else { parts[3] }
  From(image: expand(parts[2], arguments), alias:)
}

## An Alpine base image from another release cannot use this repository.
export pure other_branch(image: Str, branch: Str) -> Bool {
  let name = image.split("@")[0]
  let last = name.split("/")[-1]
  let byte_colon = last.find(":")
  return false when byte_colon == null
  let colon = last.byte_slice(0, byte_colon).count_chars()
  return false unless casefold.fold(last[..colon]) == "alpine"
  let tag = last[colon + 1..]
  let version = rx"^([0-9]+\.[0-9]+)(?:\.[0-9]+)?$"
  return false unless version.matches(tag)
  "v" + version.captures(tag)[1] != branch
}

type Stage = {start: LogicalLine, parent: Int?, image: Str, key: Bool, stale: LogicalLine?, needs: Bool}
type Edit = {start: Int, end: Int, text: Str}
## Findings and planned Dockerfile text.
export type Analysis = {findings: List[finding.Finding], fixed: Str}

pure problem(repository: Str, relative: Str, line: Int, message: Str, fixable: Bool) -> finding.Finding {
  finding.Finding(repository:, rule: "alpine-apk-repository", file: relative, message:, severity: "error", fixable:, kind: "violation", line:, column: null, code: null)
}

pure stage_key(stages: List[Stage], index: Int) -> Bool {
  var cursor: Int? = index
  while cursor != null {
    let stage = stages[cursor]
    return true when stage.key or (cursor != index and stage.needs)
    cursor = stage.parent
  }
  false
}

pure stage_base(stages: List[Stage], index: Int) -> Str {
  var cursor = index
  while stages[cursor].parent != null { cursor = stages[cursor].parent ?? cursor }
  stages[cursor].image
}

## Analyze one Dockerfile; the returned rewrite is an in-memory plan only.
export pure analyze_dockerfile(repository: Str, relative: Str, source: Str, policy: Repository) -> Analysis {
  let lines = logical_lines(source)
  let arguments = arg_values(lines)
  let instruction = key_instruction(policy)
  let destination = f"/etc/apk/keys/{policy.key_name}"
  let urls = [f"{policy.base}{policy.branch}/main", f"{policy.base}{policy.branch}/community"]
  var stages: List[Stage] = []
  var named: Map[Str, Int] = {}
  var problems: List[finding.Finding] = []
  var edits: List[Edit] = []
  for line in lines {
    if let header = from_instruction(line.text, arguments) {
      let parent_index = named.get(casefold.fold(header.image)) ?? -1
      let parent: Int? = if parent_index >= 0 { parent_index } else { null }
      stages += [Stage(start: line, parent:, image: header.image, key: false, stale: null, needs: false)]
      if let alias = header.alias { named = named.set(casefold.fold(alias), stages.len() - 1) }
      continue
    }
    continue when stages.is_empty()
    let index = stages.len() - 1
    var stage = stages[index]
    let words = [hit.text for hit in rx"(?u)\S+".find(line.text)]
    if !words.is_empty() and words[0].upper() in ["ADD", "COPY"] and words[-1] == destination {
      if words.join(" ") == instruction { stage = Stage(start: stage.start, parent: stage.parent, image: stage.image, key: true, stale: stage.stale, needs: stage.needs) } else { stage = Stage(start: stage.start, parent: stage.parent, image: stage.image, key: stage.key, stale: line, needs: stage.needs) }
      stages = stages[..index] + [stage]
      continue
    }
    let run_match = rx"(?i)^\s*RUN\b".find(line.text)
    continue when run_match.is_empty()
    let offset = line.text.byte_slice(0, run_match[0].end).count_chars()
    let body = line.text[offset..]
    let tokens = shell_tokens(body)
    for command in apk_commands(body) {
      let pinned = [package for package in command.packages if "=" in expand(package.text, arguments)]
      continue when pinned.is_empty() or ![item for item in command.arguments if item.starts_with("--repositories-file")].is_empty()
      let example = expand(pinned[0].text, arguments)
      let base = stage_base(stages, index)
      if other_branch(base, policy.branch) {
        problems += [problem(repository, relative, line.line, f"apk add pins {example} on {base}; the stuff Alpine repository serves only {policy.branch}, so move the base to {policy.branch} first", false)]
        continue
      }
      if !stage_key(stages, index) {
        stage = Stage(start: stage.start, parent: stage.parent, image: stage.image, key: stage.key, stale: stage.stale, needs: true)
        stages = stages[..index] + [stage]
      }
      let present = [expand(url, arguments) for url in command.repositories]
      let missing = [url for url in urls if url not in present]
      continue when missing.is_empty()
      let flags = [f"--repository={url}" for url in missing].join(" ")
      var previous: ShellToken? = null
      for token in tokens { if token.end <= command.packages[0].start and !token.separator { previous = token } }
      var position = null
      if previous != null {
        let span = source_span(line, offset + previous.start, offset + previous.end)
        if span != null { position = span[1] }
      }
      problems += [problem(repository, relative, line.line, f"apk add pins {example} without the stuff Alpine repository; add {flags}", position != null)]
      if position != null { edits += [Edit(start: position, end: position, text: " " + flags)] }
    }
  }
  for stage in stages {
    continue unless stage.needs
    problems += [problem(repository, relative, stage.start.line, f"stage installs pinned apk packages without the stuff Alpine key; add `{instruction}`", true)]
    if stage.stale != null {
      edits += [Edit(start: stage.stale.offsets[0], end: stage.stale.offsets[-1] + 1, text: instruction)]
    } else {
      let end = stage.start.offsets[-1] + 1
      edits += [Edit(start: end, end:, text: "\n" + instruction)]
    }
  }
  let ordered = edits |> sort-by(edit_start) |> collect()
  var fixed = source
  for edit in ordered { fixed = fixed[..edit.start] + edit.text + fixed[edit.end..] }
  Analysis(findings: problems, fixed:)
}

pure edit_start(edit: Edit) -> Int { -edit.start }

## A versioned apk token and the logical line on which it occurred.
export type PinSite = {line: Int, token: Str, pin: Str?}
type ScanLine = {number: Int, text: Str}

pure scan_lines(source: Str) -> List[ScanLine] {
  let rows = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n").split("\n")
  var result: List[ScanLine] = []
  var pending = ""
  var start = 0
  var number = 0
  pending = ""
  start = 0
  for raw in rows {
    number += 1
    continue when pending != "" and raw.trim().starts_with("#")
    if pending == "" { start = number }
    let piece = rx"(?u)(^|\s)#.*$".replace(raw, with: "")
    pending += piece
    let trimmed = rx"(?u)\s+$".replace(pending, with: "")
    if trimmed.ends_with("\\") { pending = trimmed[..trimmed.count_chars() - 1] + " "; continue }
    result += [ScanLine(start, pending)]
    pending = ""
  }
  if pending != "" { result += [ScanLine(start, pending)] }
  result
}

pure variables(source: Str) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  let shell = rx"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$"
  let docker = rx"(?i)^\s*(?:ARG|ENV)\s+([A-Za-z_][A-Za-z0-9_]*)=(\S*)"
  for raw in source.split("\n") {
    let clean = rx"(?u)(^|\s)#.*$".replace(raw, with: "")
    if shell.matches(clean) {
      let match_value = shell.captures(clean)
      var value = match_value[2].trim()
      if value.count_chars() >= 2 and ((value.starts_with("'") and value.ends_with("'")) or (value.starts_with("\"") and value.ends_with("\""))) { value = value[1..value.count_chars() - 1] }
      result = result.set(match_value[1], value)
    }
  }
  for raw in source.split("\n") {
    if docker.matches(raw) {
      let match_value = docker.captures(raw)
      var value = match_value[2]
      if value.count_chars() >= 2 and ((value.starts_with("'") and value.ends_with("'")) or (value.starts_with("\"") and value.ends_with("\""))) { value = value[1..value.count_chars() - 1] }
      result = result.set(match_value[1], value)
    }
  }
  result
}

pure command_tokens(rest: Str) -> List[Str] {
  let separators = ["&&", "||", ";", "|", "&", ")", "(", "then", "do", "fi", "done"]
  let words = [hit.text for hit in rx"(?u)\S+".find(rest)]
  let result: List[Str] = collect {
    for raw in words {
      break when raw in separators
      let split = raw.split(r"\n")
      var item = split[0]
      let stripped = rx"['\x22;)`]+$".replace(item, with: "")
      let last = split.len() > 1 or stripped != item
      item = rx"^['\x22(`]+".replace(stripped, with: "")
      yield item when item != ""
      break when last
    }
  }
  result
}

## Extract versioned apk add tokens, including unresolved variable references.
export pure pins_in_text(source: Str) -> List[PinSite] {
  let environment = variables(source)
  let options = ["--arch", "--cache-dir", "--keys-dir", "--repositories-file", "--repository", "--root", "--virtual", "-X", "-p", "-t"]
  let found: List[PinSite] = collect {
    for line in scan_lines(source) {
      for hit in rx"(?u)apk\s".find(line.text) {
        let start = line.text.byte_slice(0, hit.start).count_chars()
        continue when start > 0 and rx"(?u)^[\w./$-]$".matches(line.text[start - 1..start])
        let tokens = command_tokens(line.text[start + 3..])
        var cursor = 0
        while cursor < tokens.len() and tokens[cursor] != "add" {
          let token = tokens[cursor]
          if !token.starts_with("-") { cursor = tokens.len(); break }
          if !("=" in token) and token in options { cursor += 1 }
          cursor += 1
        }
        continue when cursor >= tokens.len()
        cursor += 1
        while cursor < tokens.len() {
          let token = tokens[cursor]
          cursor += 1
          if token.starts_with("-") {
            if !("=" in token) and token in options { cursor += 1 }
            continue
          }
          var expanded = token
          for _ in range(4) {
            let next = expand(expanded, environment)
            break when next == expanded
            expanded = next
          }
          for word in [match_value.text for match_value in rx"(?u)\S+".find(expanded)] {
            let byte_equal = word.find("=")
            continue when byte_equal == null
            let equal = word.byte_slice(0, byte_equal).count_chars()
            let name = word[..equal]
            let version = word[equal + 1..]
            continue when "<" in name or ">" in name or "~" in name
            if "$" in word { yield PinSite(line: line.number, token:, pin: null); continue }
            if rx"^[A-Za-z0-9][A-Za-z0-9+._-]*$".matches(name) and rx"^[0-9][A-Za-z0-9+._~-]*$".matches(version) {
              yield PinSite(line: line.number, token:, pin: word)
            }
          }
        }
      }
    }
  }
  found
}

type Source = {relative: Str, text: Str}
pure path_key(value: Str) -> Str { casefold.fold(value) }

proc sources(root: Path) -> Result[List[Source], Error] {
  let result = run.capture --text --timeout=120s GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -C $root ls-files -z -- @pathspecs
  if !result.status.ok { fail if result.stderr.trim() == "" { "git ls-files failed" } else { result.stderr.trim() } }
  let paths = [item for item in result.stdout.split("\0") if item != ""] |> sort-by(path_key) |> collect()
  let files: List[Source] = collect {
    for relative in paths {
      let components = relative.split("/")
      let directories = components[..components.len() - 1]
      continue unless [part for part in directories if part in [".work", "fixtures", "node_modules", "testdata", "third_party", "vendor"]].is_empty()
      let file = root / relative
      continue when (file.is_symlink() ?? false) or !(file.is_file() ?? false)
      guard let raw = file.read_text() else { continue }
      let contents = rx"\r\n|\r".replace(raw, with: "\n")
      yield Source(relative:, text: contents) when "apk" in contents
    }
  }
  Ok(files)
}

pure is_dockerfile(relative: Str) -> Bool {
  let name = relative.split("/")[-1]
  name in ["Dockerfile", "Containerfile"] or name.starts_with("Dockerfile.") or name.ends_with(".Dockerfile")
}

## Check tracked source files against an explicitly supplied repository policy.
export proc check_with(root: Path, repository: Str, tags: List[Str], policy: Repository) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let urls = [f"{policy.base}{policy.branch}/main", f"{policy.base}{policy.branch}/community"]
  let problems: List[finding.Finding] = collect {
    for file in sources(root)? {
      let pins = pins_in_text(file.text)
      for site in pins {
        if let pin = site.pin {
          let served = policy.served.get(pin) ?? []
          let missing = [arch for arch in ["x86_64", "aarch64"] if arch not in served]
          if ! missing.is_empty() {
            let detail = missing.join(" and ")
            yield problem(
              repository,
              file.relative,
              site.line,
              f"apk pin {pin} is not in the stuff Alpine repository for {detail}; add it with `repomod deps apks --write` in stuff and publish the mirror, or repin it if Alpine no longer serves it",
              false,
            )
          }
        }
      }

      if is_dockerfile(file.relative) {
        yield @analyze_dockerfile(repository, file.relative, file.text, policy).findings
      } else {
        let pinned_lines = [site.line for site in pins]
        for line in scan_lines(file.text) {
          if line.number in pinned_lines and ! [url for url in urls if ! (url in line.text)].is_empty() {
            let flags = [f"--repository={url}" for url in urls].join(" ")
            let message = f"pinned apk add must install from the stuff Alpine repository: pass {flags} and install the stuff key at /etc/apk/keys/{policy.key_name} (sha256 {policy.key_sha256})"
            yield problem(repository, file.relative, line.number, message, false)
          }
        }
      }
    }
  }
  Ok(problems)
}

## Produce a file plan using an explicitly supplied repository policy.
export proc plan_with(root: Path, tags: List[Str], policy: Repository) -> Result[Map[Str, Str], Error] {
  return Ok({}) when "fork" in tags
  var changes: Map[Str, Str] = {}
  for file in sources(root)? {
    continue unless is_dockerfile(file.relative)
    let fixed = analyze_dockerfile("", file.relative, file.text, policy).fixed
    if fixed != file.text { changes = changes.set(file.relative, fixed) }
  }
  Ok(changes)
}

pure url_table(data: Object, table_name: Str, fields: List[Str], scheme: Str) -> Result[Object, Error] {
  guard let table = field(data, table_name).require(Object) else { fail f"registries.toml [{table_name}] must contain only {fields.join(", ")}" }
  let expected = fields |> sort() |> collect()
  fail f"registries.toml [{table_name}] must contain only {fields.join(", ")}" unless keys(table) == expected
  for key in fields {
    let url = field(table, key).require(Str) ?? ""
    fail f"registries.toml {table_name}.{key} must be a {scheme} URL ending in /" unless url.starts_with(scheme) and url.ends_with("/")
  }
  Ok(table)
}

## Read and validate the registry policy's approved Alpine origin.
export pure alpine_origin(source: Str) -> Result[Str, Error] {
  let decoded = codec.decode("toml", source) ?? { fail f"registries.toml is invalid TOML: {.message}" }
  guard let data = decoded.require(Object) else { fail "registries.toml must contain only enforce, [cargo], [npm], [python], and [artifacts]" }
  fail "registries.toml must contain only enforce, [cargo], [npm], [python], and [artifacts]" unless keys(data) == ["artifacts", "cargo", "enforce", "npm", "python"]
  fail "registries.toml enforce must be a boolean" unless field(data, "enforce") is Bool
  let cargo = url_table(data, "cargo", ["source", "native"], "sparse+https://")?
  guard let npm = field(data, "npm").require(Object) else { fail "registries.toml [npm] must contain only registry and allowed" }
  fail "registries.toml [npm] must contain only registry and allowed" unless keys(npm) == ["allowed", "registry"]
  let registry = field(npm, "registry").require(Str) ?? ""
  fail "registries.toml npm.registry must be a https:// URL ending in /" unless registry.starts_with("https://") and registry.ends_with("/")
  guard let allowed = field(npm, "allowed").require(List[Any]) else { fail "registries.toml npm.allowed must contain unique https:// URLs ending in /" }
  var seen = []
  for item in allowed {
    let url = item.require(Str) ?? ""
    fail "registries.toml npm.allowed must contain unique https:// URLs ending in /" when !url.starts_with("https://") or !url.ends_with("/") or url in seen
    seen += [url]
  }
  let python = url_table(data, "python", ["index"], "https://")?
  let artifacts = url_table(data, "artifacts", ["mirror", "alpine"], "https://")?
  let base = field(artifacts, "alpine").require(Str) ?? ""
  let mirror = field(artifacts, "mirror").require(Str) ?? ""
  fail "registries.toml artifacts.alpine must be a path under artifacts.mirror" unless base.starts_with(mirror)
  Ok(base)
}

## Load the policy next to the selected fleet catalog.
export proc current() [fs, env, error] -> Result[Repository, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let fleet = catalog.parent()
  let file = fleet / "registries.toml"
  fail f"registry policy is a symlink: {file}" when file.is_symlink() ?? false
  let contents = file.read_text() ?? { fail f"cannot read registry policy at {file}: {.message}" }
  let base = alpine_origin(contents)?
  load(base, fleet.parent() / "mirror" / "alpine.toml")
}

## Check tracked files using the committed Alpine policy.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let policy = current() ?? { return Ok([finding.finding(repository, "alpine-apk-repository", "mirror/alpine.toml", .message, "operational")]) }
  check_with(root, repository, tags, policy)
}

## Plan Dockerfile rewrites using the committed Alpine policy.
export proc plan(root: Path, tags: List[Str]) -> Result[Map[Str, Str], Error] {
  return Ok({}) when "fork" in tags
  plan_with(root, tags, current()?)
}
