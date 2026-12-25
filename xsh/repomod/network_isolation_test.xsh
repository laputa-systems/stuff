##! Test network isolation workflow inspection.

use finding
use network_isolation

proc write(root: Path, relative: Str, source: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(source)
  Ok()
}

proc workflow(root: Path, steps: Str) {
  write(
    root,
    ".github/workflows/ci.yml",
    "on: pull_request\njobs:\n  test:\n    runs-on: ubuntu-26.04\n    steps:\n      - uses: actions/checkout@pin\n" + steps,
  )
  Ok()
}

test unisolated_make_and_denial_wrappers [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test\n")
  write(root, "Makefile", "test:\n\tcargo test --locked\n")
  let rows = network_isolation.check(root, "owner/repo", ["tool", "rust"])?
  assert rows.len() == 1 and rows[0].severity == "warning"
  assert "Makefile runs 'cargo test --locked'" in rows[0].message
  for recipe in [
    "unshare -rn cargo test --locked",
    "unshare --user --map-root-user --net cargo test --locked",
    "unshare -U --propagation private -n cargo test --locked",
    "sudo unshare -n sudo -u runner cargo test --locked",
    "docker run --rm --network none -v $(CURDIR):/src image cargo test --locked",
    "$(DOCKER) run --rm --network=none image cargo test --locked",
    "podman run --rm --net none image cargo test --locked",
    "sandbox-exec -n no-network cargo test --locked",
    "sandbox-exec -p '(version 1)(allow default)(deny network*)' cargo test --locked",
    "bwrap --unshare-all --ro-bind / / cargo test --locked",
  ] {
    write(root, "Makefile", "DOCKER ?= docker\n\ntest:\n\t" + recipe + "\n")
    assert network_isolation.check(root, "owner/repo", [])?.is_empty()
  }
}

test wrappers_without_denial_are_reported [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test\n")
  for recipe in [
    "unshare -Ur cargo test",
    "docker run --rm image cargo test",
    "docker run --rm --network host image cargo test",
    "docker exec builder cargo test",
    "sandbox-exec -p '(version 1)(allow default)' cargo test",
    "sandbox-exec -p '(version 1)(deny network-outbound (literal \"/var/run/docker.sock\"))' cargo test",
    "bwrap --unshare-all --share-net cargo test",
  ] {
    write(root, "Makefile", "test:\n\t" + recipe + "\n")
    let rows = network_isolation.check(root, "owner/repo", [])?
    assert rows.len() == 1
    assert "Makefile runs '" in rows[0].message
  }
}

test direct_and_workflow_denied_runners [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(
    root,
    "      - run: cargo build --release\n      - run: |\n          cd crates/app\n          cargo nextest run --locked\n",
  )
  let rows = network_isolation.check(root, "owner/repo", [])?
  assert rows.len() == 1
  assert ".github/workflows/ci.yml runs 'cargo nextest run --locked'" in rows[0].message
  workflow(root, "      - run: unshare -rn make test\n")
  write(root, "Makefile", "test:\n\tcargo test --offline\n")
  assert network_isolation.check(root, "owner/repo", [])?.is_empty()
}

test prerequisites_and_recursive_make [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test-ci\n")
  write(
    root,
    "Makefile",
    "test-ci: fixtures\n\t@echo testing\n\t$(MAKE) unit\n\nunit:\n\tunshare -rn cargo test --offline\n\nfixtures:\n\tpnpm install --frozen-lockfile\n\nlint:\n\tcargo clippy\n",
  )
  let rows = network_isolation.check(root, "owner/repo", [])?
  assert rows.len() == 1
  assert "Makefile runs 'pnpm install --frozen-lockfile'" in rows[0].message
  assert ! ("more" in rows[0].message)
}

test conditional_and_missing_recipes [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test\n")
  let isolated = "test:\nifeq ($(shell uname -s),Darwin)\n\tsandbox-exec -n no-network cargo test\nelse\n\tunshare -rn cargo test\nendif\n"
  write(root, "Makefile", isolated)
  assert network_isolation.check(root, "owner/repo", [])?.is_empty()
  write(root, "Makefile", isolated.replace("\tunshare -rn cargo test", with: "\tcargo test"))
  let rows = network_isolation.check(root, "owner/repo", [])?
  assert rows.len() == 1 and "Makefile runs 'cargo test'" in rows[0].message
  write(root, "Makefile", "include tests.mk\n\nlint:\n\tcargo clippy\n")
  let missing = network_isolation.check(root, "owner/repo", [])?
  assert missing.len() == 1 and "make test (no readable recipe)" in missing[0].message
}

test wrapper_arguments_and_confinement [fs, env, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let root = base / "repo"
  root.mkdir()
  workflow(root, "      - run: make test\n")
  write(root, "Makefile", "test:\n\tsh scripts/with-env.sh cargo test\n")
  write(root, "scripts/with-env.sh", "#!/bin/sh\nexport RUST_BACKTRACE=1\nexec \"$@\"\n")
  let rows = network_isolation.check(root, "owner/repo", [])?
  assert rows.len() == 1 and "Makefile runs 'cargo test'" in rows[0].message
  let outside = base / "outside"
  outside.mkdir()
  write(outside, "offline.sh", "#!/bin/sh\nexec unshare -rn \"$@\"\n")
  (root / "scripts/with-env.sh").unlink()
  (root / "scripts").remove_dir()
  let link = root / "scripts"
  let _ = run.text ln -s $outside $link
  write(root, "Makefile", "test:\n\tsh scripts/offline.sh cargo test\n")
  let refused = network_isolation.check(root, "owner/repo", [])?
  assert refused.len() == 1 and "Makefile runs 'sh scripts/offline.sh cargo test'" in refused[0].message
}

