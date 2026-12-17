##! Dependency inspection through local Git fixtures.

use dependency_inspect as inventory
use registry_report

pure policy() -> registry_report.Policy {
  {
    enforce: true,
    cargo_source: "",
    cargo_native: "",
    npm_registry: "",
    python_index: "",
    npm_allowed: [],
    artifact_mirror: "",
    artifact_alpine: "",
  }
}

pure repo() -> inventory.Repository { {name: "acme/demo", tags: ["tool", "go"]} }

test distinguishes_unavailable_checkouts [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  let missing = inventory.inspect(repo(), root / "missing", policy())?
  assert missing.commit == null
  assert missing.data.issues[0].kind == "checkout_missing"
  assert inventory.inspect(repo(), root, policy())?.data.issues[0].kind == "checkout_missing"
  run git -C $root init -q
  assert inventory.inspect(repo(), root, policy())?.data.issues[0].kind == "origin_mismatch"
  run git -C $root remote add origin https://github.com/acme/demo.git
  assert inventory.inspect(repo(), root, policy())?.data.issues[0].kind == "default_ref_missing"
}

test committed_inputs_and_skipped_blobs [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  run git -C $root remote add origin https://github.com/acme/demo.git
  (root / "go.mod").write("module example.org/demo\n\nrequire example.org/pkg v1.0.0\n")
  (root / "Cargo.toml").write(b"\xff")
  (root / "package.json").symlink(to: p"go.mod")
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  (root / "go.mod").write("uncommitted\n")
  let inspection = inventory.inspect(repo(), root, policy())?
  assert inspection.commit != null
  let data = inspection.data
  assert data.tags == ["go", "tool"]
  assert [item.path for item in data.inputs] == ["Cargo.toml", "go.mod", "package.json"]
  let kinds = [issue.kind for issue in data.issues]
  assert "non_utf8" in kinds
  assert "symlink_skipped" in kinds
  assert "example.org/pkg" in [item.name for item in data.components]
}
