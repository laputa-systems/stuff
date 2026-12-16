##! Native tests for Worker build scripts and development helpers.

use build_runtime
use dev_support
use fixtures_seed
use orange_config
use ordered_json
use stage_orange_runtime

type PortCase = {raw: Str, expected: Int?}

const base_config = r"""{"name":"stuff","main":"entry.ts","no_bundle":true,"compatibility_date":"2026-10-30","compatibility_flags":["nodejs_compat"],"vars":{"STUFF_RELEASE":"old","A":"x"},"r2_buckets":[{"binding":"B","bucket_name":"bucket"}],"durable_objects":{"bindings":[{"name":"DO","class_name":"Cls"}]},"migrations":[{"tag":"v1","new_sqlite_classes":["Cls"]}]}"""

proc expect_config_error(text: Str, message: Str) -> Result[Unit, Error] {
  match orange_config.decode_config(text) {
    Ok(_) => fail f"accepted invalid configuration for {message}",
    Err(problem) => {
      assert problem.message == message, f"got '{problem.message}', expected '{message}'"
      Ok()
    }
  }
}

test ordered_json_matches_javascript_json {
  assert ordered_json.string("plain") == "\"plain\""
  assert ordered_json.string("é") == "\"é\""
  assert ordered_json.string("a\"b\\c") == "\"a\\\"b\\\\c\""
  assert ordered_json.string("\n\t\r") == "\"\\n\\t\\r\""
  assert ordered_json.string("\u{8}\u{c}\u{1}") == "\"\\b\\f\\u0001\""
  let compact_values = [
    ordered_json.Member(key: "b", value: ordered_json.compact_array([
      ordered_json.integer(1),
      ordered_json.boolean(true),
      ordered_json.string("x"),
    ])),
    ordered_json.Member(key: "a", value: ordered_json.compact_object([])),
  ]
  let compact = ordered_json.compact_object(compact_values)
  assert compact == "{\"b\":[1,true,\"x\"],\"a\":{}}", compact
  let pretty_values = [
    ordered_json.Member(key: "b", value: ordered_json.pretty_array(1, [
      ordered_json.integer(1),
      ordered_json.boolean(true),
      ordered_json.string("x"),
    ])),
    ordered_json.Member(key: "a", value: ordered_json.pretty_object(1, [])),
  ]
  let pretty = ordered_json.pretty_object(0, pretty_values)
  let expected = "{\n  \"b\": [\n    1,\n    true,\n    \"x\"\n  ],\n  \"a\": {}\n}"
  assert pretty == expected, pretty
  let updated = ordered_json.set_member(compact_values, "a", ordered_json.integer(2))
  assert ordered_json.compact_object(updated) == "{\"b\":[1,true,\"x\"],\"a\":2}"
  let appended = ordered_json.set_member(updated, "c", ordered_json.integer(3))
  assert ordered_json.compact_object(appended) == "{\"b\":[1,true,\"x\"],\"a\":2,\"c\":3}"
}

