##! Check Python project metadata and produce validated uv lockfile repairs.

use casefold
use finding
use fleet.intent
use pins
use python_ci
use python_lock
use python_project_edit
use python_requirements

const id = "python-standard"
const project_path = "pyproject.toml"
const lock_path = "uv.lock"
const version_path = ".python-version"

type Object = Map[Str, Any]

type Versions = Map[Str, Str]

type VersionFile = {problem: finding.Finding?, replacement: Str?}

pure problem(repo: Str, file: Str, message: Str, manual = false) -> finding.Finding {
  finding.finding(repo, id, file, message, fixable: ! manual)
}

pure failure(repo: Str, file: Str, message: Str) -> finding.Finding {
  finding.finding(repo, id, file, message, "operational")
}

## Read the approved Python tooling pins for policy and dependency checks.
export proc approved() [fs, env, error] -> Result[Versions, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/python-tools.toml"
  fail f"approved Python tool versions are a symlink: {file}" when file.is_symlink() ?? false
  let text = file.read_text() ?? { fail f"cannot read approved Python tool versions at {file}: {.message}" }
  pins.python_versions(text)
}

proc version_file(root: Path, repo: Str) -> VersionFile {
  let file = root / version_path
  if file.kind()? == "symlink" {
    return {problem: failure(repo, version_path, ".python-version is a symlink and is not followed"), replacement: null}
  }

  let unchanged = VersionFile(problem: null, replacement: null)
  return unchanged unless file.kind(follow_symlinks: true)? != null
  if file.kind()? != "file" {
    return {problem: failure(repo, version_path, ".python-version is not a regular file"), replacement: null}
  }

  guard let text = file.read_text() else { |error|
    return {problem: failure(repo, version_path, f"cannot read .python-version: {error.message}"), replacement: null}
  }
  let hit = rx"^(3\.[0-9]+(?:\.[0-9]+)?)(\r?\n?)$".captures(text)
  if hit.is_empty() {
    return {
      problem: problem(repo, version_path, ".python-version must be one explicit Python 3 version", true),
      replacement: null,
    }
  }

  return unchanged unless pins.older(hit[1], python_requirements.floor)
  let minimum = python_requirements.floor
  {
    problem: problem(repo, version_path, f".python-version must be at least {minimum} (found {hit[1]})"),
    replacement: if hit[2] == "" { minimum } else { minimum + "\n" },
  }
}

pure normalize(name: Str) -> Str { casefold.fold(rx"[-_.]+".replace(name, with: "-")) }

pure dev_entries(project: Object) -> List[Str]? {
  guard let groups = intent.object_at(project, "dependency-groups") else { return null }
  return [] unless "dev" in groups
  guard let found = intent.field(groups, "dev").require(List[Str]) else { return null }
  found
}

pure version(entries: List[Str], name: Str) -> Str? {
  let found: List[Str] = collect {
    for entry in entries {
      let parts = rx"^([A-Za-z0-9][A-Za-z0-9._-]*)".captures(entry)
      yield entry when ! parts.is_empty() and normalize(parts[1]) == name
    }
  }
  return null unless found.len() == 1
  let exact = rx"^(uv|ruff|ty)==([0-9]+(?:\.[0-9]+){1,3})$".captures(found[0])
  if exact.is_empty() { null } else { exact[2] }
}

pure locked(lock: Object, name: Str) -> List[Str] {
  let packages = intent.field(lock, "package").require(List[Any]) ?? []
  collect {
    for raw in packages {
      guard let pkg = raw.require(Object) else { continue }
      continue unless normalize(intent.field(pkg, "name").require(Str) ?? "") == name
      guard let label = intent.field(pkg, "version").require(Str) else { continue }
      yield label
    }
  }
}

pure requirement(project: Object) -> Str? {
  let metadata = intent.object_at(project, "project") ?? {}
  guard let found = intent.field(metadata, "requires-python").require(Str) else { return null }
  found
}

pure compatible(lock: Object, required: Str) -> Bool {
  guard let value = intent.field(lock, "requires-python").require(Str) else { return false }
  python_requirements.same(required, value)
}

proc lock_issues(root: Path, repo: Str, required: Str?, expected: Versions) -> List[finding.Finding] {
  let file = root / lock_path
  return [failure(repo, lock_path, "uv.lock is a symlink and is not followed")] when file.kind()? == "symlink"
  return [problem(repo, lock_path, "uv.lock is required for Python standards")] unless file.kind()? == "file"
  guard let decoded = codec.read("toml", file) else { |error|
    return [failure(repo, lock_path, f"uv.lock is invalid TOML: {error.message}")]
  }
  let lock = decoded.require(Object) ?? {}
  let issues: List[finding.Finding] = collect {
    if required != null and ! compatible(lock, required) {
      yield problem(repo, lock_path, "uv.lock requires-python must match project.requires-python")
    }

    for name in pins.python_tools {
      guard let label = expected.get(name) else { continue }
      if locked(lock, name) != [label] {
        yield problem(repo, lock_path, f"uv.lock {name} version must match approved {name}=={label}")
      }
    }
  }
  issues
}

