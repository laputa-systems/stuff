##! Makefile lookup keeps the name a directory records.
use makefiles

test names_follow_make_order_and_recorded_spelling [fs, error] { |ctx|
  let root = ctx.temp_root
  assert makefiles.listed(root)?.is_empty() and makefiles.selected(root)? == null
  assert makefiles.listed(root / "absent")?.is_empty()
  (root / "Makefile").write("all:\n")
  assert makefiles.listed(root)? == ["Makefile"]
  assert makefiles.selected(root)? == root / "Makefile"
  (root / "GNUmakefile").symlink(to: root / "absent")
  assert makefiles.listed(root)? == ["GNUmakefile", "Makefile"]
  assert makefiles.selected(root)? == root / "GNUmakefile"
  if ! (root / "makefile").exists() {
    (root / "makefile").write("all:\n")
    assert makefiles.listed(root)? == ["GNUmakefile", "makefile", "Makefile"]
  }
}

test a_directory_that_cannot_be_listed_is_not_one_without_a_makefile [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "makefiles-unlistable")?
  (root / "Makefile").write("test:\n\tpytest\n")
  root.chmod(0o100)
  defer { root.chmod(0o700) }
  assert makefiles.listed(root) is Err(_)
  assert makefiles.selected(root) is Err(_)
}
