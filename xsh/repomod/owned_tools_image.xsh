##! Generate and verify the owned-tools image's locked inputs.
use fleet.intent
use jsonout
use ownedpolicy
use substitutes
use tools_lock

type Object = intent.Object

## One generated file and its complete desired contents.
export type Planned = {path: Path, text: Str}

## A policy and its source preserve declaration order for diagnostics.
export type Policy = {data: Object, source: Str}

const triples = ["aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]
const lock_path = "docker/owned-tools/tools.lock.json"
const shim_names = ["buildlib-tasks", "buildlib-tasks.lock"]

pure field(data: Object, key: Str) -> Any { intent.field(data, key) }

pure repr(value: Any) -> Str {
  guard value != null else { return "None" }
  if let Ok(text) = value.require(Str) { return ownedpolicy.repr(text) }
  return if value is true { "True" } else { "False" } when value is Bool
  codec.encode("json", value) ?? "None"
}

## Read the image policy, rejecting missing files and symlinks.
export proc image_policy(policy: Path) [fs, error] -> Result[Policy, Error] {
  let file = policy / "owned-tools-image.toml"
  fail f"owned-tools image policy is missing or not a regular file: {file}" when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  let source = file.read_text() ?? { fail f"cannot load owned-tools image policy: {.message}" }
  let raw = codec.decode("toml", source) ?? { fail f"cannot load owned-tools image policy: {.message}" }
  Ok(Policy(data: raw.require()?, source:))
}

pure require_assets(names: List[Str], approved: Object) -> Result[Unit, Error] {
  for name in names {
    let entry = field(approved, name).require(Object) ?? {}
    let assets = field(entry, "assets").require(Object) ?? {}
    fail f"owned-tools image tool {name} has no approved musl asset for every architecture" unless [triple for triple in triples if triple not in assets].is_empty()
  }

  Ok(())
}

## Sorted policy tools, each approved for both Linux musl architectures.
export proc image_tools(policy: Path) [fs, error] -> Result[List[Str], Error] {
  let document = image_policy(policy)?
  guard let names = field(document.data, "tools").require(List[Str]) else {
    fail "owned-tools image policy needs a tools list of names"
  }
  let listed = names |> sort |> collect()
  require_assets(listed, tools_lock.read_policy(policy / "tools-lock.toml")?)
  Ok(listed)
}

## Image tools and their installation companions.
export proc lock_tools(policy: Path) [fs, error] -> Result[List[Str], Error] {
  let listed = image_tools(policy)?
  let companions = if "kache" in listed { ["kache-engine"] } else { [] }
  require_assets(companions, tools_lock.read_policy(policy / "tools-lock.toml")?)
  Ok(set.from(listed + companions).to_list() |> sort |> collect())
}

## Render the generated lock in Python's sorted indented JSON format.
export proc render_lock(root: Path, policy: Path) [fs, error] -> Result[Str, Error] {
  let approved = tools_lock.read_policy(policy / "tools-lock.toml")?
  let current = json.decode((root / lock_path).read_text() ?? "{}") ?? {}
  let locked = field(current.require(Object) ?? {}, "tools").require(Object) ?? {}
  var entries: Object = {}
  for name in lock_tools(policy)? {
    entries = entries.set(name, tools_lock.approved_for(field(locked, name), approved.get(name)?))
  }
  let result: Object = {schema: 1, tools: entries}
  Ok(jsonout.sorted_value(result, 0)? + "\n")
}

## Load present vendored bootstrap shims in their declared order.
export proc bootstrap_sources(policy: Path) [fs, error] -> Result[List[Planned], Error] {
  let result: List[Planned] = collect {
    for name in shim_names {
      let file = policy / "buildlib-bootstrap" / name
      yield Planned(path: file, text: file.read_text()?) when file.is_file() ?? false
    }
  }
  Ok(result)
}

## Compute desired lock and bootstrap content without writing files.
export proc planned_files(root: Path, policy: Path) [fs, error] -> Result[List[Planned], Error] {
  let directory = root / "docker/owned-tools"
  var result = [Planned(path: root / lock_path, text: render_lock(root, policy)?)]
  for shim in bootstrap_sources(policy)? {
    result += [Planned(path: directory / "bootstrap" / shim.path.name(), text: shim.text)]
  }

  Ok(result)
}

## Report files which are missing, unreadable or differ from policy.
export proc drift(root: Path, policy: Path) [fs, error] -> Result[List[Str], Error] {
  let problems: List[Str] = collect {
    for item in planned_files(root, policy)? {
      let existing = item.path.read_text()
      if let Err(problem) = existing {
        yield f"{item.path}: cannot read ({problem.message})"
        continue
      }

      if existing? != item.text {
        yield f"{item.path}: differs from fleet policy; run `sh fleet/xsh xsh/repomod/owned_tools_image_cli.xsh --write`"
      }
    }
  }
  Ok(problems)
}

## Validate and return package-manager substitutions for the image's tools.
export proc package_map(policy: Path) [fs, error] -> Result[Map[Str, Map[Str, Str]], Error] {
  let document = image_policy(policy)?
  let value = document.data.get("packages") ?? {}
  guard let packages = value.require(Object) else { fail "owned-tools image policy packages must be a table" }
  let tools = image_tools(policy)?
  let managers = if packages.is_empty() { [] } else { toml.declared_keys(document.source, path: ["packages"])? }
  var result: Map[Str, Map[Str, Str]] = {}
  for manager in managers {
    let normalized = substitutes.normalize_manager(manager)
    fail f"owned-tools image policy packages names an unknown manager {ownedpolicy.repr(manager)}" unless normalized in [
      "apk",
      "apt",
      "brew",
      "dnf",
      "pacman",
    ]
    fail f"owned-tools image policy packages lists manager {normalized} more than once" when normalized in result
    guard let entries = field(packages, manager).require(Object) else {
      fail f"owned-tools image policy packages.{manager} must be a table"
    }
    let names = if entries.is_empty() { [] } else { toml.declared_keys(document.source, path: ["packages", manager])? }
    var mapped: Map[Str, Str] = {}
    for original in names {
      let label = f"packages.{manager}.{original}"
      let name = original.trim()
      fail f"{label} must be a non-empty package name" when name == ""
      if name.starts_with("^") {
        let expression = regex.compile(name)
        if let Err(problem) = expression { fail f"{label} is not a valid package pattern: {problem.message}" }
      }

      let raw = field(entries, original)
      guard let tool = raw.require(Str) else {
        fail f"{label} names {repr(raw)}, which is not an owned-tools image tool"
      }
      fail f"{label} names {ownedpolicy.repr(tool)}, which is not an owned-tools image tool" unless tool in tools
      mapped = mapped.set(name, tool)
    }

    result = result.set(normalized, mapped)
  }

  Ok(result)
}

## Read the owned-tools Dockerfile, refusing symlinks and missing files.
export proc dockerfile_text(root: Path) [fs, error] -> Result[Str, Error] {
  let file = root / "docker/owned-tools/Dockerfile"
  fail f"owned-tools Dockerfile is missing or not a regular file: {file}" when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  file.read_text()
}
