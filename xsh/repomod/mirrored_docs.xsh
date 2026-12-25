##! The mirrored-docs policy.

use finding
use fleet.intent

proc compare(root: Path, repository: Str, tree: Str, relative: Str) -> Result[List[finding.Finding]] {
  let source = root / ".agents" / relative
  let mirror = root / ".claude" / relative
  return Ok([]) when source.kind()? == "symlink" or mirror.kind()? == "symlink"
  var rows = []
  if source.kind()? == "dir" and mirror.kind()? == "dir" {
    let children = [item.path.name() for item in fs.children(source)?]
    for name in intent.sorted(children) {
      rows = rows + compare(root, repository, tree, f"{relative}/{name}")?
    }
  } else if source.kind()? == "file" and mirror.kind()? == "file" {
    let equal = try { source.read_bytes()? == mirror.read_bytes()? }
    let file = f".claude/{relative}"
    if let Err(problem) = equal {
      let message = f"cannot compare with .agents/{relative}: {problem.message}"
      rows = [finding.finding(repository, "mirrored-docs", file, message, "operational")]
    } else if equal {
      let message = f"identical copy of .agents/{relative}; make .claude/{tree} a symlink to .agents/{tree} or the reverse"
      rows = [finding.finding(repository, "mirrored-docs", file, message)]
    }
  }

  Ok(rows)
}

## Compare matching regular files without descending into linked trees.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  var rows = []
  for tree in ["skills", "agents"] {
    rows = rows + compare(root, repository, tree, tree)?
  }

  Ok(rows)
}
