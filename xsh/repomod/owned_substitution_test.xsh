##! Owned substitution scanner with offline policies and source fixtures.
use owned_substitution as rule
use substitutes

pure policy() -> substitutes.Policy {
  let rust = substitutes.ProducerSub(
    packages: {apk: ["gcc", "ripgrep"], apt: ["ripgrep"], brew: ["ripgrep"], dnf: ["ripgrep"], pacman: ["ripgrep"]},
    actions: set.from(["astral-sh/setup-uv"]),
    urls: ["example.org/tool"],
    manifests: {cargo: ["ripgrep"], pypi: ["ruff", "a.b"], npm: ["owned-js"]},
    label: "owned",
  )
  {producers: {"o/tool": rust}, order: ["o/tool"], exempt: {}}
}

test manifest_names_and_locations [error] {
  let cargo = "[dependencies]\nrg={package='ripgrep',version='1'}\n[target.'cfg(unix)'.build-dependencies]\nripgrep='1'\n"
  let found = rule.manifest_hits("manifest:cargo", "Cargo.toml", cargo, policy())
  assert found.len() == 1 and found[0].line == 2 and found[0].label == "dependency 'ripgrep' (cargo)"
  let py = "[project]\ndependencies=['ruff>=1']\n[project.optional-dependencies]\ndev=['ruff']\n"
  assert rule.manifest_hits("manifest:pypi", "pyproject.toml", py, policy()).len() == 1
  assert rule.manifest_hits("manifest:npm", "package.json", "{not json", policy()).is_empty()
  assert rule.manifest_hits(
    "manifest:npm",
    "package.json",
    "{\"dependencies\":{},\"dependencies\":{\"owned-js\":\"1\"}}",
    policy(),
  )
    .is_empty()
  assert rule.manifest_deps("manifest:pypi", "requirements-dev.txt", "# note\n-r base.txt\nruff>=1\n") == ["ruff"]
}

test command_hits_and_source_lines [error] {
  let source = "PACKAGES='ripgrep gcc'\nRUN apk add $PACKAGES \\\n  && echo ok\nRUN cargo install ripgrep\nRUN uv pip install ruff\nRUSTC_WRAPPER=/usr/bin/ripgrep\nCC=gcc\ncurl https://example.org/tool/release.tar.gz\n"
  let rows = rule.file_hits("text", source, policy())?
  assert rows.len() == 7, f"{rows.len()}"
  assert rows[0].line == 2 and rows[0].label == "package 'gcc' installed by apk"
  assert rows[1].line == 2 and rows[1].label == "package 'ripgrep' installed by apk"
  assert rows[2].line == 4 and rows[2].label == "package 'ripgrep' installed by cargo install"
  assert rows[3].line == 5 and rows[3].label == "package 'ruff' installed by uv pip install"
  assert rows[4].line == 6 and rows[4].label == "rustc-wrapper 'ripgrep'"
  assert rows[5].line == 7 and rows[5].label == "compiler setting 'CC=gcc'"
  assert rows[6].line == 8 and rows[6].label == "URL 'https://example.org/tool/release.tar.gz'"
}

test setup_uv_requires_python_use [error] {
  let without = "jobs:\n  ci:\n    steps:\n      - uses: astral-sh/setup-uv@v5\n"
  assert rule.file_hits("workflow", without, policy())?.is_empty()
  let with_version = without + "        with:\n          python-version: '3.12'\n"
  let found = rule.file_hits("workflow", with_version, policy())?
  assert found.len() == 1 and found[0].line == 4
  let install = without + "      - run: uv python install\n"
  let combined = rule.file_hits("workflow", install, policy())?
  assert combined.len() == 2 and combined[1].line == 5
}

proc write(root: Path, relative: Str, text: Str) [fs, error] {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
  Ok()
}

proc fixture(root: Path) [fs, error] {
  write(root, "fleet/catalog.toml", "[repos.acme]\nconsumer=['build']\nother=['build']\n")
  write(
    root,
    "fleet/policy/owned-tools.toml",
    "version=1\nmaintainer='Acme'\nprocedure='https://example.invalid/procedure'\nowners=['acme']\ninstall_manifest='.local/state/install.json'\n[producers.\"acme/tool\".commands]\ntool={gap='no footer'}\n[not_applicable]\n",
  )
  write(
    root,
    "fleet/policy/owned-substitutes.toml",
    "version=1\n[producers.\"acme/tool\"]\nlabel='Tool'\nurls=['example.org/tool']\n[producers.\"acme/tool\".packages]\napk=['ripgrep']\n[producers.\"acme/tool\".manifests]\ncargo=['ripgrep']\n",
  )
  (root / "repo").mkdir()
  Ok()
}

test checker_reports_and_skips_ignored_paths [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  write(root, "repo/scripts/build.sh", "apk add ripgrep\n")
  write(root, "repo/Cargo.toml", "[dependencies]\nripgrep='1'\n")
  write(root, "repo/tests/ignored.sh", "apk add ripgrep\n")
  let catalog = root / "fleet/catalog.toml"
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert rows.len() == 2, f"{rows.len()}"
  assert rows[0].file == "Cargo.toml" and rows[0].line == 2 and ! rows[0].fixable
  assert rows[1].file == "scripts/build.sh" and rows[1].line == 1
  assert "duplicates owned producer acme/tool" in rows[1].message
  let producer = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/tool")? }?
  assert producer.is_empty()
}

