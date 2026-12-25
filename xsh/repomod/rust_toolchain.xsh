##! Check and plan the fleet Rust toolchain policy.

use finding
use fleet.intent
use language_sources
use workflows

const path = "rust-toolchain.toml"
## The nightly every Rust repository in the fleet pins.
export const channel = "nightly-2026-11-09"
const required = ["rust-src", "clippy"]
const dated = rx"^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$"
const nightly = rx"nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}"
const comment = rx"(^|[ \t])#"
const assignment = rx"""(?u)^[ \t]*(channel|components|'channel'|'components'|"channel"|"components")[ \t]*="""

type Config = {source: Str?, document: intent.Object?, problem: Str?, operational: Bool}

type Span = {start: Int, end: Int}

type Replacement = {span: Span, value: Str}

type Layout = {start: Int?, end: Int, channel: List[Span], components: List[Span]}

type Analysis = {message: Str?, fixable: Bool}

pure string_end(chars: List[Str], start: Int) -> Result[Int] {
  let quote = chars[start]
  let triple = start + 2 < chars.len() and chars[start + 1] == quote and chars[start + 2] == quote
  var i = start + (if triple { 3 } else { 1 })
  while i < chars.len() {
    if quote == "\"" and chars[i] == "\\" {
      i += 2
      continue
    }

    if chars[i] == quote {
      guard triple else { return Ok(i + 1) }
      var end = i
      while end < chars.len() and chars[end] == quote { end += 1 }
      return Ok(end) when end - i >= 3
      i = end
    } else {
      i += 1
    }
  }

  fail "unterminated TOML string"
}

pure value_end(chars: List[Str], start: Int) -> Result[Int] {
  var depth = 0
  var last = start
  var index = start
  while index < chars.len() {
    let c = chars[index]
    if c in ["\"", "'"] {
      index = string_end(chars, index)?
      last = index
    } else if c == "#" {
      while index < chars.len() and chars[index] != "\n" { index += 1 }
    } else if c in ["[", "{"] {
      depth += 1
      index += 1
      last = index
    } else if c in ["]", "}"] {
      depth -= 1
      index += 1
      last = index
    } else if c == "\n" {
      return Ok(last) when depth == 0
      index += 1
    } else {
      index += 1
      if c.trim() != "" { last = index }
    }
  }

  Ok(last)
}

pure layout(source: Str) -> Result[Layout] {
  let chars = [c for c in source]
  var index = 0
  var line_start = 0
  var depth = 0
  var active = false
  var start = null
  var end = chars.len()
  var channels = []
  var components = []
  while index < chars.len() {
    if index == line_start and depth == 0 {
      var line_end = line_start
      while line_end < chars.len() and chars[line_end] != "\n" { line_end += 1 }
      let line = chars[line_start..line_end].join("")
      let trimmed = line.trim()
      let table = rx"(?u)^\[\s*(.*?)\s*\](?:[ \t]*#.*)?$"
      let header = trimmed.starts_with("[[") or table.matches(trimmed)
      if header {
        if active { end = line_start }
        let name = if table.matches(trimmed) { table.captures(trimmed)[1].trim() } else { "" }
        active = name in ["toolchain", "'toolchain'", "\"toolchain\""]
        if active { start = line_start }
        index = if line_end < chars.len() { line_end + 1 } else { line_end }
        line_start = index
        continue
      }

      if active and assignment.matches(line) {
        let hit = assignment.find(line)[0]
        let field = assignment.captures(hit.text)[1].replace("'", with: "").replace("\"", with: "")
        var value = line_start + hit.text.count_chars()
        while value < line_end and chars[value] in [" ", "\t"] { value += 1 }
        let span = Span(start: value, end: value_end(chars, value)?)
        if field == "channel" { channels = [@channels, span] } else { components = [@components, span] }
      }
    }

    let c = chars[index]
    if c in ["\"", "'"] {
      let stop = string_end(chars, index)?
      for i in range(index, stop) { if chars[i] == "\n" { line_start = i + 1 } }
      index = stop
    } else if c == "#" {
      while index < chars.len() and chars[index] != "\n" { index += 1 }
    } else if c in ["[", "{"] {
      depth += 1
      index += 1
    } else if c in ["]", "}"] {
      depth -= 1
      index += 1
    } else if c == "\n" {
      line_start = index + 1
      index += 1
    } else {
      index += 1
    }
  }

  Ok(Layout(start:, end:, channel: channels, components:))
}

