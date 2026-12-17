##! Offline selection and Buildlib cache fixtures.
use devtools
use tool_cache

test proves_paths_versions_and_receipts [fs, process, error] {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let directory = root / "locked bin"
  directory.mkdir()
  let executable = directory / "python3"
  executable.write_atomic("#!/bin/sh\nprintf 'Python 3.15.1\\n'\n")
  executable.chmod(0o755)
  let item = devtools.Installed(tool: "cpython", tag: "release-abc", version: "3.15.1", directory:, programs: ["python3"])
  let selected = devtools.prove([item], f"{directory}")?
  assert selected.tools.get("cpython")?.programs.get("python3")? == f"{executable}"
  (root / "alias").symlink(to: directory)?
  assert devtools.prove([item], f"{root / "alias"}")? == selected
  let text = devtools.render(selected)?
  assert "\n  \"schema\": 1,\n" in text
  let expected_text = f"{{\n  \"schema\": 1,\n  \"tools\": {{\n    \"cpython\": {{\n      \"programs\": {{\n        \"python3\": \"{executable}\"\n      }},\n      \"tag\": \"release-abc\",\n      \"version\": \"3.15.1\"\n    }}\n  }}\n}}\n"
  assert text == expected_text
  let decoded = json.decode(text)?
  devtools.check_receipt(decoded, selected)?
  let wrong = json.decode("{\"schema\":1,\"tools\":{\"cpython\":{\"tag\":\"old\",\"version\":\"3.15.1\",\"programs\":{\"python3\":\"/missing\"}}}}")?
  let result = devtools.check_receipt(wrong, selected)
  if let Err(problem) = result { assert "records tag 'old'" in problem.message and "records python3 at /missing" in problem.message } else { fail "bad receipt accepted" }
  assert devtools.check_receipt(json.decode("{\"schema\":2,\"tools\":{}}")?, selected) is Err(_)
  assert devtools.shell_lines([directory, root / "c"]) == f"export PATH='{directory}:{root / "c"}':\"$PATH\"\nexport UV_PYTHON_DOWNLOADS=never\nexport UV_PYTHON_PREFERENCE=only-system\n"
  (root / "other").mkdir()
  (root / "other/python3").write_atomic("#!/bin/sh\necho 'Python 3.15.1'\n")
  (root / "other/python3").chmod(0o755)
  let shadowed = devtools.prove([item], f"{root / "other"}:{directory}")
  if let Err(problem) = shadowed { assert "resolves to" in problem.message } else { fail "shadow accepted" }
  assert devtools.prove([item], f"{root / "missing"}") is Err(_)
  for version in ["3.15.10", "3.15.0", "13.15.1"] {
    executable.write_atomic(f"#!/bin/sh\necho Python {version}\n")
    executable.chmod(0o755)
    assert devtools.prove([item], f"{directory}") is Err(_)
  }
}

