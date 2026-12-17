##! Offline mirror planning and checkout discovery fixtures.
use fleet.intent
use mirror_locks as locks
use mirror_plan as mirror
use registry_report as registry

pure policy() -> registry.Policy {
  registry.Policy(
    enforce: true,
    cargo_source: "sparse+https://cargo.example/",
    cargo_native: "sparse+https://native.example/",
    npm_registry: "https://npm.example/",
    python_index: "https://pypi.example/",
    npm_allowed: [],
    artifact_mirror: "https://mirror.example/",
    artifact_alpine: "https://alpine.example/",
  )
}

pure repo(name: Str, root: Path) -> mirror.Repository {
  mirror.Repository(name:, root:, private: false, tags: [], ignored: [])
}

pure package(ecosystem: locks.Ecosystem, name: Str, version: Str) -> locks.Package {
  locks.Package(ecosystem:, name:, version:)
}

test sources_and_eligibility {
  let public = mirror.Sources(cargo: null, npm: null, python: null)
  let all: List[locks.Ecosystem] = [.Cargo, .Npm, .Pypi]
  assert mirror.mirrored_ecosystems(public, [], policy()) == all
  assert mirror.mirrored_ecosystems(public, ["registry-sources"], policy()).is_empty()
  let custom = mirror.Sources(cargo: "work", npm: "https://npm.example/", python: "work")
  let npm: List[locks.Ecosystem] = [.Npm]
  assert mirror.mirrored_ecosystems(custom, [], policy()) == npm
  let keep = repo("acme/keep", p".")
  let private = mirror.Repository(name: "acme/private", root: p".", private: true, tags: [], ignored: [])
  let fork = mirror.Repository(name: "acme/fork", root: p".", private: false, tags: ["fork"], ignored: [])
  assert mirror.eligible([keep, private, fork]) == [keep]
}

test full_offline_plan [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let base = tmp.host_path()?
  let checkout = base / "repo"
  let work = base / "upgraded"
  let scratch = base / "scratch"
  (checkout / "nested").mkdir()
  (checkout / "target/build").mkdir()
  work.mkdir()
  scratch.mkdir()
  let source = "registry+https://github.com/rust-lang/crates.io-index"
  let cargo = "version = 4\n[[package]]\nname='demo'\nversion='1'\nsource='" + source + "'\nchecksum='a'\n[[package]]\nname='unverified'\nversion='2'\nsource='" + source + "'\n"
  (checkout / "Cargo.lock").write_atomic(cargo)
  (checkout / "target/build/Cargo.lock").write_atomic(cargo)
  (work / "Cargo.lock").write_atomic(
    "version=4\n[[package]]\nname='demo'\nversion='2'\nsource='" + source + "'\nchecksum='b'\n",
  )
  (checkout / "nested/uv.lock").write_atomic(
    "version=1\nrequires-python='<3.15'\n[[package]]\nname='old'\nversion='1'\nsource={registry='https://x'}\n",
  )
  (checkout / "uv.lock").write_atomic(
    "version=1\nrequires-python='>=3.15'\n[[package]]\nname='Requests'\nversion='1.0'\nsource={registry='https://x'}\n",
  )
  (checkout / "pnpm-lock.yaml").write_atomic("packages:\n  demo@1.0.0:\n    resolution: {integrity: sha512-x}\n")
  (checkout / "package.json").write_atomic("{\"packageManager\":\"pnpm@10.2.0+sha\"}")
  let exe = locks.Lockfile(
    ecosystem: .Npm,
    project: "pnpm-exe-10.2.0",
    path: scratch / "exe/pnpm-lock.yaml",
    packages: [package(.Npm, "@pnpm/exe", "10.2.0")],
    unverified: [],
  )
  let f = mirror.Fixtures(
    relocks: [mirror.RelockOutcome(repository: "acme/repo", work:, error: null)],
    pnpm: [mirror.PnpmOutcome(version: "10.2.0", lockfile: exe, error: null)],
  )
  let holds = [locks.Hold(locks.package_key(package(.Cargo, "demo", "2")), "blocked")]
  let served = [locks.Served(.Cargo, "demo", set.from(["1"]))]
  let result = mirror.plan(
    [repo("acme/repo", checkout), repo("acme/missing", base / "missing")],
    policy(),
    served,
    scratch,
    2,
    holds,
    {ruff: "0.1"},
    f,
  )?
  assert result.failures == ["acme/missing: checkout is missing; run repomod sync"]
  assert result.skipped == [
    mirror.SkippedLockfile(repository: "acme/repo", path: "nested/uv.lock", requires_python: "<3.15"),
  ]
  assert package(.Cargo, "demo", "2") in [item.package for item in result.held]
  assert package(.Pypi, "ruff", "0.1") in result.missing
  assert package(.Pypi, "requests", "1.0") in result.missing
  assert package(.Npm, "@pnpm/exe", "10.2.0") in result.missing
  assert package(.Cargo, "unverified", "2") not in result.missing
  assert [item for item in result.lockfiles if ! item.unverified.is_empty()].len() == 1
  assert "cargo: 1 held, not published" in mirror.summary(result)
  assert "  acme/repo: nested/uv.lock (<3.15)" in mirror.summary(result)
}

