##! Rust collection rule parity tests.

use rust_collections
use workspace

test findings_positions_and_masking [fs, process, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  fp"{root}/src".mkdir()
  let source = fp"{root}/src/lib.rs"
  source.write_atomic("use std::collections::BTreeMap;\nfn main() { let _ = BTreeSet::new(); }\n")
  let _ = run.text git -C $root init -q
  let _ = run.text git -C $root add src/lib.rs
  let rows = rust_collections.check(root, "acme/demo", ["rust"])?
  assert [row.line ?? 0 for row in rows] == [1, 2]
  assert [row.column ?? 0 for row in rows] == [23, 21]
  assert [row.kind for row in rows] == ["violation", "violation"]
  assert "rustc-hash" in rows[0].message
  assert "foldhash::fast" in rows[1].message
  source.write_atomic(
    "// BTreeMap\n/* BTreeSet /* nested BTreeMap */ */\nconst DOC: &str = \"BTreeMap\";\nconst RAW: &str = r#\"BTreeSet\"#;\nconst BYTE: &[u8] = br#\"BTreeMap\"#;\nstruct MyBTreeMap;\nfn main() { let _ = MyBTreeMap; }\n",
  )
  assert rust_collections.check(root, "acme/demo", ["rust"])?.is_empty()
  source.write_atomic("const QUOTE: char = '\"';\nuse std::collections::BTreeMap;\n")
  let quote = rust_collections.check(root, "acme/demo", ["rust"])?
  assert [row.line ?? 0 for row in quote] == [2]
  assert [row.column ?? 0 for row in quote] == [23]
  source.write_atomic("é BTreeMap;\n")
  let unicode = rust_collections.check(root, "acme/demo", ["rust"])?
  assert unicode[0].column == 3
  source.write_atomic("éBTreeMap BTreeSet中\n")
  assert rust_collections.check(root, "acme/demo", ["rust"])?.is_empty()
  assert rust_collections.check(root, "acme/demo", ["fork"])?.is_empty()
  fp"{root}/tests/fixtures".mkdir()
  fp"{root}/tests/fixtures/case.rs".write_atomic("use std::collections::BTreeMap;\n")
  let _ = run.text git -C $root add tests/fixtures/case.rs
  assert rust_collections.check(root, "acme/demo", ["rust"])?.is_empty()
}

test workspace_exclusion_and_symlink [fs, process, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  fp"{root}/src".mkdir()
  fp"{root}/vendor/dep/src".mkdir()
  fp"{root}/Cargo.toml".write_atomic("[workspace]\nexclude = [\"vendor\"]\n")
  fp"{root}/vendor/dep/src/lib.rs".write_atomic("BTreeSet\n")
  fp"{root}/src/real.rs".write_atomic("BTreeMap\n")
  let link = fp"{root}/src/link.rs"
  let _ = run.text ln -s real.rs $link
  let _ = run.text git -C $root init -q
  let _ = run.text git -C $root add -f src/real.rs src/link.rs vendor/dep/src/lib.rs
  let rows = rust_collections.check(root, "acme/demo", ["rust"])?
  assert [row.file ?? "" for row in rows] == ["src/link.rs", "src/real.rs"]
  assert [row.kind for row in rows] == ["operational", "violation"]
  assert rows[0].message == "cannot read Rust source: symbolic links are not followed"
}

test nested_comment_offsets {
  let source = "let a = 1; /* x /* y */ BTreeMap */ let b = BTreeMap;\n"
  let masked = rust_collections.mask(source)
  assert masked.count_chars() == source.count_chars()
  assert masked.ends_with("let b = BTreeMap;\n")
  assert ! ("BTreeMap" in masked[..masked.find("let b") ?? 0])
}

test exclusion_paths_and_git_failure [fs, process, env, error] {
  assert workspace.excluded(["./nested//vendor/"], "nested/vendor/file.rs")
  assert ! workspace.excluded(["vendor"], "vendored/file.rs")
  assert ! workspace.excluded(["/vendor"], "vendor/file.rs")
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  env ({GIT_CEILING_DIRECTORIES: f"{root.parent()}"}) {
    let rows = rust_collections.check(root, "acme/demo", [])?
    assert rows.len() == 1
    assert rows[0].kind == "operational"
    assert rows[0].file == null
    assert rows[0].message.starts_with("cannot list Rust sources:")
  }?
}

test mask_exact_lexical_boundaries {
  let separators = bytes.from_ints([226, 128, 168, 226, 128, 169, 194, 133])?.utf8()?
  let cases = [
    {source: "", expected: ""},
    {source: "no literals é😀 BTreeMap\n", expected: "no literals é😀 BTreeMap\n"},
    {source: "/* é😀\r\n\t nested /* BTreeMap */ BTreeSet */x", expected: "      \n                                   x"},
    {source: "// é😀 BTreeMap\r\nBTreeSet", expected: "               \nBTreeSet"},
    {source: "r###\"é😀\nBTreeMap\"#\"###tail", expected: "       \n              tail"},
    {source: "br#\"éBTreeSet\"#tail", expected: "               tail"},
    {source: "wordr#\"BTreeMap\"# after", expected: "wordr#          # after"},
    {source: "ébr#\"BTreeSet\"#tail", expected: "ébr#          #tail"},
    {source: "r#\"open BTreeMap", expected: "                "},
    {source: "\"escaped \\\"BTreeMap\" after", expected: "                     after"},
    {source: "'a' '😀' '\\u{1f600}' 'life BTreeMap", expected: "                    'life BTreeMap"},
    {source: "/* unclosed BTreeSet", expected: "                    "},
    {source: "\"unterminated 😀\nBTreeSet", expected: "               \n        "},
    {source: "abcbrx raw_b r####x\nBTreeMap", expected: "abcbrx raw_b r####x\nBTreeMap"},
    {source: "a/*hi*/b//end\nBTreeMap", expected: "a      b     \nBTreeMap"},
    {source: "/*" + separators + "\r\n😀*/BTreeSet", expected: "      \n   BTreeSet"},
  ]
  for row in cases {
    let result = rust_collections.mask(row.source)
    assert result == row.expected
    assert result.count_chars() == row.source.count_chars()
  }
}
