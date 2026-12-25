##! Checkout reads that fail, naming the path, instead of passing over what they cannot read.

use workspace

## A file or symlink of a checkout, by its path relative to the root.
export type Entry = {name: Str, relative: Str, kind: Str}

type Child = {name: Str, kind: Str}

const wildcard = rx"[*?\[\]{}\\]"

proc children(root: Path, at: Str) -> Result[List[Child], Error] {
  let directory = if at == "" { root } else { root / at }
  let listed = try { [Child(name: entry.name, kind: entry.kind) for entry in fs.children(directory)?] }
  guard let entries = listed else { |problem|
    fail f"cannot list {if at == "" { "the checkout root" } else { at }}: {problem.message}"
  }
  Ok(entries |> sort-by .name |> collect())
}

pure named(root: Path, directory: Path) -> Str {
  let relative = f"{directory.relative_to(root)}"
  if relative == "." { "the checkout root" } else { relative }
}

pure path_order(item: Path) -> Str { f"{item}" }

## The paths in one checkout directory, in name order. A directory that cannot be listed fails.
export proc paths(root: Path, directory: Path) [fs, error] -> Result[List[Path], Error] {
  let listed = try { [entry.path for entry in fs.children(directory)?] }
  guard let entries = listed else { |problem| fail f"cannot list {named(root, directory)}: {problem.message}" }
  Ok(entries |> sort-by(path_order) |> collect())
}

pure entry_at(base: Path, rest: Str) -> Path { if base == p"/" { fp"/{rest}" } else { base / rest } }

proc expand(directory: Path, pattern: Str) -> Result[List[Path], Error] {
  let segments = [segment for segment in pattern.split("/") if segment != ""]
  var literal = segments.len()
  while literal > 0 and ! wildcard.matches(segments[literal - 1]) { literal -= 1 }
  return directory.glob(pattern) when literal == segments.len()
  let rest = segments[literal..].join("/")
  let bases = if literal == 0 {
    [directory]
  } else {
    [base for base in directory.glob(segments[..literal].join("/"))? if base.kind()? == "dir"]
  }
  Ok([entry_at(base, rest) for base in bases if entry_at(base, rest).kind(follow_symlinks: true)? != null])
}

## The paths below one checkout directory that match a glob. A directory the pattern reaches and
## cannot search fails, also where the pattern names an entry of it without a wildcard.
export proc matching(root: Path, directory: Path, pattern: Str) [fs, error] -> Result[List[Path], Error] {
  guard let found = try { expand(directory, pattern)? } else { |problem|
    fail f"cannot search {named(root, directory)} for {pattern}: {problem.message}"
  }
  Ok(found)
}

proc descend(root: Path, at: Str, skipped: List[Str], excluded: Set[Str], depth: Int?) -> Result[List[Entry], Error] {
  var found: List[Entry] = []
  var directories = []
  for child in children(root, at)? {
    let relative = if at == "" { child.name } else { f"{at}/{child.name}" }
    continue when relative in excluded
    if child.kind != "dir" {
      found += [Entry(name: child.name, relative:, kind: child.kind)]
    } else if child.name not in skipped and (depth == null or depth > 0) {
      directories += [relative]
    }
  }

  let below = if depth == null { null } else { depth - 1 }
  for directory in directories { found += descend(root, directory, skipped, excluded, below)? }
  Ok(found)
}

## Every entry below root that is not a directory, a directory's own before those of its subdirectories,
## each by name. Links are listed and not followed. Directories named in `skipped`, paths in
## `excluded` and directories more than `depth` levels down are not read; any other directory that
## cannot be listed fails the walk.
export proc walk(
  root: Path,
  skipped: List[Str],
  excluded: List[Str] = [],
  depth: Int? = null,
) [fs, error] -> Result[List[Entry], Error] {
  descend(root, "", skipped, set.from([workspace.parts(item).join("/") for item in excluded]), depth)
}

## The text of a checkout file, or null when it is not UTF-8.
export proc text(root: Path, relative: Str) [fs, error] -> Result[Str?, Error] {
  guard let data = (root / relative).read_bytes() else { |problem| fail f"cannot read {relative}: {problem.message}" }
  Ok(data.utf8() ?? null)
}
