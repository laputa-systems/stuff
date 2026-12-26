##! TypeScript stack policy in disposable repositories.

use finding
use fleet.intent
use typescript_stack

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

proc policy(ctx: Ctx) -> Path { ctx.file.parent().parent().parent() / "fleet/policy" }

pure package() -> intent.Object {
  {
    name: "demo",
    private: true,
    type: "module",
    packageManager: "pnpm@12.21.0",
    engines: {
      node: ">=26.14.0",
    },
    scripts: {
      lint: "oxlint src",
      typecheck: "tsrs --noEmit",
      test: "vitest run",
      check: "pnpm run lint && pnpm run typecheck && pnpm run test",
    },
    devDependencies: {
      typescript: "^7.0.0",
      oxlint: "^1.92.0",
      tsrs: "0.25.0-ts7.1.0-beta",
      vitest: "^5.0.0",
    },
  }
}

proc project(root: Path, data: intent.Object) {
  root.mkdir()
  (root / "package.json").write(codec.encode("json", data)?)
  (root / "pnpm-lock.yaml").write("lockfileVersion: '9.0'\n")
  (root / "tsconfig.json").write("{\"compilerOptions\":{\"strict\":true}}\n")
}

proc check(ctx: Ctx, tags = ["library", "typescript"]) -> Result[List[finding.Finding]] {
  typescript_stack.check(ctx.temp_root, "acme/demo", tags, policy(ctx))
}

test range_floors_match_original_examples {
  for version in ["^7.0.0", ">=7.0.0 <8", "npm:typescript@7.0.2"] { assert typescript_stack.minimum(version, 7) }
  for version in ["^6.9.0", ">=6 <8", "^6.0.0 || ^7.0.0", "latest"] { assert ! typescript_stack.minimum(version, 7) }
  for version in [">=26.13.1", ">=26.13.1 <27", ">=27 || >=26.13.1"] {
    assert typescript_stack.floor(version, "26.13.1")
  }

  for version in [">=26.13.0", ">=26.13.1 || >=26.0.0"] { assert ! typescript_stack.floor(version, "26.13.1") }
  assert typescript_stack.floor("0.25.0-ts7.1.0-beta", "0.23.0")
  assert typescript_stack.floor(">1.2.99999999999999999999", "1.2.100000000000000000000")
  assert ! typescript_stack.floor("1.2.9223372036854775808", "1.2.9223372036854775809")
  assert ! typescript_stack.floor("^1.91.0", "1.92.0")
}

test tsrs_supplies_the_compiler_under_both_version_schemes [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let data = package()
  let versions = intent.field(data, "devDependencies").require(intent.Object)?.remove("typescript")
  for version in ["0.25.0-ts7.1.0-beta", "7.1.0"] {
    project(root, data.set("devDependencies", versions.set("tsrs", version)))
    assert check(ctx)?.is_empty()
  }

  for version in ["0.25.0", "0.25.0-ts6.9.0"] {
    project(root, data.set("devDependencies", versions.set("tsrs", version)))
    assert [item for item in check(ctx)? if "lower bound of 7.0.0" in item.message].len() == 1
  }
}

test baseline_and_script_plan [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root, package())
  let baseline = check(ctx)?
  assert baseline.is_empty(), [item.message for item in baseline].join("; ")
  let source = "{\n  \"description\": \"npm run is mentioned here\",\n  \"scripts\": {\"check\": \"npm run lint && npm run typecheck\", \"message\": \"echo 'npm run lint'\"}\n}\n"
  (root / "package.json").write(source)
  let plan = typescript_stack.plan(root, "acme/demo", ["typescript"])?
  assert plan["package.json"] == source.replace(
    "\"npm run lint && npm run typecheck\"",
    with: "\"pnpm run lint && pnpm run typecheck\"",
  )
  assert (root / "package.json").read_text()? == source
  (root / "package.json").write(plan["package.json"])
  assert typescript_stack.validate(root, "acme/demo", ["typescript"], ["package.json"])?.is_empty()
  assert typescript_stack.plan(root, "acme/demo", ["typescript"])?.is_empty()
}

