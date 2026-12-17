##! Build repository Makefile and lock validation.

use build_repos
use fleet.intent

const digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

pure lock() -> intent.Object {
  let entries: List[Any] = [
    {name: "cpython", version: "3.15.1", url: "https://example.test/a", sha256: digest, size: 5},
    {name: "zlib", version: "1", urls: ["https://example.test/z"], sha256: digest},
  ]
  {schema_version: 1, inputs: entries}
}

proc write(root: Path, name: Str, data: Any) {
  (root / name).write(codec.encode("json", data)?)
}

test private_repositories_are_skipped [fs, error] { |ctx|
  assert build_repos.make_targets(ctx.temp_root, "acme/demo", true)?.is_empty()
  assert build_repos.locks(ctx.temp_root, "acme/demo", true)?.is_empty()
}

test makefile_targets_require_real_rules_not_phony_declarations [fs, error] { |ctx|
  let root = ctx.temp_root
  let missing = build_repos.make_targets(root, "acme/demo", false)?
  assert missing.len() == 1 and missing[0].file == "Makefile"
  (root / "makefile").write("build:\n\ttrue\n.PHONY: verify clean\nlint:\n\ttrue\n")
  let rows = build_repos.make_targets(root, "acme/demo", false)?
  assert rows.len() == 2
  assert "verify target" in rows[0].message and "clean target" in rows[1].message
  (root / "makefile").write("build:\nverify:\nlint:\nclean:\n")
  assert build_repos.make_targets(root, "acme/demo", false)?.is_empty()
  (root / "makefile").write("build:\rverify:\rlint:\rclean:\r")
  assert build_repos.make_targets(root, "acme/demo", false)?.is_empty()
}

test symlinks_are_not_followed [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let real = root / "real"
  real.write("build:\nverify:\nlint:\nclean:\n")
  let makefile = root / "Makefile"
  let made = run.capture --text ln -s $real $makefile
  assert made.status.ok
  assert build_repos.make_targets(root, "acme/demo", false)?[0].kind == "operational"
  let lock_file = root / "sources.lock.json"
  let linked = run.capture --text ln -s $real $lock_file
  assert linked.status.ok
  assert build_repos.locks(root, "acme/demo", false)?[0].kind == "operational"
}

test sources_are_required_and_valid_optional_locks_are_accepted [fs, error] { |ctx|
  let root = ctx.temp_root
  let missing = build_repos.locks(root, "acme/demo", false)?
  assert missing.len() == 1 and missing[0].message == "build repositories require sources.lock.json"
  write(root, "sources.lock.json", lock())
  write(root, "release-budgets.json", {schema_version: 1, targets: {}})
  write(root, "bootstrap.lock.json", {schema_version: 1, toolchain: "x"})
  assert build_repos.locks(root, "acme/demo", false)?.is_empty()
}

test schema_and_optional_documents_are_checked [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "sources.lock.json", lock())
  write(root, "release-budgets.json", {schema_version: 2, targets: []})
  write(root, "bootstrap.lock.json", {toolchain: "x"})
  let rows = build_repos.locks(root, "acme/demo", false)?
  assert [row.message for row in rows] == [
    "release-budgets.json schema_version must be the integer 1",
    "release-budgets.json needs a targets object",
    "bootstrap.lock.json schema_version must be the integer 1",
  ]
}

pure single(entry: Any) -> intent.Object { {schema_version: 1, inputs: [entry]} }

pure valid_input() -> intent.Object {
  {name: "cpython", version: "1", url: "https://example.test/a", sha256: digest, size: 5}
}

test input_fields_are_validated [fs, error] { |ctx|
  let cases: List[intent.Object] = [
    {entry: valid_input().set("name", 3), expected: "needs a non-empty string name"},
    {entry: valid_input().set("version", 3), expected: "needs a string version"},
    {entry: valid_input().set("sha256", digest.upper()), expected: "sha256 of 64 lowercase hex digits"},
    {entry: valid_input().set("sha256", "abc"), expected: "sha256 of 64 lowercase hex digits"},
    {entry: valid_input().set("url", null), expected: "exactly one of url and urls"},
    {entry: valid_input().set("urls", ["x"]), expected: "exactly one of url and urls"},
    {entry: valid_input().set("url", 3), expected: "url must be a string"},
    {entry: valid_input().set("url", null).set("urls", []), expected: "urls must be a non-empty list of strings"},
    {entry: valid_input().set("size", 0), expected: "size must be a positive integer"},
    {entry: valid_input().set("size", true), expected: "size must be a positive integer"},
    {entry: "not an object", expected: "inputs[0] must be an object"},
  ]
  for item in cases {
    write(ctx.temp_root, "sources.lock.json", single(intent.field(item, "entry")))
    let rows = build_repos.locks(ctx.temp_root, "acme/demo", false)?
    assert rows.len() == 1
    assert intent.field(item, "expected").require(Str)? in rows[0].message
  }
}

