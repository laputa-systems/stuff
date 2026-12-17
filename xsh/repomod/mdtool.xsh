##! Audit repository documentation using the installed mdtool executable.

use finding
use fleet.intent

const excluded_dirs = ["expected", "fixtures", "golden", "snapshots", "testdata"]

pure operational(repository: Str, message: Str) -> finding.Finding {
  finding.finding(repository, "mdtool", null, message, "operational")
}

pure parts(value: Str) -> List[Str] {
  let root = if value.starts_with("/") { ["/"] } else { [] }
  root + [part for part in value.split("/") if part != "" and part != "."]
}

## Whether a diagnostic path is excluded by mdtool policy.
export pure excluded(value: Str, prefixes: List[Str]) -> Bool {
  let segments = parts(value)
  if ! segments.is_empty() {
    return true when segments[-1] == "TODO.md"
    for segment in segments[..segments.len() - 1] { return true when segment in excluded_dirs }
  }
  for prefix in prefixes {
    let fields = parts(prefix)
    if ! fields.is_empty() and fields.len() <= segments.len() and segments[..fields.len()] == fields { return true }
  }
  false
}

## Whether a configured ignore addresses one mdtool finding code.
export pure is_code_ignore(value: Str) -> Bool {
  rx"^mdtool:[A-Z][0-9]{3}$".matches(value)
}

proc workspace(root: Path) -> List[Str] {
  let read = (root / "Cargo.toml").read_text()
  guard let source = read else { return [] }
  guard let doc = codec.decode("toml", source) else { return [] }
  let object = doc.require(intent.Object) ?? {}
  let config = intent.field(object, "workspace").require(intent.Object) ?? {}
  let values = intent.field(config, "exclude").require(List[Any]) ?? []
  collect {
    for item in values {
      if let Ok(text) = item.require(Str) {
        yield text unless parts(text).is_empty()
      }
    }
  }
}

enum Severity { ErrorLevel, WarningLevel, InfoLevel }

pure severity(value: Str) -> Severity? {
  match value {
    "error" => .ErrorLevel,
    "warn" => .WarningLevel,
    "warning" => .WarningLevel,
    "note" => .InfoLevel,
    "info" => .InfoLevel,
    else => null,
  }
}

pure severity_text(value: Severity) -> Str {
  match value {
    ErrorLevel => "error",
    WarningLevel => "warning",
    InfoLevel => "info",
  }
}

pure title_target(value: Str) -> Str {
  var rest = value
  while rest.starts_with("#") { rest = rest[1..] }
  rest.trim().lower()
}

## Interpret JSON Lines emitted by mdtool and its exit status.
export pure interpret(repository: Str, ignored: List[Str], prefixes: List[Str], stdout: Str, stderr: Str, status: Int) -> List[finding.Finding] {
  var rows: List[finding.Finding] = []
  var excluded_error = false
  let name = repository.split("/")[1]
  let lines = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(stdout, with: "\n").split("\n")
  for index, line in lines {
    continue when index == lines.len() - 1 and line == ""
    let decoded = codec.decode("json", line)
    guard let data = decoded else { |problem|
      rows += [operational(repository, f"mdtool returned invalid JSON: {problem.message}")]
      continue
    }
    guard let record = data.require(intent.Object) else {
      rows += [operational(repository, "mdtool returned a non-object finding")]
      continue
    }
    let code = intent.field(record, "code").require(Str)
    let level = intent.field(record, "severity").require(Str)
    let file = intent.field(record, "file").require(Str)
    let message = intent.field(record, "message").require(Str)
    let target = intent.field(record, "target").require(Str)
    if code is Err(_) or level is Err(_) or file is Err(_) or message is Err(_) or target is Err(_) {
      rows += [operational(repository, "mdtool returned a finding with invalid fields")]
      continue
    }
    let code_value = code ?? ""
    let level_value = level ?? ""
    let file_value = file ?? ""
    let message_value = message ?? ""
    let target_value = target ?? ""
    guard let mapped = severity(level_value) else {
      rows += [operational(repository, "mdtool returned a finding with invalid fields")]
      continue
    }
    continue when f"mdtool:{code_value}" in ignored
    continue when code_value in ["C001", "C002", "C003"]
    continue when code_value == "T003" and title_target(target_value) == name.lower()
    continue when code_value == "L005" and rx"^\w+(?:::\w+)+$".matches(target_value)
    if excluded(file_value, prefixes) {
      if mapped == .ErrorLevel { excluded_error = true }
      continue
    }
    let line_number = intent.field(record, "line").require(Int)
    let column = intent.field(record, "col").require(Int)
    var detail = ""
    if let Ok(number) = line_number {
      if let Ok(col) = column { detail = f"line {number}:{col}: " }
    }
    detail += f"{code_value} {message_value}"
    if target_value != "" { detail += f": {target_value}" }
    rows += [finding.Finding(repository:, rule: "mdtool", file: file_value, message: detail, severity: severity_text(mapped), fixable: false, kind: "violation", line: null, column: null, code: null)]
  }
  let errors = [row for row in rows if row.kind == "violation" and row.severity == "error"]
  let diagnostic = stderr.trim()
  if !(status in [0, 1]) {
    let detail = if diagnostic == "" { f"exited with status {status}" } else { diagnostic }
    rows += [operational(repository, f"mdtool failed: {detail}")]
  } else if status == 1 and errors.is_empty() and ! excluded_error {
    let detail = if diagnostic == "" { "without an error finding" } else { diagnostic }
    rows += [operational(repository, f"mdtool reported an error exit {detail}")]
  } else if diagnostic != "" {
    rows += [operational(repository, f"mdtool wrote to stderr: {diagnostic}")]
  }
  rows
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
    if end == offset + count {
      result += input[offset..end].utf8() ?? "�"
    } else {
      result += "�"
    }
    offset = end
  }
  result
}

## Run mdtool and report its diagnostics for a catalogued repository.
export proc check(root: Path, repository: Str, tags: List[Str], ignored: List[Str]) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let home = e"HOME" ?? ""
  let executable = fp"{home}/.local/bin/mdtool"
  let result = try { cd (root) { run.capture --bytes --timeout=60s $executable check --root $root --untracked --quiet --json }? }
  guard let output = result else { |problem|
    if problem is Timeout { return Ok([operational(repository, "mdtool timed out after 60 seconds")]) }
    return Ok([operational(repository, f"cannot run {executable}: {problem.message}")])
  }
  let status = if output.status.signaled() { 0 - output.status.signal_number()? } else { output.status.exit_code()? }
  Ok(interpret(repository, ignored, workspace(root), lossy(output.stdout), lossy(output.stderr), status))
}
