##! Find the Makefile that GNU Make reads in a directory.

use checkout_tree

const names = ["GNUmakefile", "makefile", "Makefile"]

## The Makefile names a directory lists, in the order GNU Make tries them.
## macOS ignores case, so probing for `makefile` there also finds `Makefile`.
## A directory that exists and cannot be listed fails.
export proc listed(directory: Path) [fs, error] -> Result[List[Str], Error] {
  return Ok([]) unless directory.exists()
  let present = [item.name() for item in checkout_tree.paths(directory, directory)?]
  Ok([name for name in names if name in present])
}

## The Makefile GNU Make reads in a directory, or null. It may be a symlink.
export proc selected(directory: Path) [fs, error] -> Result[Path?, Error] {
  for name in listed(directory)? { return Ok(directory / name) }
  Ok(null)
}