test docker_fixer_plan_and_diagnostics_are_read_only [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let lock = "version=1\n[tools.rg]\nrepository='acme/tool'\ntag='v1'\nproduct='rg'\nversion='1'\n[tools.rg.assets.x86_64-unknown-linux-musl]\nname='rg-x'\nsize=1\nsha256='" + digest + "'\n[tools.rg.assets.aarch64-unknown-linux-musl]\nname='rg-a'\nsize=1\nsha256='" + digest + "'\n"
  write(root, "fleet/policy/tools-lock.toml", lock)
  write(
    root,
    "fleet/policy/owned-tools-image.toml",
    "version=1\nreference='oci.example/owned'\ndigest='sha256:" + digest + "'\ntools=['rg']\n[packages.apk]\nripgrep='rg'\n",
  )
  let before = "FROM alpine\nRUN apk add ripgrep curl\n"
  write(root, "repo/Dockerfile", before)
  let catalog = root / "fleet/catalog.toml"
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert rows.len() == 1 and rows[0].line == 2 and rows[0].fixable
  let changes = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.plan(root / "repo", "acme/consumer")? }?
  assert "Dockerfile" in changes and "COPY --from=oci.example/owned@sha256:" in changes.get("Dockerfile")?
  assert (root / "repo/Dockerfile").read_text()? == before
}

test exemptions_suppress_and_detect_stale_rules [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let file = root / "fleet/policy/owned-substitutes.toml"
  let original = file.read_text()?
  file.write_atomic(
    original + "\n[exempt.\"acme/consumer\".producers.\"acme/tool\"]\nreason='temporarily needed'\nreassess='after migration'\n",
  )
  write(root, "repo/scripts/build.sh", "apk add ripgrep\n")
  let catalog = root / "fleet/catalog.toml"
  let suppressed = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert suppressed.is_empty()
  write(root, "repo/scripts/build.sh", "echo safe\n")
  let stale = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert stale.len() == 1 and "stale exemption for producer acme/tool" in stale[0].message
}

test rejects_bad_policy_and_skips_symlinks [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  write(root, "outside", "apk add ripgrep\n")
  let link = root / "repo/Makefile"
  let target = root / "outside"
  let command = run.capture --text ln -s $target $link
  assert command.status.ok
  let catalog = root / "fleet/catalog.toml"
  let rows = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert rows.is_empty()
  write(root, "fleet/policy/owned-substitutes.toml", "not toml = [")
  let failed = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert failed.len() == 1 and failed[0].kind == "operational" and failed[0].file == "fleet/policy/owned-substitutes.toml"
  let plan = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.plan(root / "repo", "acme/consumer")? }?
  assert plan.is_empty()
}

proc git(root: Path, arguments: List[Str]) [process, error] {
  let run_result = run.capture --text git -C $root @arguments
  fail run_result.stderr unless run_result.status.ok
  Ok()
}

