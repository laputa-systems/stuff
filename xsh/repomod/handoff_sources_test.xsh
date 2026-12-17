##! Offline source-lock handoff fixtures.
use fleet.intent
use handoff_model as model
use handoff_sources as sources

pure producer() -> model.Producer {
  {repository: "laputa-systems/gluon", packages: {"gluon-core": "gluon-core"}, publishes_to_crates_io: false, tools: {}}
}

pure handoff() -> model.Handoff {
  let asset1 = model.ReleaseAsset(
    name: "gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz",
    size: 950000,
    sha256: "a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2",
  )
  let asset2 = model.ReleaseAsset(
    name: "gluon-0.4.0-aarch64-apple-darwin.tar.xz",
    size: 850000,
    sha256: "c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4",
  )
  let assets: Map[Str, model.ReleaseAsset] = {
    "gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz": asset1,
    "gluon-0.4.0-aarch64-apple-darwin.tar.xz": asset2,
  }
  {
    producer: producer(),
    revision: "89abcdef0123456789abcdef0123456789abcdef",
    assets: assets,
    crate_versions: [],
    package_versions: {"gluon-core": "0.4.0"},
    archive_sha256: "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2",
  }
}

test finds_nested_source_pins [fs, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "sources.lock.json").write_atomic(
    "{\n  \"schema\": 1,\n  \"sources\": [\n    {\n      \"name\": \"gluon\",\n      \"target\": \"x86_64-unknown-linux-musl\",\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\",\n      \"sha256\": \"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\",\n      \"size\": 900000,\n      \"version\": \"0.3.1\",\n      \"release\": \"release-0123456789abcdef0123456789abcdef01234567\"\n    },\n    {\n      \"name\": \"gluon-core\",\n      \"url\": \"https://codeload.github.com/laputa-systems/gluon/tar.gz/0123456789abcdef0123456789abcdef01234567\",\n      \"rev\": \"0123456789abcdef0123456789abcdef01234567\",\n      \"sha256\": \"b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1\",\n      \"version\": \"0.3.1\"\n    },\n    {\n      \"name\": \"zlib\",\n      \"url\": \"https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz\",\n      \"sha256\": \"3838383838383838383838383838383838383838383838383838383838383838\",\n      \"version\": \"1.3.1\"\n    }\n  ],\n  \"darwin_tools\": {\n    \"gluon\": {\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-aarch64-apple-darwin.tar.xz\",\n      \"sha256\": \"c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3\",\n      \"size\": 800000,\n      \"version\": \"0.3.1\"\n    }\n  }\n}\n",
  )
  (root / "fixtures").mkdir()
  (root / "fixtures/sources.lock.json").write_atomic("not JSON")
  assert sources.pins(root, producer())? == set.from(["release-asset", "source-archive"])
  let findings = sources.findings(root, "acme/demo", handoff())?
  assert findings.len() == 3
  assert [item.fixable for item in findings] == [true, true, true]
  assert [item for item in findings if item.file == "sources.lock.json"].len() == 3
  let changes = sources.plan(root, handoff())?
  let updated = changes.get("sources.lock.json")?
  assert updated == "{\n  \"schema\": 1,\n  \"sources\": [\n    {\n      \"name\": \"gluon\",\n      \"target\": \"x86_64-unknown-linux-musl\",\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-89abcdef0123456789abcdef0123456789abcdef/gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz\",\n      \"sha256\": \"a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2\",\n      \"size\": 950000,\n      \"version\": \"0.4.0\",\n      \"release\": \"release-89abcdef0123456789abcdef0123456789abcdef\"\n    },\n    {\n      \"name\": \"gluon-core\",\n      \"url\": \"https://codeload.github.com/laputa-systems/gluon/tar.gz/89abcdef0123456789abcdef0123456789abcdef\",\n      \"rev\": \"89abcdef0123456789abcdef0123456789abcdef\",\n      \"sha256\": \"b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2\",\n      \"version\": \"0.4.0\"\n    },\n    {\n      \"name\": \"zlib\",\n      \"url\": \"https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz\",\n      \"sha256\": \"3838383838383838383838383838383838383838383838383838383838383838\",\n      \"version\": \"1.3.1\"\n    }\n  ],\n  \"darwin_tools\": {\n    \"gluon\": {\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-89abcdef0123456789abcdef0123456789abcdef/gluon-0.4.0-aarch64-apple-darwin.tar.xz\",\n      \"sha256\": \"c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4\",\n      \"size\": 850000,\n      \"version\": \"0.4.0\"\n    }\n  }\n}\n"
  (root / "sources.lock.json").write_atomic(updated)
  assert sources.findings(root, "acme/demo", handoff())?.is_empty()
  assert sources.plan(root, handoff())?.is_empty()
}