proc read_config(root: Path) -> Config {
  let file = root / path
  guard let exists = file.exists() else { |problem|
    return {source: null, document: null, problem: f"cannot inspect {path}: {problem.message}", operational: true}
  }
  let link_result = file.is_symlink()
  if let Ok(linked) = link_result {
    if linked { return {source: null, document: null, problem: f"{path} is a symlink", operational: false} }
  } else if exists {
    if let Err(problem) = link_result {
      return {source: null, document: null, problem: f"cannot inspect {path}: {problem.message}", operational: true}
    }
  }

  return {source: null, document: null, problem: null, operational: false} unless exists
  guard let regular = file.is_file() else { |problem|
    return {source: null, document: null, problem: f"cannot inspect {path}: {problem.message}", operational: true}
  }
  if ! regular { return {source: null, document: null, problem: f"{path} is not a regular file", operational: false} }
  guard let directory = fs.open_root(root) else { |problem|
    return {source: null, document: null, problem: f"cannot read {path}: {problem.message}", operational: true}
  }
  guard let snapshot = directory.read_regular(p"rust-toolchain.toml", max_bytes: 16777216) else { |problem|
    return {source: null, document: null, problem: f"cannot read {path}: {problem.message}", operational: true}
  }
  guard let source = snapshot.data.utf8() else { |problem|
    return {source: null, document: null, problem: f"cannot read {path}: {problem.message}", operational: true}
  }
  guard let parsed = codec.decode("toml", source) else { |problem|
    return {source: source, document: null, problem: f"{path} is invalid TOML: {problem.message}", operational: false}
  }
  guard let document = parsed.require(intent.Object) else {
    return {source: source, document: null, problem: f"{path} is invalid TOML", operational: false}
  }
  {source: source, document: document, problem: null, operational: false}
}

pure analysis(config: Config) -> Result[Analysis] {
  if let problem = config.problem { return Ok({message: problem, fixable: false}) }
  if config.source == null {
    return Ok({message: f"declare {path} with toolchain.channel = '{channel}' and required components", fixable: true})
  }

  let document = config.document ?? {}
  if ! ("toolchain" in document) {
    return Ok({message: f"declare [toolchain] with channel = '{channel}' and required components", fixable: true})
  }

  guard let toolchain = intent.field(document, "toolchain").require(intent.Object) else {
    return Ok({message: "toolchain must be a table", fixable: false})
  }
  let raw = intent.field(toolchain, "components")
  let components: List[Str] = if raw == null {
    []
  } else if let Ok(values) = raw.require(List[Str]) {
    values
  } else {
    return Ok({message: "toolchain.components must be an array of strings", fixable: false})
  }
  let missing = [item for item in required if item not in components]
  var messages = []
  if (intent.field(toolchain, "channel").require(Str) ?? "") != channel {
    messages = [@messages, f"toolchain.channel must be '{channel}'"]
  }

  if ! missing.is_empty() { messages = [@messages, f"toolchain.components must include {missing.join(", ")}"] }
  return Ok({message: null, fixable: false}) when messages.is_empty()
  let current = layout(config.source)?
  let fixable = current.start != null and (! ("channel" in toolchain) or current.channel.len() == 1) and (! ("components" in toolchain) or current.components.len() == 1)
  Ok({message: messages.join("; "), fixable})
}

pure update(config: Config) -> Result[Str] {
  if let problem = config.problem { fail f"cannot fix {path}: {problem}" }
  let initial = f"[toolchain]\nchannel = \"{channel}\"\ncomponents = [\"rust-src\", \"clippy\"]\n"
  guard let source = config.source else { return Ok(initial) }
  let document = config.document ?? {}
  if ! ("toolchain" in document) {
    let newline = if "\r\n" in source { "\r\n" } else { "\n" }
    var prefix = source
    if prefix != "" and ! prefix.ends_with("\n") and ! prefix.ends_with("\r") { prefix += newline }
    if prefix != "" and ! prefix.ends_with(newline + newline) { prefix += newline }
    return Ok(prefix + initial.replace("\n", with: newline))
  }

  guard let toolchain = intent.field(document, "toolchain").require(intent.Object) else {
    fail "cannot fix rust-toolchain.toml because toolchain is not a table"
  }
  let raw = intent.field(toolchain, "components")
  let components: List[Str] = if raw == null {
    []
  } else if let Ok(values) = raw.require(List[Str]) {
    values
  } else {
    fail "cannot fix rust-toolchain.toml: toolchain.components must be an array of strings"
  }
  let current = layout(source)?
  fail "cannot safely edit toolchain settings outside a [toolchain] table" when current.start == null
  let {channel: channels, components: component_spans, ..} = current
  fail "cannot safely edit ambiguous toolchain settings" when ("channel" in toolchain and channels.len() != 1) or ("components" in toolchain and component_spans.len() != 1)
  let encoded = [codec.encode("json", value)? for value in components + [item for item in required if item not in components]].join(
    ", ",
  )
  let component_value = f"[{encoded}]"
  let channel_value = f"\"{channel}\""
  var replacements: List[Replacement] = []
  var additions = []
  if (intent.field(toolchain, "channel").require(Str) ?? "") != channel {
    if channels.is_empty() {
      additions = [@additions, f"channel = {channel_value}"]
    } else {
      replacements = [@replacements, {span: channels[0], value: channel_value}]
    }
  }

  if ! [item for item in required if item not in components].is_empty() {
    if component_spans.is_empty() {
      additions = [@additions, f"components = {component_value}"]
    } else {
      replacements = [@replacements, {span: component_spans[0], value: component_value}]
    }
  }

  var result = source
  if ! additions.is_empty() {
    let newline = if "\r\n" in source { "\r\n" } else { "\n" }
    var prefix = result[..current.end]
    if prefix != "" and ! prefix.ends_with("\n") and ! prefix.ends_with("\r") { prefix += newline }
    result = prefix + additions.join(newline) + newline + result[current.end..]
  }

  if replacements.len() == 2 and replacements[0].span.start < replacements[1].span.start {
    replacements = [replacements[1], replacements[0]]
  }

  for replacement in replacements {
    result = result[..replacement.span.start] + replacement.value + result[replacement.span.end..]
  }

  Ok(result)
}

