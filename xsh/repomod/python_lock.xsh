##! Refresh Python lock text inside a disposable copy of a checkout.

const ignored = [".git", ".work", ".venv", ".pytest_cache", ".ruff_cache", "__pycache__", "node_modules", "target"]

## Copy lock inputs without carrying absolute or escaping links into a writable scratch project.
export proc copy_project(source: Path, dest: Path, base: Path, excluded: List[Str]) [fs, error] -> Result[Unit, Error] {
  dest.mkdir()
  for child in fs.children(source)? {
    let input = child.path
    let name = input.name()
    continue when name in excluded
    let output = dest / name
    if input.is_symlink() {
      let link = input.readlink()?
      fail f"cannot safely copy symlink {input}: absolute target" when f"{link}".starts_with("/")
      if ".." in f"{link}".split("/") {
        guard let resolved = input.resolve() else { fail f"cannot safely copy symlink {input}: unresolved target" }
        fail f"cannot safely copy symlink {input}: target escapes checkout" unless resolved == base or f"{resolved}".starts_with(
          f"{base}/",
        )
      }

      output.symlink(to: link)
    } else if input.is_dir() {
      copy_project(input, output, base, excluded)
    } else {
      fail f"cannot copy non-regular file {input}" unless fs.stat(input, follow_symlinks: false)?.kind == "file"
      input.copy(to: output)
      output.chmod(fs.stat(input, follow_symlinks: false)?.mode % 4096)
    }
  }

  dest.chmod(fs.stat(source, follow_symlinks: false)?.mode % 4096)
  Ok(())
}

# Match subprocess text decoding with UTF-8 replacement on invalid bytes.
pure lossy(input: Bytes) -> Str {
  var output = ""
  var i = 0
  while i < input.len() {
    let first = input.byte_at(i) ?? 0
    var length = 1
    if first >= 194 and first <= 223 { length = 2 }
    if first >= 224 and first <= 239 { length = 3 }
    if first >= 240 and first <= 244 { length = 4 }
    if first < 128 {
      output += input[i..i + 1].utf8() ?? ""
      i += 1
      continue
    }

    if length == 1 {
      output += "�"
      i += 1
      continue
    }

    var used = 1
    while used < length and i + used < input.len() {
      let next = input.byte_at(i + used) ?? 0
      var valid = next >= 128 and next <= 191
      if used == 1 and first == 224 and next < 160 { valid = false }
      if used == 1 and first == 237 and next > 159 { valid = false }
      if used == 1 and first == 240 and next < 144 { valid = false }
      if used == 1 and first == 244 and next > 143 { valid = false }
      break unless valid
      used += 1
    }

    if used == length { output += input[i..i + length].utf8() ?? "�" } else { output += "�" }
    i += used
  }

  output.replace("\r\n", with: "\n").replace("\r", with: "\n")
}

proc prepare_directory(directory: Path, temporary_root: Path) [fs, error] {
  guard let _ = directory.mkdir() else { |problem|
    fail f"cannot create Python standards scratch path {temporary_root}: {problem.message}"
  }
  fail f"temporary path is not a regular directory: {directory}" when (directory.is_symlink() ?? false) or ! (directory.is_dir() ?? false)
  Ok(())
}

proc cleanup(temporary: FsRoot, work: Path) {
  temporary.close()
  fail f"could not remove Python standards scratch directory {work}" when work.exists() ?? true
  Ok()
}

## Return refreshed lock text after running uv in a disposable checkout copy.
export proc refresh(root: Path, pyproject: Str, python_version: Str?) [fs, process, env, error] -> Result[Str, Error] {
  let work_root = root / ".work"
  let temporary_root = work_root / "tmp"
  for directory in [work_root, temporary_root] {
    fail f"temporary path is a symlink: {directory}" when directory.is_symlink() ?? false
  }

  prepare_directory(work_root, temporary_root)
  prepare_directory(temporary_root, temporary_root)
  guard let uv = process.which("uv") else { fail "uv is required to refresh the Python lockfile" }
  let temporary = fs.tempdir_in(temporary_root)?
  let work = temporary.host_path()?
  defer { cleanup(temporary, work) }
  let project = work / "project"
  fail "pyproject.toml is a symlink and is not followed" when (root / "pyproject.toml").is_symlink() ?? false
  fail ".python-version is a symlink and is not followed" when python_version != null and ((root / ".python-version").is_symlink() ?? false)
  copy_project(root, project, root.resolve()?, ignored)
  let target = project / "pyproject.toml"
  fail "pyproject.toml is a symlink and is not followed" when target.is_symlink() ?? false
  target.write(pyproject)
  if let version = python_version {
    let version_file = project / ".python-version"
    fail ".python-version is a symlink and is not followed" when version_file.is_symlink() ?? false
    version_file.write(version)
  }

  let cache = work / "cache"
  cache.mkdir()
  let attempt = cd (project) {
    env ({TMPDIR: f"{temporary_root}", UV_CACHE_DIR: f"{cache}"}) {
      try run.capture --bytes --timeout=180s $uv lock --upgrade-package uv --upgrade-package ruff --upgrade-package ty
    }?
  }?
  guard let result = attempt else { |problem|
    fail "uv lock timed out while refreshing Python standards" when problem is Timeout
    fail f"cannot run uv lock: {problem.message}"
  }
  if ! result.status.ok {
    let stderr = lossy(result.stderr).trim()
    let stdout = lossy(result.stdout).trim()
    let status = if result.status.signaled() { 0 - result.status.signal_number()? } else { result.status.exit_code()? }
    let detail = if stderr != "" { stderr } else if stdout != "" { stdout } else { f"exited with status {status}" }
    fail f"uv lock failed while refreshing Python standards: {detail}"
  }

  let lock = project / "uv.lock"
  fail "uv lock did not produce a regular uv.lock file" when (lock.is_symlink() ?? false) or ! (lock.is_file() ?? false)
  guard let contents = lock.read_text() else { |problem| fail f"cannot read refreshed uv.lock: {problem.message}" }
  Ok(contents.replace("\r\n", with: "\n").replace("\r", with: "\n"))
}
