##! Safe Dockerfile package rewrites using the approved owned-tools image.
use casefold
use dependency_installs as installs
use fleet.intent
use substitutes
use tools_lock

## Policy and repository context for a Dockerfile rewrite.
export type Context = {image: Str, packages: List[Str], repository: Str, policy: substitutes.Policy}
## A package removed from a RUN instruction at its original line.
export type Removed = {line: Int, package: Str}
## Proposed text and original source lines affected by the rewrite.
export type Rewrite = {text: Str, removed: List[Removed], prepended: Set[Int], stale: Set[Int]}
type Block = {start: Int, end: Int, keyword: Str}
type Edit = {start: Int, end: Int, replacement: List[Str]}
type Segment = {text: Str?, removed: List[Str]}
type RunEdit = {lines: List[Str], removed: List[Str]}

## Validate the image and approved asset policies and build a repository context.
export proc context(repository: Str, policy: substitutes.Policy) [fs, env, error] -> Result[Context?, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/owned-tools-image.toml"
  fail "owned-tools image policy is missing or not a regular file" when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  let source = file.read_text()?
  let data: intent.Object = codec.decode("toml", source)?.require()?
  guard let listed = intent.field(data, "tools").require(List[Str]) else { fail "owned-tools image policy needs a tools list of names" }
  let approved = tools_lock.read_policy(tools_lock.policy_file())?
  for tool in listed {
    let entry = approved.get(tool) ?? null
    guard let record = entry.require(intent.Object) else { fail f"owned-tools image tool {tool} has no approved musl asset for every architecture" }
    let asset_map = intent.field(record, "assets").require(intent.Object) ?? {}
    fail f"owned-tools image tool {tool} has no approved musl asset for every architecture" unless "aarch64-unknown-linux-musl" in asset_map and "x86_64-unknown-linux-musl" in asset_map
  }
  let empty: intent.Object = {}
  guard let managers = (data.get("packages") ?? empty).require(intent.Object) else { fail "owned-tools image policy packages must be a table" }
  var seen: Set[Str] = set.empty()
  var packages: List[Str] = []
  for entry in managers {
    let manager = substitutes.normalize_manager(entry.key)
    fail f"owned-tools image policy packages names an unknown manager {entry.key}" when manager not in ["apk", "apt", "brew", "dnf", "pacman"]
    fail f"owned-tools image policy packages lists manager {manager} more than once" when manager in seen
    seen = seen.add(manager)
    guard let entries = entry.value.require(intent.Object) else { fail f"owned-tools image policy packages.{entry.key} must be a table" }
    for package in entries {
      let name = package.key.trim()
      fail "package name must be non-empty" when name == ""
      if name.starts_with("^") { let _ = regex.compile(name)? }
      guard let tool = package.value.require(Str) else { fail f"packages.{entry.key}.{name} names an unknown image tool" }
      fail f"packages.{entry.key}.{name} names an unknown image tool" when tool not in listed
      packages += [name] when manager == "apk"
    }
  }
  let reference = intent.field(data, "reference").require(Str) ?? ""
  let digest = intent.field(data, "digest").require(Str) ?? ""
  return Ok(null) when reference.trim() == "" or digest.trim() == "" or packages.is_empty()
  Ok(Context(image: reference.trim() + "@" + digest.trim(), packages:, repository:, policy:))
}

