##! Prefer laputa-rustix for direct Cargo dependencies.

use casefold
use finding
use fleet.intent
use workspace

const id = "laputa-rustix"
const dependency_tables = ["dependencies", "dev-dependencies", "build-dependencies"]
const pruned = [".git", ".work", ".venv", "node_modules", "target"]
const skipped = ["fixtures", "testdata", "snapshots", "golden", "third_party", "vendor"]
const native_registry = "sparse+https://crates.17166969.xyz/current/registry/"
const mirror_registry = "sparse+https://crates.17166969.xyz/current/crates-io/"

type Occurrence = {line: Int, column: Int, start: Int, end: Int}
enum Decision { Swap, Migrated, Other, Local, Unknown, Invalid }

pure table_path(text: Str) -> List[Str]? {
  var items: List[Str] = []
  var value = ""
  var quote = ""
  for character in text {
    if quote != "" {
      if character == quote { quote = "" } else { value += character }
    } else if character in ["'", "\""] { quote = character } else if character == "." { items += [value.trim()]; value = "" } else { value += character }
  }
  return null when quote != ""
  items + [value.trim()]
}

pure table_header(line: Str) -> Str? {
  let text = line.trim()
  return null unless text.starts_with("[") and ! text.starts_with("[[")
  let distance = text.reverse().find("]")
  return null when distance == null
  let end = text.count_chars() - distance - 1
  let suffix = text[end + 1..].trim()
  return null when suffix != "" and ! suffix.starts_with("#")
  text[1..end]
}

pure value_end(source: Str, start: Int) -> Int {
  var index = start
  var depth = 0
  var quote = ""
  while index < source.count_chars() {
    let c = source[index..index + 1]
    if quote != "" {
      if c == "\\" and quote == "\"" { index += 2; continue }
      if c == quote { quote = "" }
      index += 1
      continue
    }
    if c in ["\"", "'"] { quote = c } else if c == "#" { break } else if c in ["{", "["] { depth += 1 } else if c in ["}", "]"] { depth -= 1 } else if c == "\n" and depth == 0 { break }
    index += 1
  }
  index
}

pure occurrences(source: Str) -> List[Occurrence] {
  var dependency = false
  var offset = 0
  var result: List[Occurrence] = []
  for index, line in source.split("\n") {
    if let header = table_header(line) {
      let fields = table_path(header) ?? []
      dependency = ! fields.is_empty() and fields[-1] in dependency_tables
    } else if dependency {
      let stripped = rx"(?u)^\s+".replace(line, with: "")
      let column = line.count_chars() - stripped.count_chars()
      for key in ["rustix", "'rustix'", "\"rustix\""] {
        continue unless stripped.starts_with(key)
        let tail = rx"(?u)^\s+".replace(stripped[key.count_chars()..], with: "")
        if tail.starts_with("=") {
          let equals = line.find("=") ?? 0
          var start = offset + equals + 1
          while start < source.count_chars() and source[start..start + 1] in [" ", "\t"] { start += 1 }
          result += [{line: index + 1, column: column + 1, start, end: value_end(source, start)}]
        }
        break
      }
    }
    offset += line.count_chars() + 1
  }
  result
}

pure decision(source: Str, item: Occurrence) -> Decision {
  let data = toml.decode("rustix = " + source[item.start..item.end] + "\n")
  guard let decoded = data else { return .Invalid }
  let document = decoded.require(intent.Object) ?? {}
  let spec = intent.field(document, "rustix")
  if spec is Str { return .Swap }
  guard let row = spec.require(intent.Object) else { return .Unknown }
  let package = intent.field(row, "package")
  if package is "laputa-rustix" { return .Migrated }
  if package is Str { return .Other }
  if package != null { return .Unknown }
  if "path" in row or "git" in row { return .Local }
  .Swap
}

proc walk(root: Path, directory: Path, excluded: List[Str]) -> Result[List[Path], Error] {
  var found: List[Path] = []
  for child in fs.children(directory)? {
    let file = child.path
    let relative = f"{file.relative_to(root)}"
    continue when [part for part in relative.split("/") if casefold.fold(part) in skipped].len() > 0
    if file.is_dir() ?? false {
      continue when (file.is_symlink() ?? false) or file.name() in pruned or workspace.excluded(excluded, relative)
      found += walk(root, file, excluded)?
    } else if file.name() == "Cargo.toml" {
      found += [file]
    }
  }
  Ok(found)
}

pure by_file(path_value: Path) -> Str { f"{path_value}" }

