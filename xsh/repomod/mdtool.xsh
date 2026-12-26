##! Audit repository documentation using the installed mdtool executable.

use casefold
use diagnostic
use finding
use fleet.intent
use workspace

const excluded_dirs = ["expected", "fixtures", "golden", "snapshots", "testdata"]

pure operational(repository: Str, message: Str) -> finding.Finding {
  finding.finding(repository, "mdtool", null, message, "operational")
}

## Whether a diagnostic path is excluded by mdtool policy.
export pure excluded(value: Str, prefixes: List[Str]) -> Bool {
  let segments = workspace.parts(value)
  if ! segments.is_empty() {
    return true when segments[-1] == "TODO.md"
    for segment in segments[..segments.len() - 1] { return true when segment in excluded_dirs }
  }

  workspace.excluded(prefixes, value)
}

pure severity(value: Str) -> Str? {
  match value {
    "error" => "error"
    "warn" => "warning"
    "warning" => "warning"
    "note" => "info"
    "info" => "info"
    else => null
  }
}

pure title_target(value: Str) -> Str {
  var rest = value
  while rest.starts_with("#") { rest = rest[1..] }
  casefold.fold(rest.trim())
}

## Interpret JSON Lines emitted by mdtool and its exit status.
export pure interpret(
  repository: Str,
  ignored: List[Str],
  prefixes: List[Str],
  stdout: Str,
  stderr: Str,
  status: Int,
) -> List[finding.Finding] {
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
    continue when code_value == "T003" and title_target(target_value) == casefold.fold(name)
    continue when code_value == "L005" and rx"(?u)^\w+(?:::\w+)+$".matches(target_value)
    if excluded(file_value, prefixes) {
      if mapped == "error" { excluded_error = true }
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
    rows += [
      finding.Finding(
        repository:,
        rule: "mdtool",
        file: file_value,
        message: detail,
        severity: mapped,
        fixable: false,
        kind: "violation",
        line: null,
        column: null,
        code: null,
      ),
    ]
  }

  let errors = [row for row in rows if row.kind == "violation" and row.severity == "error"]
  let diagnostic = stderr.trim()
  if ! (status in [0, 1]) {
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

## Run mdtool and report its diagnostics for a catalogued repository.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  ignored: List[Str],
) -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let home = e"HOME" ?? ""
  let override = e"REPOMOD_MDTOOL" ?? ""
  if override != "" and ! override.starts_with("/") {
    return Ok([operational(repository, "REPOMOD_MDTOOL must be an absolute path")])
  }
  if override == "" and home == "" { return Ok([operational(repository, "cannot locate mdtool without HOME")]) }
  let directory = path.absolute(root)?
  let executable = if override == "" { fp"{home}/.local/bin/mdtool" } else { fp"{override}" }
  let result = try {
    cd (root) { run.capture --bytes --timeout=180s $executable check --root $directory --untracked --quiet --json }?
  }
  guard let output = result else { |problem|
    if problem is Timeout { return Ok([operational(repository, "mdtool timed out after 180 seconds")]) }
    return Ok([operational(repository, f"cannot run {executable}: {problem.message}")])
  }
  let status = if output.status.signaled() { 0 - output.status.signal_number()? } else { output.status.exit_code()? }
  Ok(
    interpret(
      repository,
      ignored,
      workspace.workspace_excluded(root),
      diagnostic.lossy(output.stdout),
      diagnostic.lossy(output.stderr),
      status,
    ),
  )
}