pure lines(text: Str) -> List[Str] {
  let data = bytes.from_text(text)
  var start = 0
  var result: List[Str] = []
  for hit in rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".find(text) {
    result += [data[start..hit.end] as Str]
    start = hit.end
  }
  if start < data.len() { result += [data[start..] as Str] }
  result
}
pure eol(raw: Str) -> Str { if raw.ends_with("\r\n") { "\r\n" } else if raw.ends_with("\n") { "\n" } else if raw.ends_with("\r") { "\r" } else { "\n" } }
pure remove_eol(raw: Str) -> Str { rx"[\r\n]+$".replace(raw, with: "") }
pure words(text: Str) -> List[Str] { [item for item in rx"(?u)\s+".replace(text.trim(), with: " ").split(" ") if item != ""] }
pure rstrip(text: Str) -> Str { rx"(?u)\s+$".replace(text, with: "") }
pure continued(raw: Str) -> Bool {
  let body = rstrip(remove_eol(raw))
  body.ends_with("\\") and ! body.ends_with("\\\\")
}
pure blocks(rows: List[Str]) -> List[Block] {
  var output: List[Block] = []
  var index = 0
  while index < rows.len() {
    let raw = rows[index]
    let captured = rx"^[ \t]*([A-Za-z][A-Za-z0-9_-]*)".captures(raw)
    if raw.trim() == "" or raw.trim().starts_with("#") or captured.is_empty() { index += 1; continue }
    let start = index
    index += 1
    while index < rows.len() and continued(rows[index - 1]) { index += 1 }
    output += [{start, end: index, keyword: captured[1].upper()}]
  }
  output
}
pure logical(rows: List[Str]) -> Str {
  var parts: List[Str] = []
  for i in range(rows.len()) {
    var body = rstrip(remove_eol(rows[i]))
    if i < rows.len() - 1 and body != "" { body = rstrip(body[..body.count_chars() - 1]) }
    parts += [body]
  }
  words(parts.join(" ")).join(" ")
}
pure image_from(rows: List[Str], block: Block) -> Str? {
  let parts = words(logical(rows[block.start..block.end]))
  if parts.len() < 2 { return null }
  for word in parts[1..] { return word unless word.starts_with("--") }
  null
}
pure is_alpine(image: Str?) -> Bool {
  guard let value = image else { return false }
  let name = value.split("@")[0].split("/")[-1].split(":")[0]
  rx"(?i)^alpine(?:[.-][0-9][\w.-]*)?$".matches(name)
}
pure copy_from(rows: List[Str], block: Block) -> Str? {
  let capture = rx"(?i)^[ \t]*COPY[ \t]+--from=(\S+)".captures(logical(rows[block.start..block.end]))
  if capture.is_empty() { null } else { capture[1] }
}
pure keep_package(name: Str, context: Context) -> Result[Bool, Error] {
  guard let producer = substitutes.package_producer(name, "apk", context.policy)? else { return Ok(true) }
  let folded = casefold.fold(producer)
  return Ok(true) when folded == casefold.fold(context.repository)
  for entry in context.policy.exempt {
    if casefold.fold(entry.key) == casefold.fold(context.repository) {
      for item in entry.value { return Ok(true) when casefold.fold(item.producer) == folded }
    }
  }
  Ok(false)
}
pure covered(name: Str, packages: List[Str]) -> Result[Bool, Error] {
  for entry in packages {
    if entry.starts_with("^") {
      let pattern = regex.compile("(?u)\\A(?:" + entry + ")\\z")?
      return Ok(true) when pattern.matches(name)
    } else if casefold.fold(entry) == casefold.fold(name) { return Ok(true) }
  }
  Ok(false)
}
const value_flags = ["--virtual", "-t", "--repository", "-X", "--arch", "-a", "--cache-dir", "--keys-dir", "--fetch-timeout", "--timeout", "--proxy", "--mirror", "--allow-untrusted", "--force-non-repository", "--force-overwrite", "--force-old-package", "--latest", "-l"]
const safe_flags = ["--no-cache", "--no-network", "--update-cache", "--clean-protected-names", "--simulate", "-s", "--quiet", "-q", "--interactive", "-i", "--progress", "--upgrade", "-u", "--available"]
const pre_safe = ["-q", "--quiet", "-v", "--verbose"]
pure package_tokens(args: List[Str]) -> List[Str] {
  var result: List[Str] = []
  var index = 0
  while index < args.len() {
    let token = args[index]
    if token.starts_with("-") and token != "-" {
      index += if "=" not in token and token in value_flags { 2 } else { 1 }
    } else { result += [token]; index += 1 }
  }
  result
}
pure segment(text: Str, context: Context) -> Result[Segment?, Error] {
  let parts = words(text)
  return Ok(null) when parts.len() < 3 or parts[0] != "apk"
  var index = 1
  while index < parts.len() and parts[index].starts_with("-") {
    return Ok(null) when "=" not in parts[index] and parts[index] not in pre_safe
    index += 1
  }
  return Ok(null) when index >= parts.len() or parts[index] != "add"
  let before = parts[1..index]
  let args = parts[index + 1..]
  var kept: List[Str] = []
  var removed: List[Str] = []
  var cursor = 0
  while cursor < args.len() {
    let token = args[cursor]
    if token.starts_with("-") and token != "-" {
      if "=" in token { kept += [token]; cursor += 1; continue }
      if token in value_flags {
        return Ok(null) when cursor + 1 >= args.len()
        kept += [token, args[cursor + 1]]
        cursor += 2
        continue
      }
      return Ok(null) when token not in safe_flags and token != "--"
      kept += [token]; cursor += 1; continue
    }
    let name = installs.package_name(token)
    if name != "" and covered(name, context.packages)? and ! keep_package(name, context)? { removed += [name] } else { kept += [token] }
    cursor += 1
  }
  return Ok(null) when removed.is_empty()
  if package_tokens(kept).is_empty() { Ok({text: null, removed}) } else { Ok({text: ["apk", @before, "add", @kept].join(" "), removed}) }
}

