##! Makefile lookup keeps the name a directory records.
use makefiles

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

test names_follow_make_order_and_recorded_spelling [fs, error] { |ctx|
  let root = ctx.temp_root
  assert makefiles.listed(root).is_empty() and makefiles.selected(root) == null
  assert makefiles.listed(root / "absent").is_empty()
  (root / "Makefile").write("all:\n")
  assert makefiles.listed(root) == ["Makefile"]
  assert makefiles.selected(root) == root / "Makefile"
  (root / "GNUmakefile").symlink(to: root / "absent")
  assert makefiles.listed(root) == ["GNUmakefile", "Makefile"]
  assert makefiles.selected(root) == root / "GNUmakefile"
  if ! (root / "makefile").exists()? {
    (root / "makefile").write("all:\n")
    assert makefiles.listed(root) == ["GNUmakefile", "makefile", "Makefile"]
  }
}