## Find direct rustix dependencies and unreadable or invalid manifests.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  let excluded = workspace.workspace_excluded(root)
  let paths = walk(root, root, excluded)? |> sort-by(by_file) |> collect()
  var rows: List[finding.Finding] = []
  for file in paths {
    let relative = f"{file.relative_to(root)}"
    if file.is_symlink() ?? false {
      rows += [finding.finding(repository, id, relative, "manifest is a symlink", "operational")]
      continue
    }
    guard let source = file.read_text() else { |problem|
      rows += [finding.finding(repository, id, relative, f"cannot read manifest: {problem.message}", "operational")]
      continue
    }
    if let Err(problem) = toml.decode(source) {
      rows += [finding.finding(repository, id, relative, f"manifest is invalid TOML: {problem.message}", "operational")]
      continue
    }
    for item in occurrences(source) {
      let result = decision(source, item)
      if result == .Invalid {
        rows += [finding.finding(repository, id, relative, "cannot parse the `rustix` dependency specification", "operational")]
      } else if result == .Unknown {
        rows += [finding.finding(repository, id, relative, "dependency `rustix` has an unrecognizable specification", "operational")]
      } else if result == .Swap {
        let message = "dependency `rustix` is preferred as `laputa-rustix` (the laputa-systems fork of rustix without Windows support)"
        rows += [finding.Finding(repository:, rule: id, file: relative, message:, severity: "error", fixable: true, kind: "violation", line: item.line, column: item.column, code: null)]
      }
    }
  }
  Ok(rows)
}

pure rewrite(source: Str) -> Str {
  let items = occurrences(source)
  var result = source
  var index = items.len()
  while index > 0 {
    index -= 1
    let item = items[index]
    continue unless decision(result, item) == .Swap
    let raw = result[item.start..item.end]
    let text = raw.trim()
    let replacement = if text.starts_with("{") {
      let brace = raw.find("{") ?? 0
      let inner = rx"^[ \t]+".replace(raw[brace + 1..], with: "")
      "{ package = \"laputa-rustix\", registry = \"mycrates\", " + inner
    } else {
      f"{{ package = \"laputa-rustix\", registry = \"mycrates\", version = {text} }}"
    }
    result = result[..item.start] + replacement + result[item.end..]
  }
  result
}

pure table(doc: intent.Object, key: Str, config: Path) -> Result[intent.Object, Error] {
  return Ok({}) unless key in doc
  guard let value = doc.get(key)?.require(intent.Object) else { fail f"{config} defines `{key}` as a value, not a table" }
  Ok(value)
}

pure missing_blocks(doc: intent.Object, config: Path, replace_crates: Bool) -> Result[List[Str], Error] {
  let registries = table(doc, "registries", config)?
  if "mycrates" in registries {
    let raw = intent.field(registries, "mycrates")
    let row = raw.require(intent.Object) ?? {}
    fail f"{config} defines `registries.mycrates` with an unexpected index; expected '{native_registry}'" unless (intent.field(row, "index").require(Str) ?? "") == native_registry
    return Ok([])
  }
  let sources = table(doc, "source", config)?
  var blocks: List[Str] = []
  if replace_crates and ! ("crates-io" in sources) {
    blocks += ["[source.crates-io]\nreplace-with = \"stuff\"\n"]
    if "stuff" in sources {
      let mirror = intent.field(sources, "stuff").require(intent.Object) ?? {}
      fail f"{config} defines `source.stuff` without the expected registry '{mirror_registry}'" unless (intent.field(mirror, "registry").require(Str) ?? "") == mirror_registry
    } else { blocks += [f"[source.stuff]\nregistry = \"{mirror_registry}\"\n"] }
  }
  blocks += [f"[registries.mycrates]\nindex = \"{native_registry}\"\n"]
  Ok(blocks)
}

pure contains(composed: Any, original: Any) -> Bool {
  if let Ok(before) = original.require(intent.Object) {
    guard let after = composed.require(intent.Object) else { return false }
    for entry in before {
      if ! (entry.key in after) or ! contains(intent.field(after, entry.key), entry.value) { return false }
    }
    return true
  }
  composed == original
}

pure compose(source: Str, config: Path, replace_crates: Bool) -> Result[Str?, Error] {
  guard let document = toml.decode(source) else { |problem| fail f"{config} is invalid TOML: {problem.message}" }
  let original = document.require(intent.Object)?
  let blocks = missing_blocks(original, config, replace_crates)?
  return Ok(null) when blocks.is_empty()
  let joined = blocks.join("\n")
  let prefix = if source.ends_with("\n") { source } else { source + "\n" }
  let output = if source.trim() == "" { joined } else { prefix + "\n" + joined }
  guard let parsed = toml.decode(output) else { |problem| fail f"{config} cannot take the `mycrates` alias as appended tables ({problem.message}); edit it manually" }
  let combined = parsed.require(intent.Object)?
  fail f"{config} cannot take the `mycrates` alias without changing its existing keys" unless contains(combined, original) and missing_blocks(combined, config, replace_crates)?.is_empty()
  Ok(output)
}

proc copy(source: Path, destination: Path, base: Path) -> Result[Unit, Error] {
  destination.mkdir()
  for child in fs.children(source)? {
    let input = child.path
    let output = destination / input.name()
    continue when input.name() in pruned
    if input.is_symlink() ?? false {
      let link = input.readlink()?
      fail f"cannot safely copy symlink {input}: absolute target" when f"{link}".starts_with("/")
      guard let resolved = (input.dirname() / link).resolve() else { fail f"cannot safely copy symlink {input}: unresolved target" }
      let root = f"{base}"
      fail f"cannot safely copy symlink {input}: target escapes checkout" unless f"{resolved}" == root or f"{resolved}".starts_with(root + "/")
      output.symlink(to: link)
    } else if input.is_dir() ?? false {
      copy(input, output, base)?
    } else {
      fail f"cannot copy non-regular file {input}" unless fs.stat(input, follow_symlinks: false)?.kind == "file"
      input.copy(to: output)?
    }
  }
  Ok()
}

