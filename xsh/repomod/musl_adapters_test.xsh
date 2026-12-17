##! Musl repository adapters checked against disposable bootstrap fixtures.
use fleet.intent
use musl_adapters as adapters
use musl_policy as policy

proc fixture(file: Path) -> Result[policy.Lock, Error] {
  let root = file.parent().parent().parent()
  let loaded = policy.load(root / "fleet/policy/musl-toolchain.toml")?
  Ok({...loaded, alpine_image: null})
}

pure adapter(
  kind: Str,
  lock: Str? = null,
  workflow: Str? = null,
  version: Str? = null,
  sha: Str? = null,
) -> policy.Adapter {
  policy.Adapter(kind:, lock:, workflow:, dockerfile: null, zig_version: version, zig_archive_sha256: sha)
}

test python_bootstrap_closure [fs, error] { |ctx|
  let root = ctx.temp_root / "python"
  root.mkdir()
  let lock = fixture(ctx.file)?
  let stable = policy.channel(lock, "stable")?
  let x = stable.packages.get("x86_64")?.get("musl")?
  let a = stable.packages.get("aarch64")?.get("musl")?
  let doc: intent.Object = {
    linux_toolchain: {
      release: stable.release,
      image_index_digest: stable.index_digest,
      images: {
        amd64: {
          digest: stable.manifests.get("amd64")?,
        },
        arm64: {
          digest: stable.manifests.get("arm64")?,
        },
      },
      apk_closure: {
        x86_64: [
          {
            name: "musl",
            version: x,
          },
          {
            name: "musl-dev",
            version: x,
          },
        ],
        aarch64: [
          {
            name: "musl",
            version: a,
          },
          {
            name: "musl-dev",
            version: a,
          },
        ],
      },
    },
  }
  (root / "bootstrap.json").write_atomic(json.encode(doc)?)
  assert adapters.lock_findings(root, "acme/python", lock, adapter("python-build", lock: "bootstrap.json"))?.is_empty()
  let real = policy.load(ctx.file.parent().parent().parent() / "fleet/policy/musl-toolchain.toml")?
  if real.alpine_image != null {
    let stock = adapters.lock_findings(root, "acme/python", real, adapter("python-build", lock: "bootstrap.json"))?
    assert stock.len() == 1 and stock[0].severity == "warning" and stock[0].code == "stock-alpine"
  }

  let bad = json.encode(doc)?.replace(x, with: "stale")
  (root / "bootstrap.json").write_atomic(bad)
  let rows = adapters.lock_findings(root, "acme/python", lock, adapter("python-build", lock: "bootstrap.json"))?
  assert ! rows.is_empty() and "bootstrap refresh" in rows[0].message
  let missing = adapters.lock_findings(root, "acme/python", lock, adapter("python-build"))?
  assert missing.len() == 1 and missing[0].kind == "operational"
  let absent = adapters.lock_findings(root, "acme/python", lock, adapter("python-build", lock: "missing.json"))?
  assert absent.len() == 1 and absent[0].kind == "operational" and "[Errno 2] No such file or directory" in absent[0].message
  (root / "malformed.json").write_atomic("{")
  let malformed = adapters.lock_findings(root, "acme/python", lock, adapter("python-build", lock: "malformed.json"))?
  assert malformed.len() == 1 and malformed[0].kind == "operational" and "cannot read adapter lock" in malformed[0].message
}

test cmake_offline_package_validation [fs, error] { |ctx|
  let root = ctx.temp_root / "cmake"
  root.mkdir()
  let lock = fixture(ctx.file)?
  let stable = policy.channel(lock, "stable")?
  let main = "https://dl-cdn.alpinelinux.org/alpine/v" + stable.branch + "/main"
  var repositories: intent.Object = {}
  var targets: intent.Object = {}
  for arch in ["x86_64", "aarch64"] {
    let target = arch + "-unknown-linux-musl"
    let version = stable.packages.get(arch)?.get("musl")?
    repositories = repositories.set(target, [main])
    targets = targets.set(
      target,
      {
        packages: [
          {
            name: "musl",
            version: version,
            sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            size: 50,
            url: f"{main}/{arch}/musl-{version}.apk",
          },
        ],
      },
    )
  }

  let doc: intent.Object = {
    alpine: {
      image: "alpine",
      release: stable.release,
      image_index_digest: stable.index_digest,
      repositories: repositories,
    },
    targets: targets,
  }
  (root / "bootstrap.json").write_atomic(json.encode(doc)?)
  (root / "sources.lock.json").write_atomic("{\"inputs\":[]}")
  assert adapters.lock_findings(root, "acme/cmake", lock, adapter("cmake-build", lock: "bootstrap.json"))?.is_empty()
  (root / "sources.lock.json").write_atomic("{\"inputs\":[{\"name\":\"openssl-test-aarch64\"}]}")
  let rows = adapters.lock_findings(root, "acme/cmake", lock, adapter("cmake-build", lock: "bootstrap.json"))?
  assert rows.len() == 1 and rows[0].message == "remove openssl-test-aarch64 from ordinary CMake qualification"
}