test step_working_directory_selects_makefile [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test\n        working-directory: agent\n")
  write(root, "Makefile", "test:\n\tunshare -rn cargo test\n")
  write(root, "agent/Makefile", "test:\n\tgo test ./...\n")
  let rows = network_isolation.check(root, "owner/repo", [])?
  assert rows.len() == 1 and "agent/Makefile runs 'go test ./...'" in rows[0].message
}

test offline_wrapper_with_case_and_heredoc [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: make test\n")
  write(root, "Makefile", "test:\n\tcd app && ../scripts/offline-run.sh node --test test/*.ts\n")
  let script = r"""
    #!/bin/sh
    set -eu
    die() { echo "$*" >&2; exit 2; }
    [ "$#" -gt 0 ] || die 'usage: offline-run.sh <command>'
    cat >&2 <<'EOF'
    network denied for:
    curl https://example.invalid
    EOF
    profile='(version 1)
    (allow default)
    (deny network-outbound)
    (allow network-outbound (remote ip "localhost:*"))'
    case "$(uname -s)" in
      Darwin) exec sandbox-exec -p "$profile" "$@" ;;
      Linux|FreeBSD) exec unshare --user --map-root-user --net \
        sh -c 'ip link set lo up; exec "$@"' x "$@" ;;
      *) die "no network sandbox on $(uname -s)" ;;
    esac
    """
  write(root, "scripts/offline-run.sh", script)
  assert network_isolation.check(root, "owner/repo", [])?.is_empty()
}

test stuff_tests_have_no_network_except_the_ecosystem_smoke [fs, env, error] { |ctx|
  let root = ctx.core_dir.parent()
  let exempt = env ({REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}"}) { network_isolation.check(root, "laputa-systems/stuff", [])? }?
  assert exempt == []
  let bare = env ({REPOMOD_CATALOG: f"{fs.tempdir()?.host_path()? / "catalog.toml"}"}) { network_isolation.check(root, "laputa-systems/stuff", [])? }?
  assert bare.len() == 1 and "job 'ecosystem-smoke'" in bare[0].message
}

const exempt_test_job = r"""
version = 1
[[exempt]]
repository = "Owner/Repo"
file = ".github/workflows/ci.yml"
job = "test"
reason = "It installs from the upstream registry."
"""

proc check_with_policy(root: Path, policy: Str) [fs, env, error] -> Result[List[finding.Finding], Error] {
  write(root, "fleet/policy/network-isolation.toml", policy)
  env ({REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}"}) { network_isolation.check(root, "owner/repo", [])? }
}

test an_exemption_covers_only_its_own_job [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: cargo test\n  other:\n    steps:\n      - run: cargo test\n")
  let rows = check_with_policy(root, exempt_test_job)?
  assert rows.len() == 1 and "job 'other' runs tests with network access" in rows[0].message
  let elsewhere = check_with_policy(root, exempt_test_job.replace("Owner/Repo", with: "owner/else"))?
  assert elsewhere.len() == 2
}

test an_exemption_is_refused_once_its_job_is_isolated [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: unshare -rn cargo test\n")
  let rows = check_with_policy(root, exempt_test_job)?
  assert rows.len() == 1 and rows[0].severity == "error" and rows[0].file == "fleet/policy/network-isolation.toml"
  assert "job 'test' in .github/workflows/ci.yml runs no test with network access" in rows[0].message
}

test an_exemption_is_refused_once_its_job_is_gone [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: cargo test\n")
  for policy in [
    exempt_test_job.replace("\"test\"", with: "\"gone\""),
    exempt_test_job.replace("ci.yml", with: "gone.yml"),
  ] {
    let rows = check_with_policy(root, policy)?
    assert rows.len() == 2
    assert "job 'test' runs tests with network access" in rows[0].message
    assert rows[1].severity == "error" and "does not exist" in rows[1].message
  }
}

test an_exemption_needs_a_reason_and_a_job [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: cargo test\n")
  let reason = "reason = \"It installs from the upstream registry.\""
  for policy in [
    exempt_test_job.replace(reason, with: ""),
    exempt_test_job.replace(reason, with: "reason = \" \""),
    exempt_test_job.replace("job = \"test\"", with: ""),
    exempt_test_job.replace("version = 1", with: "version = 2"),
    exempt_test_job + exempt_test_job.replace("version = 1", with: ""),
  ] {
    let rows = check_with_policy(root, policy)?
    assert [row.kind for row in rows] == ["operational"]
    assert rows[0].file == "fleet/policy/network-isolation.toml"
  }
}

test null_shell_and_multiple_recipe_commands [fs, env, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  workflow(root, "      - run: cargo test\n        shell: null\n")
  assert network_isolation.check(root, "owner/repo", [])?.is_empty()
  workflow(root, "      - run: make test\n")
  write(root, "Makefile", "test:\n\tmkdir -p out; docker run --network none image cargo test; rm -rf out\n")
  assert network_isolation.check(root, "owner/repo", [])?.is_empty()
}
