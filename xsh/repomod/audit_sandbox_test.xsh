##! Disposable audit upgrade tasks with offline fake tools.
use audit_sandbox as sandbox
use rule

proc write(root: Path, relative: Str, text: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
  Ok()
}

test tasks_select_ecosystems_and_order [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, "pyproject.toml", "[project]\nname='x'\n")
  write(root, "uv.lock", "")
  write(root, "Cargo.toml", "[package]\nname='x'\n")
  write(root, "go.mod", "module x\n")
  write(root, "package.json", "{}")
  write(root, "pnpm-lock.yaml", "")
  write(root, "pnpm-workspace.yaml", "packages: []\n")
  let found = sandbox.tasks(root, [])?
  assert [item.tool for item in found] == ["uv", "pnpm", "cargo", "go", "go"]
  assert found[0].argv == ["uv", "lock", "--upgrade"]
  assert found[1].argv == ["pnpm", "update", "--latest", "--recursive"]
  assert found[3].argv == ["go", "get", "-u", "./..."]
}

test runs_fake_tool_in_directory_with_cache_and_reports_errors [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let bin = root / "bin"
  bin.mkdir()
  write(
    root,
    "bin/uv",
    "#!/bin/sh\nprintf '%s\\n' \"$UV_CACHE_DIR\" > cache-observed\nprintf '%s\\n' \"$*\" > args-observed\n",
  )
  let tool = bin / "uv"
  let chmod = run.capture --text chmod 755 $tool
  assert chmod.status.ok
  let task = sandbox.UpgradeTask(directory: root, argv: ["uv", "lock", "--upgrade"], tool: "uv")
  env ({REPOMOD_UV: f"{tool}"}) { sandbox.run_task(task, root / "cache") }
  assert (root / "cache-observed").read_text()? == f"{root / "cache"}\n"
  assert (root / "args-observed").read_text()? == "lock --upgrade\n"
  write(root, "bin/uv", "#!/bin/sh\nprintf 'failure detail\\n' >&2\nexit 17\n")
  let failed = env ({REPOMOD_UV: f"{tool}"}) { sandbox.run_task(task, root / "cache") }?
  assert failed is Err(_)
  if let Err(problem) = failed { assert problem.message == "uv lock --upgrade failed: failure detail" }
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text git -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok()
}

