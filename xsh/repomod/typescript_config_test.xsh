##! JSONC and safe strict-mode inheritance.

use typescript_config

test local_inheritance_and_cycles [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "config").mkdir()
  (root / "config/base.json").write("{\n // comment\n \"compilerOptions\": { \"strict\": true, },\n}\n")
  (root / "tsconfig.json").write("{\"extends\":\"./config/base\"}")
  assert typescript_config.check(root, root, "acme/demo")?.is_empty()
  (root / "config/base.json").write("{\"compilerOptions\":{\"strict\":false}}")
  assert typescript_config.check(root, root, "acme/demo")?[0].message == "set compilerOptions.strict to true"
  (root / "config/base.json").write("{\"extends\":\"../tsconfig.json\"}")
  assert typescript_config.check(root, root, "acme/demo")?[0].kind == "operational"
}

test symlink_and_external_inheritance_are_refused [fs, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "tsconfig.json"
  file.write("{\"extends\":\"some-package\"}")
  assert typescript_config.check(root, root, "acme/demo")?[0].kind == "operational"
  file.remove()
  file.symlink(to: root / "missing")
  assert typescript_config.check(root, root, "acme/demo")?[0].message == "TypeScript configuration is a symlink and is not followed"
}

test symlink_component_before_parent_is_never_followed [fs, error] { |ctx|
  let root = ctx.temp_root
  (root / "safe.json").write("{\"compilerOptions\":{\"strict\":true}}")
  (root / "link").symlink(to: root)
  (root / "tsconfig.json").write("{\"extends\":\"./link/../safe\"}")
  let rows = typescript_config.check(root, root, "acme/demo")?
  assert rows.len() == 1 and rows[0].kind == "operational"
}
