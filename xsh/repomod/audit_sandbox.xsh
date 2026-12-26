##! Run dependency upgrade tools in a disposable checkout copy.
use audit_cargo as cargo
use audit_manifests as manifests
use diagnostic
use fixer_tools
use stdlib.git

## A dependency upgrade command and its working directory.
export type UpgradeTask = {directory: Path, argv: List[Str], tool: Str}

## Result of upgrading a sandbox and its independently locked Cargo projects.
export type UpgradeResult = {ran: Bool, cargo_locks: List[Str]}

const ignored = [
  ".git",
  ".work",
  ".venv",
  "node_modules",
  "target",
  "dist",
  "build",
  "__pycache__",
  ".pytest_cache",
  ".ruff_cache",
]
const manifest_names = ["Cargo.toml", "package.json", "pyproject.toml", "go.mod"]

## Determine the tools applicable to one checkout, in execution order.
export proc tasks(root: Path, tags: List[Str]) [fs, error] -> Result[List[UpgradeTask], Error] {
  let result: List[UpgradeTask] = collect {
    if ("python" in tags or ((root / "pyproject.toml").is_file() ?? false)) and ((root / "uv.lock").is_file() ?? false) {
      yield UpgradeTask(directory: root, argv: ["uv", "lock", "--upgrade"], tool: "uv")
    }

    if "typescript" in tags or "javascript" in tags or ((root / "package.json").is_file() ?? false) {
      for project in manifests.js_project_roots(root)? {
        continue unless (project / "pnpm-lock.yaml").is_file() ?? false
        let args = [
          "pnpm",
          "update",
          "--latest",
          @if (project / "pnpm-workspace.yaml").is_file() ?? false {
            ["--recursive"]
          } else {
            []
          },
        ]
        yield UpgradeTask(directory: project, argv: args, tool: "pnpm")
      }
    }

    if (root / "Cargo.toml").is_file() ?? false {
      yield UpgradeTask(directory: root, argv: ["cargo", "update"], tool: "cargo")
    }

    if (root / "go.mod").is_file() ?? false {
      yield @[
        UpgradeTask(directory: root, argv: ["go", "get", "-u", "./..."], tool: "go"),
        UpgradeTask(directory: root, argv: ["go", "mod", "tidy"], tool: "go"),
      ]
    }
  }
  Ok(result)
}

## Run a task with a ten-minute timeout and isolated uv cache.
export proc run_task(task: UpgradeTask, cache_dir: Path) [fs, net, process, env, error] -> Result[Unit, Error] {
  fail "empty upgrade command" when task.argv.is_empty()
  let pinned = task.tool in fixer_tools.names
  let program = if pinned { fixer_tools.locate(task.tool)? } else { fp"{task.argv[0]}" }
  let arguments = task.argv[1..]
  let variables: Map[Str, Str] = match task.tool {
    "uv" => {UV_CACHE_DIR: f"{cache_dir}"},
    "cargo" => {PATH: fixer_tools.search_path(program)},
    else => {},
  }
  let attempt = try {
    cd (task.directory) {
      env (variables) { run.capture --bytes --timeout=600s $program @arguments }?
    }?
  }
  let result = attempt ?? { fail f"{task.argv.join(" ")} failed: {.message}" }
  if ! result.status.ok {
    let stderr = diagnostic.lossy(result.stderr).replace("\r\n", with: "\n").replace("\r", with: "\n").trim()
    let stdout = diagnostic.lossy(result.stdout).replace("\r\n", with: "\n").replace("\r", with: "\n").trim()
    let status = if result.status.signaled() { 0 - result.status.signal_number()? } else { result.status.exit_code()? }
    let detail = if stderr != "" { stderr } else if stdout != "" { stdout } else { f"exited with status {status}" }
    fail f"{task.argv.join(" ")} failed: {detail}"
  }

  Ok()
}

pure inside(path_value: Path, root: Path) -> Bool {
  let value = f"{path_value.normalize()}"
  let base = f"{root.normalize()}"
  value == base or value.starts_with(base + "/")
}

proc ignore(directory: Path, name: Str) -> Bool {
  return false when name not in ignored
  if name in ["build", "dist"] {
    for manifest in manifest_names { return false when (directory / name / manifest).is_file() ?? false }
  }

  true
}