test refuses_unverifiable_metadata [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let cases = json.decode(
    "[{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\",\\n      \\\"sha512\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\"\\n    }\\n  ]\\n}\\n\",\"error\":\"release metadata cannot verify the sha512 pin\"},{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-riscv64.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\"\\n    }\\n  ]\\n}\\n\",\"error\":\"the release has no asset matching gluon-riscv64.tar.xz\"},{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\",\\n      \\\"version\\\": \\\"2026.1\\\"\\n    }\\n  ]\\n}\\n\",\"error\":\"cannot derive the new version of gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\"},{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"name\\\": \\\"unknown-crate\\\",\\n      \\\"url\\\": \\\"https://codeload.github.com/laputa-systems/gluon/tar.gz/0123456789abcdef0123456789abcdef01234567\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\",\\n      \\\"version\\\": \\\"0.3.1\\\"\\n    }\\n  ]\\n}\\n\",\"error\":\"cannot derive the version 0.3.1 of\"}]",
  )?.require(List[Any])?
  for raw in cases {
    let item = raw.require(intent.Object)?
    (root / "sources.lock.json").write_atomic(intent.field(item, "input").require(Str)?)
    let outcome = sources.plan(root, handoff())
    if let Err(problem) = outcome {
      assert intent.field(item, "error").require(Str)? in problem.message
    } else {
      fail "expected refusal"
    }
  }
}

test unpublished_and_unsupported_layout [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let path = root / "sources.lock.json"
  let source = "{\n  \"schema\": 1,\n  \"sources\": [\n    {\n      \"name\": \"gluon\",\n      \"target\": \"x86_64-unknown-linux-musl\",\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\",\n      \"sha256\": \"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\",\n      \"size\": 900000,\n      \"version\": \"0.3.1\",\n      \"release\": \"release-0123456789abcdef0123456789abcdef01234567\"\n    },\n    {\n      \"name\": \"gluon-core\",\n      \"url\": \"https://codeload.github.com/laputa-systems/gluon/tar.gz/0123456789abcdef0123456789abcdef01234567\",\n      \"rev\": \"0123456789abcdef0123456789abcdef01234567\",\n      \"sha256\": \"b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1\",\n      \"version\": \"0.3.1\"\n    },\n    {\n      \"name\": \"zlib\",\n      \"url\": \"https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.xz\",\n      \"sha256\": \"3838383838383838383838383838383838383838383838383838383838383838\",\n      \"version\": \"1.3.1\"\n    }\n  ],\n  \"darwin_tools\": {\n    \"gluon\": {\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-aarch64-apple-darwin.tar.xz\",\n      \"sha256\": \"c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3\",\n      \"size\": 800000,\n      \"version\": \"0.3.1\"\n    }\n  }\n}\n"
  path.write_atomic(source)
  let release = handoff()
  let unavailable = model.Handoff(
    producer: release.producer,
    revision: release.revision,
    assets: null,
    crate_versions: [],
    package_versions: {},
    archive_sha256: null,
  )
  let findings = sources.findings(root, "acme/demo", unavailable)?
  assert findings.len() == 3
  assert [item for item in findings if item.fixable].is_empty()
  assert [item for item in findings if item.message.ends_with(", which is not published")].len() == 3
  let compact = json.encode(json.decode(source)?)?
  path.write_atomic(compact)
  let result = sources.plan(root, release)
  if let Err(problem) = result {
    assert "cannot preserve the layout of sources.lock.json" in problem.message
  } else {
    fail "unsupported layout should be refused"
  }

  assert path.read_text()? == compact
}

