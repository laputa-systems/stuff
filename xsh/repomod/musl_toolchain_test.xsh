##! Offline musl rule orchestration and file-plan fixtures.
use musl_policy as policy
use musl_toolchain as toolchain

proc lock() -> Result[policy.Lock] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  policy.load(catalog.parent() / "policy/musl-toolchain.toml")
}

proc write(root: Path, relative: Str, source: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(source)
  Ok()
}

test skips_private_forks_and_macos [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  assert toolchain.check(root, "acme/demo", ["fork"])? == []
  assert toolchain.check(root, "acme/demo", ["macos"])? == []
  assert toolchain.check(root, "acme/demo", [], true)? == []
  assert (toolchain.plan(root, "acme/demo", ["fork"])?).is_empty()
}

test reports_workflow_edge_images_and_keeps_other_mentions [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(
    root,
    ".github/workflows/ci.yml",
    "jobs:\n  build:\n    container: alpine:edge\n    services: {fixture: {image: alpine:edge}}\n    steps:\n      - uses: 'docker://alpine:edge'\n      - run: echo alpine:edge\n",
  )
  let findings = toolchain.check_with(root, "acme/demo", ["tool"], false, lock()?)?
  assert [row.message for row in findings] == [
    "Alpine edge is not approved in jobs.build.container",
    "Alpine edge is not approved in jobs.build.services.fixture",
    "Alpine edge is not approved in jobs.build.steps[0].uses",
  ]
  assert (toolchain.plan_with(root, "acme/demo", ["tool"], false, lock()?)?).is_empty()
}

test reports_missing_policy_and_workflow_symlink [fs, process, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  (root / ".github").mkdir()
  let target = root / "outside"
  target.mkdir()
  let linked = root / ".github/workflows"
  run ln -s $target $linked
  let findings = toolchain.check_with(root, "acme/demo", [], false, lock()?)?
  assert findings.len() == 1 and findings[0].kind == "operational" and findings[0].file == ".github/workflows"
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let failed = toolchain.check(root, "acme/demo", [])?
    assert failed.len() == 1 and failed[0].kind == "operational" and failed[0].file == "musl-toolchain.toml"
    assert (toolchain.plan(root, "acme/demo", [])?).is_empty()
  }
}

test rust_src_must_copy_exact_locked_stage [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let current = lock()?
  guard let image = current.image else { fail "fixture needs canonical image" }
  let prefix = f"FROM {image.reference}@{image.digest} AS rust\nFROM alpine\n"
  write(root, "Dockerfile", prefix + "COPY --from=rust /root/.rustup /root/.rustup\n")
  let accepted = toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?
  assert [row for row in accepted if row.message == "Rust builder must include the rust-src component"].is_empty()
  write(root, "Dockerfile", prefix + "COPY --from=rust /root/.RUSTUP /root/.rustup\n")
  let rejected = toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?
  assert [row for row in rejected if row.message == "Rust builder must include the rust-src component"].len() == 1
  assert ! [row for row in rejected if row.message == "Rust builder must provide the musl-cargo linker wrapper"].is_empty()
}

test canonical_final_stage_supplies_the_rust_toolchain [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let current = lock()?
  guard let image = current.image else { fail "fixture needs canonical image" }
  write(root, "Makefile", "release:\n\tcargo build -Z build-std=std -Z build-std-features=\n")
  write(root, "Dockerfile", f"FROM {image.reference}@{image.digest}\nRUN true\n")
  assert toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?.is_empty()
  write(root, "Makefile", "release:\n\tcargo build\n")
  let recipe = toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?
  assert recipe.len() == 1 and "build std" in recipe[0].message
  for base in [f"{image.reference}@sha256:stale", f"{image.reference}@{image.digest} AS rust\nFROM alpine"] {
    write(root, "Dockerfile", f"FROM {base}\nRUN true\n")
    let rows = toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?
    assert ! [row for row in rows if row.message == "Rust builder must include the rust-src component"].is_empty()
  }

  for install in [
    "ADD https://static.rust-lang.org/rustup/archive/9.9.9/x86_64-unknown-linux-musl/rustup-init /init",
    "ARG HOST=static.rust-lang.org\nRUN curl -Lo /init https://$HOST/init",
    "RUN rustup toolchain install stable",
    "COPY --from=builder \\\n  /root/.rustup /root/.rustup",
    "ADD https://example.test/mold-musl-9.9.9.tar.xz /mold.tar.xz",
  ] {
    write(root, "Dockerfile", f"FROM {image.reference}@{image.digest}\n{install}\n")
    let rows = toolchain.rust_contract(root, "acme/demo", current, "Dockerfile")?
    assert ! [row for row in rows if row.message == "Rust builder must include the rust-src component"].is_empty(), install
  }
}