proc safe_link(source: Path, target: Path, boundary: Path) {
  let value = source.readlink()?
  fail f"cannot safely copy symlink {source}: absolute target" when f"{value}".starts_with("/")
  fail f"cannot safely copy symlink {source}: target escapes sandbox" unless inside(
    (target.parent() / value).normalize(),
    boundary,
  )
  target.symlink(to: value)
  Ok(())
}

proc copy_metadata(source: Path, target: Path) {
  let metadata = fs.stat(source, follow_symlinks: false)?
  target.chmod(metadata.mode % 4096)
  fs.set_times(target, atime_ns: metadata.atime_ns, mtime_ns: metadata.mtime_ns)
  Ok(())
}

proc copy_directory(source: Path, dest: Path, boundary: Path) {
  dest.mkdir()
  for child in fs.children(source)? {
    let input = child.path
    let name = input.name()
    continue when ignore(source, name)
    let output = dest / name
    if input.is_symlink() ?? false {
      safe_link(input, output, boundary)
    } else if input.is_dir() ?? false {
      copy_directory(input, output, boundary)
    } else {
      fail f"cannot copy non-regular file {input}" unless fs.stat(input, follow_symlinks: false)?.kind == "file"
      input.copy(to: output)
      copy_metadata(input, output)
    }
  }

  copy_metadata(source, dest)
  Ok(())
}

proc git_visible(root: Path) -> Result[List[Str]?, Error] {
  return Ok(null) unless (root / ".git").exists() ?? false
  guard let names = git.files(root, ["--cached", "--others", "--exclude-standard"]) else { return Ok(null) }
  fail "cannot copy Git paths that are not UTF-8" unless names.undecodable.is_empty()
  Ok(set.from(names.paths).to_list() |> sort |> collect())
}

proc safe_parent(root: Path, relative: Str) {
  let parts = relative.split("/")
  var current = root
  for part in parts[..parts.len() - 1] {
    current = current / part
    fail f"scratch path contains a symlink: {current}" when current.is_symlink() ?? false
    if ! (current.exists() ?? false) { current.mkdir() }
    fail f"scratch path is not a directory: {current}" unless current.is_dir() ?? false
  }

  Ok(())
}

proc safe_source_parent(root: Path, relative: Str) [fs, error] {
  let parts = relative.split("/")
  var current = root
  for part in parts[..parts.len() - 1] {
    current = current / part
    fail f"checkout path contains a symlink: {current}" when current.is_symlink() ?? false
  }

  Ok(())
}

## Copy a checkout's Git-visible files, falling back to a pruned tree; refuse escaping symlinks.
export proc copy_tree(root: Path, destination: Path, boundary: Path) [fs, process, error] -> Result[Unit, Error] {
  let safe_boundary = boundary.resolve()?
  let absolute_destination = path.absolute(destination).normalize()
  let original = root.resolve()?
  fail "scratch destination overlaps the checkout" when inside(absolute_destination, original) or inside(
    original,
    absolute_destination,
  )
  fail f"scratch destination escapes boundary: {destination}" unless inside(absolute_destination, safe_boundary)
  fail f"scratch destination already exists: {destination}" when (destination.exists() ?? false) or (destination.is_symlink() ?? false)
  safe_parent(safe_boundary, f"{absolute_destination.relative_to(safe_boundary)}")
  let listing = git_visible(root)?
  return copy_directory(root, absolute_destination, safe_boundary) when listing == null
  absolute_destination.mkdir()
  for relative in listing {
    fail f"unsafe Git-visible path: {relative}" when relative.starts_with("/") or ".." in relative.split("/")
    safe_source_parent(root, relative)
    let source = root / relative
    let target = absolute_destination / relative
    safe_parent(absolute_destination, relative)
    if source.is_symlink() ?? false {
      safe_link(source, target, safe_boundary)
    } else if source.is_dir() ?? false {
      copy_directory(source, target, safe_boundary)
    } else if source.is_file() ?? false {
      source.copy(to: target)
      copy_metadata(source, target)
    }
  }

  Ok(())
}

pure field(data: Map[Str, Any], key: Str) -> Any { data.get(key) ?? null }

pure object(value: Any) -> Map[Str, Any] { value.require(Map[Str, Any]) ?? {} }