test orange_configuration_reports_validation_messages {
  let valid = orange_config.decode_config(base_config)?
  assert valid.name == "stuff"
  assert valid.vars.len() == 2
  assert valid.vars[0].name == "STUFF_RELEASE"
  assert valid.vars[1].name == "A"
  expect_config_error("[]", "invalid Orange configuration")
  expect_config_error(
    base_config.replace("\"name\":\"stuff\"", with: "\"extra\":1,\"name\":\"stuff\""),
    "unmapped Orange configuration field: extra",
  )
  expect_config_error(
    base_config.replace("\"main\":\"entry.ts\"", with: "\"main\":\"other.ts\""),
    "unsupported registry entry point",
  )
  expect_config_error(
    base_config.replace("\"compatibility_flags\":[\"nodejs_compat\"]", with: "\"compatibility_flags\":[1]"),
    "invalid compatibility configuration",
  )
  expect_config_error(
    base_config.replace("\"A\":\"x\"", with: "\"lower\":\"x\""),
    "invalid text bindings",
  )
  expect_config_error(
    base_config.replace(
      "\"r2_buckets\":[{\"binding\":\"B\",\"bucket_name\":\"bucket\"}]",
      with: "\"r2_buckets\":{}",
    ),
    "invalid storage bindings",
  )
  expect_config_error(
    base_config.replace("\"durable_objects\":{\"bindings\":[", with: "\"durable_objects\":{\"extra\":1,\"bindings\":["),
    "unmapped Durable Objects field: extra",
  )
  expect_config_error(
    base_config.replace("\"bucket_name\":\"bucket\"", with: "\"bucket_name\":\"bucket\",\"extra\":1"),
    "unmapped bucket field: extra",
  )
  expect_config_error(
    base_config.replace("\"binding\":\"B\"", with: "\"binding\":1"),
    "invalid bucket binding",
  )
  expect_config_error(
    base_config.replace("\"tag\":\"v1\"", with: "\"tag\":\"v1\",\"extra\":1"),
    "unmapped migration field: extra",
  )
  expect_config_error(
    base_config.replace("\"tag\":\"v1\"", with: "\"tag\":1"),
    "invalid migration",
  )
  expect_config_error(
    base_config.replace("\"name\":\"DO\",\"class_name\":\"Cls\"", with: "\"name\":\"DO\",\"class_name\":\"Cls\",\"extra\":1"),
    "unmapped Durable Object binding field: extra",
  )
  expect_config_error(
    base_config.replace("\"class_name\":\"Cls\"", with: "\"class_name\":\"Missing\""),
    "unmapped Durable Object class",
  )
  expect_config_error(
    base_config.replace("\"new_sqlite_classes\":[\"Cls\"]", with: "\"new_sqlite_classes\":[\"Cls\",\"Other\"]"),
    "unbound Durable Object class",
  )
}

test ordered_json_applies_javascript_property_order {
  let properties = ordered_json.properties([
    ordered_json.Member(key: "B", value: ordered_json.string("first")),
    ordered_json.Member(key: "2", value: ordered_json.string("number")),
    ordered_json.Member(key: "B", value: ordered_json.string("last")),
    ordered_json.Member(key: "10", value: ordered_json.string("ten")),
    ordered_json.Member(key: "02", value: ordered_json.string("leading")),
    ordered_json.Member(key: "A", value: ordered_json.string("a")),
    ordered_json.Member(key: "4294967295", value: ordered_json.string("past-index")),
  ])
  let compact = ordered_json.compact_object(properties)
  assert compact == "{\"2\":\"number\",\"10\":\"ten\",\"B\":\"last\",\"02\":\"leading\",\"A\":\"a\",\"4294967295\":\"past-index\"}", compact
}

test orange_descriptor_preserves_nested_order [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "orange-order")?
  let text = base_config
    .replace("\"binding\":\"B\",\"bucket_name\":\"bucket\"", with: "\"bucket_name\":\"first\",\"binding\":\"B\"")
    .replace("\"durable_objects\":{\"bindings\":[{\"name\":\"DO\",\"class_name\":\"Cls\"}]}",
      with: "\"durable_objects\":{\"bindings\":[{\"class_name\":\"Cls\",\"name\":\"DO\"}]}")
    .replace("\"migrations\":[{\"tag\":\"v1\",\"new_sqlite_classes\":[\"Cls\"]}]",
      with: "\"migrations\":[{\"new_sqlite_classes\":[\"Cls\"],\"tag\":\"v1\"}]")
  fp"{root}/orange.jsonc".write(text)
  let config = orange_config.configuration(root)?
  let compact = orange_config.render_compact(config)
  assert "\"r2_buckets\":[{\"bucket_name\":\"first\",\"binding\":\"B\"}]" in compact, compact
  assert "\"durable_objects\":{\"bindings\":[{\"class_name\":\"Cls\",\"name\":\"DO\"}]}" in compact, compact
  assert "\"migrations\":[{\"new_sqlite_classes\":[\"Cls\"],\"tag\":\"v1\"}]" in compact, compact
  let pretty = orange_config.render_pretty(config)
  assert "\"bucket_name\": \"first\",\n      \"binding\": \"B\"" in pretty, pretty
  assert "\"class_name\": \"Cls\",\n        \"name\": \"DO\"" in pretty, pretty
  assert "\"new_sqlite_classes\": [\n        \"Cls\"\n      ],\n      \"tag\": \"v1\"" in pretty, pretty
}

