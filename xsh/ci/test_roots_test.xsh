##! xsht runs only the files that xsht-config.ini names, and a filter for an unnamed file passes with no tests.

test every_test_file_is_a_test_root { |ctx|
  let root = ctx.core_dir.parent()
  let config = (root / "xsht-config.ini").read_text()?.replace("test_roots =", with: "")
  let roots = [line.trim() for line in config.lines()]
  let files = [
    entry.path.relative_to(root).display()
    for entry in fs.walk(ctx.core_dir)?
    if entry.name.ends_with("_test.xsh")
  ]
  let missing = [file for file in files if file not in roots]
  assert missing == []
}