proc workspace_members(project: Path) -> Result[List[Path], Error] {
  let path = project / "pnpm-workspace.yaml"
  return Ok([]) when (path.is_symlink() ?? false) or ! (path.is_file() ?? false)
  guard let source = path.read_text() else { return Ok([]) }
  guard let decoded = yaml.decode(source) else { return Ok([]) }
  let patterns = field(object(decoded), "packages").require(List[Any]) ?? []
  let members: List[Path] = collect {
    for item in patterns {
      guard let pattern = item.require(Str) else { continue }
      continue when pattern.starts_with("!") or ".." in pattern
      for candidate in project.glob(pattern)? { yield candidate when (candidate / "package.json").is_file() ?? false }
    }
  }
  Ok(members)
}

## Files eligible to appear in an upgrade plan, in Python's discovery order.
export proc candidate_relatives(root: Path) [fs, error] -> Result[List[Str], Error] {
  var result = ["uv.lock", "Cargo.lock", "go.mod", "go.sum"]
  for manifest in cargo.manifests(root)? { result += [f"{manifest.relative_to(root)}"] }
  for project in manifests.js_project_roots(root)? {
    let relative = f"{project.relative_to(root)}"
    let prefix = if relative == "." { "" } else { relative + "/" }
    result += [prefix + "pnpm-lock.yaml", prefix + "package.json"]
    for member in workspace_members(project)? { result += [f"{(member / "package.json").relative_to(root)}"] }
  }

  var unique = []
  for item in result { if item not in unique { unique += [item] } }
  Ok(unique)
}

proc safe_file(root: Path, relative: Str) [fs, error] -> Bool {
  var current = root
  for part in relative.split("/") {
    current = current / part
    return false when current.is_symlink() ?? false
  }

  true
}

## Find independently locked Cargo workspaces owning edited manifests.
export proc changed_cargo_locks(root: Path, work: Path) [fs, net, process, env, error] -> Result[List[Str], Error] {
  let project = work.resolve()?
  var locks: Set[Str] = set.empty()
  for original in cargo.manifests(root)? {
    let relative = f"{original.relative_to(root)}"
    fail f"unsafe Cargo manifest: {relative}" unless safe_file(root, relative) and safe_file(project, relative)
    let copied = project / relative
    fail f"missing copied Cargo manifest: {relative}" unless copied.is_file() ?? false
    continue when original.read_text()? == copied.read_text()?
    let program = fixer_tools.locate("cargo")?
    let response = cd (project) {
      env ({PATH: fixer_tools.search_path(program)}) {
        run.capture --text --timeout=600s $program locate-project --workspace --message-format plain --manifest-path $copied
      }?
    }?
    fail f"cargo locate-project failed for {relative}: {response.stderr.trim()}" unless response.status.ok
    let raw = response.stdout.trim()
    fail f"invalid Cargo workspace for {relative}: {raw}" when raw == "" or "\n" in raw or ! raw.starts_with("/")
    let owner = fp"{raw}".normalize()
    fail f"unsafe Cargo workspace for {relative}: {raw}" unless f"{owner}" == raw and owner.name() == "Cargo.toml" and inside(owner, project) and inside(
      copied.parent(),
      owner.parent(),
    )
    let owner_relative = f"{owner.relative_to(project)}"
    fail f"unsafe Cargo workspace for {relative}: {raw}" unless safe_file(root, owner_relative) and safe_file(project, owner_relative) and (owner.is_file() ?? false)
    if owner.parent() == project {
      fail "unsafe root Cargo.lock" unless safe_file(root, "Cargo.lock") and safe_file(project, "Cargo.lock")
      continue
    }
    let lock = owner.parent() / "Cargo.lock"
    let lock_relative = f"{lock.relative_to(project)}"
    fail f"independent Cargo workspace has no safe existing lockfile: {lock_relative}" unless safe_file(root, lock_relative) and safe_file(
      project,
      lock_relative,
    ) and ((root / lock_relative).is_file() ?? false) and (lock.is_file() ?? false)
    locks = locks.add(lock_relative)
  }
  Ok(locks.to_list() |> sort |> collect())
}