test authority_runtime_and_lockfile_drift [fs, process, error] { |ctx|
  let root = ctx.temp_root
  var data = package()
  data = data.set("packageManager", "npm@11.0.2").set("engines", {node: ">=24.0.0"})
  let versions = intent.field(data, "devDependencies").require(intent.Object)?.set("typescript", "^6.9.0")
  data = data.set("devDependencies", versions)
  project(root, data)
  (root / "package-lock.json").write("{}")
  (root / ".node-version").write("24.0.0\n")
  (root / ".tool-versions").write("nodejs 24.0.0\npnpm 11.0.2\n")
  (root / "packages/legacy").mkdir()
  (root / "packages/legacy/yarn.lock").write("lock")
  let rows = check(ctx)?
  assert [item for item in rows if item.message == "declare a pinned pnpm release in packageManager"].len() == 1
  assert [item for item in rows if "lower bound of 7.0.0" in item.message].len() == 1
  assert [item for item in rows if item.file == "package-lock.json"].len() == 1
  assert [item for item in rows if item.file == "packages/legacy/yarn.lock"].len() == 1
  assert [item for item in rows if "engines.node must require" in item.message].len() == 1
  assert [item for item in rows if "Node.js pin 24.0.0 is stale" in item.message].len() == 2
  assert [item for item in rows if "pnpm pin 11.0.2 is stale" in item.message].len() == 1
}

test workspace_and_local_jsonc_inheritance [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let base: intent.Object = {private: true, packageManager: "pnpm@12.21.0", engines: {node: ">=26.14.0"}}
  project(root, base)
  (root / "tsconfig.json").remove()
  (root / "pnpm-workspace.yaml").write("packages: [worker]")
  project(root / "worker", package())
  (root / "worker/pnpm-lock.yaml").remove()
  (root / "config").mkdir()
  (root / "config/base.json").write("{\n // shared\n \"compilerOptions\":{\"strict\":true,},\n}\n")
  (root / "worker/tsconfig.json").write("{\"extends\":\"../config/base\"}")
  let rows = check(ctx, ["cloudflare", "typescript"])?
  assert rows.is_empty(), [item.message for item in rows].join("; ")
  (root / "config/base.json").write("{\"compilerOptions\":{\"strict\":false}}")
  assert [item for item in check(ctx, ["cloudflare", "typescript"])? if item.file == "worker/tsconfig.json" and "strict" in item.message].len() == 1
}

test app_frontend_and_forbidden_scripts [fs, process, error] { |ctx|
  let root = ctx.temp_root
  var data = package()
  let deps = intent.field(data, "devDependencies").require(intent.Object)?.set("react", "^19.0.0")
  data = data.set("devDependencies", deps)
    .set("scripts", {lint: "oxlint", typecheck: "tsrs --noEmit", check: "npm run lint && pnpm run typecheck"})
  project(root, data)
  let rows = check(ctx, ["app", "typescript"])?
  assert [item for item in rows if "declare effect" in item.message].len() == 1
  assert [item for item in rows if "solid-js" in item.message].len() == 1
  assert [item for item in rows if "remove obsolete frontend dependency react" in item.message].len() == 1
  assert [item for item in rows if item.fixable and "invokes npm" in item.message].len() == 1
}

test duplicate_json_is_operational_and_never_repaired [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root, package())
  (root / "package.json").write("{\"scripts\":{\"check\":\"npm run lint\"},\"scripts\":{\"check\":\"npm run test\"}}")
  let rows = check(ctx)?
  assert rows.len() == 1 and rows[0].kind == "operational" and "duplicate key" in rows[0].message
  assert typescript_stack.plan(root, "acme/demo", ["typescript"])?.is_empty()
}

test node_tests_and_nested_check_script_cycles [fs, process, error] { |ctx|
  let root = ctx.temp_root
  var data = package()
  let dependencies = intent.field(data, "devDependencies").require(intent.Object)?.remove("vitest")
  let scripts: intent.Object = {
    lint: "oxlint src",
    typecheck: "tsrs --noEmit",
    test: "node --test test/*.test.ts",
    check: "pnpm run check:web && cargo check -q",
    "check:web": "pnpm run lint && pnpm run typecheck && pnpm run test",
  }
  data = data.set("devDependencies", dependencies).set("scripts", scripts)
  project(root, data)
  let rows = check(ctx)?
  assert rows.is_empty(), [item.message for item in rows].join("; ")
  data = data.set("scripts", scripts.set("check:web", "pnpm run check"))
  (root / "package.json").write(codec.encode("json", data)?)
  assert [item for item in check(ctx)? if "check script run lint and type checking" in item.message].len() == 1
}

test pnpm_pin_hash_and_temporary_tree_lockfiles [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root, package().set("packageManager", "pnpm@12.21.0+sha512.ABC/=="))
  assert check(ctx)?.is_empty()
  (root / "target").mkdir()
  (root / "target/yarn.lock").write("lock")
  assert [item for item in check(ctx)? if item.file == "target/yarn.lock"].len() == 1
}

