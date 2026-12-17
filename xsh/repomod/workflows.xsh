##! Workflow selection and policy checks.

use cache_write
use finding

## Managed workflow paths and problems encountered while enumerating them.
export type Files = {paths: List[Str], problems: List[finding.Finding]}

pure lower_key(name: Str) -> Str { name.lower() }

pure owned(name: Str) -> Bool {
  let parts = name.split("@")[0].lower().split(".")
  let stem = if parts.len() > 1 { parts[..parts.len() - 1].join(".") } else { parts[0] }
  stem in ["ci", "lint", "test", "android", "prerelease", "release"]
}

## Enumerate workflows in deterministic order without following directory or file symlinks.
export proc files(root: Path, repository: Str, id: Str, fork: Bool) [fs, error] -> Result[Files, Error] {
  let github = root / ".github"
  let directory = github / "workflows"
  if github.is_symlink() ?? false {
    return Ok(Files(paths: [], problems: [finding.finding(repository, id, ".github", "workflow parent directory is a symlink", "operational")]))
  }

  let linked = directory.is_symlink() ?? false
  return Ok(Files(paths: [], problems: [])) unless linked or (directory.exists() ?? false)
  if linked or ! (directory.is_dir() ?? false) {
    let message = "workflow directory is not a real directory"
    return Ok(Files(paths: [], problems: [finding.finding(repository, id, ".github/workflows", message, "operational")]))
  }

  var problems = []
  var paths = []
  let names = [child.path.name() for child in fs.children(directory)?]
  for name in (names |> sort-by(lower_key) |> collect()) {
    let parts = name.lower().split(".")
    continue unless parts.len() > 1 and parts[-1] in ["yaml", "yml"]
    continue when parts[..parts.len() - 1].join("") == ""
    continue when fork and ! owned(name)
    let file = directory / name
    let relative = f".github/workflows/{name}"
    if file.is_symlink() ?? false {
      let problem = finding.finding(repository, id, relative, "workflow symlinks are not followed", "operational")
      problems = [@problems, problem]
    } else if file.is_file() ?? false {
      paths = [@paths, relative]
    }
  }

  Ok(Files(paths:, problems:))
}

## Report unsafe workflow paths before inherited workflows, without following links.
export proc fork_names(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  let id = "fork-workflow-names"
  let found = files(root, repository, id, false)?
  let message = "use a fleet workflow name and retire the upstream workflow"
  let inherited = [finding.finding(repository, id, file, message) for file in found.paths if ! owned(fp"{file}".name())]
  Ok(found.problems + inherited)
}

## Check cache use in managed workflow files, reporting all file errors first.
export proc caches(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  let id = "cache-read-without-write"
  let found = files(root, repository, id, "fork" in tags)?
  var problems = found.problems
  var rows = []
  for file in found.paths {
    let source = (root / file).read_text()
    if let Ok(text) = source {
      rows = rows + cache_write.check(repository, file, text)
    } else if let Err(problem) = source {
      let message = f"cannot read workflow: {problem.message}"
      problems = [@problems, finding.finding(repository, id, file, message, "operational")]
    }
  }

  Ok(problems + rows)
}

type Diagnostic = {filepath: Str, id: Str, message: Str, line: Int, column: Int, severity: Str, fixable: Bool}

pure errors(output: Str, status: Int, targets: List[Str]) -> Result[List[Str]] {
  guard let items = codec.decode("json", output)?.require(List[Any]) else { fail "invalid workflow-lint finding list" }
  fail "invalid workflow-lint finding list" unless items.is_empty() == (status == 0)
  var problems = []
  for item in items {
    guard let row = item.require(Diagnostic) else { fail "invalid workflow-lint finding record" }
    fail "invalid workflow-lint finding record" unless row.filepath in targets and row.severity in ["error", "warning", "info"]
    if row.severity == "error" {
      let line = if row.line == 0 { 1 } else { row.line }
      problems = [@problems, f"{row.filepath}:{line}: workflow-lint {row.id}: {row.message}"]
    }
  }
  Ok(problems)
}

proc lint_changed(root: Path, executable: Path, targets: List[Str]) -> Result[List[Str]] {
  let result = cd (root) { run.capture --text --timeout=120s $executable --profile=correctness --format=json -- @targets }?
  let status = result.status.exit_code()?
  if !(status in [0, 1]) {
    let detail = result.stderr.trim()
    fail if detail == "" { f"workflow-lint exited {status}" } else { detail }
  }
  errors(result.stdout, status, targets)
}

## Check changed workflow files before committing a runner fix.
export proc validate(root: Path, changed: List[Str]) [fs, env, process, error] -> Result[List[Str], Error] {
  let targets = [path for path in changed if rx"^\.github/workflows/[^/]+\.ya?ml$".matches(path.lower())]
  return Ok([]) when targets.is_empty()
  guard let executable = process.which("workflow-lint") else {
    return Ok([".github/workflows:1: workflow-lint is required on PATH"])
  }
  guard let problems = lint_changed(root, executable, targets) else { |problem|
    if problem is Timeout { return Ok([".github/workflows:1: workflow-lint timed out while checking GitHub Actions files"]) }
    return Ok([f".github/workflows:1: workflow-lint could not check GitHub Actions files: {problem.message}"])
  }
  Ok(problems)
}
