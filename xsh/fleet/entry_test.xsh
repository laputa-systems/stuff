##! The POSIX entry point fleet/fleet and its fleet/repomod name: runtime pin, cache checks, download, dispatch and
##! rollback. Each test copies the entry into a scratch checkout with its own pin, and puts stand-in
##! curl, uname and uv first on PATH, so no test touches the network or the real runtime cache.

type Ran = {code: Int, stdout: Str, stderr: Str}

## The harness context each test receives.
type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Rig = {root: Path, entry: Path, bin: Path, cache: Path, asset: Path, log: Path, digest: Str}

const none: Map[Str, Str] = {}
const pinned_url = "https://example.invalid/xsh-release-test"
const other_digest = "0000000000000000000000000000000000000000000000000000000000000000"

## A runtime that answers --startup and otherwise prints the catalog and its arguments.
const runtime_text = r"""
  #!/bin/sh
  [ "${1:-}" = --startup ] && exit 0
  printf 'catalog=%s\n' "$REPOMOD_CATALOG"
  for a in "$@"; do printf 'arg=%s\n' "$a"; done
  """

## The portable runtime answers --startup and says where it came from.
const portable_runtime_text = r"""
  #!/bin/sh
  [ "${1:-}" = --startup ] && exit 0
  echo portable-runtime
  for a in "$@"; do printf 'arg=%s\n' "$a"; done
  """

const linux_uname_text = r"""
  #!/bin/sh
  case "$1" in -s) echo Linux ;; -m) echo x86_64 ;; esac
  """

## Logs the URL, then writes FAKE_ASSET to --output, or fails when FAKE_CURL_FAIL is set. FAKE_CURL_DROP is a
## connection that drops once: curl gets past it only when it was told to retry every error.
const curl_text = r"""
  #!/bin/sh
  out=''
  drop=${FAKE_CURL_DROP:-}
  while [ "$#" -gt 1 ]; do
    case "$1" in --output) out=$2; shift ;; --retry-all-errors) drop='' ;; esac
    shift
  done
  printf '%s\n' "$1" >> "$FAKE_CURL_LOG"
  [ -z "${FAKE_CURL_FAIL:-}" ] || exit 22
  [ -z "$drop" ] || exit 18
  cat "$FAKE_ASSET" > "$out"
  """

const uname_text = r"""
  #!/bin/sh
  case "$1" in -s) echo Plan9 ;; -m) echo mips ;; esac
  """

const uv_text = r"""
  #!/bin/sh
  printf 'uv'
  for a in "$@"; do printf ' %s' "$a"; done
  printf '\n'
  """

const path_xsh_text = r"""
  #!/bin/sh
  echo path-xsh
  exit 9
  """

const tampered_text = r"""
  #!/bin/sh
  echo tampered
  """

pure pin_text(url: Str, size: Int, digest: Str) -> Str {
  let targets = ["aarch64-apple-darwin", "aarch64-linux-musl", "x86_64-linux-musl"]
  let tables = [f"[targets.{target}]\nurl = \"{url}\"\nsize = {size}\nsha256 = \"{digest}\"\n" for target in targets]
  "# test pin\nrevision = \"feedface\"\n\n" + tables.join("\n")
}

proc rig(ctx: Ctx, name: Str) -> Result[Rig] {
  let root = test.temp_dir(ctx, name:)?
  let checkout = ctx.file.parent().parent().parent()
  let entry = fp"{root}/fleet/fleet"
  entry.parent().mkdir()
  entry.write(fp"{checkout}/fleet/fleet".read_text()?, mode: 0o755)
  let linked = run.capture --text --timeout=60s ln -s fleet ${root}/fleet/repomod
  fail linked.stderr unless linked.status.ok
  fp"{root}/xsh/fleet".mkdir()
  let bin = fp"{root}/bin"
  bin.mkdir()
  fp"{bin}/curl".write(curl_text, mode: 0o755)
  let asset = fp"{root}/asset"
  asset.write(runtime_text, mode: 0o644)
  let digest = hash.sha256(asset.read_bytes()?).hex()
  write_pin(root, pinned_url, runtime_text.byte_len(), digest)
  Ok({root, entry, bin, cache: fp"{root}/cache", asset, log: fp"{root}/curl.log", digest})
}