test symlinked_manifests_and_jsonc_extensions [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root, package())
  (root / "child").mkdir()
  (root / "child/package.json").symlink(to: root / "package.json")
  let rows = check(ctx)?
  assert [item for item in rows if item.file == "child/package.json" and "symlink" in item.message].len() == 1
  (root / "tsconfig.json").remove()
  (root / "tsconfig.json").symlink(to: root / "missing")
  assert [item for item in check(ctx)? if item.file == "tsconfig.json" and "symlink" in item.message].len() == 1
}

test frontend_policy_exact_pins_and_bad_policy [fs, process, error] { |ctx|
  let root = ctx.temp_root
  let policies = root / "policies"
  policies.mkdir()
  for name in ["typescript-tools.toml", "tools-lock.toml"] { (policies / name).write((policy(ctx) / name).read_text()?) }
  let policy_file = policies / "frontend-toolchain.toml"
  policy_file.write("repositories = [\"acme/demo\"]\n[packages]\nvitest = \"5.1.0\"\n")
  project(root, package())
  let rows = typescript_stack.check(root, "acme/demo", ["library", "typescript"], policies)?
  assert [item for item in rows if "pin vitest to 5.1.0" in item.message].len() == 1
  policy_file.write("repositories = [\"acme/demo\"]\n[packages]\nvitest = \"^5.1.0\"\n")
  let errors = typescript_stack.check(root, "acme/demo", ["library", "typescript"], policies)?
  assert [item for item in errors if item.file == "frontend-toolchain.toml" and item.kind == "operational"].len() == 1
}

test frontend_versions_come_from_the_configured_catalog [fs, process, env, error] { |ctx|
  let stuff = ctx.temp_root / "stuff/fleet"
  let elsewhere = ctx.temp_root / "elsewhere"
  (stuff / "policy").mkdir()
  elsewhere.mkdir()
  (stuff / "policy/frontend-toolchain.toml").write("repositories = [\"acme/demo\"]\n[packages]\nvitest = \"5.1.0\"\n")
  env ({REPOMOD_CATALOG: f"{stuff / "catalog.toml"}"}) {
    cd (elsewhere) {
      assert typescript_stack.frontend_versions("acme/demo")?.get("vitest")? == "5.1.0"
      assert typescript_stack.frontend_versions("acme/other")?.is_empty()
    }
  }
}

test nested_dependency_workspace_owns_its_lockfile [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root / "worker", package())
  let runtime = root / "worker/runtime"
  let manifest: intent.Object = {
    name: "runtime",
    private: true,
    packageManager: "pnpm@12.21.0",
    engines: {node: ">=26.14.0"},
    dependencies: {rivetkit: "3.1.2"},
  }
  runtime.mkdir()
  (runtime / "package.json").write(codec.encode("json", manifest)?)
  (runtime / "pnpm-lock.yaml").write("lockfileVersion: '9.0'\n")
  let nested = check(ctx)?
  assert ! [row for row in nested if "remove nested lockfile" in row.message].is_empty()
  (runtime / "pnpm-workspace.yaml").write("packages: []\n")
  assert check(ctx)?.is_empty()
}

test independent_roots_each_need_typescript [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root / "api", package())
  let dependencies = intent.field(package(), "devDependencies").require(intent.Object)?.remove("typescript").remove(
    "tsrs",
  )
  project(root / "scripts", package().set("devDependencies", dependencies))
  let rows = check(ctx, ["library", "typescript"])?
  assert [item for item in rows if item.file == "scripts/package.json" and item.message == "declare TypeScript >=7 in package.json dependencies"].len() == 1
}

test an_unreadable_source_directory_does_not_hide_a_typescript_package [fs, process, error] { |ctx|
  let root = ctx.temp_root
  project(root, package())
  let member = root / "packages/app"
  (member / "src/generated").mkdir()
  (member / "package.json").write("{\"name\": \"app\"}\n")
  (member / "src/generated/index.ts").write("export {}\n")
  assert ! check(ctx)?.is_empty()
  let sealed = member / "src/generated"
  sealed.chmod(0o000)
  let attempt = try { check(ctx)? }
  sealed.chmod(0o700)
  guard let rows = attempt else { |problem|
    assert "packages/app/src" in problem.message and "Permission denied" in problem.message, problem.message
    return
  }
  fail f"the package passed unread: {[row.message for row in rows].join("; ")}"
}
