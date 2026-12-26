##! Produce registry configuration edits and isolated lockfile refreshes.

use diagnostic
use finding
use fixer_tools
use fleet.intent
use python_lock
use registry_cargo_coverage
use registry_npm_coverage
use registry_packages
use registry_report

type Object = Map[Str, Any]

pure normalized(value: Str) -> Str { value.replace("\r\n", with: "\n").replace("\r", with: "\n") }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

pure field(value: Object, key: Str) -> Any { intent.field(value, key) }

proc cargo(text: Str, policy: registry_report.Policy) -> Result[Str] {
  let document = toml.decode(text)?.require(Object)?
  let by_hand = f"point crates-io at {policy.cargo_source} by hand"
  let sources: Map[Object] = if "source" in document {
    field(document, "source").require(Map[Object]) ?? { |_| fail f".cargo/config.toml has a source that is not a table; {by_hand}" }
  } else {
    {}
  }
  let crates: Object = sources.get("crates-io") ?? {}
  var names = []
  var next: Str? = "crates-io"
  while let name = next {
    break when name in names
    names += [name]
    next = field(sources.get(name) ?? {}, "replace-with").require(Str) ?? null
  }
  for name in [@names, "stuff"] {
    let source: Object = sources.get(name) ?? {}
    let local = [kind for kind in ["directory", "local-registry", "git"] if kind in source]
    fail f".cargo/config.toml source {name} is a {local[0]}; {by_hand}" unless local.is_empty()
  }

  # Cargo refuses two sources with the same registry and ignores a final slash.
  let approved_url = rx"/+$".replace(policy.cargo_source, with: "")
  let named = [
    name for name in sources.keys() if name != "crates-io" and rx"/+$".replace(
      field(sources.get(name)?, "registry").require(Str) ?? "",
      with: "",
    ) == approved_url
  ]
  fail f".cargo/config.toml gives {named.join(" and ")} the same registry; {by_hand}" when named.len() > 1
  let target = if named.is_empty() { "stuff" } else { named[0] }
  let approved: Object = {registry: policy.cargo_source}
  let updated = sources.set("crates-io", crates.remove("registry").set("replace-with", target)).set(target, approved)
  toml.encode(document.set("source", updated), source: text)
}

proc npm(path: Str, text: Str, policy: registry_report.Policy) -> Result[Str] {
  for entry in registry_packages.npm_entries(text) {
    fail f"{path} sets {entry.key}={entry.value}; replace it with registry={policy.npm_registry}" when entry.key == "registry" or entry.key.ends_with(
      ":registry",
    )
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
    if matches.is_empty() {
      updated += "\n[tool.uv]\n" + line
    } else {
      let found = matches[0]
      let index = bytes.from_text(updated)[..found.end].utf8()?.count_chars()
      let prefix = updated[..index]
      updated = prefix + line + updated[index..]
    }
  }

  updated += f"\n[[tool.uv.index]]\nurl = \"{policy.python_index}\"\ndefault = true\n"
  let checked = toml.decode(updated)?.require(Object)?
  let index = field(object(field(object(field(checked, "tool")), "uv")), "index")
  fail f"{path} could not be edited safely; add the stuff index by hand" unless index == [
    {url: policy.python_index, default: true},
  ]
  Ok(updated)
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

proc relock(root: Path, directories: List[Str], edits: Map[Str, Str]) -> Result[Map[Str, Str], Error] {
  let uv = fixer_tools.locate("uv")?
  let temporary = fs.tempdir()?
  let work = temporary.host_path()?
  defer { temporary.close() }
  let project = work / "project"
  fail f"cannot safely relock a symlinked project: {root}" when root.is_symlink() ?? false
  python_lock.copy_project(root, project, root.resolve()?, [".git", ".venv", ".work", "node_modules", "target"])
  for entry in edits {
    let target = safe(project, entry.key)?
    target.parent().mkdir()
    target.write(entry.value)
  }

  let cache = work / "cache"
  cache.mkdir()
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

# Cargo prefers the configuration nearest to the crate, so an edit of the root one cannot repair it.
proc refuse_nearer_cargo_sources(root: Path, file: Path, policy: registry_report.Policy) {
  var directory = (root / file).parent().parent()
  while directory != root {
    let config = directory / ".cargo/config.toml"
    if config.is_file() ?? false {
      let document = toml.decode(config.read_text()?)?.require(Object)?
      fail f"{config.relative_to(root)} sets its own sources; point crates-io at {policy.cargo_source} there by hand" when "source" in document
    }
    directory = directory.parent()
  }
}

## Return file edits for fixable findings, optionally refreshing uv lockfiles in scratch.
export proc plan(
  root: Path,
  findings: List[finding.Finding],
  ignored: List[Str],
  policy: registry_report.Policy,
  refresh: Bool,
  cargo_catalog: Object? = null,
  npm_catalog: Object? = null,
) [fs, net, process, env, error] -> Result[Map[Str, Str], Error] {
  var edits: Map[Str, Str] = {}
  let dirs: List[Str] = collect {
    for row in findings {
      continue unless row.fixable
      guard let file = row.file else { continue }
      let path = fp"{file}"
      if path.name() == "config.toml" {
        refuse_nearer_cargo_sources(root, path, policy)
        let target = root / ".cargo/config.toml"
        let text = if target.is_file() ?? false { normalized(target.read_text()?) } else { "" }
        edits = edits.set(".cargo/config.toml", cargo(text, policy)?)
      } else if path.name() == ".npmrc" {
        let target = root / file
        let text = if target.is_file() ?? false { normalized(target.read_text()?) } else { "" }
        edits = edits.set(file, npm(file, text, policy)?)
      } else if path.name() == "pyproject.toml" {
        edits = edits.set(file, python(file, normalized((root / file).read_text()?), policy)?)
        yield f"{path.parent()}"
      } else if path.name() == "uv.lock" {
        yield f"{path.parent()}"
      }
    }
  }
  if ".cargo/config.toml" in edits { registry_cargo_coverage.check(root, ignored, policy, cargo_catalog) }
  let npmrcs = [path for path in edits.keys() if fp"{path}".name() == ".npmrc"]
  registry_npm_coverage.check(root, npmrcs, policy, npm_catalog)
  if refresh and ! dirs.is_empty() {
    relock(root, set.from(dirs).to_list() |> sort |> collect(), edits)
  } else {
    Ok(edits)
  }
}