test chromium_locked_archives_and_edge_detection [fs, error] { |ctx|
  let root = ctx.temp_root / "chromium"
  root.mkdir()
  let lock = fixture(ctx.file)?
  let stable = policy.channel(lock, "stable")?
  let versions = stable.packages.get("x86_64")?
  let musl = versions.get("musl")?
  let dev = versions.get("musl-dev")?
  let main = "https://dl-cdn.alpinelinux.org/alpine/v" + stable.branch + "/main/x86_64"
  let names = ["musl-" + musl, "musl-dev-" + dev]
  var archives: intent.Object = {}
  for name in names {
    archives = archives.set(
      name,
      {
        url: f"{main}/{name}.apk",
        sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        sha512: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        size: 101,
      },
    )
  }

  let doc: intent.Object = {
    base_release: stable.release,
    world: ["musl-dev=" + dev],
    resolved: names,
    archives: archives,
  }
  (root / "lock.json").write_atomic(json.encode(doc)?)
  let base = "ARG BASE_IMAGE=alpine@" + stable.index_digest + "\nFROM " + r"${BASE_IMAGE}" + "\n"
  let offline = "RUN --network=none --mount=type=bind,from=locked-apks,target=/locked-apks set -eux; set -- /locked-apks/*.apk; apk add --no-cache --repositories-file /dev/null \"$@\"\n"
  (root / "Dockerfile").write_atomic(base + offline)
  let kind = adapter("chromium-build", lock: "lock.json")
  let valid = adapters.lock_findings(root, "acme/chromium", lock, kind)?
  assert valid.is_empty(), json.encode(valid)?
  (root / "Dockerfile").write_atomic(
    base + offline.replace("--network=none", with: "--network=default") + "FROM alpine:edge\n",
  )
  let invalid = adapters.lock_findings(root, "acme/chromium", lock, kind)?
  assert ! [row for row in invalid if row.message == "builder APKs must be installed offline from locked-apks"].is_empty()
  assert ! [row for row in invalid if row.message == "Alpine edge is not approved"].is_empty()
}

test node_workflow_pinning_and_refusal [fs, error] { |ctx|
  let root = ctx.temp_root / "node"
  root.mkdir()
  let lock = fixture(ctx.file)?
  let stable = policy.channel(lock, "stable")?
  let digest = stable.manifests.get("amd64")?
  let version = stable.packages.get("x86_64")?.get("musl")?
  let source = f"env:\n  ALPINE_AMD64: alpine@{digest}\nsteps:\n  - run: apk add --no-cache musl\n"
  (root / "build.yml").write_atomic(source)
  let kind = adapter("node-build", workflow: "build.yml")
  let rows = adapters.workflow_findings(root, "acme/node", lock, kind, {})?
  assert rows.len() == 1 and rows[0].fixable and "must be pinned" in rows[0].message
  let fixed = adapters.fixed_node_workflow(source, lock, "stable")?
  assert f"musl={version}" in fixed
  (root / "build.yml").write_atomic(fixed)
  assert adapters.workflow_findings(root, "acme/node", lock, kind, {})?.is_empty()
  let unknown = source.replace("musl\n", with: "musl missing-package\n")
  assert adapters.fixed_node_workflow(unknown, lock, "stable")? == unknown
}

test zig_checksum_workflow [fs, error] { |ctx|
  let lock = fixture(ctx.file)?
  let checksum = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let source = "steps:\n  - name: Zig\n    run: curl -fsSL https://ziglang.org/download/0.16.0/zig-linux.tar.xz | tar xJ\n"
  let kind = adapter("zzz", version: "0.16.0", sha: checksum)
  let workflows: Map[Str, Str] = {"release.yml": source}
  let rows = adapters.workflow_findings(ctx.temp_root, "acme/zzz", lock, kind, workflows)?
  assert rows.len() == 1 and rows[0].fixable and "verify" in rows[0].message
  let fixed = adapters.fixed_zig_workflow(source, checksum)
  assert checksum in fixed and "sha256sum -c -" in fixed
  let after: Map[Str, Str] = {"release.yml": fixed}
  assert adapters.workflow_findings(ctx.temp_root, "acme/zzz", lock, kind, after)?.is_empty()
}