type Span = {start: Int, end: Int}
pure strip_in_place(rows: List[Str], names: List[Str]) -> List[Str]? {
  let wanted = set.from([casefold.fold(name) for name in names])
  var output: List[Str] = []
  var saw_apk = false
  var in_add = false
  var skip_value = false
  for raw in rows {
    let end = eol(raw)
    let rawbytes = bytes.from_text(raw)
    let body = if rawbytes.len() >= end.byte_len() { rawbytes[..rawbytes.len() - end.byte_len()] as Str } else { "" }
    let stripped = rx"[ \t]+$".replace(body, with: "")
    let continuation = stripped.ends_with("\\")
    var content = if continuation { stripped[..stripped.count_chars() - 1] } else { body }
    var spans: List[Span] = []
    for token in rx"(?u)\S+".find(content) {
      let data = bytes.from_text(content)
      let word = data[token.start..token.end] as Str
      if word in ["&&", "||", ";"] { saw_apk = false; in_add = false; skip_value = false } else if rx"&&|\|\||;".matches(word) { return null } else if skip_value { skip_value = false } else if word == "apk" and ! in_add { saw_apk = true } else if saw_apk and ! in_add and word == "add" { in_add = true } else if in_add and word in value_flags { skip_value = true } else if in_add and ! word.starts_with("-") and casefold.fold(installs.package_name(word)) in wanted {
        let before = data[..token.start] as Str
        if before.trim() != "" {
          let trimmed = rx"[ \t]+$".replace(before, with: "")
          spans += [{start: trimmed.byte_len(), end: token.end}]
        } else {
          let after = data[token.end..] as Str
          let spaces = rx"^[ \t]*".find(after)
          let amount = if spaces.is_empty() { 0 } else { spaces[0].end }
          spans += [{start: token.start, end: token.end + amount}]
        }
      }
    }
    var reverse = spans.len()
    while reverse > 0 {
      reverse -= 1
      let data = bytes.from_text(content)
      content = data[..spans[reverse].start] as Str + data[spans[reverse].end..] as Str
    }
    if ! spans.is_empty() and content.trim() == "" {
      if ! continuation {
        return null when output.is_empty()
        let previous = output[-1]
        let prev_eol = eol(previous)
        let prior = bytes.from_text(previous)
        let kept = rx"[ \t]+$".replace(prior[..prior.len() - prev_eol.byte_len()] as Str, with: "")
        let shortened = if kept == "" { "" } else { kept[..kept.count_chars() - 1] }
        output = [@output[..output.len() - 1], rx"[ \t]+$".replace(shortened, with: "") + end]
      }
      continue
    }
    if continuation {
      output += [if spans.is_empty() { raw } else { rx"[ \t]+$".replace(content, with: "") + (if content.trim() != "" { " \\" } else { "\\" }) + end }]
    } else { output += [if spans.is_empty() { raw } else { content + end }] }
  }
  output
}
pure operator(value: Str) -> Str {
  let hits = rx"&&|\|\||;".find(value)
  if hits.is_empty() { ";" } else { let data = bytes.from_text(value); data[hits[0].start..hits[0].end] as Str }
}
pure rewrite_run(rows: List[Str], context: Context) -> Result[RunEdit?, Error] {
  let all = words(logical(rows))
  return Ok(null) when all.len() < 2 or all[0].upper() != "RUN"
  var index = 1
  var flags: List[Str] = []
  while index < all.len() and all[index].starts_with("--") { flags += [all[index]]; index += 1 }
  let command = all[index..].join(" ")
  return Ok(null) when command == "" or rx"""["'`$()<>#]""".matches(command) or rx"(^|[^&])&([^&]|$)|(^|[^|])\|([^|]|$)".matches(command)
  var segments: List[Str] = []
  var separators: List[Str] = []
  var cursor = 0
  let data = bytes.from_text(command)
  for hit in rx"[ \t]*(?:&&|\|\||;)[ \t]*".find(command) {
    segments += [data[cursor..hit.start] as Str]
    separators += [data[hit.start..hit.end] as Str]
    cursor = hit.end
  }
  segments += [data[cursor..] as Str]
  var rebuilt: List[Str?] = []
  var removed: List[Str] = []
  var dropped: Set[Int] = set.empty()
  for pos in range(segments.len()) {
    if let result = segment(segments[pos], context)? {
      removed += result.removed
      rebuilt += [result.text]
      if result.text == null { dropped = dropped.add(pos) }
    } else { rebuilt += [segments[pos].trim()] }
  }
  return Ok(null) when removed.is_empty()
  for pos in dropped {
    return Ok(null) when pos > 0 and operator(separators[pos - 1]) == "||"
    return Ok(null) when pos < separators.len() and operator(separators[pos]) == "||"
  }
  if dropped.is_empty() {
    if let original = strip_in_place(rows, removed) { return Ok({lines: original, removed}) }
  }
  var command_out = ""
  for pos in range(rebuilt.len()) {
    if let text = rebuilt[pos] {
      if command_out == "" { command_out = text } else { command_out += " " + operator(separators[pos - 1]) + " " + text }
    }
  }
  return Ok({lines: [], removed}) when command_out == ""
  let whitespace = rx"^[ \t]*".find(rows[0])
  let indent = if whitespace.is_empty() { "" } else { bytes.from_text(rows[0])[..whitespace[0].end] as Str }
  let flag_text = if flags.is_empty() { "" } else { " " + flags.join(" ") }
  Ok({lines: [indent + all[0] + flag_text + " " + command_out + eol(rows[0])], removed})
}