test git_visibility_and_symlinks [fs, process, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "visible").mkdir()
  (root / "ignored").mkdir()
  (root / "target/build").mkdir()
  let _ = run.text git -C $root init -q
  (root / ".gitignore").write_atomic("ignored/\n")
  (root / "visible/Cargo.lock").write_atomic("version=4\n")
  (root / "ignored/Cargo.lock").write_atomic("version=4\n")
  (root / "target/build/Cargo.lock").write_atomic("version=4\n")
  (root / "visible/uv.lock").symlink(to: root / "visible/Cargo.lock")
  let ecosystems: List[locks.Ecosystem] = [.Cargo, .Pypi]
  let files = mirror.lockfiles_in(root, ecosystems)?
  assert files == [root / "visible/Cargo.lock"]
}

test failed_relock_keeps_current_and_reports_pnpm_failure [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "repo").mkdir()
  (root / "scratch").mkdir()
  (root / "repo/pnpm-lock.yaml").write_atomic("packages:\n  foo@1: {resolution: {integrity: x}}\n")
  (root / "repo/package.json").write_atomic("{\"packageManager\":\"pnpm@10.2.0\"}")
  let fixtures = mirror.Fixtures(
    relocks: [mirror.RelockOutcome(repository: "acme/repo", work: null, error: "relock failed")],
    pnpm: [mirror.PnpmOutcome(version: "10.2.0", lockfile: null, error: "pnpm unavailable")],
  )
  let result = mirror.plan([repo("acme/repo", root / "repo")], policy(), [], root / "scratch", 1, [], {}, fixtures)?
  assert result.missing == [package(.Npm, "foo", "1")]
  assert result.failures == [
    "acme/repo: @pnpm/exe@10.2.0 (packageManager pin): pnpm unavailable",
    "acme/repo: upstream relock failed: relock failed",
  ]
}

test python_summary_oracle [error] {
  let cargo = package(.Cargo, "demo", "1")
  let held = package(.Npm, "foo", "2")
  let file = locks.Lockfile(
    ecosystem: .Cargo,
    project: "acme-one",
    path: p"Cargo.lock",
    packages: [cargo],
    unverified: [package(.Cargo, "bad", "3")],
  )
  let other = locks.Lockfile(
    ecosystem: .Npm,
    project: "other",
    path: p"pnpm-lock.yaml",
    packages: [held],
    unverified: [],
  )
  let skips = [mirror.SkippedLockfile(repository: "acme/one", path: "nested/uv.lock", requires_python: "<3.15")]
  let holds = [locks.Hold(locks.package_key(held), "held for review")]
  let result = mirror.assemble([file, other], [], skips, [], holds, {})
  # Golden summary generated by repomod.mirror.summary for the same plan.
  let expected = json.decode(
    "[\"cargo: 1 missing on stuff\",\"  demo 1\",\"npm: 1 held, not published\",\"  foo 2: held for review\",\"cargo: lockfile entries stuff cannot verify, left out of publication\",\"  acme-one: 1 without a Cargo.lock checksum, not published: bad 3\",\"pypi: 1 uv.lock skipped, requires-python excludes Python 3.15\",\"  acme/one: nested/uv.lock (<3.15)\"]",
  )?.require(List[Str])?
  assert mirror.summary(result) == expected
  assert mirror.lockfiles_for(result, .Cargo) == [file]
  assert mirror.lockfiles_for(result, .Npm).is_empty()
}