test preserves_unicode_json_layout [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let cases = json.decode(
    "[{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"n\\\\u00f3t\\\\u00e9\\\": \\\"caf\\\\u00e9 \\\\ud83d\\\\ude00\\\",\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\",\\n      \\\"version\\\": \\\"0.3.1\\\"\\n    }\\n  ]\\n}\\n\",\"output\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"n\\\\u00f3t\\\\u00e9\\\": \\\"caf\\\\u00e9 \\\\ud83d\\\\ude00\\\",\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-89abcdef0123456789abcdef0123456789abcdef/gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2\\\",\\n      \\\"version\\\": \\\"0.4.0\\\"\\n    }\\n  ]\\n}\\n\"},{\"input\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"n\\u00f3t\\u00e9\\\": \\\"caf\\u00e9 \\ud83d\\ude00\\\",\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\\\",\\n      \\\"version\\\": \\\"0.3.1\\\"\\n    }\\n  ]\\n}\\n\",\"output\":\"{\\n  \\\"sources\\\": [\\n    {\\n      \\\"n\\u00f3t\\u00e9\\\": \\\"caf\\u00e9 \\ud83d\\ude00\\\",\\n      \\\"url\\\": \\\"https://github.com/laputa-systems/gluon/releases/download/release-89abcdef0123456789abcdef0123456789abcdef/gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz\\\",\\n      \\\"sha256\\\": \\\"a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2\\\",\\n      \\\"version\\\": \\\"0.4.0\\\"\\n    }\\n  ]\\n}\\n\"}]",
  )?.require(List[Any])?
  for raw in cases {
    let item = raw.require(intent.Object)?
    let source = intent.field(item, "input").require(Str)?
    (root / "sources.lock.json").write_atomic(source)
    let result = sources.plan(root, handoff())?
    assert result.get("sources.lock.json")? == intent.field(item, "output").require(Str)?
  }
}

test escaped_tokens_and_walk_order [fs, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let original = "{\n  \"sources\": [\n    {\n      \"n\\u00f3t\\u00e9\": \"caf\\u00e9 \\ud83d\\ude00\",\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-0123456789abcdef0123456789abcdef01234567/gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz\",\n      \"sha256\": \"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1\",\n      \"version\": \"0.3.1\",\n      \"quote \\\" and slash \\\\\": \"literal \\\\ud83d and \\\"quoted\\\" and \\\\ end\"\n    }\n  ]\n}\n"
  let expected = "{\n  \"sources\": [\n    {\n      \"n\\u00f3t\\u00e9\": \"caf\\u00e9 \\ud83d\\ude00\",\n      \"url\": \"https://github.com/laputa-systems/gluon/releases/download/release-89abcdef0123456789abcdef0123456789abcdef/gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz\",\n      \"sha256\": \"a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2a2\",\n      \"version\": \"0.4.0\",\n      \"quote \\\" and slash \\\\\": \"literal \\\\ud83d and \\\"quoted\\\" and \\\\ end\"\n    }\n  ]\n}\n"
  (root / "sources.lock.json").write_atomic(original)
  (root / "a").mkdir()
  (root / "a/sources.lock.json").write_atomic(original)
  (root / "fixtures").mkdir()
  (root / "fixtures/sources.lock.json").write_atomic("invalid JSON")
  let found = sources.findings(root, "acme/demo", handoff())?
  assert [item.file ?? "" for item in found] == ["sources.lock.json", "a/sources.lock.json"]
  let changes = sources.plan(root, handoff())?
  assert changes.get("sources.lock.json")? == expected
  assert changes.get("a/sources.lock.json")? == expected
}