## Compare only eligible UTF-8 files, refusing any symlink component.
export proc changed_plan(root: Path, work: Path, cargo_locks: List[Str] = []) [fs, error] -> Result[Map[Str, Str], Error] {
  fail "cannot compare through a symlinked checkout or sandbox" when (root.is_symlink() ?? false) or (work.is_symlink() ?? false)
  var plan: Map[Str, Str] = {}
  for relative in cargo_locks {
    fail f"unsafe Cargo lockfile path: {relative}" when relative.starts_with("/") or ! [part for part in relative.split("/") if part in ["", ".", ".."]].is_empty() or ! relative.ends_with("/Cargo.lock")
    fail f"unsafe Cargo lockfile path: {relative}" unless safe_file(root, relative) and safe_file(work, relative) and ((root / relative).is_file() ?? false) and ((work / relative).is_file() ?? false)
  }
  for relative in [@candidate_relatives(root)?, @cargo_locks] {
    let updated_file = work / relative
    continue unless safe_file(work, relative) and safe_file(root, relative)
    continue unless updated_file.is_file() ?? false
    let updated = updated_file.read_text() ?? { fail f"cannot read refreshed {relative}: {.message}" }
    let normalized = updated.replace("\r\n", with: "\n").replace("\r", with: "\n")
    let original = root / relative
    var before = null
    if original.is_file() ?? false {
      let source = original.read_text() ?? { fail f"cannot read {relative}: {.message}" }
      before = source.replace("\r\n", with: "\n").replace("\r", with: "\n")
    }

    if before != normalized { plan = plan.set(relative, normalized) }
  }

  Ok(plan)
}

pure relative_path(value: Path, start: Path) -> Path {
  let left = value.normalize().components()
  let right = start.normalize().components()
  var common = 0
  while common < left.len() and common < right.len() and left[common] == right[common] { common += 1 }
  var result = p"."
  for _ in range(right.len() - common) { result = result / ".." }
  for item in left[common..] { result = result / item }
  result
}

proc sibling_sources(root: Path) -> Result[List[Path], Error] {
  var sources: Set[Str] = set.empty()
  let direct = cargo.direct(root)?
  for dependency in direct.dependencies {
    if dependency.has_path {
      if let value = dependency.path_value {
        let manifest = root / dependency.manifest
        sources = sources.add(f"{(manifest.parent() / value).normalize()}")
      }
    }
  }

  let py = manifests.python_direct(root)?
  if let document = py.document {
    let tool = object(field(document, "tool"))
    let uv = object(field(tool, "uv"))
    for entry in object(field(uv, "sources")) {
      if let Ok(value) = field(object(entry.value), "path").require(Str) {
        sources = sources.add(f"{(root / value).normalize()}")
      }
    }
  }

  for project in manifests.js_project_roots(root)? {
    let deps = manifests.js_direct(project)?
    for entry in deps {
      let spec = entry.value
      var target = null
      if spec.starts_with("link:") or spec.starts_with("file:") {
        target = spec.split(":")[1..].join(":")
      } else if spec.starts_with(".") {
        target = spec
      }

      if let value = target { sources = sources.add(f"{(project / value).normalize()}") }
    }
  }

  Ok([fp"{value}" for value in sources.to_list() |> sort |> collect()])
}

proc copy_siblings(root: Path, work: Path) {
  let sandbox = work.parent()
  let boundary = sandbox.parent()
  for source in sibling_sources(root)? {
    continue unless source.exists() ?? false
    continue when source == root or inside(source, root)
    let destination = (sandbox / relative_path(source, root.parent())).normalize()
    continue unless inside(destination, boundary)
    continue when (destination.exists() ?? false) or (destination.is_symlink() ?? false)
    safe_parent(boundary, f"{destination.relative_to(boundary)}")
    let resolved = source.resolve()?
    if resolved.is_dir() ?? false {
      copy_tree(resolved, destination, boundary)
    } else {
      resolved.copy(to: destination)
      copy_metadata(resolved, destination)
    }
  }

  Ok(())
}

## A Cargo string edit at an exact path in the decoded TOML document.
export type EditTarget = {path: List[Str], old: Str, new: Str}

## Form an upgraded Cargo requirement with the original precision and caret style.
export pure requested(requirement: Str, latest: Str) -> Str? {
  let groups = rx"(?u)^(\^?)(\d+(?:\.\d+){0,2})$".captures(requirement)
  return null when groups.is_empty()
  let count = groups[2].split(".").len()
  let parts = latest.split(".")
  let end = if count < parts.len() { count } else { parts.len() }
  groups[1] + parts[..end].join(".")
}

pure table_targets(table: Map[Str, Any], prefix: List[Str], upgrades: Map[Str, Str]) -> List[EditTarget] {
  let result: List[EditTarget] = collect {
    for dependency in table {
      let raw = dependency.value
      let spec = object(raw)
      let package = if let Ok(value) = field(spec, "package").require(Str) { value } else { dependency.key }
      let key = manifests.normalize_rust(package)
      guard let latest = upgrades.get(key) else { continue }
      let requirement = if let Ok(value) = raw.require(Str) { value } else { field(spec, "version").require(Str) ?? "" }
      continue when requirement == "" or cargo.req_satisfies(requirement, latest)
      guard let next = requested(requirement, latest) else { continue }
      let path = [@prefix, dependency.key, @if raw is Str { [] } else { ["version"] }]
      yield EditTarget(path:, old: requirement, new: next)
    }
  }
  result
}

