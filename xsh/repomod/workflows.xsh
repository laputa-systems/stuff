##! Workflow file policy for fork repositories.

use finding

const id = "fork-workflow-names"

pure lower_key(name: Str) -> Str { name.lower() }

pure owned(name: Str) -> Bool {
  let parts = name.split("@")[0].lower().split(".")
  let stem = if parts.len() > 1 { parts[..parts.len() - 1].join(".") } else { parts[0] }
  stem in ["ci", "lint", "test", "android", "prerelease", "release"]
}

## Report unsafe workflow paths before inherited workflows, without following links.
export proc fork_names(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  let github = root / ".github"
  let directory = github / "workflows"
  if github.is_symlink() ?? false {
    return Ok([finding.finding(repository, id, ".github", "workflow parent directory is a symlink", "operational")])
  }

  let linked = directory.is_symlink() ?? false
  return Ok([]) unless linked or (directory.exists() ?? false)
  if linked or ! (directory.is_dir() ?? false) {
    let message = "workflow directory is not a real directory"
    return Ok([finding.finding(repository, id, ".github/workflows", message, "operational")])
  }

  var problems = []
  var inherited = []
  let names = [child.path.name() for child in fs.children(directory)?]
  for name in (names |> sort-by(lower_key) |> collect()) {
    let parts = name.lower().split(".")
    continue unless parts.len() > 1 and parts[-1] in ["yaml", "yml"]
    continue when parts[..parts.len() - 1].join("") == ""
    let file = directory / name
    let relative = f".github/workflows/{name}"
    if file.is_symlink() ?? false {
      let problem = finding.finding(repository, id, relative, "workflow symlinks are not followed", "operational")
      problems = [@problems, problem]
    } else if (file.is_file() ?? false) and ! owned(name) {
      let message = "use a fleet workflow name and retire the upstream workflow"
      inherited = [@inherited, finding.finding(repository, id, relative, message)]
    }
  }

  Ok(problems + inherited)
}