test orange_rejects_unsupported_array_bindings_and_duplicate_keys {
  expect_config_error(
    base_config.replace("\"vars\":{\"STUFF_RELEASE\":\"old\",\"A\":\"x\"}", with: "\"vars\":[]"),
    "text bindings must be an object",
  )
  let duplicate = base_config.replace("\"A\":\"x\"", with: "\"A\":\"x\",\"A\":\"y\"")
  match orange_config.decode_config(duplicate) {
    Ok(_) => assert false, "accepted duplicate JSON keys",
    Err(problem) => assert problem.message == "duplicate key `A`", problem.message,
  }
}

test orange_bucket_bindings_follow_javascript_order [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "orange-buckets")?
  let text = base_config.replace(
    "\"r2_buckets\":[{\"binding\":\"B\",\"bucket_name\":\"bucket\"}]",
    with: "\"r2_buckets\":[{\"binding\":\"B\",\"bucket_name\":\"first\"},{\"binding\":\"2\",\"bucket_name\":\"number\"},{\"binding\":\"B\",\"bucket_name\":\"last\"}]",
  )
  fp"{root}/orange.jsonc".write(text)
  let destination = fp"{root}/generated.jsonc"
  let config = orange_config.generate(root, destination, "release-2", fp"{root}/worker")?
  let bindings = [variable.value for variable in config.vars if variable.name == "STUFF_S3_BUCKET_BINDINGS"]
  assert bindings == ["{\"2\":\"number\",\"B\":\"last\"}"], bindings[0]
  let rendered = destination.read_text()?
  assert "\"STUFF_S3_BUCKET_BINDINGS\": \"{\\\"2\\\":\\\"number\\\",\\\"B\\\":\\\"last\\\"}\"" in rendered, rendered
}

test dev_scratch_is_fresh_and_private [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "dev-scratch")?
  let scripts = path.absolute(ctx.file.parent())?
  let direct = dev_support.create_dev_root(root)?
  let direct_path = direct.host_path()?
  let direct_stat = fs.stat(direct_path)?
  assert direct_stat.mode % 4096 == 0o700, f"{direct_stat.mode}"
  let helper = fp"{root}/scratch_check.xsh"
  helper.write(r"""use dev_support
let parent = Path(args[0])
assert fs.umask()? == 0o022
let first = dev_support.create_dev_root(parent)?
let first_path = first.host_path()?
let first_stat = fs.stat(first_path)?
assert first_stat.kind == "dir"
assert first_stat.mode % 4096 == 0o700, f"{first_stat.mode}"
assert (fs.children(first_path)? |> count()) == 0
fp"{first_path}/marker".write("kept\n")
let second = dev_support.create_dev_root(parent)?
let second_path = second.host_path()?
assert second_path != first_path
let second_stat = fs.stat(second_path)?
assert second_stat.mode % 4096 == 0o700, f"{second_stat.mode}"
assert (fs.children(second_path)? |> count()) == 0
""")
  let plan = process.command_argv(
    "sh",
    ["sh", "-c", "umask 022; exec \"$@\"", "sh", ctx.xsh_bin, helper, root],
    cwd: root,
    env: {XSH_MODULE_PATH: scripts},
  )
  let status = process.run(plan)?
  assert status.shell_code()? == 0
}