pure cargo_targets(document: Map[Str, Any], upgrades: Map[Str, Str]) -> List[EditTarget] {
  var result: List[EditTarget] = []
  for kind in ["dependencies", "dev-dependencies", "build-dependencies"] {
    result += table_targets(object(field(document, kind)), [kind], upgrades)
  }

  let workspace = object(field(document, "workspace"))
  for kind in ["dependencies", "dev-dependencies", "build-dependencies"] {
    result += table_targets(object(field(workspace, kind)), ["workspace", kind], upgrades)
  }

  for target in object(field(document, "target")) {
    for kind in ["dependencies", "dev-dependencies", "build-dependencies"] {
      result += table_targets(object(field(object(target.value), kind)), ["target", target.key, kind], upgrades)
    }
  }

  result
}

pure header_path(line: Str) -> List[Str]? {
  let text = line.trim()
  return null unless text.starts_with("[") and ! text.starts_with("[[")
  guard let end = text.find("]") else { return null }
  let raw = bytes.from_text(text)
  let suffix = (raw[end + 1..] as Str).trim()
  return null when suffix != "" and ! suffix.starts_with("#")
  let inner = raw[1..end] as Str
  var quote = ""
  var current = ""
  let result: List[Str] = collect {
    for character in inner {
      if quote != "" {
        if character == quote { quote = "" } else { current += character }
      } else if character in ["'", "\""] {
        quote = character
      } else if character == "." {
        yield current.trim()
        current = ""
      } else {
        current += character
      }
    }
  }
  return null when quote != ""
  [@result, current.trim()]
}

pure assignment(line: Str) -> Str? {
  let pattern = rx"""^\s*([A-Za-z0-9_-]+|'[^']+'|"[^"]+")\s*="""
  let groups = pattern.captures(line)
  return null when groups.is_empty()
  let parsed = codec.decode("toml", groups[1] + "=0") ?? { |_| return null }
  let entries = object(parsed)
  if entries.len() == 1 { entries.keys()[0] } else { null }
}

pure set_nested(document: Map[Str, Any], path: List[Str], value: Str) -> Map[Str, Any] {
  return document.set(path[0], value) when path.len() == 1
  let child = object(field(document, path[0]))
  document.set(path[0], set_nested(child, path[1..], value))
}

pure replacement(line: Str, old: Str, next: Str, inline: Str?) -> Str? {
  let pattern = if inline == "version" {
    rx"""(?:^|[\s,{])version\s*=\s*['"][^'"\\]*['"]"""
  } else if inline == "rev" {
    rx"""(?:^|[\s,{])rev\s*=\s*['"][^'"\\]*['"]"""
  } else {
    rx"""=\s*['"][^'"\\]*['"]"""
  }
  let found = pattern.find(line)
  return null when found.len() != 1
  let match_text = found[0].text
  let offset = match_text.byte_len() - old.byte_len() - 1
  return null when offset < 1 or ! (match_text.ends_with("'" + old + "'") or match_text.ends_with("\"" + old + "\""))
  let raw = bytes.from_text(line)
  let begin = found[0].start + offset
  let end = begin + old.byte_len()
  raw[..begin] as Str + next + raw[end..] as Str
}

## Rewrite recognized Cargo version strings; refuse edits whose source layout cannot be proved safe.
export pure upgrade_manifest(source: Str, upgrades: Map[Str, Str], relative: Str) -> Result[Str, Error] {
  let raw = codec.decode("toml", source)?
  guard let original = raw.require(Map[Str, Any]) else { fail f"cannot parse Cargo manifest: {relative}" }
  apply_edits(source, original, cargo_targets(original, upgrades), relative)
}

## Apply only unambiguous source edits and verify the full decoded result.
export pure edit_manifest(source: Str, targets: List[EditTarget], relative: Str) -> Result[Str, Error] {
  let original = codec.decode("toml", source)?.require(Map[Str, Any])?
  apply_edits(source, original, targets, relative)
}