test git_copy_tracks_visible_files_and_refuses_escaping_links [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "repo"
  root.mkdir()
  write(root, ".gitignore", "ignored.txt\n")
  write(root, "tracked.txt", "tracked\n")
  git(root, ["init", "-q"])
  git(root, ["add", "."])
  git(root, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  write(root, "visible.txt", "visible\n")
  write(root, "ignored.txt", "ignored\n")
  let out = base / "scratch/work"
  (base / "scratch").mkdir()
  sandbox.copy_tree(root, out, base / "scratch")
  assert (out / "tracked.txt").read_text()? == "tracked\n"
  assert (out / "visible.txt").read_text()? == "visible\n"
  assert ! (out / "ignored.txt").exists()?
  assert ! (out / ".git").exists()?
  let link = root / "bad"
  link.symlink(to: p"../../outside")
  let refused = sandbox.copy_tree(root, base / "scratch/second", base / "scratch")
  assert refused is Err(_)
  if let Err(problem) = refused { assert "target escapes sandbox" in problem.message }
}

test fallback_copy_preserves_safe_links_and_source_packages [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "repo"
  root.mkdir()
  write(root, "build/package.json", "{}")
  write(root, "build/source.js", "source")
  write(root, "dist/output.txt", "artifact")
  write(root, "node_modules/pkg/index.js", "not copied")
  write(root, "target/data", "not copied")
  write(root, "data", "safe")
  let input = root / "data"
  input.chmod(493)
  fs.set_times(input, mtime_ns: 1234560000000000000)
  let link = root / "link"
  link.symlink(to: p"data")
  let boundary = base / "scratch"
  boundary.mkdir()
  let out = boundary / "work"
  sandbox.copy_tree(root, out, boundary)
  assert (out / "build/source.js").read_text()? == "source"
  assert ! (out / "dist").exists()? and ! (out / "target").exists()? and ! (out / "node_modules").exists()?
  let copied = fs.stat(out / "data", follow_symlinks: false)?
  assert copied.mode % 512 == 493 and copied.mtime_ns == 1234560000000000000
  assert (out / "link").is_symlink()? and (out / "link").read_text()? == "safe"
}

test changed_plan_limits_outputs_and_preserves_source [fs, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "repo"
  let work = base / "work"
  root.mkdir()
  work.mkdir()
  write(root, "Cargo.toml", "[package]\nname='old'\n")
  write(work, "Cargo.toml", "[package]\nname='new'\n")
  write(root, "package.json", "{}\n")
  write(work, "package.json", "{}\n")
  write(root, "pnpm-workspace.yaml", "packages:\n  - 'packages/*'\n  - '!packages/excluded'\n")
  write(root, "packages/a/package.json", "old\n")
  write(work, "packages/a/package.json", "new\r\n")
  write(work, "uv.lock", "new lock\r\n")
  write(work, "surprise.txt", "not allowed")
  let plan = sandbox.changed_plan(root, work)?
  assert plan.len() == 3 and plan.get("uv.lock")? == "new lock\n"
  assert plan.get("packages/a/package.json")? == "new\n"
  assert (root / "packages/a/package.json").read_text()? == "old\n"
  assert "surprise.txt" not in plan
  let external = base / "outside"
  external.write("sensitive")
  let child = work / "go.sum"
  child.symlink(to: external)
  let safe = sandbox.changed_plan(root, work)?
  assert "go.sum" not in safe
}

test cargo_manifest_edit_preserves_layout_and_rejects_unsafe_shape [error] {
  assert sandbox.requested("^1.2", "2.3.4") == "^2.3"
  assert sandbox.requested(">=1", "2.3.4") == null
  let source = "[package]\nname = 'demo'\n\n[dependencies]\nserde = '^1.0' # comment\nrg = { package = 'ripgrep', version = \"1.2\", optional = true }\nignored = '>=1'\n\n[workspace.dependencies]\nregex = \"1.1.0\"\n\n[target.'cfg(unix)'.build-dependencies]\nserde = '1'\n"
  let upgrades: Map[Str, Str] = {serde: "2.3.4", ripgrep: "3.5.7", regex: "2.4.6", ignored: "2.0.0"}
  let after = sandbox.upgrade_manifest(source, upgrades, "Cargo.toml")?
  assert after == "[package]\nname = 'demo'\n\n[dependencies]\nserde = '^2.3' # comment\nrg = { package = 'ripgrep', version = \"3.5\", optional = true }\nignored = '>=1'\n\n[workspace.dependencies]\nregex = \"2.4.6\"\n\n[target.'cfg(unix)'.build-dependencies]\nserde = '2'\n"
  let unsupported = "[dependencies]\nserde = {\n  version = '1.0',\n}\n"
  let bad = sandbox.upgrade_manifest(unsupported, {serde: "2.0"}, "Cargo.toml")
  assert bad is Err(_)
  if let Err(problem) = bad { assert "cannot preserve Cargo manifest layout" in problem.message }
}

test upstream_source_rewrites_preserve_other_settings [error] {
  let source = "[net]\ngit-fetch-with-cli=true\n\n[source.crates-io]\nreplace-with='mirror'\n[source.mirror]\nregistry='sparse+https://mirror/'\n\n[build]\ntarget='x86_64'\n"
  let changed = sandbox.drop_cargo_source(source)?
  assert "[source" not in changed and "git-fetch-with-cli=true" in changed and "target='x86_64'" in changed
  assert sandbox.drop_cargo_source("[build]\ntarget='x'\n")? == "[build]\ntarget='x'\n"
  let pnpm = "resolution: {integrity: sha512-abc, tarball: https://mirror.example/a.tgz}\nresolution: {integrity: sha512-xyz, tarball: https://other.example/b.tgz}\n"
  let output = sandbox.drop_tarball_urls(pnpm, "https://mirror.example/")?
  assert "sha512-abc}" in output and "mirror.example" not in output and "https://other.example" in output
}

test upstream_upgrade_runs_only_fake_tools_inside_scratch [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "source"
  let scratch = base / "scratch"
  root.mkdir()
  scratch.mkdir()
  write(root, "Cargo.toml", "[dependencies]\nserde='1.0'\n")
  write(root, "Cargo.lock", "before\n")
  write(
    root,
    ".cargo/config.toml",
    "[source.crates-io]\nreplace-with='mirror'\n[source.mirror]\nregistry='sparse+https://mirror/'\n[net]\ngit-fetch-with-cli=true\n",
  )
  write(root, "pyproject.toml", "[project]\nname='demo'\n")
  write(root, "uv.lock", "before\n")
  write(root, "package.json", "{}\n")
  write(root, "pnpm-lock.yaml", "resolution: {integrity: sha512-abc, tarball: https://mirror.test/a.tgz}\n")
  write(root, "go.mod", "module example.test\n")
  write(
    base,
    "bin/uv",
    "#!/bin/sh\nprintf '%s\\n' \"$*\" > uv-args\nprintf '%s\\n' \"$UV_CACHE_DIR\" > uv-cache\nprintf 'after\\n' > uv.lock\n",
  )
  write(base, "bin/pnpm", "#!/bin/sh\nprintf '%s\\n' \"$*\" > pnpm-args\n")
  write(base, "bin/cargo", "#!/bin/sh\nprintf '%s\\n' \"$*\" > cargo-args\nprintf 'after\\n' > Cargo.lock\n")
  let uv = base / "bin/uv"
  let pnpm = base / "bin/pnpm"
  let cargo = base / "bin/cargo"
  let chmod = run.capture --text chmod 755 $uv $pnpm $cargo
  assert chmod.status.ok
  let work = scratch / "sandbox/source"
  let path = f"{base / "bin"}:/usr/bin:/bin"
  let ran = env ({PATH: path, REPOMOD_CARGO: f"{cargo}", REPOMOD_UV: f"{uv}"}) {
    sandbox.upgrade(
      root,
      [],
      work,
      true,
      {serde: "2.3.4"},
      "https://mirror.test/simple",
      "https://mirror.test/",
      ["vite"],
    )?
  }?
  assert ran
  assert (work / "Cargo.toml").read_text()? == "[dependencies]\nserde='2.3'\n"
  assert "[source" not in (work / ".cargo/config.toml").read_text()?
  assert (work / ".npmrc").read_text()? == "@laputa-systems:registry=https://mirror.test/\n"
  assert "tarball:" not in (work / "pnpm-lock.yaml").read_text()?
  assert (work / "pnpm-args").read_text()? == "update --latest !pnpm !vite --registry=https://registry.npmjs.org/\n"
  assert "--index https://mirror.test/simple --default-index https://pypi.org/simple" in (work / "uv-args").read_text()?
  assert (work / "uv-cache").read_text()? == f"{scratch / "cache"}\n"
  assert (root / "Cargo.toml").read_text()? == "[dependencies]\nserde='1.0'\n"
  assert (root / "uv.lock").read_text()? == "before\n"
  let changes = sandbox.changed_plan(root, work)?
  assert changes.get("Cargo.toml")? == "[dependencies]\nserde='2.3'\n"
  assert changes.get("Cargo.lock")? == "after\n" and changes.get("uv.lock")? == "after\n"
  assert ".npmrc" not in changes and ".cargo/config.toml" not in changes
}

test no_tasks_and_missing_tools_do_not_create_sandbox [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let source = root / "source"
  source.mkdir()
  let work = root / "scratch/sandbox/source"
  assert ! sandbox.upgrade(source, [], work, false, {}, "", "", [])?
  assert ! (root / "scratch").exists()?
  write(source, "Cargo.toml", "[package]\nname='demo'\nversion='1.0.0'\n")
  let absent = root / "absent"
  let attempt = env ({REPOMOD_CARGO: f"{absent}"}) { sandbox.upgrade(source, [], work, false, {}, "", "", []) }?
  assert attempt is Err(_)
  if let Err(problem) = attempt {
    assert problem.message == f"REPOMOD_CARGO is not an executable file: {absent}"
  }

  assert ! (root / "scratch").exists()?
}

test local_cargo_python_and_js_siblings_are_copied [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let checkout = base / "checkouts/repo"
  checkout.mkdir()
  write(
    checkout,
    "Cargo.toml",
    "[package]\nname='demo'\nversion='1.0.0'\n[dependencies]\nhelper={path='../rust-helper'}\n",
  )
  write(
    checkout,
    "pyproject.toml",
    "[project]\nname='demo'\nversion='1.0'\n[tool.uv.sources]\nhelper={path='../python-helper'}\n",
  )
  write(checkout, "uv.lock", "lock")
  write(checkout, "package.json", "{\"dependencies\":{\"helper\":\"file:../js-helper\"}}")
  write(checkout, "pnpm-lock.yaml", "lock")
  write(base, "checkouts/rust-helper/Cargo.toml", "[package]\nname='helper'\nversion='1.0.0'\n")
  write(base, "checkouts/python-helper/pyproject.toml", "[project]\nname='helper'\nversion='1.0'\n")
  write(base, "checkouts/js-helper/package.json", "{}")
  let bin = base / "bin"
  bin.mkdir()
  for name in ["cargo", "uv", "pnpm"] {
    write(bin, name, "#!/bin/sh\nexit 0\n")
    let tool = bin / name
    let changed = run.capture --text chmod 755 $tool
    assert changed.status.ok
  }

  let scratch = base / "scratch"
  scratch.mkdir()
  let work = scratch / "sandbox/repo"
  let tools = {PATH: f"{bin}:/usr/bin:/bin", REPOMOD_CARGO: f"{bin}/cargo", REPOMOD_UV: f"{bin}/uv"}
  let done = env (tools) { sandbox.upgrade(checkout, [], work, false, {}, "", "", [])? }?
  assert done
  assert (scratch / "sandbox/rust-helper/Cargo.toml").is_file()?
  assert (scratch / "sandbox/python-helper/pyproject.toml").is_file()?
  assert (scratch / "sandbox/js-helper/package.json").is_file()?
}

test rejects_scratch_path_through_checkout_symlink [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let source = base / "source"
  source.mkdir()
  write(source, "Cargo.toml", "[package]\nname='demo'\nversion='1.0.0'\n")
  let scratch = base / "scratch"
  scratch.mkdir()
  (scratch / "link").symlink(to: source)
  let bin = base / "bin"
  bin.mkdir()
  write(bin, "cargo", "#!/bin/sh\nexit 0\n")
  let program = bin / "cargo"
  let chmod = run.capture --text chmod 755 $program
  assert chmod.status.ok
  let attempt = env ({REPOMOD_CARGO: f"{program}"}) {
    sandbox.upgrade(source, [], scratch / "link/sandbox/repo", false, {}, "", "", [])
  }?
  assert attempt is Err(_)
  assert ! (source / "sandbox").exists()?
}

test refuses_tracked_path_under_replaced_symlink [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let repo = root / "repo"
  repo.mkdir()
  write(repo, "nested/file.txt", "tracked")
  git(repo, ["init", "-q"])
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  let nested = repo / "nested"
  let moved = repo / "old"
  nested.rename(to: moved)
  let external = root / "external"
  external.mkdir()
  write(external, "file.txt", "outside")
  nested.symlink(to: external)
  let boundary = root / "scratch"
  boundary.mkdir()
  let refused = sandbox.copy_tree(repo, boundary / "work", boundary)
  assert refused is Err(_)
  if let Err(problem) = refused {
    assert "checkout path contains a symlink" in problem.message or "absolute target" in problem.message
  }
}

test cargo_edits_handle_unicode_headers_and_crlf [error] {
  let source = "[target.'cfg(é)'.dependencies]\r\nserde = '1.0' # é\r\n"
  let after = sandbox.upgrade_manifest(source, {serde: "2.1.0"}, "Cargo.toml")?
  assert after == "[target.'cfg(é)'.dependencies]\r\nserde = '2.1' # é\r\n"
}

test rejects_non_utf8_git_paths_before_copy [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let repo = base / "repo"
  repo.mkdir()
  (repo / ".git").mkdir()
  let bin = base / "bin"
  bin.mkdir()
  write(bin, "git", "#!/bin/sh\nprintf '\\377\\000'\n")
  let program = bin / "git"
  let mode = run.capture --text chmod 755 $program
  assert mode.status.ok
  let boundary = base / "scratch"
  boundary.mkdir()
  let copied = env ({PATH: f"{bin}"}) { sandbox.copy_tree(repo, boundary / "work", boundary) }?
  assert copied is Err(_)
  if let Err(problem) = copied { assert "Git paths that are not UTF-8" in problem.message }
  assert ! (boundary / "work").exists()?
}

test target_alias_version_and_revision [error] {
  let source = "[dependencies]\nalias = { package = 'tool', version = '~1', rev = 'abc' } # stable\n"
  let edits: List[sandbox.EditTarget] = [
    {path: ["dependencies", "alias", "version"], old: "~1", new: "~2"},
    {path: ["dependencies", "alias", "rev"], old: "abc", new: "def"},
  ]
  let updated = sandbox.edit_manifest(source, edits, "Cargo.toml")?
  assert updated == "[dependencies]\nalias = { package = 'tool', version = '~2', rev = 'def' } # stable\n"
  assert sandbox.edit_manifest(updated, edits, "Cargo.toml") is Err(_)
}

test relocks_only_changed_independent_cargo_workspaces [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "source"
  let scratch = base / "scratch"
  root.mkdir()
  scratch.mkdir()
  write(root, "Cargo.toml", "[workspace]\nmembers=['member']\nexclude=['agent', 'other']\n")
  write(root, "Cargo.lock", "root-before\n")
  write(root, "member/Cargo.toml", "[package]\nname='member'\nversion='1.0.0'\n[dependencies]\nexample='0.9'\n")
  write(root, "agent/Cargo.toml", "[package]\nname='agent'\nversion='1.0.0'\n[dependencies]\nexample='0.9'\n")
  write(root, "agent/Cargo.lock", "agent-before\n")
  write(root, "other/Cargo.toml", "[package]\nname='other'\nversion='1.0.0'\n")
  write(root, "other/Cargo.lock", "other-before\n")
  write(base, "bin/cargo", "#!/bin/sh\nif [ \"$1\" = locate-project ]; then\n  for arg do manifest=$arg; done\n  case \"$manifest\" in */agent/Cargo.toml) printf '%s\\n' \"$PWD/agent/Cargo.toml\" ;; *) printf '%s\\n' \"$PWD/Cargo.toml\" ;; esac\nelse\n  case \"$PWD\" in */agent) printf 'agent-after\\n' > Cargo.lock ;; *) printf 'root-after\\n' > Cargo.lock ;; esac\nfi\n")
  let cargo = base / "bin/cargo"
  cargo.chmod(493)
  let work = scratch / "sandbox/source"
  let result = env ({REPOMOD_CARGO: f"{cargo}"}) {
    sandbox.upgrade_with_locks(root, sandbox.tasks(root, [])?, work, false, {example: "0.10.0"}, "", "", [])?
  }?
  assert result.ran
  assert (work / "agent/Cargo.lock").read_text()? == "agent-after\n"
  assert (work / "other/Cargo.lock").read_text()? == "other-before\n"
  let changes = sandbox.changed_plan(root, work, result.cargo_locks)?
  assert changes.get("agent/Cargo.lock")? == "agent-after\n"
  assert changes.get("Cargo.lock")? == "root-after\n"
  assert changes.get("agent/Cargo.toml")? == "[package]\nname='agent'\nversion='1.0.0'\n[dependencies]\nexample='0.10'\n"
  assert "other/Cargo.lock" not in changes
  for {key, value} in changes { (root / key).write_atomic(value) }
  let second = scratch / "second/source"
  let again = env ({REPOMOD_CARGO: f"{cargo}"}) {
    sandbox.upgrade_with_locks(root, sandbox.tasks(root, [])?, second, false, {example: "0.10.0"}, "", "", [])?
  }?
  assert again.ran
  assert sandbox.changed_plan(root, second, again.cargo_locks)?.is_empty()
}

test cargo_workspace_ambiguity_and_unsafe_locks_fail_closed [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let source = base / "source"
  source.mkdir()
  write(source, "Cargo.toml", "[workspace]\nexclude=['agent']\n")
  write(source, "Cargo.lock", "root-before\n")
  write(source, "agent/Cargo.toml", "[package]\nname='agent'\nversion='1.0.0'\n[dependencies]\nexample='0.9'\n")
  write(base, "bin/cargo", "#!/bin/sh\nif [ \"$1\" = locate-project ]; then\n  case \"$MODE\" in outside) printf '/outside/Cargo.toml\\n' ;; *) printf '%s\\n' \"$PWD/agent/Cargo.toml\" ;; esac\nelse\n  case \"$PWD:$MODE\" in */agent:fail) printf 'nested update failed\\n' >&2; exit 1 ;; */source:mutate) printf '\\n# changed\\n' >> agent/Cargo.toml ;; esac\nfi\n")
  let cargo = base / "bin/cargo"
  cargo.chmod(493)
  for mode in ["missing", "outside", "symlink", "fail", "mutate"] {
    let lock = source / "agent/Cargo.lock"
    if lock.exists() ?? false { lock.remove() }
    if mode == "symlink" { lock.symlink(to: p"../Cargo.lock") } else if mode != "missing" { lock.write("agent-before\n") }
    let scratch = base / f"scratch-{mode}"
    scratch.mkdir()
    let work = scratch / "sandbox/source"
    let result = env ({REPOMOD_CARGO: f"{cargo}", MODE: mode}) {
      sandbox.upgrade_with_locks(source, sandbox.tasks(source, [])?, work, false, {example: "0.10.0"}, "", "", [])
    }?
    assert result is Err(_)
    if let Err(problem) = result {
      let expected = if mode == "outside" { "unsafe Cargo workspace" } else if mode == "fail" {
        "nested update failed"
      } else if mode == "mutate" { "Cargo manifests changed" } else { "no safe existing lockfile" }
      assert expected in problem.message
    }
    assert (source / "agent/Cargo.toml").read_text()? == "[package]\nname='agent'\nversion='1.0.0'\n[dependencies]\nexample='0.9'\n"
  }
}

test real_cargo_relocks_excluded_project_offline [fs, net, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "source"
  let scratch = base / "scratch"
  root.mkdir()
  scratch.mkdir()
  write(root, "Cargo.toml", "[workspace]\nresolver='2'\nmembers=['member']\nexclude=['agent', 'vendor/example']\n")
  write(root, "Cargo.lock", "version = 4\n")
  write(root, "agent/Cargo.lock", "version = 4\n")
  for name in ["member", "agent"] {
    write(root, f"{name}/Cargo.toml", f"[package]\nname='{name}'\nversion='1.0.0'\nedition='2021'\n[dependencies]\nexample={{path='../vendor/example', version='0.9'}}\n")
    write(root, f"{name}/src/lib.rs", "pub fn example() {}\n")
  }
  write(root, "vendor/example/Cargo.toml", "[package]\nname='example'\nversion='0.10.0'\nedition='2021'\n")
  write(root, "vendor/example/src/lib.rs", "pub fn example() {}\n")
  let program = process.which("cargo")?
  let work = scratch / "sandbox/source"
  let result = env ({REPOMOD_CARGO: f"{program}", CARGO_NET_OFFLINE: "true"}) {
    sandbox.upgrade_with_locks(root, sandbox.tasks(root, [])?, work, false, {example: "0.10.0"}, "", "", [])?
  }?
  assert result.cargo_locks == ["agent/Cargo.lock"]
  let plan = sandbox.changed_plan(root, work, result.cargo_locks)?
  assert "version = \"0.10.0\"" in plan.get("Cargo.lock")?
  assert "version = \"0.10.0\"" in plan.get("agent/Cargo.lock")?
  let fixer = rule.find("audit-upgrades")?
  assert [name for name in plan.keys() if ! rule.allowed(name, fixer.allowed_paths)].is_empty()
  assert (root / "agent/Cargo.lock").read_text()? == "version = 4\n"
}