test workflow_plan_uses_fake_lock_and_preserves_checkout [fs, process, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let policy_path = root / "fleet/policy/owned-substitutes.toml"
  let source = policy_path.read_text()?
  policy_path.write_atomic(source.replace("label='Tool'", with: "label='Tool'\nactions=['astral-sh/setup-uv']"))
  let digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let tools = "version=1\n[tools.cpython]\nrepository='acme/tool'\ntag='v1'\nproduct='cpython'\nversion='3.15.1'\n[tools.cpython.assets.x86_64-unknown-linux-musl]\nname='cpython-x'\nsize=1\nsha256='" + digest + "'\n[tools.cpython.assets.aarch64-unknown-linux-musl]\nname='cpython-a'\nsize=1\nsha256='" + digest + "'\n"
  write(root, "fleet/policy/tools-lock.toml", tools)
  let sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  write(
    root,
    "fleet/policy/actions.toml",
    "[actions.\"laputa-systems/buildlib\"]\nchannel='v0'\nversion='v0.3.1'\nsha='" + sha + "'\n",
  )
  let before = "name: test\njobs:\n  test:\n    steps:\n      - uses: astral-sh/setup-uv@v10\n      - run: uv python install 3.15\n      - run: make test\n"
  write(root, "repo/.github/workflows/ci.yml", before)
  let repo = root / "repo"
  git(repo, ["init", "-q"])
  git(repo, ["add", "."])
  git(repo, ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
  let fake = "#!/bin/sh\nset -eu\nif [ \"$*\" = 'auth token' ]; then printf 'fixture-token\\n'; exit 0; fi\n[ \"$GH_TOKEN\" = 'fixture-token' ]\nif [ \"$FAKE_FAIL\" = yes ]; then exit 17; fi\nprintf '%s\\n' \"$*\" > \"$FAKE_LOG\"\ncat > .github/workflows/actions.lock <<'LOCK'\nversion: v0.0.3\ndependencies:\n  laputa-systems/buildlib@v0.3.1:\n    commit: sha1-" + sha + "\nworkflows:\n  .github/workflows/ci.yml: [laputa-systems/buildlib@v0.3.1]\nLOCK\n"
  write(root, "bin/gh", fake)
  let gh = root / "bin/gh"
  let mode = run.capture --text chmod 755 $gh
  assert mode.status.ok
  (root / "scratch").mkdir()
  let catalog = root / "fleet/catalog.toml"
  let overlay: Map[Str, Str] = {
    REPOMOD_CATALOG: f"{catalog}",
    PATH: f"{root / "bin"}:/usr/bin:/bin",
    TMPDIR: f"{root / "scratch"}",
    FAKE_LOG: f"{root / "fake.log"}",
    FAKE_FAIL: "no",
  }
  let found = env (overlay) { rule.check(repo, "acme/consumer")? }?
  assert found.len() == 2 and found[0].fixable and found[1].fixable
  let changes = env (overlay) { rule.plan(repo, "acme/consumer")? }?
  assert changes.len() == 3 and ".github/workflows/actions.lock" in changes and ".github/tools.lock.json" in changes
  assert "laputa-systems/buildlib/setup@v0.3.1" in changes.get(".github/workflows/ci.yml")?
  assert (repo / ".github/workflows/ci.yml").read_text()? == before
  assert ! (repo / ".github/workflows/actions.lock").exists()?
  assert (root / "scratch").glob("*")?.is_empty()
  let failed_overlay = overlay.set("FAKE_FAIL", "yes")
  let refused = env (failed_overlay) { rule.plan(repo, "acme/consumer") }?
  assert refused is Err(_)
  if let Err(problem) = refused { assert "exit status 17" in problem.message }
  assert (repo / ".github/workflows/ci.yml").read_text()? == before
  assert (root / "scratch").glob("*")?.is_empty()
}

test cargo_config_linker_and_compiler_boundaries [error] {
  let data = "[build]\nrustc-wrapper='/opt/ripgrep.exe'\n[target.x86_64]\nlinker='x86_64-linux-musl-gcc'\n"
  let items = rule.cargo_config_hits(data, policy())?
  assert items.len() == 2 and items[0].line == 2 and items[1].line == 4
  let source = "CC ?= gcc\nCXX := x86_64-linux-musl-g++-14\nHOSTCC=clang\nMYCC=gcc\ncmake -DCMAKE_C_COMPILER=gcc .\n"
  let rows = rule.file_hits("text", source, policy())?
  assert rows.len() == 3
  assert rows[0].line == 1 and rows[1].line == 2 and rows[2].line == 5
}

test filename_and_manifest_dot_boundaries [error] {
  assert rule.surface_kind(".github/workflows/CI.YAML") == "workflow"
  assert rule.surface_kind("crates/pkg/Cargo.toml") == "manifest:cargo"
  assert rule.surface_kind(".cargo/config.toml") == "cargo-config"
  assert rule.surface_kind("docs/Makefile") == "text"
  let found = rule.manifest_hits("manifest:pypi", "requirements.txt", "axb\na.b>=1\n", policy())
  assert found.len() == 1 and found[0].line == 2
}

test semantic_policy_diagnostics_are_reported_once [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  fixture(root)
  let file = root / "fleet/policy/owned-substitutes.toml"
  let before = file.read_text()?
  file.write_atomic(
    before + "\n[producers.\"foreign/tool\"]\nlabel='Other'\nactions=['example/tool']\n[exempt.\"acme/missing\".producers.\"missing/tool\"]\nreason='needed'\nreassess='later'\n",
  )
  let catalog = root / "fleet/catalog.toml"
  let first = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/consumer")? }?
  assert first.len() == 3
  assert "foreign/tool is not an owned-tools producer" in first[0].message
  assert "not an active catalog repository" in first[1].message
  assert "names unknown producer missing/tool" in first[2].message
  let second = env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(root / "repo", "acme/other")? }?
  assert second.is_empty()
}

test package_managers_and_lookalikes [error] {
  let source = "apt-get install -y ripgrep=1 curl\nbrew install ripgrep\ndnf install ripgrep\npacman -S --needed ripgrep\npacman -Q ripgrep\napk add ripgrep-extra\n# apk add ripgrep\n"
  let found = rule.file_hits("text", source, policy())?
  assert found.len() == 4
  assert [row.label for row in found] == [
    "package 'ripgrep' installed by apt",
    "package 'ripgrep' installed by brew",
    "package 'ripgrep' installed by dnf",
    "package 'ripgrep' installed by pacman",
  ]
  assert [row.line for row in found] == [1, 2, 3, 4]
}

test urls_and_install_lookalikes [error] {
  let source = "curl https://example.org/tool/release.zip\ncurl https://example.org/tool-evil/x\necho https://example.org/tool.git\nuv pip install ruff\nRUSTC_WRAPPER=ripgrep-extra\nMYCC=gcc\n"
  let found = rule.file_hits("text", source, policy())?
  assert found.len() == 3
  assert [row.line for row in found] == [1, 3, 4]
  assert found[2].label == "package 'ruff' installed by uv pip install"
}
