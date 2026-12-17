##! Produce registry configuration edits and isolated lockfile refreshes.

use diagnostic
use finding
use fleet.intent
use registry_packages
use registry_report

type Object = Map[Str, Any]
pure normalized(value: Str) -> Str { value.replace("\r\n", with: "\n").replace("\r", with: "\n") }
pure object(value: Any) -> Object { value.require(Object) ?? {} }
pure field(value: Object, key: Str) -> Any { intent.field(value, key) }
proc cargo(text: Str, policy: registry_report.Policy) -> Result[Str] {
  let document = toml.decode(text)?.require(Object)?
  fail f".cargo/config.toml already defines [source]; point crates-io at {policy.cargo_source} by hand" when "source" in document
  let block = f"[source.crates-io]\nreplace-with = \"stuff\"\n\n[source.stuff]\nregistry = \"{policy.cargo_source}\"\n"
  if text.trim() == "" { Ok(block) } else { Ok(rx"(?u)\s+$".replace(text, with: "") + "\n\n" + block) }
}
proc npm(path: Str, text: Str, policy: registry_report.Policy) -> Result[Str] {
  for entry in registry_packages.npm_entries(text) {
    fail f"{path} sets {entry.key}={entry.value}; replace it with registry={policy.npm_registry}" when entry.key == "registry" or entry.key.ends_with(":registry")
  }
  Ok(text + (if text == "" or text.ends_with("\n") { "" } else { "\n" }) + f"registry={policy.npm_registry}\n")
}
proc python(path: Str, text: Str, policy: registry_report.Policy) -> Result[Str] {
  let doc = toml.decode(text)?.require(Object)?
  let uv = object(field(object(field(doc, "tool")), "uv"))
  fail f"{path} already defines tool.uv.index; make the stuff index default by hand" when "index" in uv
  var updated = rx"\n+$".replace(text, with: "") + "\n"
  if "environments" not in uv {
    let line = "environments = [\"sys_platform == 'darwin'\", \"sys_platform == 'linux'\"]\n"
    let header = rx"(?m)^\[tool\.uv\][ \t]*\n"
    let matches = header.find(updated)
    if matches.is_empty() { updated += "\n[tool.uv]\n" + line } else {
      let found = matches[0]
      let index = bytes.from_text(updated)[..found.end].utf8()?.count_chars()
      let prefix = updated[..index]
      updated = prefix + line + updated[index..]
    }
  }
  updated += f"\n[[tool.uv.index]]\nurl = \"{policy.python_index}\"\ndefault = true\n"
  let checked = toml.decode(updated)?.require(Object)?
  let index = field(object(field(object(field(checked, "tool")), "uv")), "index")
  fail f"{path} could not be edited safely; add the stuff index by hand" unless index == [{url: policy.python_index, default: true}]
  Ok(updated)
}
proc copy_project(source: Path, dest: Path) -> Result[Unit] {
  dest.mkdir()?
  for child in fs.children(source)? {
    let input = child.path
    let name = input.name()
    continue when name in [".git", ".venv", ".work", "node_modules", "target"]
    fail f"cannot safely relock a project containing a symlink: {input}" when input.is_symlink()?
    let output = dest / name
    if input.is_dir()? { copy_project(input, output)? } else {
      fail f"cannot copy non-regular file {input}" unless fs.stat(input, follow_symlinks: false)?.kind == "file"
      input.copy(to: output)?
      output.chmod(fs.stat(input, follow_symlinks: false)?.mode % 4096)?
    }
  }
  dest.chmod(fs.stat(source, follow_symlinks: false)?.mode % 4096)?
  Ok(())
}
proc safe(base: Path, relative: Str) -> Result[Path] {
  fail f"unsafe relock path {relative}" when relative.starts_with("/") or ".." in relative.split("/")
  var current = base
  for part in relative.split("/") {
    continue when part in ["", "."]
    current = current / part
    fail f"symlink in relock path: {current}" when current.is_symlink() ?? false
  }
  Ok(current)
}
proc relock(root: Path, directories: List[Str], edits: Map[Str, Str]) [fs,process,env,error] -> Result[Map[Str, Str], Error] {
  guard let uv = process.which("uv") else { fail "uv is required to relock uv.lock and was not found" }
  let temporary = fs.tempdir()?
  let work = temporary.host_path()?
  defer { temporary.close() }
  let project = work / "project"
  fail f"cannot safely relock a symlinked project: {root}" when root.is_symlink() ?? false
  copy_project(root, project)?
  for entry in edits {
    let target = safe(project, entry.key)?
    target.parent().mkdir(parents: true)?
    target.write(entry.value)?
  }
  let cache = work / "cache"
  cache.mkdir()?
  var result = edits
  for directory in directories {
    let cwd = safe(project, directory)?
    let attempt = cd (cwd) { env ({UV_CACHE_DIR: f"{cache}"}) { try run.capture --bytes --timeout=600s $uv lock }? }?
    guard let output = attempt else { |problem| fail f"cannot run uv lock in {directory}: {problem.message}" }
    if ! output.status.ok {
      let stderr = diagnostic.lossy(output.stderr).replace("\r\n", with: "\n").replace("\r", with: "\n").trim()
      let stdout = diagnostic.lossy(output.stdout).replace("\r\n", with: "\n").replace("\r", with: "\n").trim()
      let detail = if stderr != "" { stderr } else { stdout }
      fail f"uv lock failed in {directory}: {detail}"
    }
    let relative = if directory == "." { "uv.lock" } else { directory + "/uv.lock" }
    let lock = safe(project, relative)?
    fail f"uv lock did not produce a regular file: {relative}" unless lock.is_file() ?? false
    result = result.set(relative, normalized(lock.read_text()?))
  }
  Ok(result)
}

## Return file edits for fixable findings, optionally refreshing uv lockfiles in scratch.
export proc plan(root: Path, findings: List[finding.Finding], policy: registry_report.Policy, refresh: Bool) [fs,process,env,error] -> Result[Map[Str, Str], Error] {
  var edits: Map[Str, Str] = {}
  var dirs: List[Str] = []
  for row in findings {
    continue unless row.fixable
    guard let file = row.file else { continue }
    let path = Path(file)
    if path.name() == "config.toml" {
      let target = root / ".cargo/config.toml"
      let text = if target.is_file() ?? false { normalized(target.read_text()?) } else { "" }
      edits = edits.set(".cargo/config.toml", cargo(text, policy)?)
    } else if path.name() == ".npmrc" {
      let target = root / file
      let text = if target.is_file() ?? false { normalized(target.read_text()?) } else { "" }
      edits = edits.set(file, npm(file, text, policy)?)
    } else if path.name() == "pyproject.toml" {
      edits = edits.set(file, python(file, normalized((root / file).read_text()?), policy)?)
      dirs += [f"{path.parent()}"]
    } else if path.name() == "uv.lock" { dirs += [f"{path.parent()}"] }
  }
  if refresh and ! dirs.is_empty() { relock(root, set.from(dirs).to_list() |> sort |> collect(), edits) } else { Ok(edits) }
}
