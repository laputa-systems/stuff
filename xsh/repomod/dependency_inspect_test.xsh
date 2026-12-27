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

test reads_mixed_large_inputs_without_dropping_duplicate_paths [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  run git -C $root remote add origin https://github.com/acme/demo.git
  let first = "#" + "a".repeat(9437184)? + "\nalpha==1\n"
  let second = "#" + "b".repeat(9437184)? + "\nbeta==2\n"
  (root / "requirements-a.txt").write(first)
  (root / "requirements-b.txt").write(second)
  (root / "requirements-copy.txt").write(first)
  (root / "go.mod").write("module example.org/demo\n\nrequire example.org/pkg v1.0.0\n")
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let data = inventory.inspect(repo(), root, policy())?.data
  assert "git_failure" not in [item.kind for item in data.issues]
  assert [item.path for item in data.inputs] == ["go.mod", "requirements-a.txt", "requirements-b.txt", "requirements-copy.txt"]
  assert data.inputs[1].blob == data.inputs[3].blob and data.inputs[1].blob != data.inputs[2].blob
  let names = [item.name for item in data.components]
  assert "alpha" in names and "beta" in names and "example.org/pkg" in names
  assert [edge.evidence[0].path for edge in data.edges if edge.evidence[0].path == "requirements-copy.txt"] == ["requirements-copy.txt"]
}

test retains_native_capture_boundary_and_error [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q --object-format=sha1
  run git -C $root remote add origin https://github.com/acme/demo.git
  # A SHA-1 cat-file frame has 56 bytes at this body size: 40 hex digits,
  # " blob ", eight decimal digits, header newline and body newline.
  let size = 16777216 - 56
  let body = bytes.concat([b"a".repeat(size - 1)?, b"\xff"])
  (root / "Cargo.toml").write(body)
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm boundary
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let exact = inventory.inspect(repo(), root, policy())?.data
  assert [issue.kind for issue in exact.issues] == ["non_utf8"]
  (root / "Cargo.toml").write(bytes.concat([body, b"a"]))
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm above
  run git -C $root update-ref refs/remotes/origin/main HEAD
  let above = inventory.inspect(repo(), root, policy())?.data
  assert [issue.kind for issue in above.issues] == ["git_failure"]
  assert above.issues[0].message == "captured output exceeded the capture limit of 16777216 bytes"
}

test missing_blob_remains_a_git_failure [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  run git -C $root remote add origin https://github.com/acme/demo.git
  (root / "Cargo.toml").write("[invalid table\n")
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let malformed = inventory.inspect(repo(), root, policy())?.data
  assert [issue.kind for issue in malformed.issues] == ["parse_error"]
  let id = run.text git -C $root rev-parse HEAD:Cargo.toml
  let blob = id.trim()
  (root / ".git" / "objects" / blob[..2] / blob[2..]).remove()
  let found = inventory.inspect(repo(), root, policy())?.data
  assert [issue.kind for issue in found.issues] == ["git_failure"]
  assert blob in found.issues[0].message
}

test size_queries_cover_more_than_one_group [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  run git -C $root remote add origin https://github.com/acme/demo.git
  for index in range(4097) {
    (root / f"requirements-{index}.txt").write(bytes.concat([b"\xff", bytes.from_text(f"{index}")]))
  }
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let found = inventory.inspect(repo(), root, policy())?.data
  assert found.inputs.len() == 4097 and found.issues.len() == 4097
  assert [issue for issue in found.issues if issue.kind != "non_utf8"].is_empty()
  assert set.from([item.blob for item in found.inputs]).len() == 4097
}