pure apply_edits(source: Str, original: Map[Str, Any], targets: List[EditTarget], relative: Str) -> Result[Str, Error] {
  fail "empty Cargo edit path" unless [item for item in targets if item.path.is_empty()].is_empty()
  return Ok(source) when targets.is_empty()
  var expected = original
  for target in targets { expected = set_nested(expected, target.path, target.new) }
  var pending = targets
  var path = []
  var output = []
  for line in source.split("\n") {
    if let header = header_path(line) {
      path = header
      output += [line]
      continue
    }

    guard let key = assignment(line) else {
      output += [line]
      continue
    }
    let actual = [@path, key]
    var edited = line
    for target in pending {
      if target.path == actual {
        guard let changed = replacement(edited, target.old, target.new, null) else {
          fail f"cannot preserve Cargo manifest layout: {relative}"
        }
        edited = changed
        pending = [row for row in pending if row.path != target.path]
        break
      }

      if target.path.len() == actual.len() + 1 and target.path[..actual.len()] == actual and target.path[-1] in [
        "version",
        "rev",
      ] {
        guard let changed = replacement(edited, target.old, target.new, target.path[-1]) else {
          fail f"cannot preserve Cargo manifest layout: {relative}"
        }
        edited = changed
        pending = [row for row in pending if row.path != target.path]
      }
    }

    output += [edited]
  }

  fail f"cannot preserve Cargo manifest layout: {relative}" unless pending.is_empty()
  let rendered = output.join("\n")
  let decoded = codec.decode("toml", rendered) ?? { |_| fail f"cannot preserve Cargo manifest layout: {relative}" }
  let actual = codec.encode("json", decoded) ?? { |_| fail f"cannot preserve Cargo manifest layout: {relative}" }
  let wanted = codec.encode("json", expected) ?? { |_| fail f"cannot preserve Cargo manifest layout: {relative}" }
  fail f"cannot preserve Cargo manifest layout: {relative}" unless actual == wanted
  Ok(rendered)
}

## Remove Cargo source replacement while retaining unrelated TOML; refuse ambiguous layouts.
export pure drop_cargo_source(source: Str) -> Result[Str, Error] {
  let decoded = codec.decode("toml", source)?
  let original = object(decoded)
  return Ok(source) when "source" not in original
  let expected = original.remove("source")
  var in_source = false
  var table = []
  let result: List[Str] = collect {
    for line in source.split("\n") {
      if let header = header_path(line) {
        table = header
        in_source = ! header.is_empty() and header[0] == "source"
        yield line unless in_source
        continue
      }

      continue when in_source
      if table.is_empty() { if let key = assignment(line) { continue when key == "source" } }
      yield line
    }
  }
  let rendered = result.join("\n")
  let parsed = codec.decode("toml", rendered) ?? { |_|
    fail "cannot preserve Cargo config layout while removing source replacement"
  }
  let observed = codec.encode("json", parsed) ?? { |_|
    fail "cannot preserve Cargo config layout while removing source replacement"
  }
  let wanted = codec.encode("json", expected) ?? { |_|
    fail "cannot preserve Cargo config layout while removing source replacement"
  }
  fail "cannot preserve Cargo config layout while removing source replacement" unless observed == wanted
  Ok(rendered)
}

pure regex_escape(value: Str) -> Str { rx"([\\.^$|?*+()\[\]{}])".replace(value, with: "\\$1") }

## Remove mirror-specific pnpm tarball URLs without dropping integrity values.
export pure drop_tarball_urls(source: Str, registry: Str) -> Result[Str, Error] {
  let pattern = regex.compile(",[ \\t]*tarball:[ \\t]*" + regex_escape(registry) + "[^\\s,}]*")?
  Ok(pattern.replace(source, with: ""))
}

proc prepare_upstream(work: Path) {
  let config = work / ".cargo/config.toml"
  if (config.is_file() ?? false) and ! (config.is_symlink() ?? false) {
    fail "cannot rewrite Cargo config through a symlinked directory" unless safe_file(work, ".cargo/config.toml")
    let source = config.read_text()?
    let after = drop_cargo_source(source)?
    if after != source { config.write(after) }
  }

  Ok(())
}

