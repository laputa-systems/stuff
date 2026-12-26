##! Source-aware action discovery and pin rewriting.
use action_uses
use actions_pins

const sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

pure pins() -> Map[Str, actions_pins.Pin] {
  {
    "actions/checkout": actions_pins.Pin(channel: "v4", version: "v4.2.0", sha:),
    "dtolnay/rust-toolchain": actions_pins.Pin(channel: "v1", version: "v1", sha:),
  }
}

test discovery {
  let source = "jobs:\n  build:\n    uses: owner/reusable@v1\n    steps:\n      - uses: './local/action'\n      - uses: actions/checkout@v3\n      - uses: &shared actions/checkout@v2\n      - uses: *shared\n      - uses: ./../unsafe\n"
  let rows = action_uses.discover(source, true)?
  assert rows.len() == 6
  assert ! rows[0].lockable and rows[0].reference != null
  assert rows[1].local_directory == "local/action" and rows[1].quote == "'"
  assert rows[2].lockable and rows[2].rewritable and source[rows[2].start..rows[2].end] == "actions/checkout@v3"
  assert ! rows[3].rewritable and ! rows[4].rewritable
  assert rows[5].local_directory == null
}

test rewrite_pins_and_comments {
  let source = "jobs:\n  call:\n    uses: actions/checkout@v1\n  build:\n    steps:\n      - uses: 'actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' # v4.0.0 # keep\n      - {uses: actions/checkout@v2}\n"
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert changed.lock_needed
  assert "uses: actions/checkout@" + sha in changed.source
  assert "'actions/checkout@v4.2.0'  # keep" in changed.source
  assert "{uses: actions/checkout@v2}" in changed.source
  let filtered = action_uses.rewrite(source, true, pins(), set.from(["other/action"]))?
  assert filtered.source == source and ! filtered.lock_needed
}

test toolchain_and_composite {
  let source = "jobs:\n  build:\n    steps:\n      - uses: dtolnay/rust-toolchain@stable\n        with: {components: clippy}\n"
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert "dtolnay/rust-toolchain@" + sha in changed.source
  assert "with: {toolchain: stable, components: clippy}" in changed.source
  let composite = "runs:\n  using: composite\n  steps:\n    - uses: actions/checkout@v1\n"
  let changed_composite = action_uses.rewrite(composite, false, pins(), null)?
  assert ! changed_composite.lock_needed and "actions/checkout@" + sha in changed_composite.source
  let invalid = "jobs:\n  build:\n    steps:\n      - uses: dtolnay/rust-toolchain@stable\n        with: {}\n"
  let empty_flow = action_uses.rewrite(invalid, true, pins(), null)?
  assert "with: {toolchain: stable}" in empty_flow.source
}

test source_boundaries_and_refusals {
  let source = "# é\r\njobs:\r\n  x:\r\n    steps:\r\n      - uses: !!str \"actions/checkout@v1\"\r\n      - uses: ./safe\r\n"
  let found = action_uses.discover(source, true)?
  assert found.len() == 2 and found[0].line == 5 and found[0].column == 15
  assert source[found[0].start..found[0].end] == "!!str \"actions/checkout@v1\""
  assert found[0].quote == "\"" and found[1].local_directory == "safe"
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert "uses: \"actions/checkout@v4.2.0\"\r\n" in changed.source
  let block = "jobs:\n  x:\n    steps:\n      - uses: dtolnay/rust-toolchain@nightly\n        with:\n          components: clippy\n"
  let planned = action_uses.rewrite(block, true, pins(), null)?
  assert "with:\n          toolchain: nightly\n          components: clippy" in planned.source
  let no_with = "jobs:\n  x:\n    steps:\n      - uses: dtolnay/rust-toolchain@stable"
  let added = action_uses.rewrite(no_with, true, pins(), null)?
  assert "\n        with:\n          toolchain: stable\n" in added.source
  let refusal = "jobs:\n  x:\n    steps:\n      - uses: dtolnay/rust-toolchain@stable\n        with: null\n"
  assert action_uses.rewrite(refusal, true, pins(), null) is Err(_)
}