test orange_generation_preserves_order_and_layout [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "orange-config")?
  fp"{root}/orange.jsonc".write(base_config)
  let destination = fp"{root}/generated.jsonc"
  let worker_directory = fp"{root}/worker"
  let config = orange_config.generate(root, destination, "release-2", worker_directory)?
  assert config.vars.len() == 3
  assert config.vars[0].name == "STUFF_RELEASE"
  assert config.vars[0].value == "release-2"
  assert config.vars[1].name == "A"
  assert config.vars[2].name == "STUFF_S3_BUCKET_BINDINGS"
  assert config.vars[2].value == "{\"B\":\"bucket\"}"
  let text = destination.read_text()?
  assert text.ends_with("}\n")
  assert f"\"main\": \"{worker_directory}/bundle/entry.js\"" in text
  assert "\"STUFF_S3_BUCKET_BINDINGS\": \"{\\\"B\\\":\\\"bucket\\\"}\"" in text
  let release_at = text.find("\"STUFF_RELEASE\"") ?? -1
  let a_at = text.find("\"A\"") ?? -1
  let bindings_at = text.find("\"STUFF_S3_BUCKET_BINDINGS\"") ?? -1
  assert release_at >= 0 and a_at > release_at and bindings_at > a_at
  if let Err(problem) = orange_config.generate(root, destination, "", worker_directory) {
    assert problem.message == "expected a release label", problem.message
  } else {
    assert false, "accepted an empty release label"
  }
}

test orange_stage_relocates_bundle [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "orange-stage")?
  fp"{root}/orange.jsonc".write(base_config)
  let worker_directory = fp"{root}/worker"
  let bundle = fp"{worker_directory}/bundle"
  fp"{bundle}/nested".mkdir()
  fp"{bundle}/entry.js".write("entry\n")
  fp"{bundle}/nested/module.js".write("module\n")
  let app = fp"{root}/app"
  fp"{app}/bundle".mkdir()
  fp"{app}/bundle/stale.txt".write("stale\n")
  let staged = stage_orange_runtime.stage(root, app, "staged-1", worker_directory)?
  assert staged.main == "./bundle/entry.js"
  let config = orange_config.decode_config(fp"{app}/stuff.jsonc".read_text()?, strict: false)?
  assert config.main == "./bundle/entry.js"
  assert config.vars.len() == 3
  assert config.vars[0].name == "STUFF_RELEASE" and config.vars[0].value == "staged-1"
  assert config.vars[1].name == "A"
  assert config.vars[2].name == "STUFF_S3_BUCKET_BINDINGS"
  assert fp"{app}/bundle/entry.js".read_text()? == "entry\n"
  assert fp"{app}/bundle/nested/module.js".read_text()? == "module\n"
  assert fp"{app}/bundle/stale.txt".read_text()? == "stale\n"
}

test port_value_matches_javascript_number_rules {
  let valid: List[PortCase] = [
    {raw: "", expected: 0},
    {raw: "  ", expected: 0},
    {raw: "0", expected: 0},
    {raw: "8080", expected: 8080},
    {raw: " 65535 ", expected: 65535},
    {raw: "1e3", expected: 1000},
    {raw: "0x10", expected: 16},
    {raw: "0X1f", expected: 31},
    {raw: "0b101", expected: 5},
    {raw: "0o17", expected: 15},
    {raw: "+5", expected: 5},
    {raw: "-0", expected: 0},
    {raw: "123.0", expected: 123},
    {raw: "0xFFFF", expected: 65535},
    {raw: "0b1111111111111111", expected: 65535},
    {raw: "0o177777", expected: 65535},
    {raw: "65536", expected: null},
    {raw: "-1", expected: null},
    {raw: "1.5", expected: null},
    {raw: "abc", expected: null},
    {raw: "Infinity", expected: null},
    {raw: "0x", expected: null},
    {raw: "1e-2", expected: null},
    {raw: " 1 2 ", expected: null},
    {raw: "+0x10", expected: null},
  ]
  for case in valid {
    let actual = dev_support.port_value(case.raw)
    assert actual == case.expected, f"{case.raw}: got {actual ?? -1}, expected {case.expected ?? -1}"
  }
}