test duplicate_and_nonstring_urls_are_reported [fs, error] { |ctx|
  let root = ctx.temp_root
  let mixed: List[Union[Str, Int]] = ["ok", 3]
  let second = valid_input().set("url", null).set("urls", mixed)
  let entries: List[Any] = [valid_input(), second]
  write(root, "sources.lock.json", {schema_version: 1, inputs: entries})
  let rows = build_repos.locks(root, "acme/demo", false)?
  assert rows.len() == 2
  assert "duplicates an earlier input name" in rows[0].message
  assert "urls must be a non-empty list of strings" in rows[1].message
}

test numeric_json_keeps_python_type_and_range_behavior [fs, error] { |ctx|
  let root = ctx.temp_root
  let source = "{\"schema_version\":1,\"extra\":1e999,\"other\":NaN,\"inputs\":[{\"name\":\"a\",\"version\":\"1\",\"url\":\"x\",\"sha256\":\"" + digest + "\",\"size\":922337203685477580800000}]}"
  (root / "sources.lock.json").write(source)
  assert build_repos.locks(root, "acme/demo", false)?.is_empty()
  let unmodified = source.replace("https://example.test", with: "unchanged")
  (root / "sources.lock.json").write(
    unmodified.replace("\"name\":\"a\"", with: "\"name\":\"922337203685477580800000\""),
  )
  assert build_repos.locks(root, "acme/demo", false)?.is_empty()
  (root / "sources.lock.json").write(source.replace("922337203685477580800000", with: "1.0"))
  assert "size must be a positive integer" in build_repos.locks(root, "acme/demo", false)?[0].message
  (root / "sources.lock.json").write(source.replace("922337203685477580800000", with: "-922337203685477580800000"))
  assert "size must be a positive integer" in build_repos.locks(root, "acme/demo", false)?[0].message
  (root / "sources.lock.json").write(source.replace("922337203685477580800000", with: "01"))
  assert "not a valid JSON object" in build_repos.locks(root, "acme/demo", false)?[0].message
}

test rejects_malformed_documents_and_boolean_schema [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "sources.lock.json").write("{")
  (root / "release-budgets.json").write("[]")
  (root / "bootstrap.lock.json").write("nope")
  let malformed = build_repos.locks(root, "acme/demo", false)?
  assert [row.file ?? "" for row in malformed] == ["sources.lock.json", "release-budgets.json", "bootstrap.lock.json"]
  assert [row for row in malformed if "not a valid JSON object" in row.message].len() == 3
  write(root, "sources.lock.json", lock().set("schema_version", true))
  (root / "release-budgets.json").unlink()
  (root / "bootstrap.lock.json").unlink()
  let schema = build_repos.locks(root, "acme/demo", false)?
  assert schema.len() == 1 and "schema_version must be the integer 1" in schema[0].message
  write(root, "sources.lock.json", lock().set("schema_version", 1.0))
  let float_schema = build_repos.locks(root, "acme/demo", false)?
  assert float_schema.len() == 1 and "schema_version must be the integer 1" in float_schema[0].message
}

test missing_empty_and_nonlist_inputs_are_rejected [fs, error] { |ctx|
  let root = ctx.temp_root
  let cases: List[Any] = [{schema_version: 1}, {schema_version: 1, inputs: []}, {schema_version: 1, inputs: {}}]
  for data in cases {
    write(root, "sources.lock.json", data)
    let rows = build_repos.locks(root, "acme/demo", false)?
    assert rows.len() == 1 and rows[0].message == "sources.lock.json inputs must be a non-empty list"
  }
}

test rejects_ambiguous_duplicate_keys [fs, error] { |ctx|
  let root = ctx.temp_root
  let source = "{\"schema_version\":2,\"schema_version\":1,\"inputs\":[{\"name\":\"a\",\"version\":\"1\",\"url\":\"x\",\"sha256\":\"" + digest + "\"}]}"
  (root / "sources.lock.json").write(source)
  let rows = build_repos.locks(root, "acme/demo", false)?
  assert rows.len() == 1 and "not a valid JSON object" in rows[0].message
}

test rejects_unpaired_surrogate_escapes [fs, error] { |ctx|
  let source = "{\"schema_version\":1,\"inputs\":[{\"name\":\"\\ud800\",\"version\":\"1\",\"url\":\"x\",\"sha256\":\"" + digest + "\"}]}"
  (ctx.temp_root / "sources.lock.json").write(source)
  let rows = build_repos.locks(ctx.temp_root, "acme/demo", false)?
  assert rows.len() == 1 and "not a valid JSON object" in rows[0].message
}

test excessive_integer_digits_fail_as_in_python [fs, error] { |ctx|
  var digits = ""
  for _ in range(4301) { digits += "9" }
  let data = "{\"schema_version\":1,\"inputs\":[],\"extra\":" + digits + "}"
  (ctx.temp_root / "sources.lock.json").write(data)
  assert build_repos.locks(ctx.temp_root, "acme/demo", false) is Err(_)
}
