##! Tool lock policy checks and plans.

use tools_lock

const undated: Map[Str, Str] = {}

pure fixtures(file: Path) -> Path { file.parent().parent().parent() / "tests" / "repomod" / "fixtures" / "tools_lock" }

test fixture_findings_and_canonical_plan [fs, net, process, env, error] { |ctx|
  let fixture = fixtures(ctx.file)
  let policy = fixture / "policy" / "tools-lock.toml"
  let root = fixture / "before" / "consumer"
  let findings = tools_lock.check_policy(root, "laputa-systems/gluon", policy)?
  assert findings.len() == 2
  assert findings[0].fixable and findings[1].fixable
  let plan = tools_lock.plan_policy(root, policy, published: undated)?
  assert plan.len() == 2
  assert plan.get("tools.lock.json")? == (fixture / "after" / "consumer" / "tools.lock.json").read_text()?
  assert plan.get(".github/tools.lock.json")? == (fixture / "after" / "consumer" / ".github" / "tools.lock.json").read_text()?
}

test unknown_invalid_and_unreleased_tools [fs, net, process, env, error] { |ctx|
  let root = ctx.temp_root
  let policy = fixtures(ctx.file) / "policy" / "tools-lock.toml"
  let lock = root / "tools.lock.json"
  lock.write("{\"schema\":1,\"tools\":{\"not-a-tool\":{\"tag\":\"x\"},\"zig\":{}}}")
  let findings = tools_lock.check_policy(root, "acme/repo", policy)?
  assert findings.len() == 1
  assert findings[0].message == "tools.lock.json records unknown tool 'not-a-tool'"
  assert ! findings[0].fixable
  assert tools_lock.plan_policy(root, policy, published: undated)?.is_empty()
  lock.write("{\"schema\":2,\"tools\":{}}")
  let invalid = tools_lock.check_policy(root, "acme/repo", policy)?
  assert invalid[0].message == "tools.lock.json schema must be 1, found 2"
  assert tools_lock.plan_policy(root, policy, published: undated)?.is_empty()
  lock.write("{bad")
  assert tools_lock.check_policy(root, "acme/repo", policy)?[0].message.starts_with(
    "tools.lock.json is not a valid JSON object:",
  )
  assert tools_lock.plan_policy(root, policy, published: undated)?.is_empty()
}

test invalid_policy_is_operational_and_not_fixed [fs, net, process, env, error] { |ctx|
  let file = ctx.temp_root / "bad.toml"
  file.write("version = 2\n[tools]\n")
  let result = tools_lock.check_policy(ctx.temp_root, "acme/repo", file)?
  assert result.len() == 1
  assert result[0].kind == "operational"
  assert result[0].message == "unknown or missing tools-lock policy, or invalid version"
  assert tools_lock.plan_policy(ctx.temp_root, file, published: undated)?.is_empty()
}

test duplicate_keys_are_operational_and_never_fixed [fs, net, process, env, error] { |ctx|
  let policy = fixtures(ctx.file) / "policy" / "tools-lock.toml"
  (ctx.temp_root / "tools.lock.json").write("{\"schema\":1,\"tools\":{},\"tools\":{}}")
  let findings = tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?
  assert findings.len() == 1
  assert findings[0].kind == "operational"
  assert ! findings[0].fixable
  assert tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?.is_empty()
}

test findings_follow_source_order [fs, error] { |ctx|
  let policy = fixtures(ctx.file) / "policy" / "tools-lock.toml"
  (ctx.temp_root / "tools.lock.json").write("{\"schema\":1,\"tools\":{\"zzz\":{},\"aaa\":{}}}")
  let findings = tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?
  assert findings.len() == 2
  assert findings[0].message == "tools.lock.json records unknown tool 'zzz'"
  assert findings[1].message == "tools.lock.json records unknown tool 'aaa'"
}