test watch_targets_selects_trees_and_named_files [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "watch-targets")?
  fp"{root}/crates/a/src".mkdir()
  fp"{root}/crates/a/assets".mkdir()
  fp"{root}/crates/a/Cargo.toml".write("package\n")
  fp"{root}/crates/b/src".mkdir()
  fp"{root}/crates/c".mkdir()
  fp"{root}/worker/scripts".mkdir()
  let worker = fp"{root}/worker"
  let targets = dev_support.watch_targets(root, worker)?
  let trees = [item.relative_to(root).display() for item in targets.trees] |> sort |> collect()
  assert trees == ["crates/a/assets", "crates/a/src", "crates/b/src", "worker/scripts"], trees.join(",")
  let files = [item.relative_to(root).display() for item in targets.files] |> sort |> collect()
  assert files == [
    "Cargo.lock",
    "Cargo.toml",
    "crates/a/Cargo.toml",
    "crates/a/build.rs",
    "worker/entry.ts",
    "worker/orange.jsonc",
    "worker/tsconfig.json",
  ], files.join(",")
}

test watch_recovery_helpers_preserve_roots_and_bound_backoff {
  let previous = dev_support.WatchTargets(trees: [p"a/src", p"b/src"], files: [p"Cargo.toml"])
  let fresh = dev_support.WatchTargets(trees: [p"b/src", p"c/src"], files: [p"Cargo.toml", p"x/Cargo.toml"])
  let merged = dev_support.merge_watch_targets(previous, fresh)
  assert merged.trees == [p"a/src", p"b/src", p"c/src"]
  assert merged.files == [p"Cargo.toml", p"x/Cargo.toml"]
  assert dev_support.watch_retry_delay(1) == 100ms
  assert dev_support.watch_retry_delay(2) == 200ms
  assert dev_support.watch_retry_delay(6) == 2s
  assert dev_support.watch_retry_delay(20) == 2s
}

test child_records_parse_and_confirm_owned_process_groups [process, error, time] {
  let sample = dev_support.ChildRecord(pid: 42, parent_pid: 7, group: 42, session: 7, start_ticks: 99)
  let rendered = dev_support.render_child_record(sample)
  assert rendered == "42 7 42 7 99\n"
  assert dev_support.parse_child_record(rendered) == sample
  assert dev_support.parse_child_record("42\n") == null
  assert dev_support.parse_child_record("42 7 43 7 99\n") == null
  let plan = process.command_argv("sh", ["sh", "-c", "sleep 5"])
  let child = spawn plan?
  let live = dev_support.child_record(child.pid)?
  assert live.pid == child.pid
  assert live.parent_pid == process.current_pid()?
  assert live.group == child.pid
  let check = dev_support.inspect_child_records([live])?
  assert check.groups == [child.pid]
  let stale = dev_support.ChildRecord(pid: 1, parent_pid: 0, group: 1, session: 1, start_ticks: 0)
  let stale_check = dev_support.inspect_child_records([stale])?
  assert stale_check.groups == []
  let _ = child.cancel(signal: "TERM", kill_after: 1s)?
  let exited = spawn process.command_argv("sh", ["sh", "-c", "exit 0"])?
  time.sleep(100ms)
  let zombie_live = dev_support.live_members([exited.pid])?
  assert zombie_live == []
  let _ = exited.cancel()?
  Ok()
}

test fixture_puts_are_ordered_and_complete [fs, error] { |ctx|
  let script = ctx.file
  let worker = script.parent().parent()
  let repository = worker.parent().parent()
  let puts = fixtures_seed.seed_puts(repository)?
  assert puts.len() == 37, f"{puts.len()}"
  assert puts[0].binding == "MYCRATES" and puts[0].key == "current" and puts[0].bytes == "ZzE="
  assert puts[22].binding == "MYNPM" and puts[22].key == "tarballs/abc.tgz"
  assert puts[23].binding == "OCI" and puts[23].key == "current"
  assert puts[36].binding == "OCI_BLOBS"
  assert puts[36].key.starts_with("sha256/")
  let catalog = puts[1].bytes.base64_decode()?
  let text = catalog as Str
  assert text == r"""{"schema_version":1,"registry":"cargo","generation":"g1","packages":[{"name":"crate","source":"native","latest":"1.0.0","versions":[{"version":"1.0.0","yanked":false}]}]}"""
}

