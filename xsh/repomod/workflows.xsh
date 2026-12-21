##! Workflow selection and policy checks.

use cache_write
use casefold
use finding
use workspace

const skipped = [
  ".cache",
  ".git",
  ".repomod",
  ".tox",
  ".venv",
  ".work",
  "__pycache__",
  "build",
  "dist",
  "node_modules",
  "target",
  "testdata",
  "vendor",
]
const lock = ".github/workflows/actions.lock"

## Managed workflow paths and problems encountered while enumerating them.
export type Files = {paths: List[Str], problems: List[finding.Finding]}

pure lower_key(name: Str) -> Str { casefold.fold(name) }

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
    return Ok(
      Files(
        paths: [],
        problems: [finding.finding(repository, id, ".github", "workflow parent directory is a symlink", "operational")],
      ),
    )
  }

  let linked = directory.is_symlink() ?? false
  return Ok(Files(paths: [], problems: [])) unless linked or (directory.exists() ?? false)
  if linked or ! (directory.is_dir() ?? false) {
    let message = "workflow directory is not a real directory"
    return Ok(
      Files(paths: [], problems: [finding.finding(repository, id, ".github/workflows", message, "operational")]),
    )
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
  var rows: List[finding.Finding] = []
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

pure workflow_path(name: Str) -> Bool {
  let pieces = name.split("/")
  pieces.len() == 3 and pieces[0] == ".github" and pieces[1] == "workflows" and (pieces[2].lower().ends_with(".yml") or pieces[2].lower()
    .ends_with(".yaml"))
}

pure composite_path(name: Str) -> Bool {
  casefold.fold(fp"{name}".name()) in ["action.yml", "action.yaml"]
}

proc composites(root: Path) -> List[Str] {
  let ignored = workspace.ignored_directories(root)
  var pending = [root]
  var found = []
  while ! pending.is_empty() {
    let directory = pending[-1]
    pending = pending[..pending.len() - 1]
    guard let entries = fs.children(directory) else { continue }
    for entry in entries {
      let file = entry.path
      continue when file.is_symlink() ?? false
      if file.is_dir() ?? false {
        if file.name() not in skipped and ! workspace.excluded(ignored, f"{file.relative_to(root)}") {
          pending += [file]
        }
      } else if (file.is_file() ?? false) and composite_path(file.name()) {
        found += [f"{file.relative_to(root)}"]
      }
    }
  }

  found
}

## Select workflows and local actions for workflow-lint, retaining filesystem diagnostics.
export proc action_files(root: Path, repository: Str, fork = false) [fs, process, error] -> Result[Files, Error] {
  let selected = files(root, repository, "gha-syntax", fork)?
  var paths = selected.paths
  if fork {
    paths = [file for file in paths if rx"^(ci|lint|test)\.ya?ml$".matches(casefold.fold(fp"{file}".name()))]
  } else {
    paths += composites(root)
  }

  var problems = selected.problems
  if (root / lock).is_symlink() ?? false {
    paths = []
    problems += [
      finding.finding(
        repository,
        "gha-syntax",
        lock,
        "GitHub Actions lockfile symlinks are not followed",
        "operational",
      ),
    ]
  }

  Ok(Files(paths: set.from(paths).to_list() |> sort-by(lower_key) |> collect(), problems:))
}

pure decode(repository: Str, output: Str, status: Int, targets: List[Str]) -> Result[List[finding.Finding]] {
  guard let items = codec.decode("json", output)?.require(List[Any]) else { fail "invalid workflow-lint finding list" }
  fail "invalid workflow-lint finding list" unless items.is_empty() == (status == 0)
  let rows: List[finding.Finding] = collect {
    for item in items {
      guard let row = item.require(Diagnostic) else { fail "invalid workflow-lint finding record" }
      fail "invalid workflow-lint finding record" unless row.filepath in targets and row.severity in [
        "error",
        "warning",
        "info",
      ]
      let entry = finding.finding(repository, "gha-syntax", row.filepath, f"workflow-lint {row.id}: {row.message}")
      yield {...entry, line: row.line, column: row.column, severity: row.severity, code: row.id}
    }
  }
  Ok(rows)
}

proc invoke(
  root: Path,
  executable: Path,
  targets: List[Str],
  correctness: Bool,
  repository: Str,
) -> Result[List[finding.Finding]] {
  let profile = if correctness { "--profile=correctness" } else { "--profile=default" }
  let result = cd (root) { run.capture --text --timeout=120s $executable $profile --format=json -- @targets }?
  let status = result.status.exit_code()?
  if ! (status in [0, 1]) {
    let detail = result.stderr.trim()
    fail if detail == "" { f"workflow-lint exited {status}" } else { detail }
  }

  decode(repository, result.stdout, status, targets)
}

## Run workflow-lint and return structured diagnostics without checking action approval.
export proc lint(
  root: Path,
  repository: Str,
  targets: List[Str],
  correctness = false,
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when targets.is_empty()
  guard let executable = process.which("workflow-lint") else {
    return Ok(
      [finding.finding(repository, "gha-syntax", ".github/workflows", "workflow-lint is required on PATH", "operational")],
    )
  }
  guard let rows = invoke(root, executable, targets, correctness, repository) else { |problem|
    let message = if problem is Timeout {
      "workflow-lint timed out while checking GitHub Actions files"
    } else {
      f"workflow-lint could not check GitHub Actions files: {problem.message}"
    }
    return Ok([finding.finding(repository, "gha-syntax", ".github/workflows", message, "operational")])
  }
  Ok(rows)
}

## Check changed workflow and local action files before committing a fix.
export proc validate(
  root: Path,
  changed: List[Str],
  fork = false,
) [fs, process, env, error] -> Result[List[Str], Error] {
  var targets = [name for name in changed if workflow_path(name) or composite_path(name)]
  if lock in changed {
    let selected = action_files(root, "", fork)?
    return Ok([f"{row.file ?? ""}: {row.message}" for row in selected.problems]) unless selected.problems.is_empty()
    targets = set.from(targets + [name for name in selected.paths if workflow_path(name)]).to_list()
      |> sort
      |> collect()
  }

  let rows = lint(root, "", targets, true)?
  Ok(
    [
      f"{row.file ?? ""}:{if row.line == null or row.line == 0 { 1 } else { row.line }}: {row.message}"
      for row in rows
      if row.severity == "error"
    ],
  )
}