test sync_lock_is_planned_and_conforms_afterwards [fs, net, process, env, error] { |ctx|
  let fixture = fixtures(ctx.file)
  let policy = fixture / "policy" / "tools-lock.toml"
  let directory = ctx.temp_root / "tools" / "sync"
  directory.mkdir()
  let file = directory / "tools.lock.json"
  file.write((fixture / "before" / "consumer" / "tools.lock.json").read_text()?)
  let result = tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?
  assert ! result.is_empty()
  assert result[0].file == "tools/sync/tools.lock.json"
  let plan = tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?
  let updated = plan.get("tools/sync/tools.lock.json")?
  assert updated == (fixture / "after" / "consumer" / "tools.lock.json").read_text()?
  file.write(updated)
  let remaining = tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?
  assert remaining.is_empty(), codec.encode("json", remaining) ?? "failed"
  assert tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?.is_empty()
}

test a_lock_keeps_the_platforms_it_has [fs, net, process, env, error] { |ctx|
  let policy = ctx.file.parent().parent().parent() / "fleet" / "policy" / "tools-lock.toml"
  let mold = json.get(tools_lock.read_policy(policy)?, ["mold"])?.require(Map[Str, Any])?
  let assets = mold.get("assets")?.require(Map[Str, Any])?
  let lock = ctx.temp_root / "tools.lock.json"
  let linux: Map[Any] = {"x86_64-unknown-linux-musl": assets.get("x86_64-unknown-linux-musl")?}
  for pinned in [assets, linux] {
    lock.write(json.encode({schema: 1, tools: {mold: mold.set("assets", pinned)}})?)
    assert tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?.is_empty()
    assert tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?.is_empty()

    lock.write(json.encode({schema: 1, tools: {mold: mold.set("assets", pinned).set("tag", "old")}})?)
    assert tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?.len() == 1
    let plan = tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?.get("tools.lock.json")?
    let planned = json.get(json.decode(plan)?, ["tools", "mold"])?.require(Map[Str, Any])?
    assert planned.get("tag")? == mold.get("tag")?
    assert json.encode(planned.get("assets")?)? == json.encode(pinned)?
  }

  lock.write(json.encode({schema: 1, tools: {mold: mold.set("assets", {"riscv64-unknown-linux-musl": {}})}})?)
  assert tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?.len() == 1
}

test symlink_lock_is_ignored [fs, net, process, env, error] { |ctx|
  let fixture = fixtures(ctx.file)
  let policy = fixture / "policy" / "tools-lock.toml"
  let target = ctx.temp_root / "target"
  target.write("{bad")
  (ctx.temp_root / "tools.lock.json").symlink(to: target)
  assert tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?.is_empty()
  assert tools_lock.plan_policy(ctx.temp_root, policy, published: undated)?.is_empty()
}

test shipped_policy_is_valid [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let approved = tools_lock.read_policy(root / "fleet" / "policy" / "tools-lock.toml")?
  assert ! approved.is_empty()
}

test invalid_schema_uses_python_value_rendering [fs, error] { |ctx|
  let policy = fixtures(ctx.file) / "policy" / "tools-lock.toml"
  (ctx.temp_root / "tools.lock.json").write("{\"schema\":[true,null,\"x\"],\"tools\":{}}")
  let findings = tools_lock.check_policy(ctx.temp_root, "acme/repo", policy)?
  assert findings[0].message == "tools.lock.json schema must be 1, found [True, None, 'x']"
}

test a_pin_newer_than_the_policy_is_not_replaced [fs, net, process, env, error] { |ctx|
  let policy = ctx.file.parent().parent().parent() / "fleet" / "policy" / "tools-lock.toml"
  let mold = json.get(tools_lock.read_policy(policy)?, ["mold"])?.require(Map[Str, Any])?
  let releases = f"repos/{mold.get("repository")?.require(Str)?}/releases/tags/"
  let lock = ctx.temp_root / "tools.lock.json"
  lock.write(json.encode({schema: 1, tools: {mold: mold.set("tag", "other")}})?)
  let approved = releases + mold.get("tag")?.require(Str)?
  let newer: Map[Str, Str] = {[approved]: "2026-12-12T00:00:00Z", [releases + "other"]: "2026-12-26T00:00:00Z"}
  if let Err(problem) = tools_lock.plan_policy(ctx.temp_root, policy, published: newer) {
    assert "mold other in tools.lock.json" in problem.message and "instead of downgrading" in problem.message
  } else {
    fail "replaced a newer release"
  }
  let older = newer.set(releases + "other", "2026-12-01T00:00:00Z")
  assert tools_lock.plan_policy(ctx.temp_root, policy, published: older)?.keys() == ["tools.lock.json"]
}