test uses_pinned_buildlib_cache_without_network { |ctx|
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let lock = root / "tools.lock.json"
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let source = "{\"schema\":1,\"tools\":{\"cpython\":{\"repository\":\"laputa-systems/python-build\",\"product\":\"cpython\",\"tag\":\"release-test\",\"version\":\"3.15.1\",\"assets\":{\"x86_64-unknown-linux-musl\":{\"name\":\"cpython-3.15.1-x86_64-unknown-linux-musl.tar.xz\",\"size\":1,\"sha256\":\"" + sha + "\"}}}}}"
  lock.write_atomic(source)
  let cache = root / "cache"
  let directory = cache / "cpython" / sha / "bin"
  directory.mkdir(parents: true)
  (directory / "python3").write_atomic("#!/bin/sh\necho 'Python 3.15.1'\n")
  (directory / "python3").chmod(0o755)
  let found = devtools.select(lock, [], cache, true, "/usr/bin")?
  assert found.directories == [directory]
  assert found.receipt.tools.get("cpython")?.version == "3.15.1"
  let checked = devtools.select(lock, ["cpython"], cache, false, f"{directory}")?
  assert checked.receipt == found.receipt
  assert devtools.select(lock, ["cpython"], root / "absent", false, "") is Err(_)
  let entry = ctx.file.parent() / "devtools_cli.xsh"
  let receipt = root / "receipt.json"
  let program_path = f"{directory}:/usr/bin:/bin"
  let cli_result = run.capture --text PATH=$program_path ${ctx.xsh_bin} $entry prove cpython --lock $lock --cache $cache --receipt $receipt
  assert cli_result.status.ok
  assert json.decode(cli_result.stdout)? == json.decode(receipt.read_text()?)?
  let replay = run.capture --text PATH=$program_path ${ctx.xsh_bin} $entry prove cpython --lock $lock --cache $cache --buildlib-receipt $receipt
  assert replay.status.ok and "records the same selection" in replay.stderr
  let install_result = run.capture --text ${ctx.xsh_bin} $entry install --lock $lock --cache $cache --receipt $receipt
  assert install_result.status.ok and "export PATH=" in install_result.stdout
  assert json.decode(receipt.read_text()?)? == json.decode(cli_result.stdout)?
  let invalid = run.capture --text ${ctx.xsh_bin} $entry prove
  assert invalid.status.exit_code()? == 2

}

proc fixture_fetch(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  let source = fp"{e"DEVTOOLS_ARCHIVE"?}"
  source.copy(to: dest)?
  Ok(())
}

test cold_install_verifies_fixture_archive {
  let tmp = fs.tempdir()?
  defer { tmp.close() }
  let root = tmp.host_path()?
  let source = root / "tree"
  (source / "cpython/bin").mkdir(parents: true)
  (source / "cpython/bin/python3").write_atomic("#!/bin/sh\necho Python 3.15.1\n")
  (source / "cpython/bin/python3").chmod(0o755)
  let archive_file = root / "asset.tar.xz"
  let command = run.capture --text tar -C $source -cJf $archive_file cpython
  assert command.status.ok
  let digest = hash.digest_file(archive_file, "sha256")?.hex()
  let size = fs.stat(archive_file)?.size
  let lock = root / "tools.lock.json"
  let serialized = f"{{\"schema\":1,\"tools\":{{\"cpython\":{{\"repository\":\"laputa-systems/python-build\",\"product\":\"cpython\",\"tag\":\"release-test\",\"version\":\"3.15.1\",\"assets\":{{\"x86_64-unknown-linux-musl\":{{\"name\":\"cpython-3.15.1-x86_64-unknown-linux-musl.tar.xz\",\"size\":{size},\"sha256\":\"{digest}\"}}}}}}}}}}"
  lock.write_atomic(serialized)
  env ({DEVTOOLS_ARCHIVE: f"{archive_file}"}) {
    let installed = devtools.select(lock, ["cpython"], root / "cache", true, "/usr/bin", fixture_fetch)?
    assert installed.receipt.tools.get("cpython")?.version == "3.15.1"
    assert (installed.directories[0] / "python3").is_file()?
    let bad = serialized.replace(digest, with: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    lock.write_atomic(bad)
    assert devtools.select(lock, ["cpython"], root / "bad-cache", true, "/usr/bin", fixture_fetch) is Err(_)
    assert !(root / "bad-cache/cpython/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").exists()?
  }?
}


test selects_host_tools_and_folds_engine {
  let entries: Map[Str, Any] = {cpython: {assets: {host: {}}}, kache: {assets: {host: {}}}, "kache-engine": {assets: {host: {}}}, llvm: {assets: {other: {}}}}
  assert devtools.default_tools(["cpython", "kache", "kache-engine", "llvm"], entries, "host") == ["cpython", "kache"]
  assert devtools.default_tools(["kache-engine"], entries, "host") == ["kache-engine"]
}