proc prepare_npm(project: Path, registry: Str) {
  let lock = project / "pnpm-lock.yaml"
  if (lock.is_file() ?? false) and ! (lock.is_symlink() ?? false) {
    let text = lock.read_text()?
    let updated = drop_tarball_urls(text, registry)?
    if updated != text { lock.write(updated) }
  }

  let file = project / ".npmrc"
  fail f"cannot rewrite symlinked npm configuration: {file}" when file.is_symlink() ?? false
  let old = if file.is_file() ?? false { file.read_text()? } else { "" }
  let rows = old.replace("\r\n", with: "\n").replace("\r", with: "\n").split("\n")
  let kept = [line for line in rows if line.split("=")[0].trim() != "@laputa-systems:registry"]
  var trimmed = kept
  if ! trimmed.is_empty() and trimmed[-1] == "" { trimmed = trimmed[..trimmed.len() - 1] }
  file.write_lines([@trimmed, "@laputa-systems:registry=" + registry])
  Ok(())
}

proc validate_links(directory: Path, boundary: Path) {
  for child in fs.children(directory)? {
    let current = child.path
    if current.is_symlink() ?? false {
      let link = current.readlink()?
      fail f"cannot safely use symlink {current}: absolute target" when f"{link}".starts_with("/")
      let target = (current.parent() / link).normalize()
      fail f"cannot safely use symlink {current}: target escapes sandbox" unless inside(target, boundary)
      var cursor = boundary
      let relative = f"{target.relative_to(boundary)}"
      for part in relative.split("/") {
        continue when part in ["", "."]
        cursor = cursor / part
        if cursor.is_symlink() ?? false {
          let resolved = cursor.resolve() ?? { |_| fail f"cannot safely resolve symlink {cursor}" }
          fail f"cannot safely use symlink {current}: target escapes sandbox" unless inside(resolved, boundary)
        }

        break unless cursor.exists() ?? false
      }
    } else if current.is_dir() ?? false {
      validate_links(current, boundary)
    }
  }

  Ok(())
}

proc update_cargo(work: Path, upgrades: Map[Str, Str]) {
  return Ok(()) when upgrades.is_empty()
  for manifest in cargo.manifests(work)? {
    let relative = f"{manifest.relative_to(work)}"
    fail f"cannot rewrite Cargo manifest through a symlink: {relative}" unless safe_file(work, relative)
    let source = manifest.read_text()?
    let after = upgrade_manifest(source, upgrades, relative)?
    if after != source { manifest.write(after) }
  }

  Ok(())
}

proc cargo_snapshot(root: Path) -> Result[Map[Str, Str], Error] {
  var result: Map[Str, Str] = {}
  for manifest in cargo.manifests(root)? {
    let relative = f"{manifest.relative_to(root)}"
    fail f"unsafe Cargo manifest: {relative}" unless safe_file(root, relative)
    result = result.set(relative, manifest.read_text()?)
  }
  Ok(result)
}

proc prepare_boundary(raw: Path, source: Path) -> Result[Path, Error] {
  let absolute = path.absolute(raw).normalize()
  var ancestor = absolute
  while ! (ancestor.exists() ?? false) and ! (ancestor.is_symlink() ?? false) {
    let parent = ancestor.parent()
    fail f"cannot find scratch ancestor: {raw}" when parent == ancestor
    ancestor = parent
  }

  fail f"scratch ancestor is a symlink: {ancestor}" when ancestor.is_symlink() ?? false
  let resolved = ancestor.resolve()?
  fail f"scratch ancestor resolves through a symlink: {ancestor}" when resolved != ancestor
  fail "scratch boundary overlaps the checkout" when inside(resolved, source) or inside(source, resolved)
  absolute.mkdir()
  let actual = absolute.resolve()?
  fail "scratch boundary overlaps the checkout" when inside(actual, source) or inside(source, actual)
  Ok(actual)
}

## Copy the checkout and its sibling inputs below work.parent().parent() and validate all links.
export proc stage(root: Path, work: Path) [fs, process, error] -> Result[Unit, Error] {
  let source = root.resolve()?
  let parent = work.parent()
  let boundary = prepare_boundary(parent.parent(), source)?
  let sandbox = boundary / parent.name()
  fail f"scratch parent is a symlink: {sandbox}" when sandbox.is_symlink() ?? false
  sandbox.mkdir()
  let project = sandbox / work.name()
  fail "scratch destination overlaps the checkout" when inside(project, source) or inside(source, project)
  copy_tree(source, project, boundary)
  copy_siblings(source, project)
  validate_links(sandbox, boundary)
  Ok(())
}