proc is_rust(root: Path, tags: List[Str]) -> Result[Bool] {
  return Ok(true) when "rust" in tags
  Ok(! language_sources.cargo_candidates(root)?.is_empty())
}

# The dated nightly the configuration names, or an empty string.
pure configured(config: Config) -> Str {
  let toolchain = intent.object_at(config.document ?? {}, "toolchain") ?? {}
  let value = intent.field(toolchain, "channel").require(Str) ?? ""
  if dated.matches(value) { value } else { "" }
}

# A workflow line up to its comment.
pure uncommented(line: Str) -> Str {
  let comments = comment.find(line)
  if comments.is_empty() { line } else { line.split(comments[0].text, maxsplit: 1)[0] }
}

# A workflow may test an older nightly on purpose, so these are warnings and no fixer moves them. The
# nightly rust-toolchain.toml itself names is left out: that file's own finding covers it.
proc stale_workflows(root: Path, repository: Str, tags: List[Str], own: Str) -> Result[List[finding.Finding]] {
  let found = workflows.files(root, repository, "rust-toolchain", "fork" in tags)?
  var rows = found.problems
  for file in found.paths {
    let source = (root / file).read_text() ?? { fail f"cannot read {file}: {.message}" }
    for index, line in source.split("\n") {
      for hit in nightly.find(uncommented(line)) {
        continue when hit.text == own or hit.text >= channel
        var row = finding.finding(
          repository,
          "rust-toolchain",
          file,
          f"names {hit.text}, older than the approved {channel}; move it, or keep it if the job tests that nightly on purpose",
        )
        row.severity = "warning"
        row.line = index + 1
        rows += [row]
      }
    }
  }

  Ok(rows)
}

## Report toolchain policy violations for Rust repositories.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) unless is_rust(root, tags)
  let config = read_config(root)
  let result = analysis(config)?
  let stale = stale_workflows(root, repository, tags, configured(config))?
  guard let message = result.message else { return Ok(stale) }
  Ok(
    [
      finding.finding(
        repository,
        "rust-toolchain",
        path,
        message,
        if config.operational {
          "operational"
        } else {
          "violation"
        },
        fixable: result.fixable,
      ),
      @stale,
    ],
  )
}

# A comment keeps the old date: it may say why that nightly was chosen, or name what an action's commit stands for.
pure repinned(line: Str, old: Str) -> Str {
  let code = uncommented(line)
  code.replace(old, with: channel) + line.byte_slice(code.byte_len())
}

# Workflows that repeat the nightly the repair replaces, with the approved one in its place. Another
# toolchain a workflow names is a choice of its own and stays.
proc workflow_edits(root: Path, repository: Str, tags: List[Str], config: Config) -> Result[Map[Str, Str]] {
  let old = configured(config)
  return Ok({}) when old in ["", channel]
  let found = workflows.files(root, repository, "rust-toolchain", "fork" in tags)?
  for problem in found.problems { fail f"cannot update the toolchain in {problem.file ?? "a workflow"}: {problem.message}" }
  var edits: Map[Str, Str] = {}
  for file in found.paths {
    let source = (root / file).read_text() ?? { fail f"cannot read {file}: {.message}" }
    let updated = [repinned(line, old) for line in source.split("\n")].join("\n")
    if updated != source { edits = edits.set(file, updated) }
  }

  Ok(edits)
}

## Plan a source-preserving toolchain repair without writing the checkout.
export proc plan(root: Path, repository: Str, tags: List[Str]) [fs, process, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) unless is_rust(root, tags)
  let config = read_config(root)
  let source = update(config)?
  Ok(workflow_edits(root, repository, tags, config)?.set(path, source))
}