proc verify_links(directory: Path, base: Path) -> Result[Unit, Error] {
  for child in fs.children(directory)? {
    let file = child.path
    if file.is_symlink() ?? false {
      guard let resolved = file.resolve() else { fail f"cannot safely use symlink {file}: unresolved target" }
      let root = f"{base}"
      fail f"cannot safely use symlink {file}: target escapes scratch" unless f"{resolved}" == root or f"{resolved}".starts_with(root + "/")
    } else if file.is_dir() ?? false {
      verify_links(file, base)?
    }
  }
  Ok()
}

proc lock_directories(root: Path, manifests: List[Str]) -> List[Str] {
  var directories: List[Str] = []
  for name in manifests {
    var parent = fp"{name}".dirname()
    while true {
      let relative = f"{parent}"
      if (root / relative / "Cargo.lock").is_file() ?? false {
        if ! (relative in directories) { directories += [relative] }
        break
      }
      break when relative == "."
      parent = parent.dirname()
    }
  }
  directories |> sort |> collect()
}

pure lossy(input: Bytes) -> Str {
  if let Ok(text) = input.utf8() { return text }
  var result = ""
  var offset = 0
  while offset < input.len() {
    let first = input.byte_at(offset) ?? 0
    let count = if first < 128 { 1 } else if first >= 194 and first <= 223 { 2 } else if first >= 224 and first <= 239 { 3 } else if first >= 240 and first <= 244 { 4 } else { 0 }
    if count == 0 {
      result += "�"
      offset += 1
      continue
    }
    var end = offset + 1
    while end < input.len() and end < offset + count {
      let current = input.byte_at(end) ?? 0
      break when current < 128 or current > 191
      if end == offset + 1 and ((first == 224 and current < 160) or (first == 237 and current >= 160) or (first == 240 and current < 144) or (first == 244 and current >= 144)) { break }
      end += 1
    }
    result += if end == offset + count { input[offset..end].utf8() ?? "�" } else { "�" }
    offset = end
  }
  result
}

proc refresh_locks(root: Path, manifests: List[Str], changes: Map[Str, Str]) -> Result[Map[Str, Str], Error] {
  guard let cargo = process.which("cargo") else { fail "cargo is required to refresh Cargo.lock and was not found" }
  let temporary = fs.tempdir()?
  defer { temporary.close() }
  let dest = fp"{temporary.host_path()?}/work"
  copy(root, dest, root.resolve()?)?
  verify_links(dest, dest.resolve()?)?
  for change in changes {
    let file = fp"{dest}/{change.key}"
    file.dirname().mkdir()
    file.write(change.value)
  }
  var result = changes
  for directory in lock_directories(dest, manifests) {
    let project = dest / directory
    let outcome = cd (project) { env ({CARGO_TERM_COLOR: "never"}) { run.capture --bytes --timeout=600s $cargo metadata --format-version 1 --color never }? }?
    if ! outcome.status.ok {
      let detail = if outcome.stderr.len() != 0 { lossy(outcome.stderr).trim() } else { lossy(outcome.stdout).trim() }
      fail f"cargo metadata failed in {directory}: {detail}"
    }
    let name = if directory == "." { "Cargo.lock" } else { f"{directory}/Cargo.lock" }
    result = result.set(name, (project / "Cargo.lock").read_text()?)
  }
  Ok(result)
}

## Construct a validated manifest, registry and lockfile change plan.
export proc plan(root: Path, repository: Str, tags: List[Str]) -> Result[Map[Str, Str], Error] {
  let rows = check(root, repository, tags)?
  var changes: Map[Str, Str] = {}
  for row in rows {
    if row.fixable and row.file != null and ! (row.file in changes) {
      changes = changes.set(row.file, rewrite((root / row.file).read_text()?))
    }
  }
  let manifests = changes.keys()
  return Ok(changes) when manifests.is_empty()
  let legacy = root / ".cargo" / "config"
  fail f"{legacy} uses the legacy name, which Cargo reads instead of .cargo/config.toml; rename it to .cargo/config.toml before adding the `mycrates` alias" when (legacy.exists() ?? false) or (legacy.is_symlink() ?? false)
  let config = root / ".cargo" / "config.toml"
  fail f"{config} is a symlink; the `mycrates` alias cannot be ensured" when config.is_symlink() ?? false
  let source = if config.is_file() ?? false { config.read_text()? } else { "" }
  if let output = compose(source, config, ! ("fork" in tags))? { changes = changes.set(".cargo/config.toml", output) }
  refresh_locks(root, manifests, changes)
}