test invalid_uv_rejects_whole_repository [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "repo").mkdir()
  (root / "scratch").mkdir()
  (root / "repo/Cargo.lock").write_atomic(
    "version=4\n[[package]]\nname='ok'\nversion='1'\nsource='registry+https://github.com/rust-lang/crates.io-index'\nchecksum='a'\n",
  )
  (root / "repo/uv.lock").write_atomic("version=1\nrequires-python='>=3.x'\n")
  let fixtures = mirror.Fixtures(
    relocks: [mirror.RelockOutcome(repository: "acme/repo", work: null, error: null)],
    pnpm: [],
  )
  let result = mirror.plan([repo("acme/repo", root / "repo")], policy(), [], root / "scratch", 1, [], {}, fixtures)?
  assert result.lockfiles.is_empty() and result.missing.is_empty()
  assert result.failures.len() == 1 and "uv.lock:" in result.failures[0] and "not a valid specifier set" in result.failures[0]
}

test reads_top_level_registry_configuration [fs, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / ".cargo").mkdir()
  (root / ".cargo/config.toml").write_atomic(
    "[source.crates-io]\nreplace-with='custom'\n[source.custom]\nregistry='sparse+https://work.example/'\n",
  )
  (root / ".npmrc").write_atomic("# comment\nregistry = https://npm.work/\n")
  (root / "uv.toml").write_atomic("[[index]]\nurl='https://python.work/'\ndefault=true\n")
  let sources = mirror.configured_sources(root)
  assert sources.cargo == "sparse+https://work.example/"
  assert sources.npm == "https://npm.work/"
  assert sources.python == "https://python.work/"
  assert mirror.mirrored_ecosystems(sources, [], policy()).is_empty()
}

test non_utf8_git_output_fails_closed [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  (root / "repo/.git").mkdir()
  (root / "bin").mkdir()
  let fake = root / "bin/git"
  fake.write_atomic("#!/bin/sh\nprintf '\\377\\000'\n")
  fake.chmod(493)
  env ({PATH: f"{root}/bin"}) {
    let ecosystems: List[locks.Ecosystem] = [.Cargo]
    assert mirror.lockfiles_in(root / "repo", ecosystems) is Err(_)
  }?
}

test real_pnpm_task_uses_only_scratch [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let checkout = root / "repo"
  let bin = root / "bin"
  checkout.mkdir()
  bin.mkdir()
  let fake = bin / "pnpm"
  fake.write_atomic(
    "#!/bin/sh\ncase \"$1\" in\n  update) exit 0;;\n  install) [ \"$2\" = --lockfile-only ] && [ \"$3\" = --ignore-scripts ] && [ \"$4\" = --registry=https://registry.npmjs.org/ ] || exit 9; printf '%s\\n' 'packages:' '  \"@pnpm/exe@10.2.0\": {resolution: {integrity: sha512-x}}' > pnpm-lock.yaml;;\n  *) exit 2;;\nesac\n",
  )
  fake.chmod(493)
  let original = "packages:\n  demo@1: {resolution: {integrity: x}}\n"
  (checkout / "pnpm-lock.yaml").write_atomic(original)
  (checkout / "package.json").write_atomic("{\"packageManager\":\"pnpm@10.2.0\"}")
  (root / "scratch").mkdir()
  let path = e"PATH" ?? ""
  env ({PATH: f"{bin}:{path}"}) {
    let result = mirror.plan([repo("acme/repo", checkout)], policy(), [], root / "scratch", 1, [], {}, null)?
    assert package(.Npm, "@pnpm/exe", "10.2.0") in result.missing
    assert result.failures.is_empty()
    assert (checkout / "pnpm-lock.yaml").read_text()? == original
    assert (root / "scratch/pnpm-exe-10.2.0/pnpm-lock.yaml").is_file()?
  }?
}