pure replace_first(text: Str, before: Str, after: Str) -> Str {
  guard let pos = text.find(before) else { return text }
  let data = bytes.from_text(text)
  data[..pos] as Str + after + data[pos + before.byte_len()..] as Str
}
pure same_reference(value: Str, reference: Str) -> Bool { value == reference or value.starts_with(reference + "@") }
pure add_edit(edits: List[Edit], edit: Edit) -> List[Edit] {
  var pos = 0
  while pos < edits.len() and (edits[pos].start < edit.start or (edits[pos].start == edit.start and edits[pos].end <= edit.end)) { pos += 1 }
  [@edits[..pos], edit, @edits[pos..]]
}
## Compute the complete source-preserving proposal without changing files.
export pure rewrite(text: Str, context: Context) -> Result[Rewrite?, Error] {
  var rows = lines(text)
  let all = blocks(rows)
  let reference = context.image.split("@")[0]
  var stale: Set[Int] = set.empty()
  for block in all {
    if block.keyword == "COPY" {
      if let value = copy_from(rows, block) {
        if value != context.image and same_reference(value, reference) {
          let old = rows[block.start]
          let changed = replace_first(old, "--from=" + value, "--from=" + context.image)
          if old != changed { rows[block.start] = changed; stale = stale.add(block.start + 1) }
        }
      }
    } else if block.keyword == "FROM" {
      let capture = rx"(?i)^[ \t]*FROM[ \t]+(?:--\S+[ \t]+)*(\S+)".captures(rows[block.start])
      if ! capture.is_empty() {
        let value = capture[1]
        if value != "\\" and value != context.image and same_reference(value, reference) {
          let line = rows[block.start]
          let hits = rx"(?i)^[ \t]*FROM[ \t]+(?:--\S+[ \t]+)*".find(line)
          let start = hits[0].end
          let data = bytes.from_text(line)
          rows[block.start] = data[..start] as Str + context.image + data[start + value.byte_len()..] as Str
          stale = stale.add(block.start + 1)
        }
      }
    }
  }
  let froms = [block for block in all if block.keyword == "FROM"]
  var edits: List[Edit] = []
  var removed: List[Removed] = []
  for stage in range(froms.len()) {
    let from = froms[stage]
    let stage_end = if stage + 1 < froms.len() { froms[stage + 1].start } else { rows.len() }
    continue unless is_alpine(image_from(rows, from))
    var touched = false
    for block in all {
      continue unless block.keyword == "RUN" and block.start >= from.end and block.start < stage_end
      if let proposal = rewrite_run(rows[block.start..block.end], context)? {
        edits = add_edit(edits, {start: block.start, end: block.end, replacement: proposal.lines})
        for name in proposal.removed {
          let item: Removed = {line: block.start + 1, package: casefold.fold(name)}
          removed += [item] when item not in removed
          touched = true
        }
      }
    }
    continue unless touched
    var has_copy = false
    var has_env = false
    for block in all {
      continue when block.start < from.end or block.start >= stage_end
      if block.keyword == "COPY" {
        if let value = copy_from(rows, block) { has_copy = true when same_reference(value, reference) }
      } else if block.keyword == "ENV" {
        has_env = true when rx"PATH=(?:/opt/laputa/bin:\$PATH|\$PATH:/opt/laputa/bin)(?:$|[^\w:/])".matches(logical(rows[block.start..block.end]))
      }
    }
    let ending = eol(rows[from.end - 1])
    var inserted: List[Str] = []
    if ! has_copy { inserted += ["COPY --from=" + context.image + " /opt/laputa /opt/laputa" + ending] }
    if ! has_env { inserted += ["ENV PATH=$PATH:/opt/laputa/bin" + ending] }
    if ! inserted.is_empty() { edits = add_edit(edits, {start: from.end, end: from.end, replacement: inserted}) }
  }
  var prepended: Set[Int] = set.empty()
  for block in all {
    continue unless block.keyword == "ENV" and block.end - block.start == 1
    let raw = rows[block.start]
    let ending = eol(raw)
    let rawbytes = bytes.from_text(raw)
    let body = if rawbytes.len() >= ending.byte_len() { rawbytes[..rawbytes.len() - ending.byte_len()] as Str } else { "" }
    let capture = rx"(?i)^([ \t]*ENV[ \t]+PATH=)/opt/laputa/bin:\$PATH([ \t]*)$".captures(body)
    if ! capture.is_empty() {
      edits = add_edit(edits, {start: block.start, end: block.end, replacement: [capture[1] + "$PATH:/opt/laputa/bin" + capture[2] + ending]})
      prepended = prepended.add(block.start + 1)
    }
  }
  var output: List[Str] = []
  var cursor = 0
  for edit in edits {
    output += rows[cursor..edit.start]
    output += edit.replacement
    cursor = edit.end
  }
  output += rows[cursor..]
  Ok({text: output.join(""), removed, prepended, stale})
}