test fixes_scoped_dockerfile_but_preserves_original [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let source = "# musl builder\nFROM alpine:3.24.2\nRUN apk add --no-cache bash musl-dev=1.2.6-r3\n"
  write(root, "Dockerfile", source)
  let findings = toolchain.check_with(root, "acme/demo", ["tool"], false, lock()?)?
  assert ! [row for row in findings if row.fixable].is_empty()
  let plan = toolchain.plan_with(root, "acme/demo", ["tool"], false, lock()?)?
  assert "Dockerfile" in plan and (root / "Dockerfile").read_text()? == source
  assert "bash=5.3.9-r1" in plan["Dockerfile"] and "sha256:" in plan["Dockerfile"]
}

test workflow_edge_follows_source_job_order [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(
    root,
    ".github/workflows/ci.yml",
    "jobs:\n  zebra:\n    container: alpine:edge\n  alpha:\n    container: alpine:edge\n",
  )
  let results = toolchain.check_with(root, "acme/demo", [], false, lock()?)?
  assert [row.message for row in results] == [
    "Alpine edge is not approved in jobs.zebra.container",
    "Alpine edge is not approved in jobs.alpha.container",
  ]
}

test workflow_selects_nonstandard_referenced_container [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(root, "docker/Containerfile", "FROM alpine:3.24.2\n")
  write(
    root,
    ".github/workflows/ci.yml",
    "jobs:\n  build:\n    steps:\n      - run: docker build -f docker/Containerfile --build-arg TARGET=x86_64-unknown-linux-musl .\n",
  )
  let results = toolchain.check_with(root, "acme/demo", [], false, lock()?)?
  assert ! [item for item in results if item.file == "docker/Containerfile"].is_empty()
  assert [item for item in results if item.file == "docker/Containerfile" and item.fixable].is_empty()
  assert (toolchain.plan_with(root, "acme/demo", [], false, lock()?)?).is_empty()
}

test stock_alpine_exemption_is_counted_without_leaking_internal_code [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let original = lock()?
  let approved = original.channels["stable"]
  let current = {
    ...original,
    stock_alpine_exemptions: [
      policy.StockAlpineExemption(repository: "acme/demo", paths: ["Dockerfile"], reason: "fixture"),
    ],
  }
  write(root, "Dockerfile", f"# musl\nFROM {approved.image}@{approved.index_digest}\n")
  let results = toolchain.check_with(root, "acme/demo", [], false, current)?
  assert ! [row for row in results if row.severity == "info" and row.message == "1 stock Alpine finding exempted under Dockerfile: fixture"].is_empty()
  assert [row for row in results if row.code != null].is_empty()
}

test host_only_musl_prerelease_requires_container [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(root, "Cargo.toml", "[package]\nname='demo'\nversion='1.0.0'\n")
  write(root, "src/main.rs", "fn main() {}\n")
  let source = r"""on:
  workflow_dispatch:
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - run: cargo build --release --target x86_64-unknown-linux-musl
      - uses: actions/upload-artifact@v4
  publish:
    steps:
      - uses: actions/download-artifact@v4
      - run: gh release create "$RELEASE_TAG" --target "${GITHUB_SHA}" --prerelease demo.tar.xz
        env:
          RELEASE_TAG: release-${{ github.sha }}
"""
  write(root, ".github/workflows/release.yml", source)
  let results = toolchain.check_with(root, "acme/demo", ["tool"], false, lock()?)?
  assert ! [item for item in results if item.message == "binary prerelease must build Linux musl targets in a container or through Docker"].is_empty()
  write(
    root,
    ".github/workflows/release.yml",
    source.replace("runs-on: ubuntu-latest", with: "runs-on: ubuntu-latest\n    container: alpine:3.24"),
  )
  let fixed = toolchain.check_with(root, "acme/demo", ["tool"], false, lock()?)?
  assert [item for item in fixed if item.message == "binary prerelease must build Linux musl targets in a container or through Docker"].is_empty()
}

test workflow_edge_merged_job_order [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  write(
    root,
    ".github/workflows/ci.yml",
    "base: &base\n  zebra: {container: 'alpine:edge'}\n  alpha: {container: 'alpine:edge'}\njobs:\n  <<: *base\n  gamma: {container: 'alpine:edge'}\n",
  )
  let results = toolchain.check_with(root, "acme/demo", [], false, lock()?)?
  assert [row.message for row in results] == [
    "Alpine edge is not approved in jobs.zebra.container",
    "Alpine edge is not approved in jobs.alpha.container",
    "Alpine edge is not approved in jobs.gamma.container",
  ]
}

test zig_adapter_finds_and_plans_checksum_repair [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  let source = "jobs:\n  build:\n    steps:\n      - name: Download zig\n        run: curl -fsSL https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz | tar xJ\n"
  write(root, ".github/workflows/release.yml", source)
  let current = lock()?
  let results = toolchain.check_with(root, "laputa-systems/zzz", ["tool"], false, current)?
  assert ! [item for item in results if item.message == "Zig archive download must verify the approved sha256 checksum" and item.fixable].is_empty()
  let changes = toolchain.plan_with(root, "laputa-systems/zzz", ["tool"], false, current)?
  assert ".github/workflows/release.yml" in changes
  assert "sha256sum -c -" in changes[".github/workflows/release.yml"]
  assert (root / ".github/workflows/release.yml").read_text()? == source
}