## Populate a caller-owned sandbox and run upgrade tools from its copied checkout.
export proc upgrade_with_locks(
  root: Path,
  tasks: List[UpgradeTask],
  work: Path,
  upstream: Bool,
  cargo_upgrades: Map[Str, Str],
  python_index: Str,
  npm_registry: Str,
  held_npm: List[Str],
) [fs, net, process, env, error] -> Result[UpgradeResult, Error] {
  var selected = tasks
  if upstream { selected = [item for item in selected if item.tool != "go"] }
  return Ok(UpgradeResult(ran: false, cargo_locks: [])) when selected.is_empty()
  let required = set.from([item.tool for item in selected]).to_list()
  for tool in required { if tool in fixer_tools.names { let _ = fixer_tools.locate(tool)? } }
  let missing = [tool for tool in required if tool not in fixer_tools.names and process.which(tool) is Err(_)]
    |> sort
    |> collect()
  if ! missing.is_empty() {
    fail f"{missing.join(" and ")} {if missing.len() == 1 { "is" } else { "are" }} required to upgrade dependencies and was not found"
  }

  stage(root, work)
  let project = work.resolve()?
  let boundary = project.parent().parent()
  if upstream { prepare_upstream(project) }
  if ! [item for item in selected if item.tool == "cargo"].is_empty() { update_cargo(project, cargo_upgrades) }
  let check_cargo = ! upstream and ! cargo_upgrades.is_empty() and ! [item for item in selected if item.tool == "cargo"].is_empty()
  if check_cargo {
    for relative in ["Cargo.toml", "Cargo.lock"] {
      fail f"unsafe root {relative}" unless safe_file(root, relative) and safe_file(project, relative)
    }
  }
  let snapshot = if check_cargo { cargo_snapshot(project)? } else { {} }
  let cargo_locks = if check_cargo { changed_cargo_locks(root, project)? } else { [] }
  if check_cargo {
    for lock in cargo_locks {
      selected += [UpgradeTask(directory: root / fp"{lock}".parent(), argv: ["cargo", "update"], tool: "cargo")]
    }
  }
  let cache = boundary / "cache"
  fail f"scratch cache is a symlink: {cache}" when cache.is_symlink() ?? false
  cache.mkdir()
  for task in selected {
    let relative = f"{task.directory.relative_to(root)}"
    fail f"upgrade task escapes checkout: {relative}" when relative.starts_with("/") or ".." in relative.split("/")
    let directory = if relative == "." { project } else { project / relative }
    fail f"upgrade task directory is unsafe: {relative}" unless safe_file(project, relative) and (directory.is_dir() ?? false)
    var args = task.argv
    if upstream and task.tool == "pnpm" { prepare_npm(directory, npm_registry) }
    if task.tool == "pnpm" {
      # pnpm's own release is pinned by typescript-tools.toml, not the
      # held set, so exclude it from the latest update too.
      args += ["!pnpm", @["!" + name for name in held_npm]]
    }

    if task.tool == "uv" {
      # Owned wheels live only in the stuff index; without it, uv resolves
      # laputa-buildlib against pypi.org and the relock fails. Upstream
      # runs keep pypi.org as the default so public packages still resolve.
      args += [
        "--index",
        python_index,
        @if upstream {
          ["--default-index", "https://pypi.org/simple"]
        } else {
          ["--default-index", python_index]
        },
        "--index-strategy",
        "unsafe-best-match",
      ]
    }

    if upstream and task.tool == "pnpm" { args += ["--registry=https://registry.npmjs.org/"] }
    run_task(UpgradeTask(directory:, argv: args, tool: task.tool), cache)
  }

  if check_cargo {
    fail "Cargo manifests changed while resolving upgrades" unless cargo_snapshot(project)? == snapshot
    fail "root Cargo.lock was not safely refreshed" unless safe_file(project, "Cargo.lock") and ((project / "Cargo.lock").is_file() ?? false)
  }
  Ok(UpgradeResult(ran: true, cargo_locks:))
}

## Populate a caller-owned sandbox and report whether upgrade tools ran.
export proc upgrade(
  root: Path,
  tags: List[Str],
  work: Path,
  upstream: Bool,
  cargo_upgrades: Map[Str, Str],
  python_index: Str,
  npm_registry: Str,
  held_npm: List[Str],
) [fs, net, process, env, error] -> Result[Bool, Error] {
  let selected = tasks(root, tags)?
  let result = upgrade_with_locks(root, selected, work, upstream, cargo_upgrades, python_index, npm_registry, held_npm)?
  Ok(result.ran)
}
