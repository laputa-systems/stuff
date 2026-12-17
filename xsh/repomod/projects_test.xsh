##! Project metadata must be read without running package managers.

use projects

test jsonc_only_for_typescript {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let package = root / "package.json"
  package.write("{}")
  let config = root / "tsconfig.json"
  config.write(r"""{
    "url": "https://example.com/\"/*",
    // Comments can follow commas.
    "items": [1, /* comment */ 2,],
  }""")
  assert projects.javascript(root, "acme/demo", [])?.is_empty()
  config.write("{/*")
  let rows = projects.javascript(root, "acme/demo", [])?
  assert rows.len() == 1
  assert "unterminated block comment at offset 1" in rows[0].message
  package.write("{/* comment */}")
  let invalid = projects.javascript(root, "acme/demo", [])?
  assert invalid.len() == 1
  assert invalid[0].file == "package.json"
}

test locks_and_nested_manifests {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let missing = projects.javascript(root, "acme/demo", ["typescript"])?
  assert missing[0].message == "JavaScript or TypeScript tag has no package.json"
  (root / "build").mkdir()
  (root / "build/package.json").write("invalid")
  (root / "package.json").write("{\"packageManager\":\"pnpm@10\"}")
  let absent = projects.javascript(root, "acme/demo", [])?
  assert absent.len() == 1
  assert "without a matching lockfile" in absent[0].message
  (root / "pnpm-lock.yaml").write("")
  (root / "bun.lockb").write("")
  let rows = projects.javascript(root, "acme/demo", [])?
  assert rows.len() == 1
  assert rows[0].message == "multiple package-manager lockfiles are present: bun.lockb, pnpm-lock.yaml"
}

test python_metadata_and_symlinks {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let missing = projects.python(root, "acme/demo", ["python"])?
  assert missing[0].message == "python language tag has no pyproject.toml"
  (root / "buildsys").mkdir()
  (root / "buildsys/targets.py").write("")
  assert projects.python(root, "acme/demo", ["python"])?.is_empty()
  (root / "pyproject.toml").write("[project]\nrequires-python = '>=3.11'\n")
  (root / "uv.lock").symlink(to: root / "absent")
  let rows = projects.python(root, "acme/demo", [])?
  assert rows[0].message == "uv.lock is a symlink and is not followed"
}