proc write_pin(root: Path, url: Str, size: Int, digest: Str) {
  fp"{root}/fleet/xsh-runtime.toml".write(pin_text(url, size, digest))
  Ok()
}

proc run_entry(r: Rig, args: List[Str], extra: Map[Str, Str]) -> Result[Ran] {
  run_as(r, r.entry, args, extra)
}

## Run the entry by its fleet/repomod symlink, as `sh fleet/repomod` does.
proc run_repomod(r: Rig, args: List[Str], extra: Map[Str, Str]) -> Result[Ran] {
  run_as(r, fp"{r.root}/fleet/repomod", args, extra)
}

proc run_as(r: Rig, entry: Path, args: List[Str], extra: Map[Str, Str]) -> Result[Ran] {
  let path = e"PATH" ?? "/usr/bin:/bin"
  let overlay = {
    PATH: f"{r.bin}:{path}",
    REPOMOD_XSH_CACHE: f"{r.cache}",
    FAKE_ASSET: f"{r.asset}",
    FAKE_CURL_LOG: f"{r.log}",
  }
  env (overlay) {
    env (extra) {
      let ran = run.capture --text --timeout=60s sh ${entry} @args
      {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
    }?
  }?
}

proc downloads(r: Rig) -> Result[Int] {
  return Ok(0) unless r.log.exists()
  Ok(r.log.read_lines()?.len())
}

proc cached(r: Rig) -> Path {
  fp"{r.cache}/{r.digest}/xsh"
}

test cold_run_downloads_verifies_and_dispatches_every_argument { |ctx|
  let r = rig(ctx, "entry-cold")?
  let ran = run_entry(r, ["show", "--freshness", "offline", "--json"], none)?
  assert ran.code == 0, ran.stderr
  assert "downloading XSH release-feedface to " in ran.stderr, ran.stderr
  assert downloads(r)? == 1
  assert r.log.read_text()? == pinned_url + "\n"
  assert cached(r).read_text()? == runtime_text
  let lines = ran.stdout.lines()
  assert lines.len() == 6, ran.stdout
  assert lines[0].starts_with("catalog=/") and lines[0].ends_with("/fleet/catalog.toml"), lines[0]
  assert lines[1].starts_with("arg=/") and lines[1].ends_with("/xsh/fleet/cli.xsh"), lines[1]
  assert [lines[2], lines[3], lines[4], lines[5]] == ["arg=show", "arg=--freshness", "arg=offline", "arg=--json"]
}

test a_connection_that_drops_once_does_not_stop_the_first_run { |ctx|
  let r = rig(ctx, "entry-drop")?
  let ran = run_entry(r, ["validate"], {FAKE_CURL_DROP: "1"})?
  assert ran.code == 0, ran.stderr
  assert cached(r).read_text()? == runtime_text
}

test warm_run_uses_the_verified_cache_without_a_download { |ctx|
  let r = rig(ctx, "entry-warm")?
  let cold = run_entry(r, ["validate"], none)?
  assert cold.code == 0, cold.stderr
  let warm = run_entry(r, ["validate"], {FAKE_CURL_FAIL: "1"})?
  assert warm.code == 0, warm.stderr
  assert warm.stderr == "", warm.stderr
  assert warm.stdout == cold.stdout
  assert downloads(r)? == 1
}

test the_entry_runs_from_any_directory_and_ignores_xsh_on_path { |ctx|
  let r = rig(ctx, "entry-cwd")?
  fp"{r.bin}/xsh".write(path_xsh_text, mode: 0o755)
  let elsewhere = fp"{r.root}/elsewhere"
  elsewhere.mkdir()
  let ran = cd (elsewhere) { run_entry(r, ["brief"], none)? }?
  assert ran.code == 0, ran.stderr
  assert "path-xsh" not in ran.stdout
  assert ran.stdout.lines()[-1] == "arg=brief"
}

test a_cached_runtime_that_lost_its_mode_is_made_executable { |ctx|
  let r = rig(ctx, "entry-mode")?
  fp"{r.cache}/{r.digest}".mkdir()
  cached(r).write(runtime_text, mode: 0o644)
  let ran = run_entry(r, ["brief"], {FAKE_CURL_FAIL: "1"})?
  assert ran.code == 0, ran.stderr
  assert downloads(r)? == 0
}

test a_corrupt_cached_runtime_is_replaced { |ctx|
  let r = rig(ctx, "entry-corrupt")?
  fp"{r.cache}/{r.digest}".mkdir()
  cached(r).write(tampered_text, mode: 0o755)
  let ran = run_entry(r, ["brief"], none)?
  assert ran.code == 0, ran.stderr
  assert "replacing a corrupt or partial cached runtime" in ran.stderr, ran.stderr
  assert "tampered" not in ran.stdout
  assert cached(r).read_text()? == runtime_text
  assert downloads(r)? == 1
}

test a_mismatched_download_fails_without_rollback_and_leaves_nothing { |ctx|
  let r = rig(ctx, "entry-mismatch")?
  write_pin(r.root, pinned_url, runtime_text.byte_len(), other_digest)
  let ran = run_entry(r, ["validate"], none)?
  assert ran.code == 1
  assert ran.stdout == ""
  assert "does not match its pinned size and SHA-256" in ran.stderr, ran.stderr
  assert "roll back" not in ran.stderr, ran.stderr
  assert [entry for entry in fs.children(fp"{r.cache}/{other_digest}")?].is_empty()
}

test a_failed_download_of_an_xsh_only_command_offers_no_rollback { |ctx|
  let r = rig(ctx, "entry-offline")?
  let ran = run_entry(r, ["prs"], {FAKE_CURL_FAIL: "1"})?
  assert ran.code == 1
  assert "cannot get XSH release-feedface from " + pinned_url + ": the download failed" in ran.stderr, ran.stderr
  assert "roll back" not in ran.stderr, ran.stderr
  assert [entry for entry in fs.children(fp"{r.cache}/{r.digest}")?].is_empty()
}

test a_pin_that_is_not_https_is_refused { |ctx|
  let r = rig(ctx, "entry-http")?
  write_pin(r.root, "http://example.invalid/xsh", runtime_text.byte_len(), r.digest)
  let ran = run_entry(r, ["brief"], none)?
  assert ran.code == 1
  assert "is not HTTPS" in ran.stderr, ran.stderr
  assert downloads(r)? == 0
}

test a_writable_cache_directory_is_refused { |ctx|
  let r = rig(ctx, "entry-writable")?
  let directory = fp"{r.cache}/{r.digest}"
  directory.mkdir()
  directory.chmod(0o777)
  let ran = run_entry(r, ["brief"], none)?
  assert ran.code == 1
  assert "not writable by group or others" in ran.stderr, ran.stderr
  assert downloads(r)? == 0
}

test an_unsupported_host_names_the_platforms { |ctx|
  let r = rig(ctx, "entry-host")?
  fp"{r.bin}/uname".write(uname_text, mode: 0o755)
  let ran = run_entry(r, ["ready"], none)?
  assert ran.code == 1
  assert "no pinned XSH release for Plan9 mips (supported: Linux x86-64 and arm64, macOS arm64)" in ran.stderr, ran.stderr
  assert "roll back" not in ran.stderr, ran.stderr
  assert downloads(r)? == 0
}

test fleet_rejects_rollback_before_starting_uv { |ctx|
  let r = rig(ctx, "entry-python")?
  fp"{r.bin}/uv".write(uv_text, mode: 0o755)
  let ran = run_entry(r, ["brief", "--json"], {REPOMOD_FLEET_ENGINE: "python"})?
  assert ran.code == 1, ran.stderr
  assert ran.stdout == ""
  assert ran.stderr == "fleet: brief has no Python engine; unset REPOMOD_FLEET_ENGINE\n"
  assert downloads(r)? == 0
  let bad = run_entry(r, ["brief"], {REPOMOD_FLEET_ENGINE: "perl"})?
  assert bad.code == 2
  assert bad.stderr == "fleet: REPOMOD_FLEET_ENGINE must be xsh\n", bad.stderr
}

test the_repomod_name_dispatches_to_the_repomod_cli { |ctx|
  let r = rig(ctx, "entry-repomod")?
  let ran = run_repomod(r, ["rule", "list"], none)?
  assert ran.code == 0, ran.stderr
  let lines = ran.stdout.lines()
  assert lines.len() == 4, ran.stdout
  assert lines[0].starts_with("catalog=/") and lines[0].ends_with("/fleet/catalog.toml"), lines[0]
  assert lines[1].starts_with("arg=/") and lines[1].ends_with("/xsh/repomod/cli.xsh"), lines[1]
  assert [lines[2], lines[3]] == ["arg=rule", "arg=list"]
  let warm = run_repomod(r, ["rule", "list"], {FAKE_CURL_FAIL: "1", REPOMOD_FLEET_ENGINE: "python"})?
  assert warm.code == 0, warm.stderr
  assert warm.stdout == ran.stdout
  assert downloads(r)? == 1
}

test repomod_upgrades_preserves_arguments_and_uses_the_planner { |ctx|
  let r = rig(ctx, "entry-upgrades")?
  let ran = run_repomod(r, ["upgrades", "validate", "--manifest", "my fleet.toml", "--json"], none)?
  assert ran.code == 0, ran.stderr
  let lines = ran.stdout.lines()
  assert lines[1].ends_with("/xsh/upgrades/cli.xsh"), ran.stdout
  assert lines[2..] == ["arg=validate", "arg=--manifest", "arg=my fleet.toml", "arg=--json"]
  let warm = run_repomod(r, ["upgrades", "baseline", "--status", "status.json"], {FAKE_CURL_FAIL: "1"})?
  assert warm.code == 0, warm.stderr
  assert warm.stdout.lines()[2..] == ["arg=baseline", "arg=--status", "arg=status.json"]
  assert downloads(r)? == 1
}

test repomod_refuses_other_engines_before_download_or_dispatch { |ctx|
  let r = rig(ctx, "entry-repomod-python")?
  fp"{r.bin}/uv".write(uv_text, mode: 0o755)
  for command in ["lint", "fix", "release", "rule", "status", "sync", "upgrades", "deps diff", "deps why"] {
    for engine in ["python", "perl"] {
      let refused = run_repomod(r, command.split(" "), {REPOMOD_ENGINE: engine})?
      assert refused.code == 2 and refused.stdout == ""
      assert refused.stderr == "repomod: REPOMOD_ENGINE must be xsh\n", refused.stderr
    }
  }

  assert downloads(r)? == 0
}

test repomod_failures_offer_no_python_rollback { |ctx|
  let r = rig(ctx, "entry-repomod-rollback")?
  fp"{r.bin}/uname".write(uname_text, mode: 0o755)
  for command in ["lint", "fix", "release", "rule", "status", "sync", "upgrades", "deps diff", "deps why"] {
    let native = run_repomod(r, command.split(" "), none)?
    assert native.code == 1
    assert native.stderr.starts_with("repomod: no pinned XSH release for Plan9 mips"), native.stderr
    assert "roll back" not in native.stderr, native.stderr
  }
}

test xsht_requires_a_verified_runner_beside_the_pinned_interpreter { |ctx|
  let r = rig(ctx, "entry-xsht")?
  let entry = r.root / "fleet/xsht"
  entry.symlink(to: r.entry)
  let missing = run_as(r, entry, ["test"], none)?
  assert missing.code == 1 and "no pinned XSH release" in missing.stderr
  let pin = pin_text(pinned_url, runtime_text.byte_len(), r.digest)
  (r.root / "fleet/xsh-runtime.toml").write(
    pin + pin.split("\n\n", maxsplit: 1)[1].replace("[targets.", with: "[xsht."),
  )
  let cold = run_as(r, entry, ["test", "xsh/"], none)?
  assert cold.code == 0 and "arg=test\narg=xsh/" in cold.stdout
  assert downloads(r)? == 2
  let runner = r.cache / r.digest / "xsht"
  runner.write(tampered_text)
  let broken = run_as(r, entry, ["test"], {FAKE_CURL_FAIL: "1"})?
  assert broken.code == 1 and "the download failed" in broken.stderr
}

test a_pre_v3_host_runs_the_portable_pin { |ctx|
  let r = rig(ctx, "entry-portable")?
  fp"{r.bin}/uname".write(linux_uname_text, mode: 0o755)
  let cpuinfo = fp"{r.root}/cpuinfo"
  cpuinfo.write("flags : fpu sse sse2 ssse3 sse4_1 pni lahf_lm cx16\n")
  let portable_asset = fp"{r.root}/portable-asset"
  portable_asset.write(portable_runtime_text, mode: 0o644)
  let portable_digest = hash.sha256(portable_asset.read_bytes()?).hex()
  let portable_url = "https://example.invalid/xsh-portable-test"
  (r.root / "fleet/xsh-runtime.toml").write(f"""revision = "feedface"

[targets.x86_64-linux-musl]
url = "{pinned_url}"
size = {runtime_text.byte_len()}
sha256 = "{r.digest}"

[targets_portable.x86_64-linux-musl]
url = "{portable_url}"
size = {portable_runtime_text.byte_len()}
sha256 = "{portable_digest}"
""")
  let ran = run_entry(r, ["brief"], {FAKE_ASSET: f"{portable_asset}", SYNC_CPUINFO: f"{cpuinfo}"})?
  assert ran.code == 0, ran.stderr
  assert "portable-runtime" in ran.stdout, ran.stdout
  assert (r.log.read_text()?) == portable_url + "\n"
  assert downloads(r)? == 1
}

test a_pre_v3_host_without_a_portable_pin_is_refused { |ctx|
  let r = rig(ctx, "entry-portable-missing")?
  fp"{r.bin}/uname".write(linux_uname_text, mode: 0o755)
  let cpuinfo = fp"{r.root}/cpuinfo"
  cpuinfo.write("flags : fpu sse sse2 ssse3 sse4_1 pni lahf_lm cx16\n")
  let ran = run_entry(r, ["brief"], {SYNC_CPUINFO: f"{cpuinfo}"})?
  assert ran.code == 1
  assert "no pinned XSH release for x86_64-linux-musl" in ran.stderr, ran.stderr
  assert downloads(r)? == 0
}

type Asset = {url: Str, size: Int, sha256: Str}

type Pin = {revision: Str, targets: Map[Str, Asset], xsht: Map[Str, Asset], targets_portable: Map[Str, Asset], xsht_portable: Map[Str, Asset]}

test runtime_pins_match_ci_and_cover_supported_hosts [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let pin = toml.decode((root / "fleet/xsh-runtime.toml").read_text()?)?.require(Pin)?
  let ci = (root / "xsh/work-pilot/verify_linux.sh").read_text()?
  let release = f"release-{pin.revision}"
  assert f"\nci_pin={pin.revision}\n" in ci
  let tools: Map[Str, Map[Str, Asset]] = {xsh: pin.targets, xsht: pin.xsht}
  for {key: tool, value: assets} in tools {
    assert set.from(assets.keys()) == set.from(["aarch64-apple-darwin", "aarch64-linux-musl", "x86_64-linux-musl"])
    for {key: host, value: asset} in assets {
      assert asset.url == f"https://github.com/laputa-systems/xsh/releases/download/{release}/{tool}-{release}-{host}"
      assert asset.size > 0 and rx"^[0-9a-f]{64}$".matches(asset.sha256)
    }

    let digest = assets["aarch64-linux-musl"].sha256
    assert f"\nci_{tool}_sha256={digest}\n" in ci
  }
  let portable_tag = f"portable-{pin.revision}"
  let portable_tools: Map[Str, Map[Str, Asset]] = {xsh: pin.targets_portable, xsht: pin.xsht_portable}
  for {key: tool, value: assets} in portable_tools {
    assert set.from(assets.keys()) == set.from(["x86_64-linux-musl"])
    for {key: host, value: asset} in assets {
      assert asset.url == f"https://github.com/laputa-systems/xsh/releases/download/{portable_tag}/{tool}-{portable_tag}-{host}"
      assert asset.size > 0 and rx"^[0-9a-f]{64}$".matches(asset.sha256)
    }
  }
}

test warm_runs_reuse_the_recorded_verification_without_hashing { |ctx|
  let r = rig(ctx, "entry-stamp")?
  let real = process.which("sha256sum")?
  let hashes = fp"{r.root}/sha.log"
  fp"{r.bin}/sha256sum".write(f"#!/bin/sh\necho hashed >> '{hashes}'\nexec '{real}' \"$@\"\n", mode: 0o755)
  let cold = run_entry(r, ["brief"], none)?
  assert cold.code == 0, cold.stderr
  let after_cold = hashes.read_lines()?.len()
  assert after_cold >= 1
  let warm = run_entry(r, ["brief"], {FAKE_CURL_FAIL: "1"})?
  assert warm.code == 0, warm.stderr
  assert hashes.read_lines()?.len() == after_cold
}

test commands_that_verify_the_runtime_together_all_run { |ctx|
  let r = rig(ctx, "entry-together")?
  # Each command waits here for the other, so both have written what they are about to record.
  let real = process.which("mv")?
  fp"{r.bin}/mv".write(
    f"""
    #!/bin/sh
    waiting() {{ set -- '{r.root}'/recording.*; [ "$#" -lt 2 ]; }}
    case "$*" in
      *.verified)
        : > '{r.root}/recording.'"$$"
        tries=0
        while waiting && [ "$tries" -lt 200 ]; do sleep 0.05; tries=$((tries + 1)); done
        ;;
    esac
    exec '{real}' "$@"
    """,
    mode: 0o755,
  )
  let both = fp"{r.root}/both"
  both.write(
    f"""
    first=0 second=0
    sh '{r.entry}' "$@" & one=$!
    sh '{r.entry}' "$@" & two=$!
    wait "$one" || first=$?
    wait "$two" || second=$?
    echo "codes=$first,$second"
    """,
  )
  let ran = run_as(r, both, ["brief"], none)?
  assert "codes=0,0" in ran.stdout, ran.stderr
  assert [line for line in ran.stdout.lines() if line == "arg=brief"].len() == 2, ran.stdout
  let warm = run_entry(r, ["brief"], {FAKE_CURL_FAIL: "1"})?
  assert warm.code == 0, warm.stderr
  let left = [entry.name for entry in fs.children(cached(r).parent())? if entry.name not in ["xsh", "xsh.verified"]]
  assert left == [], left.join(" ")
}

test a_runtime_changed_after_its_verification_is_replaced { |ctx|
  let r = rig(ctx, "entry-stamp-tamper")?
  let cold = run_entry(r, ["brief"], none)?
  assert cold.code == 0, cold.stderr
  cached(r).write(tampered_text, mode: 0o755)
  let ran = run_entry(r, ["brief"], none)?
  assert ran.code == 0, ran.stderr
  assert "replacing a corrupt or partial cached runtime" in ran.stderr, ran.stderr
  assert "tampered" not in ran.stdout
  assert cached(r).read_text()? == runtime_text
  assert downloads(r)? == 2
}

test repomod_help_reads_only_the_reference { |ctx|
  let r = rig(ctx, "entry-help")?
  for args in [[], ["-h"], ["--help"]] {
    let ran = run_repomod(r, args, none)?
    assert ran.code == 0, ran.stderr
    let lines = ran.stdout.lines()
    assert lines.len() == 2, ran.stdout
    assert lines[1].starts_with("arg=/") and lines[1].ends_with("/xsh/repomod/help.xsh"), lines[1]
  }

  let sub = run_repomod(r, ["gc", "--help"], none)?
  assert sub.stdout.lines()[1].ends_with("/xsh/repomod/cli.xsh"), sub.stdout
}
