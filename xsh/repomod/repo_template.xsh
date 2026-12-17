##! The repo-integrity and repo-template rules.

use finding

const readmes = ["README.md", "README.rst", "README", "readme.md"]
const metadata = ["Cargo.toml", "pyproject.toml", "package.json", "go.mod", "Package.swift", "Makefile", "justfile"]

pure overlap(left: List[Str], right: List[Str]) -> Bool {
  ! [item for item in left if item in right].is_empty()
}

proc regular(directory: Path, filename: Str) -> Bool {
  let item = fp"{directory}/{filename}"
  (item.is_file() ?? false) and ! (item.is_symlink() ?? false)
}

proc has_any(directory: Path, names: List[Str]) -> Bool {
  for name in names {
    return true when regular(directory, name)
  }

  false
}

proc extension_manifest(directory: Path) -> Result[Bool] {
  return Ok(true) when regular(directory, "manifest.json")
  for item in fs.children(directory)? {
    if ! (item.path.is_symlink() ?? false) and (item.path.is_dir() ?? false)
      and has_any(item.path, ["manifest.json", "src/manifest.json"]) {
      return Ok(true)
    }
  }

  Ok(false)
}

## Check that a checkout has Git metadata and no symlinked top-level policy files.
export proc integrity(repository: Str, directory: Path) -> List[finding.Finding] {
  var rows = []
  if ! (fp"{directory}/.git".exists() ?? false) {
    rows = [finding.finding(repository, "repo-integrity", ".git", "checkout has no .git metadata")]
  }

  for name in ["README.md", "Cargo.toml", "pyproject.toml", "package.json"] {
    if fp"{directory}/{name}".is_symlink() ?? false {
      rows = [@rows, finding.finding(repository, "repo-integrity", name, "top-level policy file is a symlink")]
    }
  }

  rows
}

## Check the documentation and metadata that a repository's tags call for.
export proc templates(repository: Str, directory: Path, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  let needs_readme = overlap(tags, ["tool", "library", "app", "extension"])
  let needs_metadata = needs_readme or overlap(tags, ["system", "build"])
  let readme = has_any(directory, readmes)
  let extension = "extension" in tags
  if extension and ! (directory.exists() ?? false) {
    return Ok(
      [
        finding.finding(
          repository,
          "repo-template",
          null,
          f"rule could not complete: [Errno 2] No such file or directory: '{directory}'",
          "operational",
        ),
      ],
    )
  }

  let has_extension = extension and extension_manifest(directory)?
  let project = has_extension or has_any(directory, metadata)
  var rows = []
  if needs_readme and ! readme {
    rows = [@rows, finding.finding(repository, "repo-template", null, "add a human-written README")]
  }

  if needs_metadata and ! project {
    rows = [
      @rows,
      finding.finding(repository, "repo-template", null, "add project metadata or an understandable build entry point"),
    ]
  }

  if extension and ! has_extension {
    rows = [@rows, finding.finding(repository, "repo-template", null, "add the browser or editor extension manifest")]
  }

  if "library" in tags and readme and ! project {
    rows = [@rows, finding.finding(repository, "repo-template", null, "document package metadata and public API")]
  }

  Ok(rows)
}
