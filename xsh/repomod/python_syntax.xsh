##! Validate Python source using the pinned native Ruff parser.
use fleet.intent

type Object = Map[Str, Any]

## Source syntax rejected by the parser; other errors indicate tool failure.
export error ValidationError = Invalid(message: Str)

proc approved_version() -> Result[Str] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let project = catalog.parent().parent() / "pyproject.toml"
  let source = project.read_text() ?? { fail f"cannot read Ruff pin from {project}: {.message}" }
  let parsed = codec.decode("toml", source) ?? { fail f"cannot parse Ruff pin from {project}: {.message}" }
  let doc = parsed.require(Object)?
  let groups = intent.field(doc, "dependency-groups").require(Object) ?? {}
  let dev = intent.field(groups, "dev").require(List[Str]) ?? []
  let matches = [item[6..] for item in dev if rx"^ruff==[0-9]+(?:\.[0-9]+)+$".matches(item)]
  fail f"expected one exact Ruff pin in {project}" unless matches.len() == 1
  Ok(matches[0])
}

## Reject invalid Python syntax; missing, mismatched, or failing Ruff is an error.
export proc validate(source: Str) [fs, process, env, error] -> Result[Unit, Error] {
  guard let executable = process.which("ruff") else { fail "ruff is required to validate Python syntax" }
  let approved = approved_version()?
  let version = run.capture --text $executable --version
  fail "cannot determine Ruff version" unless version.status.ok
  fail f"Ruff version must be {approved} (found {version.stdout.trim()})" unless version.stdout.trim() == f"ruff {approved}"
  let temp = fs.tempdir()?
  defer { temp.close() }
  let input = temp.host_path()? / "source.py"
  input.write_atomic(source)
  let result = run.capture --text $executable check --isolated --no-cache --ignore ALL --output-format json - < $input
  let code = result.status.shell_code()?
  fail f"Ruff syntax check failed: {result.stderr.trim()}" when code != 0 and code != 1
  let parsed = codec.decode("json", result.stdout) ?? { fail f"Ruff returned invalid syntax diagnostics: {.message}" }
  guard let diagnostics = parsed.require(List[Any]) else { fail "Ruff returned invalid syntax diagnostics" }
  if diagnostics.is_empty() {
    fail "Ruff failed without syntax diagnostics" unless code == 0
    return Ok(())
  }

  for raw in diagnostics {
    guard let row = raw.require(Object) else { fail "Ruff returned invalid syntax diagnostics" }
    let kind = intent.field(row, "code").require(Str) ?? ""
    fail "Ruff returned unexpected diagnostics" unless kind == "invalid-syntax"
    let message = intent.field(row, "message").require(Str) ?? "invalid syntax"
    let location = intent.field(row, "location").require(Object) ?? {}
    let line = intent.field(location, "row").require(Int) ?? 0
    let column = intent.field(location, "column").require(Int) ?? 0
    return Err(ValidationError.Invalid(f"invalid Python syntax at {line}:{column}: {message}"))
  }

  Ok(())
}
