##! Find the Makefile that GNU Make reads in a directory.

const names = ["GNUmakefile", "makefile", "Makefile"]

## The Makefile names a directory lists, in the order GNU Make tries them.
## macOS ignores case, so probing for `makefile` there also finds `Makefile`.
export proc listed(directory: Path) [fs] -> List[Str] {
  let present = try { [child.path.name() for child in fs.children(directory)?] } ?? []
  [name for name in names if name in present]
}

## The Makefile GNU Make reads in a directory, or null. It may be a symlink.
export proc selected(directory: Path) [fs] -> Path? {
  for name in listed(directory) { return directory / name }
  null
}