## Inspect Python tooling and CI without invoking the Python interpreter or uv.
export proc check(root: Path, repo: Str, tags: List[Str]) [fs, env, error] -> Result[List[finding.Finding], Error] {
  let file = root / project_path
  return Ok([failure(repo, project_path, "pyproject.toml is a symlink and is not followed")]) when file.kind()? == "symlink"
  return Ok([problem(repo, project_path, "Python standards require a root pyproject.toml")]) unless file.kind()? == "file"
  guard let project = codec.read("toml", file) else { |error|
    return Ok([failure(repo, project_path, f"pyproject.toml is invalid TOML: {error.message}")])
  }
  let doc = project.require(Object)?
  var rows = python_ci.check(root, repo, tags)?
  if let issue = version_file(root, repo).problem { rows += [issue] }
  let required = requirement(doc)
  let blocked = python_requirements.below_floor(required ?? "")
  if blocked {
    rows += [problem(repo, project_path, f"project.requires-python excludes Python >={python_requirements.floor}", true)]
  } else if ! python_requirements.has_floor(required ?? "") {
    rows += [problem(repo, project_path, f"project.requires-python must be >={python_requirements.floor}")]
  }

  let tools = intent.object_at(doc, "tool") ?? {}
  let ruff = intent.object_at(tools, "ruff") ?? {}
  let target = python_requirements.ruff_target()
  if (intent.field(ruff, "target-version").require(Str) ?? "") != target {
    rows += [problem(repo, project_path, f"tool.ruff.target-version must be {target}")]
  }

  let ty = intent.object_at(tools, "ty") ?? {}
  let environment = intent.object_at(ty, "environment") ?? {}
  if (intent.field(environment, "python-version").require(Str) ?? "") != python_requirements.floor {
    rows += [
      problem(repo, project_path, f"tool.ty.environment.python-version must be {python_requirements.floor}"),
    ]
  }

  let policy = approved()
  if let Err(error) = policy { rows += [failure(repo, "python-tools.toml", error.message)] }
  let entries = dev_entries(doc)
  if entries == null {
    rows += [problem(repo, project_path, "dependency-groups.dev must be an array of string requirements", true)]
  }

  var expected = policy ?? {}
  for name in pins.python_tools {
    let current = version(entries ?? [], name)
    let label = expected.get(name) ?? "version"
    if current == null {
      rows += [problem(repo, project_path, f"dev dependency {name} must be pinned as {name}=={label}")]
    } else if name not in expected {
      expected = expected.set(name, current)
    } else if current != label {
      rows += [problem(repo, project_path, f"dev dependency {name} must match approved {name}=={label}")]
    }
  }

  rows += lock_issues(root, repo, required, expected)
  if blocked { return Ok([{...row, fixable: false} for row in rows]) }
  Ok(rows)
}

## Return a coherent project, workflow and lockfile plan only after validating uv's output.
export proc plan(root: Path, repo: Str, tags: List[Str]) [fs, net, process, env, error] -> Result[Map[Str, Str], Error] {
  fail "uv.lock is a symlink and is not followed" when (root / lock_path).is_symlink() ?? false
  let file = root / project_path
  let creating = ! (file.exists() ?? false)
  fail "cannot refresh Python standards without a regular pyproject.toml" when (file.is_symlink() ?? false) or (! creating and ! (file.is_file() ?? false))
  let pin = version_file(root, repo)
  if let issue = pin.problem { fail issue.message unless issue.fixable }
  let versions = approved()?
  let updated = if creating {
    python_project_edit.skeleton(repo, versions)?
  } else {
    let text = file.read_text() ?? { fail f"cannot read pyproject.toml: {.message}" }
    let doc = codec.decode("toml", text)?.require(Object)?
    let current = requirement(doc)
    fail f"project.requires-python excludes Python >={python_requirements.floor}" when python_requirements.below_floor(current ?? "")
    python_project_edit.update(text, versions, python_requirements.update(current))?
  }
  guard let required = requirement(codec.decode("toml", updated)?.require()?) else {
    fail "refreshed pyproject.toml has no Python requirement"
  }
  let text = python_lock.refresh(root, updated, pin.replacement)?
  let decoded = codec.decode("toml", text) ?? { fail f"uv lock produced invalid TOML: {.message}" }
  let lock = decoded.require(Object)?
  fail "uv lock produced a lockfile with incompatible Python metadata" unless compatible(lock, required)
  for name in pins.python_tools {
    let expected = versions.get(name)?
    fail f"uv lock did not lock the refreshed {name} version {expected}" unless locked(lock, name) == [expected]
  }

  var edits = python_ci.plan(root, repo, tags)?
  if let replacement = pin.replacement { edits = edits.set(version_path, replacement) }
  Ok(edits.set(project_path, updated).set(lock_path, text))
}