test shared_pnpm_failure_sorts_pinners [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  for name in ["a", "z"] {
    let checkout = root / name
    checkout.mkdir()
    (checkout / "pnpm-lock.yaml").write_atomic("packages: {}\n")
    (checkout / "package.json").write_atomic("{\"packageManager\":\"pnpm@10.2.0\"}")
  }

  (root / "scratch").mkdir()
  let fixtures = mirror.Fixtures(
    relocks: [
      mirror.RelockOutcome(repository: "acme/a", work: null, error: null),
      mirror.RelockOutcome(repository: "acme/z", work: null, error: null),
    ],
    pnpm: [mirror.PnpmOutcome(version: "10.2.0", lockfile: null, error: "unavailable")],
  )
  let result = mirror.plan(
    [repo("acme/z", root / "z"), repo("acme/a", root / "a")],
    policy(),
    [],
    root / "scratch",
    2,
    [],
    {},
    fixtures,
  )?
  assert result.failures == ["acme/a, acme/z: @pnpm/exe@10.2.0 (packageManager pin): unavailable"]
}

test parallel_real_sandboxes_stay_disjoint [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let bin = root / "bin"
  bin.mkdir()
  let fake = bin / "pnpm"
  fake.write_atomic(
    "#!/bin/sh\ncase \"$1\" in\n  update) exit 0;;\n  install) [ \"$3\" = --ignore-scripts ] || exit 9; printf '%s\\n' 'packages:' '  \"@pnpm/exe@10.2.0\": {resolution: {integrity: sha512-x}}' > pnpm-lock.yaml;;\n  *) exit 2;;\nesac\n",
  )
  fake.chmod(493)
  let original = "packages:\n  demo@1: {resolution: {integrity: x}}\n"
  for name in ["a", "z"] {
    let checkout = root / name
    checkout.mkdir()
    (checkout / "pnpm-lock.yaml").write_atomic(original)
    (checkout / "package.json").write_atomic("{\"packageManager\":\"pnpm@10.2.0\"}")
  }

  let scratch = root / "scratch"
  scratch.mkdir()
  let path = e"PATH" ?? ""
  env ({PATH: f"{bin}:{path}"}) {
    let result = mirror.plan(
      [repo("acme/tool-a", root / "a"), repo("acme-tool/a", root / "z")],
      policy(),
      [],
      scratch,
      2,
      [],
      {},
      null,
    )?
    assert result.failures.is_empty()
    assert result.lockfiles.len() == 5
    assert (scratch / hash.sha256(bytes.from_text("acme/tool-a")).hex() / "sandbox/a/pnpm-lock.yaml").is_file()?
    assert (scratch / hash.sha256(bytes.from_text("acme-tool/a")).hex() / "sandbox/z/pnpm-lock.yaml").is_file()?
    assert (root / "a/pnpm-lock.yaml").read_text()? == original
    assert (root / "z/pnpm-lock.yaml").read_text()? == original
  }?
}

test unsafe_scratch_is_refused_before_writes [fs, net, process, env, time, error, io] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let checkout = root / "repo"
  let nested = checkout / "scratch"
  let separate = root / "separate"
  nested.mkdir()
  separate.mkdir()
  (root / "alias").symlink(to: separate)
  let source = "version=4\n[[package]]\nname='unverified'\nversion='1'\nsource='registry+https://github.com/rust-lang/crates.io-index'\n"
  (checkout / "Cargo.lock").write_atomic(source)
  let f = mirror.Fixtures(relocks: [mirror.RelockOutcome(repository: "acme/repo", work: null, error: null)], pnpm: [])
  let repositories = [repo("acme/repo", checkout)]
  assert mirror.plan(repositories, policy(), [], nested, 1, [], {}, f) is Err(_)
  assert mirror.plan(repositories, policy(), [], root, 1, [], {}, f) is Err(_)
  assert mirror.plan(repositories, policy(), [], root / "alias", 1, [], {}, f) is Err(_)
  assert mirror.plan(repositories, policy(), [], root / "absent", 1, [], {}, f) is Err(_)
  assert mirror.plan([repo("acme/root", p"/")], policy(), [], separate, 1, [], {}, f) is Err(_)
  assert ! (nested / "verified-cargo-locks").exists()?
  assert (checkout / "Cargo.lock").read_text()? == source
}