test rewritten_uses_carry_no_stale_version_comment {
  let old = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let steps = "jobs:\n  x:\n    steps:\n      - uses: actions/checkout@v3.1.0  # [pin:v3.1.0]\n      - uses: actions/checkout@" + old + " # release-" + old + "\n      - uses: actions/checkout@v3.1.0 # v3.1.0\n      - uses: actions/checkout@v3 # needed for tags\n"
  let changed = action_uses.rewrite(steps, true, pins(), null)?.source
  assert changed == "jobs:\n  x:\n    steps:\n      - uses: actions/checkout@v4.2.0  # [pin:v4.2.0]\n      - uses: actions/checkout@v4.2.0\n      - uses: actions/checkout@v4.2.0\n      - uses: actions/checkout@v4.2.0 # needed for tags\n"
  let composite = "runs:\n  using: composite\n  steps:\n    - uses: actions/checkout@" + old + " # v3.1.0\n"
  let expected = "runs:\n  using: composite\n  steps:\n    - uses: actions/checkout@" + sha + " # v4.2.0\n"
  assert action_uses.rewrite(composite, false, pins(), null)?.source == expected
}

test version_comment_boundary {
  let source = "jobs:\n  x:\n    steps:\n      - uses: actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa # v1#keep\n"
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert "# v1#keep" in changed.source
}

test multiple_documents_and_unchanged_lock {
  let source = "jobs:\n  x:\n    steps:\n      - uses: actions/checkout@v4.2.0\n---\njobs:\n  y:\n    steps:\n      - uses: |\n          actions/checkout@v1\n"
  let found = action_uses.discover(source, true)?
  assert found.len() == 2 and ! found[1].rewritable
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert changed.lock_needed and changed.source == source
  let malformed = "jobs: [broken\n"
  assert action_uses.discover(malformed, true) is Err(_)
}

test preserve_existing_toolchain_and_crlf {
  let source = "jobs:\r\n  x:\r\n    steps:\r\n      - uses: dtolnay/rust-toolchain@stable\r\n        with:\r\n          toolchain: beta\r\n"
  let changed = action_uses.rewrite(source, true, pins(), null)?
  assert "toolchain: beta\r\n" in changed.source
  assert ! ("toolchain: stable" in changed.source)
  let no_input = "jobs:\r\n  x:\r\n    steps:\r\n      - uses: dtolnay/rust-toolchain@stable\r\n"
  let added = action_uses.rewrite(no_input, true, pins(), null)?
  assert "\r\n        with:\r\n          toolchain: stable\r\n" in added.source
}

test mixed_newlines_unicode_anchors_and_documents {
  let source = "# é😀\r\njobs:\r  first:\n    steps:\r\n      - uses: &shared actions/checkout@v3\r\n      - uses: *shared\n      - uses: !!str \"actions/checkout@v1\"\r\n        name: \"é\"\n      - uses: dtolnay/rust-toolchain@stable\n        with: {components: clippy}\r\n---\r\njobs:\r\n  second:\r\n    steps:\r\n      - {name: 'é😀', uses: actions/checkout@v2}\r\n"
  let rows = action_uses.discover(source, true)?
  assert [row.line for row in rows] == [5, 5, 7, 9, 15]
  assert [row.column for row in rows] == [15, 15, 15, 15, 28]
  assert [row.start for row in rows] == [47, 47, 112, 173, 301]
  assert [row.end for row in rows] == [74, 74, 139, 202, 320]
  assert [row.rewritable for row in rows] == [false, false, true, true, false]
  assert [source[row.start..row.end] for row in rows] == [
    "&shared actions/checkout@v3",
    "&shared actions/checkout@v3",
    "!!str \"actions/checkout@v1\"",
    "dtolnay/rust-toolchain@stable",
    "actions/checkout@v2",
  ]
  let changed = action_uses.rewrite(source, true, pins(), null)?
  let expected = source.replace("!!str \"actions/checkout@v1\"", with: "\"actions/checkout@v4.2.0\"").replace(
    "dtolnay/rust-toolchain@stable",
    with: "dtolnay/rust-toolchain@" + sha,
  ).replace("{components: clippy}", with: "{toolchain: stable, components: clippy}")
  assert changed.lock_needed and changed.source == expected
}