test build_writes_ordered_worker_configuration [fs, process, error, io] { |ctx|
  let root = test.temp_dir(ctx, name: "worker-build")?
  let config_text = r"""{"name":"stuff","main":"entry.ts","no_bundle":true,"compatibility_date":"2026-10-30","compatibility_flags":["nodejs_compat"],"vars":{"B":"variable","Z":"last"},"r2_buckets":[{"binding":"B","bucket_name":"bucket"},{"binding":"2","bucket_name":"numeric"}],"durable_objects":{"bindings":[{"name":"DO","class_name":"Cls"},{"name":"10","class_name":"2"}]},"migrations":[{"tag":"v1","new_sqlite_classes":["Cls","2"]}]}"""
  fp"{root}/orange.jsonc".write(config_text)
  fp"{root}/scripts".mkdir()
  fp"{root}/scripts/build-wasm.sh".write(
    "#!/bin/sh\nset -eu\nmkdir -p build/wasm\nprintf wasm > build/wasm/stuff_worker.js\nprintf wasmbin > build/wasm/stuff_worker_bg.wasm\n",
    mode: 0o755,
  )
  fp"{root}/node_modules/.bin".mkdir()
  fp"{root}/node_modules/.bin/tsrs".write(
    "#!/bin/sh\nset -eu\nout=\nwhile [ $# -gt 0 ]; do case \"$1\" in --outDir) out=$2; shift 2;; *) shift;; esac; done\nmkdir -p \"$out/src\" \"$out/vendor/stats-producer\"\nprintf 'export default {};\\n' > \"$out/entry.js\"\nprintf '{}' > \"$out/entry.js.map\"\n",
    mode: 0o755,
  )
  fp"{root}/vendor/stats-producer".mkdir()
  fp"{root}/vendor/stats-producer/index.js".write("export {};\n")
  fp"{root}/vendor/stats-producer/protocol.js".write("export {};\n")
  let worker_directory = fp"{root}/build/orange/workers/default"
  build_runtime.build(root, worker_directory)
  let written = fp"{worker_directory}/worker.config.json".read_text()?
  let expected = "{\"name\":\"stuff\",\"compatibilityDate\":\"2026-10-30\",\"compatibilityFlags\":[\"nodejs_compat\"],\"env\":{\"2\":{\"type\":\"r2\",\"name\":\"numeric\"},\"10\":{\"type\":\"durable-object\",\"worker\":\"stuff\",\"exportName\":\"2\"},\"B\":{\"type\":\"r2\",\"name\":\"bucket\"},\"Z\":{\"type\":\"text\",\"value\":\"last\"},\"DO\":{\"type\":\"durable-object\",\"worker\":\"stuff\",\"exportName\":\"Cls\"}},\"exports\":{\"2\":{\"type\":\"durable-object\",\"storage\":\"sqlite\"},\"Cls\":{\"type\":\"durable-object\",\"storage\":\"sqlite\"}},\"manifest\":{\"type\":\"complete\",\"mainModule\":\"entry.js\",\"modules\":{\"entry.js\":{\"type\":\"esm\"},\"src/coordinator.js\":{\"type\":\"esm\"},\"src/gateway.js\":{\"type\":\"esm\"},\"src/sigv4.js\":{\"type\":\"esm\"},\"src/s3.js\":{\"type\":\"esm\"},\"src/telemetry.js\":{\"type\":\"esm\"},\"vendor/stats-producer/index.js\":{\"type\":\"esm\"},\"vendor/stats-producer/protocol.js\":{\"type\":\"esm\"},\"build/wasm/stuff_worker.js\":{\"type\":\"esm\"},\"build/wasm/stuff_worker_bg.wasm\":{\"type\":\"wasm\"},\"entry.js.map\":{\"type\":\"sourcemap\"}}}}"
  assert written == expected, written
  let copied = fp"{worker_directory}/bundle/build/wasm/stuff_worker_bg.wasm".read_text()?
  assert copied == "wasmbin"
  if let Err(problem) = build_runtime.worker_directory_argument(root, ["/tmp/not-default"]) {
    assert problem.message == "expected an optional workers/default output directory", problem.message
  } else {
    assert false, "accepted a non-default worker directory"
  }
}
